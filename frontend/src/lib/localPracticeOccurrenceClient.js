import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';
import { applyPracticeExceptions } from '@squadlogic/core/utils/practiceExceptions.js';
import { toDayNumber } from '@squadlogic/core/fieldAdmin/index.js';
import {
  lightingOverrideWindowOf,
  approvedLightingOverridesFromRows,
} from '@squadlogic/core/practice/lightingOverrides.js';

const id = z.uuid(),
  day = z.iso.date(),
  time = z.iso.datetime(),
  revision = z.number().int().nonnegative();
const reason = z.enum([
  'no-legal-slot-at-venue',
  'contended',
  'change-budget',
  'objective-preferred-tbd',
  'coach-preference',
  'declined',
  'past-sunset',
  'sunset-unknown',
]);
const causal = z.enum(['blackout', 'retirement', 'daylight']);
const editFields = {
  id,
  practiceId: id,
  firstDate: day,
  lastDate: day.nullable(),
  kind: z.enum(['relocated', 'time_tbd']),
  slotId: id.nullish(),
  reason: reason.nullish(),
  causeKind: causal.nullish(),
  causeId: id.nullish(),
};
const validEx = (r) =>
  (r.lastDate == null || r.lastDate >= r.firstDate) &&
  (r.kind === 'relocated'
    ? r.slotId != null && r.reason == null
    : r.slotId == null && r.reason != null);
export const localPracticeException = z
  .strictObject({
    ...editFields,
    teamId: id,
    createdBy: id,
    createdAt: time,
    withdrawnBy: id.nullable(),
    withdrawnAt: time.nullable(),
  })
  .refine((r) => validEx(r) && (r.withdrawnAt === null) === (r.withdrawnBy === null));
export const localLightingOverride = z
  .strictObject({
    id,
    originSeasonId: id,
    slotId: id,
    firstDate: day,
    lastDate: day,
    kind: z.literal('portable-lighting'),
    status: z.enum(['requested', 'approved', 'rejected', 'withdrawn']),
    requestedBy: id,
    requestedAt: time,
    decidedBy: id.nullable(),
    decidedAt: time.nullable(),
    withdrawnBy: id.nullable(),
    withdrawnAt: time.nullable(),
  })
  .refine(
    (r) =>
      r.firstDate <= r.lastDate &&
      (r.decidedAt === null) === (r.decidedBy === null) &&
      r.decidedBy !== r.requestedBy &&
      (!['approved', 'rejected'].includes(r.status) || r.decidedBy !== null) &&
      (r.status === 'withdrawn') === (r.withdrawnAt !== null) &&
      (r.withdrawnAt === null) === (r.withdrawnBy === null)
  );
const change = z.discriminatedUnion('type', [
  z.strictObject({ type: z.literal('recordException'), ...editFields }).refine(validEx),
  z.strictObject({ type: z.literal('withdrawException'), id }),
  z.strictObject({ type: z.literal('withdrawLighting'), id }),
  z
    .strictObject({
      type: z.literal('requestLighting'),
      id,
      slotId: id,
      firstDate: day,
      lastDate: day,
    })
    .refine((r) => r.firstDate <= r.lastDate),
  z.strictObject({
    type: z.literal('decideLighting'),
    id,
    decision: z.enum(['approve', 'reject']),
  }),
]);
const scope = z.strictObject({ leagueId: id, seasonId: id });
const snapshot = scope.extend({
  revision,
  practiceExceptions: z.array(localPracticeException),
  lightingOverrides: z.array(localLightingOverride),
});
const record = z.union([localPracticeException, localLightingOverride]);
const receipt = z.strictObject({ id, revision, before: record.nullable(), after: record });
const token = z.string().regex(/^[a-f0-9]{64}$/);
const preview = receipt.extend({ previewToken: token });
export function createLocalPracticeOccurrenceClient(session, invoke = invokeDesktop) {
  const send = (request) => invoke('local_league_action', { session, request });
  const failed = () =>
    Error(
      'The saved practice change could not be verified. Reopen the selected league and season.'
    );
  async function run(l, s, r, c, approval = undefined) {
    const input = {
      ...scope.parse({ leagueId: l, seasonId: s }),
      expectedRevision: revision.parse(r),
      change: change.parse(c),
    };
    const result = approval
      ? receipt.safeParse(
          await send({
            ...input,
            type: 'applyPracticeOverride',
            operationId: id.parse(approval.operationId),
            previewToken: token.parse(approval.previewToken),
          })
        )
      : preview.safeParse(await send({ ...input, type: 'previewPracticeOverride' }));
    if (
      !result.success ||
      result.data.revision !== r + Number(Boolean(approval)) ||
      result.data.id !== c.id ||
      result.data.after.id !== c.id ||
      (result.data.before && result.data.before.id !== c.id)
    )
      throw failed();
    return result.data;
  }
  return {
    async readPracticeOverrides(leagueId, seasonId) {
      const r = snapshot.safeParse(
        await send({ ...scope.parse({ leagueId, seasonId }), type: 'readPracticeOverrides' })
      );
      if (!r.success || r.data.leagueId !== leagueId || r.data.seasonId !== seasonId)
        throw failed();
      return r.data;
    },
    previewPracticeOverride: async (l, s, r, c) => preview.parse(await run(l, s, r, c)),
    applyPracticeOverride: (
      l,
      s,
      r,
      c,
      previewToken,
      operationId = /** @type {string} */ (crypto.randomUUID())
    ) => run(l, s, r, c, { previewToken, operationId }),
  };
}

