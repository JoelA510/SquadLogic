import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';
import { localPracticePreferenceRule } from './localPracticePreferenceClient.js';
import { localPracticeException, localLightingOverride } from './localPracticeOccurrenceClient.js';

const id = z.uuid(),
  revision = z.number().int().nonnegative(),
  week = z.number().int().positive(),
  date = z.iso.date();
const kind = z.enum(['games', 'practices']);
const score = z.strictObject({ homeScore: revision.max(32767), awayScore: revision.max(32767) });
const game = z.strictObject({
  id,
  divisionId: id,
  homeTeamId: id,
  awayTeamId: id,
  slotId: id,
  weekIndex: week,
  start: z.iso.datetime(),
  end: z.iso.datetime(),
  published: z.boolean(),
  scored: z.boolean(),
});
const practice = z.strictObject({
  id,
  divisionId: id,
  teamId: id,
  slotId: id,
  firstDate: date,
  lastDate: date,
  locked: z.boolean(),
});
const preferenceDetails = {
  rules: z.array(id).optional(),
  dimensions: z.array(z.enum(['weekday', 'start_time', 'venue'])).optional(),
};
const absence = z.strictObject({
  id,
  divisionId: id,
  homeTeamId: id.nullish(),
  awayTeamId: id.nullish(),
  weekIndex: week.nullish(),
  teamId: id.nullish(),
  unitId: z.string().max(96).nullish(),
  date: date.nullish(),
  externalRef: z.string().max(160).nullish(),
  reason: z.string().min(1).max(80),
  ...preferenceDetails,
});
const bye = z.strictObject({ teamId: id, divisionId: id, weekIndex: week });
const finding = z.strictObject({
  code: z.string().min(1).max(80),
  slotId: id.nullish(),
  teamId: id.nullish(),
  recordId: id.nullish(),
  ...preferenceDetails,
  level: z.enum(['must', 'prefer']).optional(),
});
const parts = { unplaced: z.array(absence), byes: z.array(bye), findings: z.array(finding) };
const review = z.discriminatedUnion('kind', [
  z.strictObject({ kind: z.literal('games'), assignments: z.array(game), ...parts }),
  z.strictObject({
    kind: z.literal('practices'),
    asOf: date.optional(),
    assignments: z.array(practice),
    ...parts,
  }),
]);
const run = z.object({
  id,
  kind,
  status: z.enum(['staged', 'superseded', 'applied']),
  stageRevision: revision,
  appliedRevision: revision.nullable(),
});
const staged = run.extend({ review });
const snapshot = z.object({
  leagueId: id,
  seasonId: id,
  revision,
  games: z.array(
    game.extend({
      score: score.nullable(),
      imported: z.boolean().optional(),
      externalRef: z.string().max(160).nullish(),
    })
  ),
  practices: z.array(practice),
  preferenceRules: z.array(localPracticePreferenceRule).default([]),
  practiceExceptions: z.array(localPracticeException).default([]),
  lightingOverrides: z.array(localLightingOverride).default([]),
  unplaced: z.object({ games: z.array(absence), practices: z.array(absence) }),
  byes: z.array(bye),
  runs: z.array(run),
  staged: z.object({ games: staged.nullable(), practices: staged.nullable() }),
});
const editSchema = z.discriminatedUnion('type', [
  z.strictObject({
    type: z.literal('practiceTiming'),
    divisionId: id,
    practiceMinutes: z.number().int().min(15).max(240).nullable(),
    practicePairs: z.array(z.enum(['mon-wed', 'tue-thu', 'wed-fri'])).max(3),
  }),
  z.strictObject({ type: z.literal('stage'), review }),
  z.strictObject({ type: z.literal('apply'), runId: id }),
  z.strictObject({ type: z.literal('moveGame'), gameId: id, slotId: id }),
  z.strictObject({ type: z.literal('publishGame'), gameId: id, published: z.boolean() }),
  z
    .strictObject({
      type: z.literal('scoreGame'),
      gameId: id,
      homeScore: score.shape.homeScore.nullable(),
      awayScore: score.shape.awayScore.nullable(),
    })
    .refine(
      (s) => (s.homeScore === null) === (s.awayScore === null),
      'Enter or clear both scores.'
    ),
  z.strictObject({
    type: z.literal('movePractice'),
    practiceId: id,
    slotId: id,
    locked: z.boolean(),
    firstDate: date.optional(),
    lastDate: date.optional(),
  }),
  z.strictObject({
    type: z.literal('divisionRules'),
    divisionId: id,
    practicesPerWeek: revision.max(7),
    practiceOnly: z.boolean(),
  }),
]);
export function createLocalScheduleClient(session, invoke = invokeDesktop) {
  const send = (request) => invoke('local_league_action', { session, request });
  async function readSchedule(leagueId, seasonId) {
    const request = {
      type: 'readSchedule',
      leagueId: id.parse(leagueId),
      seasonId: id.parse(seasonId),
    };
    const result = snapshot.safeParse(await send(request));
    if (!result.success || result.data.leagueId !== leagueId || result.data.seasonId !== seasonId)
      throw new Error('The local schedule could not be read. Reopen this league and season.');
    return result.data;
  }
  async function change(
    leagueId,
    seasonId,
    expectedRevision,
    edit,
    operationId = crypto.randomUUID()
  ) {
    const clean = editSchema.parse(edit);
    const request = {
      type: 'changeSchedule',
      leagueId: id.parse(leagueId),
      seasonId: id.parse(seasonId),
      expectedRevision: revision.parse(expectedRevision),
      operationId: id.parse(operationId),
      edit: clean,
    };
    const runOp = ['stage', 'apply'].includes(clean.type);
    const schema = runOp ? z.object({ revision, runId: id }) : z.object({ revision, id });
    const result = schema.safeParse(await send(request));
    const target = edit.runId ?? edit.gameId ?? edit.practiceId ?? edit.divisionId;
    if (
      !result.success ||
      result.data.revision !== expectedRevision + 1 ||
      (target && result.data[runOp ? 'runId' : 'id'] !== target)
    )
      throw new Error(
        'The local schedule change did not return a readable receipt. Reopen this season before retrying.'
      );
    return result.data;
  }
  return {
    readSchedule,
    stageSchedule: (l, s, r, review, op = undefined) =>
      change(l, s, r, { type: 'stage', review }, op),
    applySchedule: (l, s, r, runId, op = undefined) =>
      change(l, s, r, { type: 'apply', runId }, op),
    editGame: (l, s, r, game, op = undefined) => change(l, s, r, { ...game, type: 'moveGame' }, op),
    setGamePublished: (l, s, r, game, op = undefined) =>
      change(l, s, r, { ...game, type: 'publishGame' }, op),
    recordScore: (l, s, r, game, op = undefined) =>
      change(l, s, r, { ...game, type: 'scoreGame' }, op),
    editPractice: (l, s, r, practice, op = undefined) =>
      change(l, s, r, { ...practice, type: 'movePractice' }, op),
    saveDivisionScheduling: (l, s, r, rules, op = undefined) =>
      change(l, s, r, { ...rules, type: 'divisionRules' }, op),
    saveDivisionPracticeTiming: (l, s, r, rules, op = undefined) =>
      change(l, s, r, { ...rules, type: 'practiceTiming' }, op),
  };
}
