import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';
const id = z.uuid(),
  ref = z.union([id, z.string().startsWith('new:').max(2050)]),
  count = z.number().int().nonnegative(),
  kind = z.enum(['games', 'practices']),
  date = z.iso.date(),
  clock = z.string().regex(/^\d\d:\d\d$/),
  token = z.string().regex(/^[a-f0-9]{64}$/);
const entity = z.strictObject({
  kind: z.enum(['division', 'venue', 'field', 'subunit', 'team', 'outside']),
  key: ref,
  name: z.string().trim().min(1).max(160),
  parent: ref.nullable(),
});
const row = count.positive(),
  game = z.strictObject({
    row,
    division: ref,
    home: ref,
    away: ref,
    field: ref.nullable(),
    externalRef: z.string().min(1).max(160).nullable(),
    date,
    week: row.max(255),
    startTime: clock.nullable(),
    endTime: clock.nullable(),
  });
const practice = z.strictObject({
  row,
  team: ref.nullable(),
  division: ref.nullable(),
  field: ref,
  subunit: ref.nullable(),
  day: z.enum(['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun']),
  startTime: clock,
  endTime: clock,
  capacity: row.max(32767),
  firstDate: date,
  lastDate: date,
});
const plan = z.strictObject({
  kind,
  entities: z.array(entity).max(10000),
  games: z.array(game).max(10000),
  practices: z.array(practice).max(10000),
});
const receipt = z.object({
  revision: count,
  created: count,
  updated: count,
  unchanged: count,
  open: count,
  refused: count,
  unplaced: count,
  entities: count,
  slots: count,
  changes: z.array(
    z.object({
      row,
      kind: z.literal('game'),
      id,
      previousActor: id.nullish(),
      previousAt: z.iso.datetime().nullish(),
      before: z.record(z.string(), z.unknown()),
      after: z.record(z.string(), z.unknown()),
    })
  ),
  warnings: z.array(z.object({ row, code: z.string().min(1) })),
});
const jobs = z.object({
  leagueId: id,
  seasonId: id,
  revision: count,
  jobs: z.array(
    z.object({
      id,
      kind,
      status: z.enum(['applied', 'rolledBack']),
      appliedRevision: count,
      rolledBackRevision: count.nullable(),
      actor: id,
      at: z.iso.datetime(),
      created: count,
      updated: count,
      unchanged: count,
    })
  ),
});
export function createLocalScheduleImportClient(session, invoke = invokeDesktop) {
  const send = (data) => invoke('local_league_action', { session, request: data });
  const scope = (l, s) => ({ leagueId: id.parse(l), seasonId: id.parse(s) });
  const checked = (schema, value) => {
    const r = schema.safeParse(value);
    if (!r.success)
      throw Error(
        'The schedule import receipt could not be read. Reopen the season to check the saved history.'
      );
    return r.data;
  };
  const receive = (schema, value, revision) => {
    const r = checked(schema, value);
    if (r.revision !== revision)
      throw Error(
        'The schedule import acknowledgment is for a different revision. Reopen the season.'
      );
    return r;
  };
  return {
    async readHistory(l, s) {
      const result = checked(jobs, await send({ type: 'readScheduleFiles', ...scope(l, s) }));
      if (result.leagueId !== l || result.seasonId !== s)
        throw Error('The selected import history belongs to a different season.');
      return result;
    },
    async preview(l, s, r, p) {
      return receive(
        receipt.extend({ previewToken: token }),
        await send({
          type: 'previewScheduleFile',
          ...scope(l, s),
          expectedRevision: count.parse(r),
          plan: plan.parse(p),
        }),
        r
      );
    },
    async apply(
      l,
      s,
      r,
      p,
      previewToken,
      confirmChanges = false,
      operationId = crypto.randomUUID(),
      sourceLabel = undefined
    ) {
      return receive(
        receipt.extend({ jobId: id }),
        await send({
          type: 'applyScheduleFile',
          ...(sourceLabel === undefined ? {} : { sourceLabel }),
          ...scope(l, s),
          expectedRevision: count.parse(r),
          plan: plan.parse(p),
          previewToken: token.parse(previewToken),
          confirmChanges: z.boolean().parse(confirmChanges),
          operationId: id.parse(operationId),
        }),
        r + 1
      );
    },
    async rollback(l, s, r, jobId, operationId = crypto.randomUUID()) {
      const result = receive(
        z.object({ jobId: id, revision: count }),
        await send({
          type: 'rollbackScheduleFile',
          ...scope(l, s),
          expectedRevision: count.parse(r),
          jobId: id.parse(jobId),
          operationId: id.parse(operationId),
        }),
        r + 1
      );
      if (result.jobId !== jobId) throw Error('The named import rollback could not be confirmed.');
      return result;
    },
  };
}