/** Resolve one team's dates with the same exception reader used for hosted calendars. */
export function localPracticeOccurrences({ teamId, schedule, facilities }) {
  id.parse(teamId);
  if (
    schedule.leagueId !== facilities.leagueId ||
    schedule.seasonId !== facilities.seasonId ||
    schedule.revision !== facilities.revision
  )
    throw Error('Reopen the same league and season to read these practice dates.');
  const slots = new Map(facilities.practiceSlots.map((s) => [s.id, s]));
  const rows = schedule.practices
    .filter((p) => p.teamId === teamId)
    .map((p) => ({
      id: p.id,
      effective_date_range: lightingOverrideWindowOf(p.firstDate, p.lastDate),
      slot: slots.get(p.slotId) ?? null,
    }));
  const exceptions = (schedule.practiceExceptions ?? [])
    .filter((e) => e.teamId === teamId)
    .map((e) => ({
      id: e.id,
      assignment_id: e.practiceId,
      window: e.lastDate
        ? lightingOverrideWindowOf(e.firstDate, e.lastDate)
        : '[' + e.firstDate + ',)',
      kind: e.kind,
      tbd_reason: e.reason,
      cause_kind: e.causeKind,
      cause_id: e.causeId,
      withdrawn_at: e.withdrawnAt,
      slot: e.slotId ? (slots.get(e.slotId) ?? null) : null,
    }));
  return applyPracticeExceptions({ rows, exceptions });
}
export function localApprovedLighting(rows) {
  return approvedLightingOverridesFromRows(
    rows.map((r) => ({
      practice_slot_id: r.slotId,
      kind: 'portable-lighting',
      status: r.status,
      window: lightingOverrideWindowOf(r.firstDate, r.lastDate),
    }))
  );
}

/** Expand saved practice dates for reports, calendars and publication comparisons. */
export function* localPracticeReportDates(schedule, facilities) {
  const series = new Map(schedule.practices.map((p) => [p.id, p]));
  const teams = new Map();
  for (const p of schedule.practices) {
    if (!teams.has(p.teamId)) teams.set(p.teamId, { practices: [], practiceExceptions: [] });
    teams.get(p.teamId).practices.push(p);
  }
  for (const exception of schedule.practiceExceptions ?? []) {
    const group = teams.get(exception.teamId);
    if (!group || series.get(exception.practiceId)?.teamId !== exception.teamId)
      throw Error(
        'A dated practice change references a missing series. Reopen the season before exporting.'
      );
    group.practiceExceptions.push(exception);
  }
  for (const [teamId, group] of teams) {
    const { occurrences, undated } = localPracticeOccurrences({
      teamId,
      schedule: { ...schedule, ...group },
      facilities,
    });
    for (const row of occurrences) {
      yield {
        assignment: series.get(row.assignmentId),
        date: row.date,
        slot: row.slot,
        code: row.code,
        exceptionId: row.exceptionId,
        kind: row.kind,
      };
    }
    for (const row of undated) {
      yield {
        assignment: series.get(row.assignmentId),
        date: '',
        slot: null,
        code: row.code,
        exceptionId: row.exceptionId,
        kind: 'time_tbd',
      };
    }
  }
}

/** Count a saved series once in the team's target, and reserve only its actual timed dates. */
export function localPracticeBookings(schedule, facilities) {
  const changed = new Set(
    (schedule.practiceExceptions ?? []).filter((r) => r.withdrawnAt === null).map((r) => r.teamId)
  );
  if (!changed.size) return schedule.practices;
  const result = schedule.practices.filter((p) => !changed.has(p.teamId));
  for (const teamId of changed) {
    const { occurrences } = localPracticeOccurrences({ teamId, schedule, facilities });
    const lastBySlot = new Map();
    for (const row of [...occurrences].sort((a, b) => a.date.localeCompare(b.date))) {
      if (row.kind === 'time_tbd') continue;
      const key = row.assignmentId + '/' + row.slot.id;
      const last = lastBySlot.get(key);
      if (last && toDayNumber(row.date) === toDayNumber(last.lastDate) + 7) {
        last.lastDate = row.date;
        continue;
      }
      const booking = {
        id: row.assignmentId,
        teamId,
        slotId: row.slot.id,
        firstDate: row.date,
        lastDate: row.date,
      };
      result.push(booking);
      lastBySlot.set(key, booking);
    }
  }
  return result;
}
