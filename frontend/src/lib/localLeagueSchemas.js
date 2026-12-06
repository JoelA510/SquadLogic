import { z } from 'zod';

const id = z.uuid();
const count = z.number().int().nonnegative();
const label = z.string().trim().min(1);
const league = z.object({
  id,
  name: label,
  displayName: label.nullish(),
  seasonId: id,
  seasonName: label,
  seasonYear: z.number().int(),
  revision: count,
  timeZone: z.string().min(1).nullish(),
  startDate: z.iso.date().nullish(),
  endDate: z.iso.date().nullish(),
  ageCutoffMode: z.enum(['school_year_aug_jul', 'birth_year', 'custom']),
  ageCutoffMonth: z.number().int().min(1).max(12).nullish(),
  ageCutoffDay: z.number().int().min(1).max(31).nullish(),
  status: z.enum(['draft', 'active', 'completed']).optional(),
  statusInferred: z.boolean().optional(),
});
const record = z.object({ id, name: label });
const rosterSize = z.number().int().min(1).max(10000);
const rosterLimits = z
  .object({
    minRosterSize: rosterSize,
    maxRosterSize: rosterSize,
    targetTeamSize: rosterSize,
    playFormat: z.string().min(1).max(80).optional(),
  })
  .refine((v) => v.minRosterSize <= v.targetTeamSize && v.targetTeamSize <= v.maxRosterSize);
const enrollmentStatus = z.enum(['active', 'waitlist', 'pending', 'inactive']);
const player = z.object({
  id,
  division_id: id.nullable(),
  first_name: label,
  last_name: label,
  external_registration_id: z.string().nullable(),
  natural_age: z.number().int().min(1).max(25).nullable(),
  status: enrollmentStatus,
  gender: z.string().nullable(),
  grade: z.string().nullable(),
  preferred_name: z.string().nullable(),
  skill_tier: z.enum(['novice', 'developing', 'advanced']).nullable(),
  rating: z.number().int().min(1).max(5).nullish(),
  years_played: count.max(30).nullable(),
  play_up_requested: z.boolean().nullable(),
  ageExceptionDivisionId: id.optional(),
  willing_to_coach: z.boolean().nullable(),
  buddy_request: z.string().nullable(),
  mutual_buddy_code: z.string().nullable(),
  custom_attributes: z
    .object({
      team_name: z.string().optional(),
      team_age: z.string().optional(),
      team_gender: z.string().optional(),
      coaching_answer: z.string().optional(),
    })
    .default({}),
});
const team = z.object({
  id,
  name: label,
  locked: z.boolean(),
  playerIds: z.array(id),
  leadCoachId: id.nullish(),
  assistantCoachIds: z.array(id).optional(),
});
const runDiagnostics = z.object({
  playerFacts: z
    .array(
      z.object({
        playerId: id,
        name: label,
        placement: z.enum(['in_band', 'play_up', 'play_down', 'no_division', 'unknown']),
        waitlisted: z.boolean(),
        naturalAge: count.nullable(),
      })
    )
    .optional(),
  waitlistExceptions: z
    .array(
      z.object({
        division: id,
        playerId: id,
        name: label,
        childId: id,
        childName: label,
        coachId: id,
      })
    )
    .optional(),
  unplaced: z.array(z.object({ reason: label, players: z.array(record) })),
  playUp: z.array(
    z.object({
      playerId: id,
      name: label,
      kind: label,
      requested: z.boolean(),
      naturalAge: count.nullable(),
      registeredDivision: id.nullable(),
      registeredDivisionName: label.nullable(),
      playedDivision: id.nullable(),
      playedDivisionName: label.nullable(),
      heldSeat: z.boolean(),
      ageExceptionApplied: z.boolean().optional(),
      buddyId: id.nullish(),
      buddyName: label.nullish(),
      buddyDivision: id.nullish(),
      buddyDivisionName: label.nullish(),
      buddyInPlayedDivision: z.boolean().nullish(),
      ruleDivision: id.nullish(),
      ruleDivisionName: label.nullish(),
    })
  ),
});
const fieldValue = z.union([z.null(), z.boolean(), z.number(), z.string()]);
const change = z.object({
  playerId: id,
  name: label,
  previousActor: id.nullable(),
  previousAt: z.iso.datetime().nullable(),
  fields: z.array(z.object({ field: label, before: fieldValue, after: fieldValue })).nonempty(),
});
const registrationReceipt = z.object({
  revision: count,
  created: count,
  updated: count,
  unchanged: count,
});
const schemas = {
  listLeagues: z.array(league),
  createLeague: league,
  readLeague: z.object({
    league,
    divisions: z.array(
      record.extend({
        rosterLimits,
        importAliases: z.array(label).optional(),
        min_age: z.number().int().min(1).max(25).nullish(),
        max_age: z.number().int().min(1).max(25).nullish(),
        gender_policy: z.enum(['coed', 'boys', 'girls']).nullish(),
        practices_per_week: z.number().int().min(0).max(7).optional(),
        practice_only: z.boolean().optional(),
        practice_minutes: z.number().int().min(15).max(240).nullish(),
        practice_pairs: z.array(z.enum(['mon-wed', 'tue-thu', 'wed-fri'])).optional(),
        birthdate_start: z.iso.date().nullish(),
        birthdate_end: z.iso.date().nullish(),
      })
    ),
    players: z.array(player),
    coaches: z
      .array(
        z.object({
          id,
          status: z.enum(['active', 'pending-confirmation', 'inactive']),
          canCoachMultipleTeams: z.boolean(),
          childPlayerIds: z.array(id),
        })
      )
      .optional(),
    teams: z.array(team.extend({ divisionId: id })),
    externalTeams: z
      .array(z.object({ id, name: z.string(), divisionId: id, isExternal: z.literal(true) }))
      .optional(),
    runs: z.array(
      z.object({
        id,
        divisionId: id,
        revision: count,
        teams: z.array(team),
        diagnostics: runDiagnostics.nullish(),
      })
    ),
  }),
  previewRegistrations: registrationReceipt.extend({
    changes: z.array(change),
    previewToken: z.string().regex(/^[a-f0-9]{64}$/),
  }),
  applyRegistrations: registrationReceipt,
  saveRoster: z.object({ revision: count, runId: id }),
  changeTeam: z.object({ revision: count, id }),
  setPlayerAgeException: z.object({ id, divisionId: id, enabled: z.boolean(), revision: count }),
  setPlayerDivision: z.object({ id, divisionId: id, revision: count }),
  setPlayerStatus: z.object({ id, revision: count, status: enrollmentStatus }),
  saveDivisionRosterLimits: z.object({ revision: count, divisionId: id, rosterLimits }),
};

