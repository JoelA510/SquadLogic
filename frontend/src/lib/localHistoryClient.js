import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const id = z.uuid();
const revision = z.number().int().nonnegative().max(Number.MAX_SAFE_INTEGER);
const subject = z.strictObject({
  leagueId: id,
  seasonId: id,
  kind: z.enum(['game', 'practice', 'roster', 'playerAssignment']),
  entityId: id,
});
const labels = z.record(id, z.string());
const row = z.object({
  versionId: id,
  revision,
  actor: z.string(),
  at: z.string(),
  source: z.string(),
  action: z.string(),
  before: z.json(),
  after: z.json(),
});
const listing = z.object({
  revision,
  entries: z.array(row).max(25),
  hasMore: z.boolean(),
  labels,
  recordedVersionCount: revision,
  earliestRetainedAt: z.string().nullable(),
});
const review = z.object({
  previewId: id.nullable(),
  baseRevision: revision,
  blockedReason: z.string().nullable(),
  labels,
  changes: z.array(
    z.object({ id, kind: z.string(), label: z.string(), before: z.json(), after: z.json() })
  ),
});
export function createLocalHistoryClient(session, invoke = invokeDesktop) {
  const send = (request) => invoke('local_league_history', { session, request });
  return {
    async list(scope, offset = 0) {
      const result = listing.parse(
        await send({ ...subject.parse(scope), type: 'list', offset: revision.parse(offset) })
      );
      if (result.hasMore && result.entries.length !== 25)
        throw new Error('History returned an incomplete page. Reopen the record to retry.');
      return result;
    },
    async preview(scope, versionId, side) {
      const result = review.parse(
        await send({
          ...subject.parse(scope),
          type: 'previewRestore',
          versionId: id.parse(versionId),
          side: z.enum(['before', 'after']).parse(side),
        })
      );
      if (!result.blockedReason && (!result.previewId || !result.changes.length))
        throw new Error('Reopen history to review all affected records.');
      return result;
    },
    async cancel(previewId) {
      z.object({ status: z.literal('canceled') }).parse(
        await send({ type: 'cancelRestore', previewId: id.parse(previewId) })
      );
    },
    async confirm(previewId, operationId) {
      const result = z.object({ versionId: id, revision, changed: revision.positive() }).parse(
        await send({
          type: 'confirmRestore',
          previewId: id.parse(previewId),
          operationId: id.parse(operationId),
        })
      );
      if (result.versionId !== operationId)
        throw new Error(
          'The restore receipt named a different operation. Reopen history to verify this record.'
        );
      return result;
    },
  };
}
