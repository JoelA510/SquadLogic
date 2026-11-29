import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const id = z.uuid();
const count = z.number().int().nonnegative();
const stamp = z.iso.datetime({ offset: true }).nullable();
const counts = z.object(
  Object.fromEntries(
    [
      'created',
      'updated',
      'unchanged',
      'unmatched',
      'warnings',
      'errors',
      'deleted',
      'restored',
      'blocked',
    ].map((key) => [key, count.nullable().optional()])
  )
);
const undo = z.object({
  available: z.boolean(),
  reason: z.string().optional(),
  kind: z.string().optional(),
  jobId: id.optional(),
});
const fields = {
  operationKind: z.enum([
    'scheduler',
    'registrations',
    'coaches',
    'fields',
    'fieldAvailability',
    'games',
    'practices',
    'evaluation',
    'export',
  ]),
  status: z.enum([
    'completed',
    'completedWithWarnings',
    'needsFix',
    'failed',
    'canceled',
    'rolledBack',
    'partiallyRolledBack',
  ]),
  source: z.enum(['local', 'hosted']),
  sourceLabel: z.string().max(255).nullable(),
  completedAt: stamp,
  createdAt: stamp,
  actor: id.nullable(),
  totalRows: count.nullable(),
  processedRows: count.nullable(),
  counts,
};
const resultRow = z.object({
  id,
  result: z.enum(['restored', 'deleted', 'blocked']),
  reason: z.string().nullable(),
});
const item = z.object({ ...fields, id, seasonId: id.nullable(), recordedHere: z.boolean(), undo });
const stepCounts = z.record(
  z.string(),
  z.union([count, z.enum(['completed', 'completed_with_warnings', 'failed'])])
);
const registrationReview = z.object({
  finalize: stepCounts.nullable(),
  buddyPairs: stepCounts.nullable(),
  ageRuleRevision: z
    .string()
    .regex(/^(0|[1-9][0-9]*)$/)
    .nullable(),
  usesSeasonAgeRule: z.boolean(),
  progressPercent: count.max(100).nullable(),
});
const outcome = z.discriminatedUnion('kind', [
  z.object({
    kind: z.literal('schedulerRun'),
    scope: z.enum(['team', 'game', 'practice']),
    method: z.string(),
    gameReview: z
      .object({
        summary: z.object({ totalGames: count, unscheduledMatchups: count, teamsWithByes: count }),
        metricTerminationReason: z.string().max(96).optional(),
        warnings: z
          .array(z.object({ type: z.string(), message: z.string().min(1).max(1024) }))
          .optional(),
      })
      .optional(),
    updatedAt: stamp,
    startedAt: stamp,
    metrics: z.record(z.string(), z.number()),
    terminationReason: z.string().nullable(),
    summary: z.object({ totalAssignments: count.nullable(), source: z.string().nullable() }),
    parameters: z.object({
      source: z.string().nullable(),
      importJobId: id.nullable(),
      arrivePublished: z.boolean().nullable(),
      previousRunId: id.nullable(),
    }),
    notJudged: z.array(z.string()),
    warnings: z.array(z.object({ code: z.string(), severity: z.string(), count })),
  }),
  z.object({ kind: z.literal('import'), registrationReview: registrationReview.optional() }),
  z.object({ kind: z.literal('playerRatings') }),
  z.object({
    kind: z.literal('hostedEvaluation'),
    scope: z.enum(['team', 'game', 'practice', 'composite']).nullable(),
    executionMs: count.nullable(),
    severity: z.enum(['none', 'warnings', 'errors']).nullable(),
    startedAt: stamp,
    metrics: z
      .array(
        z.object({
          id,
          key: z.enum([
            'optimization_best_score',
            'optimization_seed_score',
            'execution_latency',
            'combined_fairness_index',
            'practice_coverage',
          ]),
          value: z.number().nullable(),
          thresholds: z
            .object({
              min: z.number().optional(),
              max: z.number().optional(),
              target: z.number().optional(),
            })
            .nullable(),
        })
      )
      .max(2000),
  }),
  z.object({
    kind: z.literal('evaluation'),
    metrics: z.array(
      z.object({
        key: z.string(),
        value: z.number(),
        minimum: z.number().nullable(),
        maximum: z.number().nullable(),
      })
    ),
    findings: z.array(
      z.object({ code: z.string(), severity: z.string(), count, entityIds: z.array(id) })
    ),
  }),
  z.object({
    kind: z.literal('export'),
    reportKind: z.string(),
    schema: z.string().nullable(),
    fileName: z.string().nullable(),
    byteLength: count.nullable(),
    sha256: z
      .string()
      .regex(/^[a-f0-9]{64}$/)
      .nullable(),
  }),
  z.object({ kind: z.literal('rollback'), jobId: id, results: z.array(resultRow) }),
]);
const detail = z.object({
  revision: count,
  id,
  seasonId: id.nullable(),
  undo,
  recordedHere: z.boolean(),
  receipt: z.object({ ...fields, outcome }),
});
const index = z.object({ revision: count, receipts: z.array(item).max(25), hasMore: z.boolean() });
const labels = z.record(id, z.string().min(1)).default({});
const preview = z.object({
  revision: count,
  previewToken: z.string().regex(/^[a-f0-9]{64}$/),
  alreadyUndone: count,
  canApply: z.boolean(),
  results: z.array(resultRow),
  labels,
});
const applied = z.object({
  revision: count,
  id,
  jobId: id,
  status: z.enum(['rolledBack', 'partiallyRolledBack']),
  results: z.array(resultRow),
  counts,
});
const scope = (seasonId, item) => item.seasonId === null || item.seasonId === seasonId;
export function createLocalTerminalClient(session, invoke = invokeDesktop) {
  const action = (request) => invoke('local_league_archive', { session, request });
  return {
    async list(leagueId, seasonId, offset = 0) {
      const result = index.parse(
        await action({ type: 'listTerminalOperations', leagueId, seasonId, offset })
      );
      if (
        result.receipts.some((row) => !scope(seasonId, row)) ||
        (result.hasMore && result.receipts.length !== 25)
      )
        throw Error('The recorded operations do not match the selected season.');
      return result;
    },
    async read(leagueId, seasonId, selected) {
      const result = detail.parse(
        await action({ type: 'readTerminalOperation', leagueId, seasonId, id: selected })
      );
      if (result.id !== selected || !scope(seasonId, result))
        throw Error('The operation details do not match your selection.');
      return result;
    },
    async preview(leagueId, seasonId, selected, expectedRevision) {
      const result = preview.parse(
        await action({
          type: 'previewTerminalUndo',
          leagueId,
          seasonId,
          id: selected,
          expectedRevision,
        })
      );
      if (
        result.revision !== expectedRevision ||
        result.canApply !== result.results.some((row) => row.result !== 'blocked')
      )
        throw Error('The rollback review is inconsistent. Reload the operation.');
      return result;
    },
    async confirm(leagueId, seasonId, selected, expectedRevision, previewToken, operationId) {
      const result = applied.parse(
        await action({
          type: 'confirmTerminalUndo',
          leagueId,
          seasonId,
          id: selected,
          expectedRevision,
          previewToken,
          operationId,
        })
      );
      if (
        result.revision !== expectedRevision + 1 ||
        result.jobId !== selected ||
        result.counts.blocked !== result.results.filter((r) => r.result === 'blocked').length
      )
        throw Error(
          'The rollback receipt does not match your review. Check the operation history.'
        );
      return result;
    },
  };
}