export function parseLocalLeagueResponse(request, value) {
  const { type: operation } = request;
  const result = schemas[operation].safeParse(value);
  if (
    !result.success ||
    (operation === 'readLeague' &&
      (result.data.league.id !== request.leagueId ||
        (request.seasonId && result.data.league.seasonId !== request.seasonId))) ||
    (operation === 'previewRegistrations' &&
      (result.data.revision !== request.expectedRevision ||
        result.data.changes.length !== result.data.updated ||
        result.data.created + result.data.updated + result.data.unchanged !==
          request.rows.length)) ||
    (operation === 'saveDivisionRosterLimits' &&
      (result.data.divisionId !== request.divisionId ||
        (request.clearPlayFormat && result.data.rosterLimits.playFormat !== undefined) ||
        (request.rosterLimits.playFormat !== undefined &&
          result.data.rosterLimits.playFormat !== request.rosterLimits.playFormat) ||
        ['minRosterSize', 'maxRosterSize', 'targetTeamSize'].some(
          (key) => result.data.rosterLimits[key] !== request.rosterLimits[key]
        ))) ||
    (operation === 'setPlayerAgeException' &&
      (result.data.id !== request.playerId ||
        result.data.divisionId !== request.divisionId ||
        result.data.enabled !== request.enabled ||
        result.data.revision !== request.expectedRevision + 1)) ||
    (operation === 'setPlayerDivision' &&
      (result.data.id !== request.playerId ||
        result.data.divisionId !== request.divisionId ||
        result.data.revision !== request.expectedRevision + 1)) ||
    (operation === 'setPlayerStatus' &&
      (result.data.id !== request.playerId ||
        result.data.status !== request.status ||
        result.data.revision !== request.expectedRevision + 1)) ||
    (operation === 'changeTeam' && result.data.id !== request.teamId) ||
    (['changeTeam', 'applyRegistrations', 'saveRoster', 'saveDivisionRosterLimits'].includes(
      operation
    ) &&
      result.data.revision !== request.expectedRevision + 1)
  ) {
    throw new Error(
      `The local workspace returned an unreadable response to ${operation}. Reopen the league and check its saved records before retrying.`
    );
  }
  return result.data;
}
