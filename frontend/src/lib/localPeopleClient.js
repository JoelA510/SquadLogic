import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const id = z.uuid(),
  count = z.number().int().nonnegative(),
  nonempty = z.string().trim().min(1);
const status = z.enum(['active', 'pending-confirmation', 'inactive']);
export const localCoachImportRow = z.strictObject({
  fullName: nonempty.max(160),
  email: z.email().max(254),
  status: status.nullish(),
  canCoachMultipleTeams: z.boolean().nullish(),
  certifications: z.array(nonempty.max(120)).nullish(),
  childRegistrationIds: z.array(nonempty.max(500)).nullish(),
});
export const localEvaluationImportRow = z.strictObject({
  registrationId: nonempty.max(500),
  yearsPlayed: count.max(30).nullish(),
  skillTier: z.enum(['novice', 'developing', 'advanced']).nullish(),
  rating: z.number().int().min(1).max(5).nullish(),
});
const coach = z.object({
  id,
  fullName: nonempty,
  email: z.email(),
  status,
  canCoachMultipleTeams: z.boolean(),
  certifications: z.array(nonempty),
  childPlayerIds: z.array(id),
  modifiedBy: id,
  modifiedAt: z.iso.datetime(),
});
const snapshot = z.object({ leagueId: id, seasonId: id, revision: count, coaches: z.array(coach) });
const value = z.union([z.string(), z.number(), z.boolean(), z.null(), z.array(z.string())]);
const receipt = z.object({
  revision: count,
  created: count,
  updated: count,
  unchanged: count,
  unmatched: count,
  changes: z.array(
    z.object({
      id,
      name: nonempty,
      previousActor: id.nullable(),
      previousAt: z.iso.datetime().nullable(),
      fields: z.array(z.object({ field: nonempty, before: value, after: value })).nonempty(),
    })
  ),
  warnings: z.array(
    z.object({ row: count.positive(), code: z.enum(['unmatched-child', 'unmatched-player']) })
  ),
});
const token = z.string().regex(/^[a-f0-9]{64}$/);
const preview = receipt.extend({ previewToken: token });
const assignment = z.strictObject({
  teamId: id,
  leadCoachId: id.nullable(),
  assistantCoachIds: z.array(id),
});

export function createLocalPeopleClient(session, invoke = invokeDesktop) {
  const send = (request) => invoke('local_league_action', { session, request });
  const scope = (leagueId, seasonId) => ({
    leagueId: id.parse(leagueId),
    seasonId: id.parse(seasonId),
  });
  function checked(schema, raw) {
    const r = schema.safeParse(raw);
    if (!r.success)
      throw Error(
        'The saved people records could not be read. Reopen the current season and try again.'
      );
    return r.data;
  }
  async function importRows(
    kind,
    leagueId,
    seasonId,
    expectedRevision,
    rows,
    operationId = undefined,
    previewToken = undefined,
    sourceLabel = undefined
  ) {
    const parsed = z
      .array(kind === 'coaches' ? localCoachImportRow : localEvaluationImportRow)
      .min(1)
      .max(10000)
      .parse(rows);
    const input = {
      ...scope(leagueId, seasonId),
      expectedRevision: count.parse(expectedRevision),
      import: { kind, rows: parsed },
    };
    const apply = operationId !== undefined;
    const result = checked(
      apply ? receipt : preview,
      await send(
        apply
          ? {
              ...input,
              type: 'applyPeople',
              ...(sourceLabel === undefined ? {} : { sourceLabel }),
              operationId: id.parse(operationId),
              previewToken: token.parse(previewToken),
            }
          : { ...input, type: 'previewPeople' }
      )
    );
    if (
      result.revision !== expectedRevision + Number(apply) ||
      result.changes.length !== result.updated ||
      result.created + result.updated + result.unchanged + result.unmatched !== parsed.length
    )
      throw Error(
        'The people import counts differ from the reviewed rows. Reopen the season before applying further changes.'
      );
    return result;
  }
  return {
    async readCoaches(leagueId, seasonId) {
      const result = checked(
        snapshot,
        await send({ type: 'readPeople', ...scope(leagueId, seasonId) })
      );
      if (result.leagueId !== leagueId || result.seasonId !== seasonId)
        throw Error('The people records belong to another season.');
      return result;
    },
    previewCoaches: (l, s, r, rows) => importRows('coaches', l, s, r, rows),
    applyCoaches: (l, s, r, rows, operationId, previewToken, sourceLabel = undefined) =>
      importRows(
        'coaches',
        l,
        s,
        r,
        rows,
        id.parse(operationId),
        token.parse(previewToken),
        sourceLabel
      ),
    previewEvaluations: (l, s, r, rows) => importRows('evaluations', l, s, r, rows),
    applyEvaluations: (l, s, r, rows, operationId, previewToken, sourceLabel = undefined) =>
      importRows(
        'evaluations',
        l,
        s,
        r,
        rows,
        id.parse(operationId),
        token.parse(previewToken),
        sourceLabel
      ),
    async setTeamCoaches(
      leagueId,
      seasonId,
      expectedRevision,
      selection,
      operationId = crypto.randomUUID()
    ) {
      const result = checked(
        z.object({ id, revision: count }),
        await send({
          type: 'setTeamCoaches',
          ...scope(leagueId, seasonId),
          expectedRevision: count.parse(expectedRevision),
          assignment: assignment.parse(selection),
          operationId: id.parse(operationId),
        })
      );
      if (result.id !== selection.teamId || result.revision !== expectedRevision + 1)
        throw Error('The named coaching assignment could not be confirmed. Reopen the team.');
      return result;
    },
  };
}
