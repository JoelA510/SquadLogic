import { z } from 'zod';
import { CoachPreferenceRuleSchema } from '@squadlogic/core/practice/coachPreferences.js';
import { invokeDesktop } from './desktopNative.js';
import { readPreferenceFile } from '../utils/practicePreferenceFile.js';
import { previewPracticePreferenceImport } from '../utils/practicePreferenceImportPreview.js';

const id = z.uuid(),
  revision = z.number().int().nonnegative(),
  level = z.enum(['prefer', 'must']);
const inputRule = CoachPreferenceRuleSchema.safeExtend({ id, teamId: id, coachId: id });
export const localPracticePreferenceRule = inputRule
  .safeExtend({
    requestedLevel: level,
    mustDecision: z.enum(['pending', 'accepted', 'kept_prefer']).nullable(),
    status: z.enum(['in_force', 'removed', 'replaced']),
    source: z.enum(['import', 'admin']),
    createdBy: id,
    createdAt: z.iso.datetime(),
    modifiedBy: id,
    modifiedAt: z.iso.datetime(),
  })
  .refine(
    (r) =>
      (r.requestedLevel === 'must') === (r.mustDecision !== null) &&
      (r.level === 'must') === (r.mustDecision === 'accepted')
  );
const scope = z.strictObject({ leagueId: id, seasonId: id });
const changeSchema = z.discriminatedUnion('type', [
  z.strictObject({ type: z.literal('add'), rule: inputRule }),
  z.strictObject({ type: z.literal('edit'), rule: inputRule }),
  z.strictObject({ type: z.literal('import'), rules: z.array(inputRule).nonempty().max(10000) }),
  z.strictObject({ type: z.literal('remove'), id }),
  z.strictObject({
    type: z.literal('decideMust'),
    id,
    decision: z.enum(['accept', 'keep_prefer']),
  }),
]);
const snapshot = scope.extend({ revision, rules: z.array(localPracticePreferenceRule) });
const token = z.string().regex(/^[a-f0-9]{64}$/);
const receipt = z.object({
  revision,
  changes: z.array(
    z.object({
      id,
      before: localPracticePreferenceRule.nullable(),
      after: localPracticePreferenceRule,
    })
  ),
});
const preview = receipt.extend({ previewToken: token });
export function createLocalPracticePreferenceClient(session, invoke = invokeDesktop) {
  const send = (request) => invoke('local_league_action', { session, request });
  const readError = () =>
    Error(
      'The practice preferences could not be confirmed. Reopen the selected season and try again.'
    );
  async function run(leagueId, seasonId, expectedRevision, change, approval = undefined) {
    const request = {
      ...scope.parse({ leagueId, seasonId }),
      expectedRevision: revision.parse(expectedRevision),
      change: changeSchema.parse(change),
    };
    const result = approval
      ? receipt.safeParse(
          await send({
            ...request,
            type: 'applyPracticePreferences',
            operationId: id.parse(approval.operationId),
            previewToken: token.parse(approval.previewToken),
          })
        )
      : preview.safeParse(await send({ ...request, type: 'previewPracticePreferences' }));
    if (
      !result.success ||
      result.data.revision !== expectedRevision + Number(Boolean(approval)) ||
      result.data.changes.some((c) => c.after.id !== c.id || (c.before && c.before.id !== c.id))
    )
      throw readError();
    return result.data;
  }
  return {
    async readPracticePreferences(leagueId, seasonId) {
      const result = snapshot.safeParse(
        await send({ type: 'readPracticePreferences', ...scope.parse({ leagueId, seasonId }) })
      );
      if (!result.success || result.data.leagueId !== leagueId || result.data.seasonId !== seasonId)
        throw readError();
      return result.data;
    },
    previewPracticePreferences: async (l, s, r, change) =>
      preview.parse(await run(l, s, r, change)),
    applyPracticePreferences: (
      l,
      s,
      r,
      change,
      previewToken,
      operationId = /** @type {string} */ (crypto.randomUUID())
    ) => run(l, s, r, change, { previewToken, operationId }),
  };
}

/** Convert a parsed preference worksheet with the same allowlist, duplicate handling and name matching as the hosted import. */
export function prepareLocalPreferenceFile({
  headers,
  rows,
  league,
  facilities,
  preferences,
  today,
}) {
  if (
    league.league.id !== facilities.leagueId ||
    league.league.id !== preferences.leagueId ||
    league.league.seasonId !== facilities.seasonId ||
    league.league.seasonId !== preferences.seasonId ||
    league.league.revision !== facilities.revision ||
    league.league.revision !== preferences.revision
  )
    throw Error('Reopen the same league and season before reviewing practice preferences.');
  z.iso.date().parse(today);
  const seasonId = preferences.seasonId;
  const file = readPreferenceFile({ headers, rows });
  const plan = previewPracticePreferenceImport({
    staged: file.staged,
    context: {
      seasonId,
      today,
      locations: facilities.locations,
      coaches: league.coaches
        .filter((c) => c.status !== 'inactive')
        .map((c) => ({
          id: c.id,
          email: c.email,
          full_name: c.fullName,
          season_settings_id: seasonId,
        })),
      teams: league.teams.map((t) => ({ id: t.id, name: t.name, division_id: t.divisionId })),
      divisions: league.divisions.map((d) => ({ id: d.id, season_settings_id: seasonId })),
      assignments: league.teams.flatMap((t) =>
        [t.leadCoachId, ...(t.assistantCoachIds ?? [])]
          .filter(Boolean)
          .map((coach_id) => ({ team_id: t.id, coach_id, effective_from: today }))
      ),
      ruleRows: preferences.rules.map((r) => ({ ...r, team_id: r.teamId })),
    },
  });
  const rules = plan.rules.map(
    ({
      teamId,
      coachId,
      requestedLevel,
      weekdays,
      startMinutes,
      venueIds,
      effectiveFrom,
      effectiveTo,
      coachPriority,
    }) =>
      inputRule.parse({
        id: crypto.randomUUID(),
        teamId,
        coachId,
        level: requestedLevel,
        weekdays,
        startMinutes,
        venueIds,
        effectiveFrom,
        effectiveTo,
        coachPriority,
      })
  );
  return { file, plan, change: rules.length ? { type: 'import', rules } : null };
}
