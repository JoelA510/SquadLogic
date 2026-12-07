/**
 * Mock Supabase Client
 * Extracted from supabaseClient.js for clean separation between mock (E2E/dev)
 * and real (staging/production) environments.
 *
 * This module provides a sessionStorage-backed in-memory database that mimics
 * the Supabase JS client API surface used by SquadLogic's hooks and pages.
 */
import { logger } from './logger.js';
import { MOCK_CAPABLE_BUILD } from '../env.js';
import { captureMockLeagueVersions } from './mockLeagueVersions.js';
import { handleMockLeagueHistory } from './mockLeagueRestore.js';
import { HEADER_ALIASES, RESERVED_KEYS } from '../utils/telemetryUtils.js';
import { canonicalizeForUpload } from '../utils/gotsportCanonicalizer.js';
import {
  ALLOWLIST_ENTITY_TYPES,
  declaredAttributes,
  filterImportRows,
  importPayloadText,
  keptPlayerAttributes,
  withDeclaredColumns,
  withoutBirthKeys,
} from '../utils/importAllowlist.js';
import { NATURAL_AGE_MAX, NATURAL_AGE_MIN, importNaturalAge } from '@squadlogic/core/ageGroups.js';
import { composeFullName, normalizeImportRow, sanitizeImportText } from '../utils/importRows.js';
import { selectLatestTeamRunsPerDivision } from '../utils/schedulerRunFilters.js';
import { handleCoachPreferenceRpc } from './mockCoachPreferences.js';
import { handleLightingOverrideRpc } from './mockLightingOverrides.js';
import { defaultProgramOf, handleProgramRpc, normalizePrograms } from './mockPrograms.js';
import { handleScopedSettingRpc } from './mockScopedSettings.js';
import {
  ageRuleChangedRefusal,
  completedSeasonRefusal,
  handleSeasonRpc,
  ageRuleForImport,
  divisionBandRefusal,
  scheduleWriteRefusal,
} from './mockSeasons.js';
import {
  activeSeasonOf,
  coachTeamSeasonRefusal,
  enrollmentRefusal,
  importSeasonMissing,
  importSeasonOf,
  normalizeEnrollment,
  playerPatchSeasonRefusal,
} from './mockEnrollment.js';
import {
  createMockStorage,
  handleFacilityPermitRpc,
  permitsUnlinkedBy,
} from './mockFacilityPermits.js';
import { handleHeatSettingsRpc } from './mockHeatSettings.js';
import { handleEvaluationImportRpc } from './mockEvaluations.js';
import { handleGameImportFunction, handleGameImportRpc } from './mockGameImport.js';
import { handlePracticeImportFunction, handlePracticeImportRpc } from './mockPracticeImport.js';
import { validateEvaluationRow } from '../utils/importEvaluations.js';
import { handleScheduleTbdRpc } from './mockScheduleTbd.js';
import {
  handleGamePublishedRpc,
  publishedRpcRefusal,
  publishedWriteRefusal,
} from './mockGamePublished.js';
import { mockPersistGameSchedule } from './mockGameIdentity.js';
import {
  deriveCurrentGameRuns,
  deriveLeagueStandings,
  mockUpdateSavedGameScore,
} from './mockGameScores.js';
import { handleServerSideReadRpc } from './mockServerSideReads.js';
import { applyMockReadPolicy, RESTRICTED_TABLES } from './mockReadPolicies.js';
import { handleAdminWriteRpc, unmockedRpcError } from './mockAdminWrites.js';
import { handlePracticeEnactRpc } from './mockPracticeEnact.js';
import { handleDemoRpc, makeAnonymousSession } from './mockDemo.js';
import { MOCK_ORG_ID, MOCK_SEASON_ID } from './mockSeedIds.js';
import { embedsOfSavedGames, resolveSavedGameEmbeds } from './mockSavedGames.js';
import { ADMIN_ROLES, ASSIGNABLE_ROLES } from '../constants/permissions.js';

const mockId = (prefix = '') =>
  prefix + (crypto.randomUUID?.() || crypto.getRandomValues(new Uint32Array(4)).join('-'));

/** A write the database would refuse: the builder every chained call resolves to the refusal. */
function refusedWrite(refusal) {
  const chainable = {
    select: () => chainable,
    single: () => Promise.resolve(refusal),
    maybeSingle: () => Promise.resolve(refusal),
    then: (onFulfilled, onRejected) => Promise.resolve(refusal).then(onFulfilled, onRejected),
  };
  return chainable;
}
/**
 * What Postgres accepts for a `uuid` cast. Used where a mocked RPC mirrors a
 * real one that casts and raises `22023` rather than dropping the value.
 */
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SCHEMA_ENTITIES = new Set(['player', 'coach', 'team']);

// The keys `sanitize_player_patch` accepts (20261026010000: no birth date). admin_update_player,
// admin_bulk_update_players and admin_create_player all pass through it, so all
// three arms refuse any other key, as the SQL does with 22023.
const PLAYER_PATCH_FIELDS = new Set([
  'first_name',
  'last_name',
  'preferred_name',
  'gender',
  'grade',
  'notes',
  'buddy_request',
  'status',
  'rating',
  'years_played',
  'jersey_number',
  'willing_to_coach',
  'play_up_requested',
  'division_id',
  'team_id',
]);
/** The first key `sanitize_player_patch` would refuse, or undefined. */
const rejectedPlayerPatchField = (patch) =>
  Object.keys(patch || {}).find((key) => !PLAYER_PATCH_FIELDS.has(key));
const SCHEMA_VALUE_TYPES = new Set(['string', 'number', 'boolean', 'date']);
const stableSchemaKey = (schema) =>
  JSON.stringify(
    Object.keys(schema || {})
      .sort()
      .map((key) => [key, schema[key]])
  );

// ── Mock Data Seed ──────────────────────────────────────────────────────────
const initialMockData = {
  organizations: [{ id: MOCK_ORG_ID, name: 'SquadLogic FC', is_onboarded: true }],
  audit_log: [
    {
      id: 'audit-1',
      organization_id: MOCK_ORG_ID,
      action: 'auth.password_updated',
      user_id: 'mock-admin-id',
      metadata: { user_id: 'mock-admin-id' },
      created_at: new Date(Date.now() - 3600000 * 2).toISOString(),
    },
    {
      id: 'audit-2',
      organization_id: MOCK_ORG_ID,
      action: 'impersonation.started',
      user_id: 'mock-admin-id',
      metadata: { target_user_id: 'mock-coach-id', admin_email: 'admin@example.com' },
      created_at: new Date(Date.now() - 3600000).toISOString(),
    },
    {
      id: 'audit-3',
      organization_id: MOCK_ORG_ID,
      action: 'settings.flags_updated',
      user_id: 'mock-coach-id',
      metadata: {
        impersonated_by: 'mock-admin-id',
        admin_email: 'admin@example.com',
        flags: { ADVANCED_FAIRNESS: true },
      },
      created_at: new Date(Date.now() - 1800000).toISOString(),
    },
  ],
  profiles: [
    {
      id: 'mock-admin-id',
      first_name: 'Mock',
      last_name: 'Admin',
      full_name: 'Mock Admin',
      email: 'admin@example.com',
      role: 'admin',
      organization_id: MOCK_ORG_ID,
    },
  ],
  organization_members: [
    { organization_id: MOCK_ORG_ID, profile_id: 'mock-admin-id', role: 'admin' },
  ],
  season_settings: [
    {
      id: MOCK_SEASON_ID,
      organization_id: MOCK_ORG_ID,
      name: 'Fall 2024',
      status: 'active',
      season_start: '2025-01-01',
      season_end: '2025-12-31',
      timezone: 'America/Los_Angeles',
      school_day_end: '16:00',
      created_at: new Date().toISOString(),
    },
  ],
  divisions: [
    {
      id: 'u8-div-id',
      name: 'U8 Coed',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      max_roster_size: 10,
      min_roster_size: 7,
      target_team_size: 9,
      min_teams: 1,
      max_teams: 4,
      plays_games: true,
      practices_per_week: 1,
      practice_minutes: null,
    },
    {
      id: 'u10-div-id',
      name: 'U10 Girls',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      max_roster_size: 14,
      min_roster_size: 10,
      target_team_size: 12,
      plays_games: true,
      practices_per_week: 1,
      practice_minutes: null,
    },
  ],
  teams: [
    {
      id: 't1',
      name: 'Team A',
      division_id: 'u8-div-id',
      coach_id: 'mock-coach-id',
      organization_id: MOCK_ORG_ID,
    },
    {
      id: 't2',
      name: 'Team B',
      division_id: 'u8-div-id',
      coach_id: 'c2',
      organization_id: MOCK_ORG_ID,
    },
    {
      id: '00000000-0000-0000-0000-000000000001',
      name: 'Tigers',
      division_id: 'u8-div-id',
      organization_id: MOCK_ORG_ID,
    },
  ],
  // 20261021020000: each team's calendar feed token, moved off `teams`. The
  // mock's own team writers do not add one (the database's insert trigger
  // does); rotate_calendar_token creates a missing one.
  team_calendar_tokens: [
    {
      team_id: '00000000-0000-0000-0000-000000000001',
      token: 'mock-calendar-token-tigers',
      expires_at: new Date(Date.now() + 90 * 86400000).toISOString(),
    },
  ],
  // 8.8: the backfill 20260923000000 performs, for the seeded teams. The mock
  // twins of admin_assign_team_coach / admin_delete_coaches keep these rows and
  // the teams' coach columns in step through mockSetTeamCoaches(), exactly as
  // set_team_coaches() does in Postgres.
  team_coach_assignments: [
    {
      id: 'tca-t1-lead',
      organization_id: MOCK_ORG_ID,
      team_id: 't1',
      coach_id: 'mock-coach-id',
      role: 'lead',
      effective_from: '2026-01-01',
      effective_to: null,
      started_via: 'backfill',
    },
    {
      id: 'tca-t2-lead',
      organization_id: MOCK_ORG_ID,
      team_id: 't2',
      coach_id: 'c2',
      role: 'lead',
      effective_from: '2026-01-01',
      effective_to: null,
      started_via: 'backfill',
    },
  ],
  team_players: [
    { team_id: '00000000-0000-0000-0000-000000000001', player_id: 'player-1' },
    { team_id: '00000000-0000-0000-0000-000000000001', player_id: 'player-2' },
  ],
  player_buddies: [],
  players: [
    {
      id: 'player-1',
      first_name: 'Alex',
      last_name: 'Smith',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      team_id: '00000000-0000-0000-0000-000000000001',
      division_id: 'u8-div-id',
      gender: 'm',
      status: 'active',
      years_played: 2,
      rating: 3,
      jersey_number: 7,
      willing_to_coach: false,
      buddy_request: 'Jamie Jones',
    },
    {
      id: 'player-2',
      first_name: 'Jamie',
      last_name: 'Jones',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      team_id: '00000000-0000-0000-0000-000000000001',
      division_id: 'u8-div-id',
      gender: 'f',
      status: 'waitlist',
      years_played: 0,
      rating: null,
      jersey_number: null,
      willing_to_coach: true,
    },
  ],
  coaches: [
    {
      id: 'mock-coach-id',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      full_name: 'Mock Coach',
      email: 'coach@example.com',
      phone: '555-0101',
      status: 'active',
      import_source: 'coach_import',
      last_imported_at: new Date(Date.now() - 7 * 86400000).toISOString(),
      can_coach_multiple_teams: true,
    },
    {
      id: 'c2',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      full_name: 'Casey Rivera',
      email: 'casey.rivera@example.com',
      phone: '555-0102',
      status: 'active',
      import_source: 'coach_import',
      last_imported_at: new Date(Date.now() - 12 * 86400000).toISOString(),
      can_coach_multiple_teams: false,
    },
    {
      id: 'coach-lead-1',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      full_name: 'Morgan Reyes',
      email: 'morgan.reyes@example.com',
      phone: '555-0103',
      status: 'interested',
      import_source: 'player_import_lead',
      last_imported_at: new Date(Date.now() - 2 * 86400000).toISOString(),
      can_coach_multiple_teams: false,
    },
  ],
  practice_slots: [
    {
      id: 'ps-1',
      day_of_week: 'tue',
      start_time: '18:00',
      end_time: '19:30',
      capacity: 2,
      valid_from: '2025-01-01',
      valid_until: '2025-12-31',
      field_id: 'v1',
      organization_id: MOCK_ORG_ID,
    },
  ],
  practice_assignments: [
    {
      id: 'pa-1',
      organization_id: MOCK_ORG_ID,
      team_id: '00000000-0000-0000-0000-000000000001',
      slot_id: 'ps-1',
      practice_slot_id: 'ps-1',
      run_id: 'run-practice-1',
      day_of_week: 'tue',
      start_time: '18:00',
      end_time: '19:30',
      field_id: 'v1',
      source: 'auto',
      effective_date_range: '[2025-01-01,2025-12-31)',
    },
  ],
  // 8.9 D14: written only by the four lighting-override RPCs (mockLightingOverrides.js).
  practice_lighting_overrides: [],
  // 8.6 3b PR 12c (plan R7, read side): saved practice exceptions, read by the
  // team portal. The one seeded row is WITHDRAWN, so it changes nothing shown:
  // it holds the table's shape (with `organization_id`) and is exactly the
  // row every reader must leave unapplied. E2E seeds its own live rows.
  practice_exceptions: [
    {
      id: 'pe-withdrawn-1',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      team_id: '00000000-0000-0000-0000-000000000001',
      assignment_id: 'pa-1',
      window: '[2025-03-01,2025-03-31]',
      kind: 'time_tbd',
      practice_slot_id: null,
      tbd_reason: 'contended',
      cause_kind: 'blackout',
      withdrawn_at: '2025-02-20T00:00:00.000Z',
    },
  ],
  locations: [{ id: 'loc-1', organization_id: MOCK_ORG_ID, name: 'Central Park' }],
  fields: [
    {
      id: 'v1',
      name: 'Field 1',
      location_id: 'loc-1',
      organization_id: MOCK_ORG_ID,
      active: true,
      surface_type: 'Grass',
      size: '11v11',
    },
    {
      id: 'v2',
      name: 'Field 2',
      location_id: 'loc-1',
      organization_id: MOCK_ORG_ID,
      active: true,
      surface_type: 'Turf',
      size: '7v7',
    },
  ],
  game_slots: [
    {
      id: 'gs-1',
      field_id: 'v1',
      start: '2026-04-04T08:00:00Z',
      end: '2026-04-04T09:00:00Z',
      capacity: 1,
      organization_id: MOCK_ORG_ID,
    },
    {
      id: 'gs-2',
      field_id: 'v1',
      start: '2026-04-04T09:30:00Z',
      end: '2026-04-04T10:30:00Z',
      capacity: 1,
      organization_id: MOCK_ORG_ID,
    },
    {
      id: 'gs-3',
      field_id: 'v2',
      start: '2026-04-04T08:00:00Z',
      end: '2026-04-04T09:00:00Z',
      capacity: 1,
      organization_id: MOCK_ORG_ID,
    },
    {
      id: 'gs-4',
      field_id: 'v2',
      start: '2026-04-04T09:30:00Z',
      end: '2026-04-04T10:30:00Z',
      capacity: 1,
      organization_id: MOCK_ORG_ID,
    },
  ],
  game_assignments: [],
  // The legacy table: kept, unread by any page since F11-3, and seeded with nothing (F11-5 drops it).
  scheduler_runs: [
    {
      id: 'run-practice-1',
      organization_id: MOCK_ORG_ID,
      season_id: MOCK_SEASON_ID,
      run_type: 'practice',
      status: 'completed',
      created_at: new Date().toISOString(),
      completed_at: new Date().toISOString(),
      results: {
        summary: { assignmentRate: 1.0, manualFollowUpRate: 0, unassignedTeams: 0 },
        baseSlotDistribution: [
          { baseSlotId: 'slot_mon_1800', day: 'Monday', totalCapacity: 10, totalAssigned: 1 },
          { baseSlotId: 'slot_wed_1800', day: 'Wednesday', totalCapacity: 10, totalAssigned: 0 },
        ],
      },
    },
    {
      id: 'run-game-1',
      organization_id: MOCK_ORG_ID,
      season_id: MOCK_SEASON_ID,
      run_type: 'game',
      status: 'completed',
      created_at: new Date().toISOString(),
      completed_at: new Date().toISOString(),
      results: {
        summary: { assignmentRate: 1.0, manualFollowUpRate: 0, unassignedTeams: 0 },
      },
    },
    {
      id: 'run-1',
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      run_type: 'team',
      status: 'completed',
      results: {
        teamsByDivision: {
          'U8 Boys': [
            { id: 't1', name: 'Team A', division_id: 'U8 Boys', headCoach: 'Mock Admin' },
            { id: 't2', name: 'Team B', division_id: 'U8 Boys', headCoach: 'Mock Coach' },
          ],
        },
        rosterBalanceByDivision: {
          'U8 Boys': {
            summary: { totalPlayers: 24, totalCapacity: 30, averageFillRate: 0.8 },
            teamStats: [
              { teamId: 't1', slotsRemaining: 3 },
              { teamId: 't2', slotsRemaining: 3 },
            ],
          },
        },
        coachCoverageByDivision: {
          'U8 Boys': { totalTeams: 2, teamsWithCoach: 2, coverageRate: 1.0 },
        },
      },
      started_at: new Date(Date.now() - 3600000).toISOString(),
      completed_at: new Date().toISOString(),
    },
  ],
  team_summaries: [
    {
      id: 'summary-1',
      organization_id: MOCK_ORG_ID,
      season_id: MOCK_SEASON_ID,
      total_players: 24,
      total_teams: 2,
      unassigned_players: 0,
      skill_balance_score: 92,
      last_updated: new Date().toISOString(),
    },
  ],
  imports: [
    {
      id: 'import-1',
      user_id: 'mock-admin-id',
      organization_id: MOCK_ORG_ID,
      import_type: 'players',
      data: {
        totalRows: 2,
        validRows: 2,
        data: [
          {
            'First Name': 'Alex',
            'Last Name': 'Smith',
            Birthdate: '2015-05-15',
            Gender: 'm',
            'Skill Level': 'advanced',
          },
          {
            'First Name': 'Sam',
            'Last Name': 'Jones',
            Birthdate: '2016-08-20',
            Gender: 'f',
            'Skill Level': 'developing',
          },
        ],
        fileName: 'mock_players.csv',
      },
      created_at: new Date(Date.now() - 86400000).toISOString(),
    },
  ],
  import_jobs: [],
  staging_players: [],
  staging_import_rows: [],
  import_application_records: [],
  field_availability_profiles: [],
  field_availability_profile_formats: [],
  field_blackout_windows: [],
  field_blackouts: [],
  publication_baselines: [],
  field_equipment_requirements: [],
  field_availability_scenarios: [],
  field_availability_scenario_members: [],
  view_org_metrics: [
    {
      organization_id: MOCK_ORG_ID,
      season_settings_id: MOCK_SEASON_ID,
      total_players: 150,
      total_teams: 12,
      total_users: 25,
    },
  ],
};

// ── Realtime & Auth Event Plumbing ──────────────────────────────────────────
// Every `onAuthStateChange` subscriber, as in supabase-js (AuthProvider and ImportProvider both
// subscribe). It was ONE slot, so the last subscriber to (re)subscribe took every event: once the
// organization loaded and ImportProvider resubscribed, a sign-out never reached AuthProvider and
// the signed-out app stayed on screen (found writing the demo timer's tests, D4).
const mockSubscriptionCallbacks = new Set();
const realtimeCallbacks = [];
let pendingAuthEvents = [];

const triggerRealtimeEvent = (table, event, payload) => {
  realtimeCallbacks.forEach((cb) => {
    if (cb.table === table && (cb.event === '*' || cb.event === event)) {
      // Include eventType in payload so Supabase Realtime subscription handlers can read it
      cb.callback({ ...payload, eventType: event });
    }
  });
};

const triggerAuthEvent = (event, session) => {
  if (mockSubscriptionCallbacks.size > 0) {
    [...mockSubscriptionCallbacks].forEach((callback) => callback(event, session));
  } else {
    pendingAuthEvents.push({ event, session });
  }
};

// ── Mock Data Management ────────────────────────────────────────────────────
const mergeSource = (db, source) => {
  if (!source) return db;
  Object.keys(source).forEach((key) => {
    if (Array.isArray(source[key])) {
      db[key] = db[key] || [];
      source[key].forEach((record) => {
        const idx = db[key].findIndex((r) => {
          if (r.id && record.id) return String(r.id) === String(record.id);
          if (key === 'organization_members')
            return (
              String(r.organization_id) === String(record.organization_id) &&
              String(r.profile_id) === String(record.profile_id)
            );
          if (key === 'player_buddies')
            return (
              String(r.player_id) === String(record.player_id) &&
              String(r.buddy_player_id) === String(record.buddy_player_id)
            );
          // **`team_players` is the same shape as the two above and did not
          // have the same contract** (nor did `profile_players`, the guardian
          // link table 20261024010000 dropped), which made every
          // write EXPONENTIAL rather than merely wrong. They are join rows
          // with a composite key and no `id`, so the `r.id && record.id`
          // branch never fires, no other branch matched them, and each merge
          // re-PUSHED the seed's rows beside the stored copy: 2 rows became
          // 6, then 14, then 30, doubling on every `getDB()`/`saveDB()` pair.
          // Six extra writes in one test took `getDB` from 0ms to 1.8s and a
          // 33ms case to 26s -- a suite that grows quadratically with how
          // much a test does, which reads as a flaky timeout rather than as
          // the defect it is. Found by adding five seeds to
          // tests/fieldDeleteGuard.test.js and measuring why.
          if (key === 'team_players')
            return (
              String(r.team_id) === String(record.team_id) &&
              String(r.player_id) === String(record.player_id)
            );
          if (key === 'team_calendar_tokens') return String(r.team_id) === String(record.team_id);
          if (key === 'game_scores') return String(r.game_id) === String(record.game_id);
          if (key === 'view_org_metrics')
            return String(r.organization_id) === String(record.organization_id);
          return false;
        });
        if (idx >= 0) {
          db[key][idx] = { ...db[key][idx], ...record };
        } else {
          db[key].push(record);
        }
      });
    } else if (source[key] && typeof source[key] === 'object') {
      db[key] = { ...(db[key] || {}), ...source[key] };
    } else {
      db[key] = source[key];
    }
  });
  return db;
};

const getDB = () => {
  let db = JSON.parse(JSON.stringify(initialMockData));

  if (typeof window !== 'undefined') {
    const storedDB = sessionStorage.getItem('__MOCK_DB__');
    if (storedDB) {
      try {
        const parsed = JSON.parse(storedDB);
        db = mergeSource(db, parsed);
      } catch (e) {
        logger.error('[Mock Supabase] SessionStorage parse error:', e);
      }
    }
    if (window.__MOCK_DB__) {
      db = mergeSource(db, window.__MOCK_DB__);
    }
  }
  // mergeSource only adds/updates, so seed rows deleted by an RPC would
  // resurrect on the next read. Tombstones recorded via markMockDeleted
  // keep hard deletes durable across re-merges.
  const tombstones = db.__deleted__ || {};
  for (const [table, keys] of Object.entries(tombstones)) {
    if (Array.isArray(db[table]) && Array.isArray(keys) && keys.length > 0) {
      const removed = new Set(keys.map(String));
      db[table] = db[table].filter((row) => !removed.has(tombstoneKey(table, row)));
    }
  }
  // 20261101020000's two triggers: every season has its default program, every division is in a
  // program of its own season.
  normalizePrograms(db);
  // 20261108010000's two fill triggers: a player and a coach row are in a season.
  normalizeEnrollment(db);
  return db;
};

// Tables without a single `id` column get a composite tombstone key here;
// everything else keys on String(row.id).
//
// **A key is only useful if `getDB` can recompute it from the re-merged row.**
// `team_players` has no `id`, so `String(row.id)` would key every one of its
// rows to the literal 'undefined' -- one tombstone that matches the whole
// table. The composite below is the same pair `mergeSource` treats as one row.
const TOMBSTONE_KEY_FNS = {
  organization_members: (row) => `${row.organization_id}:${row.profile_id}`,
  team_players: (row) => `${row.team_id}:${row.player_id}`,
  player_buddies: (row) => `${row.player_id}:${row.buddy_player_id}`,
  team_calendar_tokens: (row) => String(row.team_id),
  // 20261122010000: a score's key is its game (the table has no `id`).
  game_scores: (row) => String(row.game_id),
};
const tombstoneKey = (table, row) =>
  TOMBSTONE_KEY_FNS[table] ? TOMBSTONE_KEY_FNS[table](row) : String(row.id);

// Record hard deletes so getDB's seed re-merge cannot resurrect the rows.
// `keys` are tombstone keys: row ids, or composite keys per TOMBSTONE_KEY_FNS.
const markMockDeleted = (db, table, keys) => {
  db.__deleted__ = db.__deleted__ || {};
  const existing = db.__deleted__[table] || [];
  // **`String(undefined)` is a key, and it matches every keyless row.** A row
  // with no `id` and no `TOMBSTONE_KEY_FNS` entry keys to the literal
  // `'undefined'`, and one such tombstone would make `getDB()` drop the whole
  // table's keyless rows on the next read.
  //
  // **Stated plainly: no test can currently make this fail.**
  // `liftMockTombstonesForPresentRows` clears an `'undefined'` key on the same
  // save, because such a row always resurrects and is therefore always
  // "present" again -- so the bad key never survives to be observed. This is a
  // guard on the producer, not an enforced invariant, and it is here because
  // the lift is the only thing standing between one keyless delete and an
  // emptied table.
  const usable = keys
    .map(String)
    .filter((key) => key !== '' && key !== 'undefined' && key !== 'null');
  db.__deleted__[table] = Array.from(new Set([...existing, ...usable]));
};

// Removes the coach links `matches` picks (S7: the coach import replaces a coach's links, and a
// rollback puts the old ones back), with their tombstones so the seed re-merge cannot restore them.
const dropCoachLinks = (db, matches) => {
  const doomed = (db.coach_team_requests || []).filter(matches);
  markMockDeleted(
    db,
    'coach_team_requests',
    doomed.map((row) => tombstoneKey('coach_team_requests', row))
  );
  db.coach_team_requests = (db.coach_team_requests || []).filter((row) => !matches(row));
};

/**
 * Is this row's key already tombstoned?
 *
 * **A seeding convenience must not undo an administrative action.** The
 * sign-in block below creates an `organization_members` row for any profile
 * that has none, which is right for a user who was never a member and wrong
 * for one an admin removed -- and it cannot tell the two apart from the rows
 * alone. The tombstone is what tells them apart.
 *
 * @param {Record<string, any>} db
 * @param {string} table
 * @param {string} key - a tombstone key, per `tombstoneKey`
 * @returns {boolean}
 */
const isMockDeleted = (db, table, key) =>
  Array.isArray(db.__deleted__?.[table]) && db.__deleted__[table].includes(String(key));

/**
 * Drop the tombstone for any row that is BACK in the table, on every save.
 *
 * **A tombstone outlives the row it was written for, and composite keys
 * recur.** `team_players` is keyed `team_id:player_id`, so moving player-1 off
 * team A and back onto it re-creates the exact key a previous delete
 * tombstoned -- and `getDB()` would then filter out a row that is genuinely
 * there, turning a fixed resurrection into a silent disappearance. The
 * id-keyed tables hid this because `mockId()` never repeats.
 *
 * Presence is read from `db[table]` AFTER the caller has filtered it, so the
 * rows a delete just removed are absent and keep their tombstones; only a row
 * that was written back survives this. One producer, in `saveDB`, rather than
 * a `clearMockDeleted` call to remember beside every insert.
 *
 * @param {Record<string, any>} db - mutated in place
 */
const liftMockTombstonesForPresentRows = (db) => {
  const tombstones = db.__deleted__;
  if (!tombstones || typeof tombstones !== 'object') return;
  for (const [table, keys] of Object.entries(tombstones)) {
    if (!Array.isArray(keys) || keys.length === 0) continue;
    const present = new Set((db[table] || []).map((row) => tombstoneKey(table, row)));
    const kept = keys.filter((key) => !present.has(String(key)));
    if (kept.length !== keys.length) tombstones[table] = kept;
  }
};

/**
 * `public.fields_retirement_deactivates`, the BEFORE INSERT OR UPDATE trigger.
 *
 * **A trigger fires on every write, and this only fired inside the RPC block.**
 * `from('fields').insert()` and `.update()` bypassed it entirely, so a row
 * written directly could sit `active = true` with a retirement already in the
 * past -- a state the database makes unreachable. The shared scenario table
 * seeds its `before` states through `.insert()`, so a case like
 * `{active: true, effectiveTo: -1}` landed as one thing in Postgres and another
 * in the mock, and the two runners were quietly testing different scenarios.
 *
 * One producer at module scope, called from every write path including the
 * RPCs, rather than a copy per call site.
 *
 * @param {Record<string, any>} row - mutated in place, as a BEFORE trigger does
 * @returns {Record<string, any>} `row`
 */
const applyFieldRetirementTrigger = (row) => {
  const today = new Date().toISOString().slice(0, 10);
  if (row && row.effective_to && String(row.effective_to) < today) row.active = false;
  return row;
};

/** Seconds past midnight of an `HH:MM[:SS]` wall time, or null. */
const mockWallSeconds = (value) => {
  const m = /^(\d{1,2}):(\d{2})(?::(\d{2}))?/.exec(String(value ?? '').trim());
  return m ? Number(m[1]) * 3600 + Number(m[2]) * 60 + Number(m[3] ?? 0) : null;
};
const MOCK_ISO_DOW = { mon: 1, tue: 2, wed: 3, thu: 4, fri: 5, sat: 6, sun: 7 };

/**
 * The first stored practice slot a new one would clash with (migration
 * 20261029010000's `practice_slot_conflicts`, mirrored): same surface (the
 * same subunit, or for a whole field the field and each of its subunits), the
 * same weekday, effective dates sharing that weekday, and overlapping (the
 * turnover defaults to 0: back to back is allowed).
 *
 * @param {Array<Record<string, any>>} slots
 * @param {{ organizationId: string, fieldId: string, fieldSubunitId: string|null, day: string,
 *   start: string, end: string, validFrom: string|null, validUntil: string|null,
 *   excludeSlotId?: string|null }} probe
 */
/**
 * 20261101010000: a field import goes only to the organization's active season (fields and
 * locations are organization-level). Since 20261111010000 a draft season takes a player or coach
 * import, as players and coaches belong to one season; this is the refusal that remains. Mirrors
 * the SQL refusal.
 */
// Mirror division_import_alias_target: an ambiguous former name needs a human choice.
function importGenderPolicy(gender) {
  const value = String(gender ?? '')
    .trim()
    .toLowerCase();
  if (['b', 'm', 'male', 'boy', 'boys', 'men'].includes(value)) return 'boys';
  if (['g', 'f', 'female', 'girl', 'girls', 'women'].includes(value)) return 'girls';
  return null;
}

function mockDivisionAlias(divisions, label, gender) {
  const key = String(label ?? '')
    .trim()
    .toLowerCase();
  if (!key) return { division: null };
  const aliases = divisions.filter((d) => d.import_aliases?.some((a) => a.toLowerCase() === key));
  if (!aliases.length) return { division: null };
  const policy = importGenderPolicy(gender);
  const possible = aliases.filter(
    (d) => !d.gender_policy || d.gender_policy === 'coed' || d.gender_policy === policy
  );
  if (possible.length === 1 && (aliases.length === 1 || policy)) return { division: possible[0] };
  return {
    division: null,
    error: {
      code: '22023',
      message: 'Choose the current division explicitly for this registration.',
    },
  };
}

function seasonNotActiveError(seasonId, status, noun) {
  return {
    code: '22023',
    message: `${noun} ${seasonId} is ${status} and takes no import: only the active season does`,
    details: 'season_not_active',
  };
}

function mockPracticeSlotConflict(slots, probe) {
  const turnover = 0;
  const s = mockWallSeconds(probe.start);
  const e = mockWallSeconds(probe.end);
  const dow = MOCK_ISO_DOW[probe.day];
  return (
    (slots || []).find((ps) => {
      if (String(ps.organization_id) !== String(probe.organizationId)) return false;
      if (String(ps.field_id) !== String(probe.fieldId)) return false;
      if (String(ps.day_of_week).slice(0, 3) !== probe.day) return false;
      if (probe.excludeSlotId && String(ps.id) === String(probe.excludeSlotId)) return false;
      if (
        probe.fieldSubunitId &&
        ps.field_subunit_id &&
        String(ps.field_subunit_id) !== String(probe.fieldSubunitId)
      ) {
        return false;
      }
      const lo = [ps.valid_from, probe.validFrom].filter(Boolean).sort().at(-1) ?? null;
      const hi = [ps.valid_until, probe.validUntil].filter(Boolean).sort()[0] ?? null;
      if (lo && hi) {
        if (lo > hi) return false;
        const first = new Date(`${lo}T00:00:00Z`);
        const shift = (dow - (first.getUTCDay() || 7) + 7) % 7;
        first.setUTCDate(first.getUTCDate() + shift);
        if (first.toISOString().slice(0, 10) > hi) return false;
      }
      const ps0 = mockWallSeconds(ps.start_time);
      const ps1 = mockWallSeconds(ps.end_time);
      return ps0 < e + turnover && s < ps1 + turnover;
    }) ?? null
  );
}

/**
 * The LAST DAY a practice range covers, and the two producers that read it.
 *
 * **These three were declared INSIDE the facility-RPC block**, where
 * `rollback_field_import_job` -- the third path in this file that deletes a
 * field -- could not see them. LIVE-3 is that path having its own two-table
 * answer to "what is booked on this ground" while the other two shared one,
 * and a producer only two of its three callers can reach is how that happens
 * again. They are at module scope for the same reason
 * `applyFieldRetirementTrigger` is: one producer, every call site.
 *
 * `db` and `orgId` were closed over and are parameters now. Nothing else
 * changed.
 */
/**
 * The LAST DAY a practice range covers, or null when it covers no end.
 *
 * **This used to return the exclusive upper bound**, mirroring Postgres
 * `upper()`, and both arms then compared that to the retirement date --
 * so a practice running through the 30th, whose range canonicalises to
 * `[.., 31st)`, was reported stranded by a retirement on the 30th while a
 * game slot the same day was not. The two implementations AGREED, which
 * is why the shared scenario table could not see it: agreement is not
 * correctness. The boundary is now stated as data in the fixture, in the
 * `retire-*-on-boundary` / `retire-*-day-after-boundary` pairs.
 *
 * Postgres normalises a discrete range to `[lower, upper)`, so both
 * spellings in this repo's fixtures reduce to one rule: `[a,b]` covers
 * through b, `[a,b)` covers through the day before b. Null when there is
 * no upper bound at all, which is what `upper_inf` is true for.
 *
 * @param {string|null} range a daterange literal
 * @returns {string|null} ISO date of the last covered day
 */
const rangeLastDay = (range) => {
  const text = String(range || '');
  const match = /^[[(]([^,]*),([^,]*)([\])])$/.exec(text);
  if (match === null) return null;
  const end = match[2].trim();
  if (end === '') return null;
  // `]` means the bound itself is covered; `)` means the day before it is.
  if (match[3] === ']') return end;
  const previous = new Date(`${end}T00:00:00Z`);
  if (Number.isNaN(previous.getTime())) return null;
  previous.setUTCDate(previous.getUTCDate() - 1);
  return previous.toISOString().slice(0, 10);
};

// **One enumerator for "what is booked on this field", used by both
// admin_retire_field and admin_delete_field.**
//
// The booking tables were written out twice in the SQL -- once in
// each RPC -- and writing them out twice HERE as well is the shape that
// produced every HIGH in three consecutive rounds of PR 2: a correction
// landing on one arm and not its twin. The two callers differ in exactly
// one thing, the date, so that is the parameter.
//
// `after` is an ISO date: bookings on or before it are unaffected. `null`
// means NO date applies -- a deletion takes everything on the ground,
// dated or not -- which is a different answer from an empty filter.
//
// `undated` means the row records no date at all, so it cannot be judged
// (and, for a deletion, cannot be shown to the operator). `unbounded`
// means it runs forever and is therefore CERTAINLY affected. Two
// different answers, never collapsed into one.
//
// Retirement and deletion enumerate the same bookings, including saved assignments
// reached through slots. The date filter distinguishes the two operations.
//
// **SCOPED as of 20260911000000, and scoped HERE rather than twinned.**
// Retiring a venue asks about every pitch at the site and retiring a
// sub-surface asks about the rows that NAME it, which is narrower than the
// parent pitch. Writing a venue-scoped enumerator beside this one is
// precisely how LIVE-1, LIVE-2 and LIVE-3 happened -- one arm of a guard
// corrected while its sibling was not -- so this producer gains a scope and
// keeps being the only one.
//
// An UNRECOGNISED scope THROWS rather than matching nothing, mirroring the
// 22023 the SQL raises. A guard that answers "nothing is booked here" because
// its scope was misspelled is the loudest form of the silent pass this
// repository keeps finding.
//
// Mirrors `public.field_bookings(p_organization_id, p_scope_id, p_after, p_scope)`.
//
// @param {string} scopeId the field, location or field_subunit being judged
// @param {string|null} after `null` means no date applies -- a deletion
//   takes everything on the ground, which is not the same as an empty
//   filter.
// @param {'field'|'location'|'subunit'} [scope]
// **Exported for tests, and that is a decision rather than convenience.** The
// unknown-scope throw below is unreachable through any RPC arm, because every
// arm passes a literal -- so a behavioural test cannot make it fire, and the
// mutation sweep scored a plant that removed it NOT CAUGHT. A guard nothing
// can make fail is the shape this whole phase exists around. Exporting the
// producer lets `tests/estateBookingScopes.test.js` reach it directly, which
// turns the throw from an unenforced assertion into an enforced one. The mock
// is test infrastructure; widening its surface for a test is not the same
// compromise it would be in production code.
export const mockFieldBookings = (db, orgId, scopeId, after, scope = 'field') => {
  if (!['field', 'location', 'subunit'].includes(scope)) {
    throw new Error(`unknown booking scope ${scope}; expected field, location or subunit`);
  }
  if (orgId === null || orgId === undefined || scopeId === null || scopeId === undefined) {
    throw new Error('mockFieldBookings requires an organization and a scope id');
  }
  // `public.estate_scope_covers`, in JavaScript. One rule, three scopes, and
  // the kinds that cannot name a sub-surface pass `null` for the second
  // argument -- which is why they match nothing at subunit scope, as a fact
  // about the schema rather than an oversight.
  const scopeCovers = (rowFieldId, rowSubunitId) => {
    if (scope === 'field') {
      return (
        rowFieldId !== null && rowFieldId !== undefined && String(rowFieldId) === String(scopeId)
      );
    }
    if (scope === 'location') {
      return (db.fields || []).some(
        (f) =>
          String(f.id) === String(rowFieldId) &&
          String(f.location_id) === String(scopeId) &&
          String(f.organization_id) === String(orgId)
      );
    }
    return (
      rowSubunitId !== null &&
      rowSubunitId !== undefined &&
      String(rowSubunitId) === String(scopeId)
    );
  };
  // A row with no date of its own is affected whatever `after` says.
  // **An empty string is "no date", not a date before every date.** The
  // field-import apply path writes `valid_until: ''` for an open-ended
  // practice slot, and `'' <= anything` is true -- so a slot that is
  // certainly stranded was being dropped from the affected list while
  // the same row still reported `unbounded: true`. The pre-diff filters
  // used `!slot.valid_until`, which treats '' as absent; this restores
  // that meaning for every kind at once.
  const undatedValue = (value) => value === null || value === undefined || String(value) === '';
  const past = (value) => after !== null && !undatedValue(value) && String(value) <= after;
  const gameDate = (slot) =>
    slot.slot_date || (slot.start ? String(slot.start).slice(0, 10) : null);
  const mine = (row) =>
    String(row.organization_id) === String(orgId) && scopeCovers(row.field_id, null);

  const gameSlotIds = new Set(
    (db.game_slots || [])
      .filter((row) => scopeCovers(row.field_id, null))
      .map((row) => String(row.id))
  );
  // The only slot table that can name a sub-surface, so the only one whose
  // membership is asked with both facts.
  const practiceSlotIds = new Set(
    (db.practice_slots || [])
      .filter((row) => scopeCovers(row.field_id, row.field_subunit_id ?? null))
      .map((row) => String(row.id))
  );
  const onGameSlot = (row) =>
    gameSlotIds.has(String(row.game_slot_id)) || gameSlotIds.has(String(row.slot_id));
  const onPracticeSlot = (row) =>
    practiceSlotIds.has(String(row.practice_slot_id)) || practiceSlotIds.has(String(row.slot_id));
  const inScope = (row, viaSlot) =>
    String(row.organization_id) === String(orgId) &&
    (scopeCovers(row.field_id, null) || viaSlot(row));

  return [
    ...(db.game_slots || [])
      .filter((slot) => mine(slot) && !past(gameDate(slot)))
      .map((slot) => ({
        kind: 'game_slot',
        id: slot.id,
        on_date: gameDate(slot),
        week_index: slot.week_index ?? null,
        undated: !gameDate(slot),
        unbounded: false,
        cascades: true,
        // **The pitch, reported as well as the booking.** At venue scope an
        // affected list with no field on it is unattributable: the operator
        // is shown "4 game slots" with no way to tell which ground. Mirrors
        // the `field_id` column 20260911000000 added to the producer.
        field_id: slot.field_id ?? null,
      })),
    ...(db.practice_slots || [])
      .filter(
        (slot) =>
          String(slot.organization_id) === String(orgId) &&
          scopeCovers(slot.field_id, slot.field_subunit_id ?? null) &&
          !past(slot.valid_until ?? null)
      )
      .map((slot) => ({
        kind: 'practice_slot',
        id: slot.id,
        // **`undatedValue` is the single reading, projection included.**
        // The filter above already treats `valid_until: ''` -- what the
        // field-import apply path writes for an open-ended slot -- as no
        // date, but the projection still passed the `''` through, so this
        // row read `{on_date: '', unbounded: true}` here and
        // `{on_date: null, unbounded: true}` in Postgres, where an empty
        // string is not a storable date. A consumer branching on
        // `on_date === null` took different paths on the two arms for
        // precisely the row this hunk was written for.
        on_date: undatedValue(slot.valid_until) ? null : slot.valid_until,
        week_index: null,
        // Unbounded, therefore CERTAINLY stranded -- not unjudged.
        undated: false,
        unbounded: undatedValue(slot.valid_until),
        cascades: true,
        field_id: slot.field_id ?? null,
      })),
    // **The assignment tables.** The mock enumerated the two SLOT tables
    // only, so the E2E client reported `affected_count: 0` for a field
    // with every game assigned to it -- the migration's own header calls
    // that out as gutting the acceptance criterion, and the mock
    // reproduced the defect the SQL had already been fixed for. A mock
    // that disagrees with the database about who is affected is a second
    // answer to a question that is supposed to have one.
    ...(db.game_assignments || [])
      .filter(
        (row) =>
          inScope(row, onGameSlot) && !past(row.start ? String(row.start).slice(0, 10) : null)
      )
      .map((row) => ({
        kind: 'game_assignment',
        id: row.id,
        on_date: row.start ? String(row.start).slice(0, 10) : null,
        week_index: row.week_index ?? null,
        undated: !row.start,
        unbounded: false,
        // **Per row, not per table.** `field_id` is SET NULL, but the
        // slot columns are CASCADE, so a scheduler-produced assignment is
        // destroyed while a free-standing one survives venueless. The
        // producer computes it for both callers; retire ignores it,
        // because a retirement destroys nothing.
        cascades: onGameSlot(row),
        field_id: row.field_id ?? null,
      })),
    ...(db.practice_assignments || [])
      .filter(
        (row) => inScope(row, onPracticeSlot) && !past(rangeLastDay(row.effective_date_range))
      )
      .map((row) => {
        // `null` covers both "no range at all" and an unbounded one; the
        // SQL treats both as running forever. The LAST COVERED DAY is
        // what the other four arms report and compare, so this arm
        // reports and compares it too.
        const upper = rangeLastDay(row.effective_date_range);
        return {
          kind: 'practice_assignment',
          id: row.id,
          on_date: upper,
          week_index: null,
          undated: false,
          unbounded: upper === null,
          cascades: onPracticeSlot(row),
          field_id: row.field_id ?? null,
        };
      }),
    // **The sixth kind, added with 20260909000000 (LIVE-3).** The migration
    // excluded this table on the reasoning that nothing is destroyed, which
    // the SET NULL made false in effect: the profile survived describing
    // ground that no longer existed, with its blackout windows attached, and
    // the delete reported `affected_count: 0`. The FK is CASCADE now, so the
    // profile IS destroyed and the operator is shown it.
    //
    // Dated by `available_until`, which is NOT NULL in Postgres, so this arm
    // can be neither undated nor unbounded -- and that is the reason no new
    // parameter was needed to fit it into the shared producer.
    //
    // **The filter is spelled out rather than reusing `past()`.** `past()`
    // reads a missing date as "never past, therefore always affected", which
    // is right for the five arms whose date columns are nullable. Postgres
    // cannot hold a profile without an `available_until`, and if one appeared
    // here anyway `available_until > p_after` would be NULL and the SQL would
    // EXCLUDE it. Writing the comparison out makes the two arms agree on a row
    // neither can legitimately see, instead of leaving a divergence that only
    // a corrupt mock fixture would reveal.
    ...(db.field_availability_profiles || [])
      .filter(
        (row) =>
          mine(row) &&
          (after === null ||
            (!undatedValue(row.available_until) && String(row.available_until) > after))
      )
      .map((row) => ({
        kind: 'availability_profile',
        id: row.id,
        on_date: row.available_until ?? null,
        week_index: null,
        undated: false,
        unbounded: false,
        cascades: true,
        field_id: row.field_id ?? null,
      })),
  ];
};

/**
 * `public.estate_contained_nodes` in JavaScript: every field and sub-surface a
 * venue holds, and whether each one's own window already ends no later than
 * the date being applied.
 *
 * **One producer, shared by the retire and the unretire arm**, for the reason
 * the SQL gives: two arms reporting different children is the twin-arm failure
 * this phase keeps recording.
 *
 * `alreadyRetired` exists so a retirement does not claim credit for closing
 * something that was already closed. A number in front of a decision that
 * overstates what the decision does is a wrong number, not a rounding.
 *
 * @param {Record<string, any>} db
 * @param {string} orgId
 * @param {string} locationId
 * @param {string|null} effectiveTo `null` when no date is being applied
 * @returns {Array<Record<string, any>>}
 */
export const mockEstateContainedNodes = (db, orgId, locationId, effectiveTo) => {
  const already = (own) =>
    own !== null &&
    own !== undefined &&
    String(own) !== '' &&
    effectiveTo !== null &&
    effectiveTo !== undefined &&
    String(own) <= String(effectiveTo);
  const fields = (db.fields || []).filter(
    (f) =>
      String(f.organization_id) === String(orgId) && String(f.location_id) === String(locationId)
  );
  const fieldIds = new Set(fields.map((f) => String(f.id)));
  const rows = [
    ...fields.map((f) => ({
      kind: 'field',
      id: f.id,
      name: f.name,
      own_effective_to: f.effective_to ?? null,
      already_retired: already(f.effective_to),
    })),
    // **Enumerated from `field_subunits` and filtered by their parent's id**,
    // not gathered from anything a retirement writes. A retirement writes
    // nothing to a child, so deriving this set from child state would report
    // an empty containment for every venue.
    ...(db.field_subunits || [])
      .filter(
        (su) => String(su.organization_id) === String(orgId) && fieldIds.has(String(su.field_id))
      )
      .map((su) => ({
        kind: 'field_subunit',
        id: su.id,
        name: su.label,
        own_effective_to: su.effective_to ?? null,
        already_retired: already(su.effective_to),
      })),
  ];
  // The SQL orders by kind, then name, then id. A consumer comparing the two
  // arms' output element by element needs one order, not two.
  return rows.sort(
    (a, b) =>
      String(a.kind).localeCompare(String(b.kind)) ||
      String(a.name).localeCompare(String(b.name)) ||
      String(a.id).localeCompare(String(b.id))
  );
};

// **The audit row is BOUNDED, here as in the database.** A refusal writes
// the affected list into `audit_log.metadata`, and a delete refused on a
// busy field would otherwise write an arbitrarily large row on every
// attempt. `public.field_bookings_digest` caps it at a sample plus the
// totals the sample is a sample of, and this is that function -- same
// keys, same limit, same reading of an empty list.
//
// Writing the raw array here while the database wrote the digest is the
// exact divergence this PR exists to remove, one level up: a consumer
// reading `metadata.affected.total` would get `undefined` under the mock
// and a number in production, or read `.length` and get the reverse.
const mockFieldBookingsDigest = (affected, limit = 25) => {
  const rows = Array.isArray(affected) ? affected : [];
  const byKind = {};
  for (const row of rows) {
    byKind[row.kind] = (byKind[row.kind] || 0) + 1;
  }
  return {
    total: rows.length,
    omitted: Math.max(rows.length - limit, 0),
    by_kind: byKind,
    sample: rows.slice(0, limit),
  };
};

/**
 * The availability scenarios any profile on this field belongs to, and the
 * prune that follows the delete.
 *
 * `public.field_availability_scenario_ids_on_field` and
 * `public.prune_empty_field_availability_scenarios` (20260909000000). Both
 * field deleters call them, here as in the database: the capture has to run
 * BEFORE the delete, because the cascade removes the membership rows that
 * answer the question, and the prune after.
 *
 * The contract is narrow, matching `rollback_field_availability_import_job`:
 * only scenarios the deleted profiles belonged to are considered, so an empty
 * scenario created by some other path is left alone.
 *
 * @param {Object} db
 * @param {string} orgId
 * @param {string} fieldId
 * @returns {string[]}
 */
const mockScenarioIdsOnField = (db, orgId, fieldId) => {
  const profileIds = new Set(
    (db.field_availability_profiles || [])
      .filter(
        (row) =>
          String(row.organization_id) === String(orgId) && String(row.field_id) === String(fieldId)
      )
      .map((row) => String(row.id))
  );
  return [
    ...new Set(
      (db.field_availability_scenario_members || [])
        .filter((row) => profileIds.has(String(row.profile_id)))
        .map((row) => String(row.scenario_id))
    ),
  ];
};

/**
 * @param {Object} db
 * @param {string} orgId
 * @param {string[]} scenarioIds
 * @param {(table: string, doomed: Array<Object>) => void} destroy
 * @returns {number} how many scenarios were removed
 */
const mockPruneEmptyScenarios = (db, orgId, scenarioIds, destroy) => {
  if (!Array.isArray(scenarioIds) || scenarioIds.length === 0) return 0;
  const named = new Set(scenarioIds.map(String));
  const doomed = (db.field_availability_scenarios || []).filter(
    (scenario) =>
      String(scenario.organization_id) === String(orgId) &&
      named.has(String(scenario.id)) &&
      !(db.field_availability_scenario_members || []).some(
        (member) => String(member.scenario_id) === String(scenario.id)
      )
  );
  destroy('field_availability_scenarios', doomed);
  return doomed.length;
};

const saveDB = (db, historyRecorded = false) => {
  liftMockTombstonesForPresentRows(db);
  if (typeof window !== 'undefined') {
    if (MOCK_CAPABLE_BUILD && !historyRecorded) {
      const prior = sessionStorage.getItem('__MOCK_DB__');
      const actor =
        JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')?.user?.id ?? null;
      captureMockLeagueVersions(prior ? JSON.parse(prior) : initialMockData, db, actor);
    }
    window.__MOCK_DB__ = db;
    sessionStorage.setItem('__MOCK_DB__', JSON.stringify(db));
  }
};

/**
 * Drop every subunit of one field: tombstoned, then announced.
 *
 * **Three call sites filtered `db.field_subunits` and fired a DELETE event
 * without recording a tombstone** -- this sync helper, the `fields` insert
 * path and the `fields` update path -- so the mock announced a deletion it
 * could not make durable. `field_subunits` is ON DELETE CASCADE from `fields`
 * and `admin_delete_field` already tombstones it (`drop('field_subunits')`),
 * which is the contract the halves paths were missing. One producer for all
 * three rather than a fourth spelling of the same three lines.
 *
 * @param {Record<string, any>} db - mutated in place
 * @param {string} fieldId
 */
const dropMockFieldSubunits = (db, fieldId) => {
  const doomed = (db.field_subunits || []).filter(
    (subunit) => String(subunit.field_id) === String(fieldId)
  );
  if (doomed.length === 0) return;
  markMockDeleted(
    db,
    'field_subunits',
    doomed.map((subunit) => tombstoneKey('field_subunits', subunit))
  );
  db.field_subunits = (db.field_subunits || []).filter(
    (subunit) => String(subunit.field_id) !== String(fieldId)
  );
  doomed.forEach((subunit) =>
    triggerRealtimeEvent('field_subunits', 'DELETE', { new: null, old: subunit })
  );
};

/**
 * The sub-surface step of `admin_create_field` / `admin_update_field`
 * (20261018060000): with halves on, `A` and `B` exist afterwards (insert-only,
 * so a retired one stays retired); with halves off, nothing is deleted -- a
 * sub-surface leaves only through `admin_retire_field_subunit`. Production's
 * `trigger_manage_field_subunits` used to delete them, with their practice
 * slots and assignments; this mock imitated it until that trigger was dropped.
 *
 * @returns {string[]} the labels it created, as the RPC's audit row names them
 */
const syncMockFieldSubunits = (db, field, supportsHalves) => {
  db.field_subunits = db.field_subunits || [];
  if (!supportsHalves) return [];

  const created = [];
  ['A', 'B'].forEach((label) => {
    const exists = db.field_subunits.some(
      (subunit) => String(subunit.field_id) === String(field.id) && String(subunit.label) === label
    );
    if (exists) return;

    const subunit = {
      id: `sub-${field.id}-${label.toLowerCase()}`,
      field_id: field.id,
      label,
      organization_id: field.organization_id || MOCK_ORG_ID,
    };
    db.field_subunits.push(subunit);
    created.push(label);
    triggerRealtimeEvent('field_subunits', 'INSERT', { new: subunit, old: null });
  });
  return created;
};

// Initial state load
if (typeof window !== 'undefined') {
  window.__MOCK_DB__ = getDB();
  // **The sanctioned page-side writer.** The E2E steps seed by reading the db
  // out of the page, mutating it and writing it back; done by hand that
  // assignment skips `saveDB`, and with it the tombstone lift. There is no way
  // to `import` from a `page.evaluate`, so the producer is published here
  // instead of copied into every step file.
  window.__saveMockDB__ = saveDB;
}

/**
 * `public.field_closures`, derived the way the SQL view derives it.
 *
 * **Without this, PR 3 has no way to obey the single-reader rule in the mock.**
 * The view is the only sanctioned answer to "is this ground closed on this
 * date", and a mock with no counterpart forces the UI either to query the two
 * tables directly -- reintroducing the two-answers defect the view exists to
 * remove -- or to ship a view nothing exercises.
 *
 * The column split is the SQL's, deliberately: `closes_*` is SCOPE, and
 * `field_location_id` is the site the closed field sits on, which is a
 * different fact. They were one column once and a location filter closed every
 * other pitch on the site.
 *
 * @param {Object} db
 * @returns {Array<Object>}
 */
const deriveFieldClosures = (db) => {
  const fields = db.fields || [];
  const profiles = db.field_availability_profiles || [];
  const fieldById = new Map(fields.map((f) => [String(f.id), f]));

  const admin = (db.field_blackouts || []).map((b) => ({
    id: b.id,
    organization_id: b.organization_id,
    closes_location_id: b.location_id ?? null,
    closes_field_id: b.field_id ?? null,
    field_location_id: b.field_id ? (fieldById.get(String(b.field_id))?.location_id ?? null) : null,
    blackout_from: b.blackout_from,
    blackout_until: b.blackout_until,
    start_minutes: b.start_minutes ?? null,
    end_minutes: b.end_minutes ?? null,
    reason: b.reason ?? null,
    note: b.note ?? null,
    source_reason_text: null,
    source: 'field_blackouts',
  }));

  const imported = (db.field_blackout_windows || []).flatMap((w) => {
    const profile = profiles.find((p) => String(p.id) === String(w.profile_id));
    if (!profile) return [];
    const field = profile.field_id ? fieldById.get(String(profile.field_id)) : undefined;
    return [
      {
        id: w.id,
        organization_id: w.organization_id,
        // NULL, not the field's site: an import window closes its profile's
        // ground and is not site-scoped.
        closes_location_id: null,
        closes_field_id: profile.field_id ?? null,
        field_location_id: field?.location_id ?? null,
        blackout_from: w.blackout_from,
        blackout_until: w.blackout_until,
        start_minutes: null,
        end_minutes: null,
        // No structured reason on this arm; its own words are their own column.
        reason: null,
        note: null,
        source_reason_text: w.reason ?? null,
        source: 'field_blackout_windows',
      },
    ];
  });

  return [...admin, ...imported];
};

const mockToday = () => new Date().toISOString().slice(0, 10);

/**
 * Mock twin of `public.set_team_coaches()` (20260923000000): the only place the
 * mock writes a team's coach columns, and it writes the assignment rows in the
 * same step. Row arithmetic and date refusals are core's `applyCoachChange()`
 * and `coachChangeRefusal()` -- what the consequence preview runs -- so mock,
 * preview and SQL share one contract. Rows are updated in place, never removed.
 */
//
// Loaded on first use: this file ships in the main bundle, and the budget has
// no room for code only a mock session runs.
const mockSetTeamCoaches = async (
  db,
  team,
  leadCoachId,
  assistantCoachIds,
  effectiveOn,
  via,
  userId
) => {
  const { applyCoachChange, coachChangeRefusal } =
    await import('@squadlogic/core/people/assignmentChange.js');
  const table = (db.team_coach_assignments = db.team_coach_assignments || []);
  const rows = table.filter((row) => String(row.team_id) === String(team.id));
  const { ended, started } = applyCoachChange(
    rows,
    { teamId: String(team.id), leadCoachId, assistantCoachIds },
    effectiveOn
  );
  const moved = ended.length + started.length > 0;
  const refusal = moved && coachChangeRefusal(rows, effectiveOn, mockToday());
  if (refusal) return { error: { message: refusal } };
  for (const closed of ended) {
    Object.assign(table.find((row) => row.id === closed.id) || {}, {
      effective_to: closed.effective_to,
      ended_via: via,
    });
  }
  for (const opened of started) {
    table.push({
      ...opened,
      id: mockId('tca-'),
      organization_id: team.organization_id,
      started_via: via,
    });
  }
  const before = JSON.stringify([team.coach_id ?? null, team.assistant_coach_ids ?? null]);
  team.coach_id = leadCoachId ?? null;
  if (assistantCoachIds != null) {
    team.assistant_coach_ids = [...new Set(assistantCoachIds.filter((id) => id != null))];
  }
  const written = before !== JSON.stringify([team.coach_id, team.assistant_coach_ids ?? null]);
  if (moved || written) {
    team.updated_at = new Date().toISOString();
    (db.audit_log = db.audit_log || []).push({
      id: mockId(),
      organization_id: team.organization_id,
      user_id: userId,
      action: 'team.coach_assignments_changed',
      resource_type: 'team',
      resource_id: team.id,
      metadata: { team_id: team.id, effective_on: effectiveOn, via, ended, started },
      created_at: new Date().toISOString(),
    });
  }
  return { error: null };
};

export const getMockData = (table, col, val) => {
  const db = getDB();
  // 20261122010000: the standings and "the schedule" are views, computed on every read (mockGameScores.js).
  let results =
    table === 'field_closures'
      ? deriveFieldClosures(db)
      : table === 'view_league_standings'
        ? deriveLeagueStandings(db)
        : table === 'current_game_runs'
          ? deriveCurrentGameRuns(db)
          : db[table] || [];

  if (table === 'players') results = results.map((row) => ({ age_exception: false, ...row }));

  if (col && val) {
    results = results.filter((item) => {
      const itemVal = item[col] !== undefined ? String(item[col]) : 'undefined';
      const filterVal = String(val);
      return itemVal === filterVal;
    });
  }

  return results;
};

// ── Ambiguous embed (PGRST201) ──────────────────────────────────────────────
// `practice_assignments` has two foreign keys to `practice_slots` (`slot_id`,
// `practice_slot_id`; `20260331000000_definitive_schema.sql`). PostgREST
// refuses an unhinted `practice_slots(...)` embed off it with PGRST201 rather
// than pick one. The mock used to resolve it through `slot_id` and never err,
// which is how every unhinted reader passed E2E while failing in production
// (fix #64). Now: no hint is PGRST201, a hint naming no FK column is PGRST200,
// and a column hint (`practice_slots!practice_slot_id(...)`) joins on that
// column and returns under its alias. The error keeps the mock's existing
// `{ code, message }` shape. `!inner`/`!left` are join modifiers, not hints.
// A constraint-name hint is refused (PGRST200) on purpose: names differ
// between environments, so readers must hint by column. Only this pair is
// strict: `games -> teams` (home/away) is hinted by constraint name, which
// this mock does not model.
const PRACTICE_SLOT_FKS = ['slot_id', 'practice_slot_id'];
const PRACTICE_SLOT_EMBED = /(?:(\w+)\s*:\s*)?\bpractice_slots((?:\s*!\s*\w+)*)\s*\(/g;

// ── Chainable Mock Query Builder ────────────────────────────────────────────
// The signed-in mock user, or null with no mock session (the generic reads
// then stay unfiltered, the mock's default of acting as the seeded admin).
const mockSessionUserId = () => {
  if (typeof window === 'undefined') return null;
  const stored = sessionStorage.getItem('__MOCK_SESSION__');
  return stored ? JSON.parse(stored)?.user?.id || null : null;
};

/**
 * PostgREST's `max_rows` (supabase/config.toml, and the hosted default): a response never holds
 * more rows than this, whatever `limit` or `range` asked for, so a read that must see a whole
 * table has to page. The mock applies it so a read that forgets to page fails here too.
 */
const MOCK_MAX_ROWS = 1000;

const createMockQuery = (table, data = null) => {
  // A generic read honours the restricted tables' SELECT policies
  // (20261021020000; mockReadPolicies.js says what is and is not mirrored).
  let results = data || getMockData(table);
  const sortKeys = [];
  if (!data && RESTRICTED_TABLES.includes(table)) {
    results = applyMockReadPolicy(getDB(), table, results, mockSessionUserId());
  }
  let isSingle = false;
  let isMaybeSingle = false;
  let queryContent = '';
  // Set by `select()` when the embed is one PostgREST would refuse.
  let embedError = null;
  // `select(columns, { count, head })`: an exact count of the matching rows (before the row
  // cap, as PostgREST counts), and with `head` no rows at all.
  let wantsCount = false;
  let headOnly = false;
  // Set by `select()` for a read whose embeds name their columns: applied to the rows that are returned, after the
  // filters and orders, which see every column of the table as PostgREST's do.
  let projectRow = null;

  const proxy = {
    select: (query, options) => {
      queryContent = query;
      wantsCount = Boolean(options?.count);
      headOnly = options?.head === true;
      // Schema-level, so it errs whether or not any row matches.
      let slotEmbed = null;
      embedError = null;
      if (table === 'practice_assignments') {
        for (const [, key, bangs] of String(query || '').matchAll(PRACTICE_SLOT_EMBED)) {
          const hint = bangs
            .split('!')
            .map((w) => w.trim())
            .find((w) => w && w !== 'inner' && w !== 'left');
          if (!PRACTICE_SLOT_FKS.includes(hint)) {
            embedError = {
              code: hint ? 'PGRST200' : 'PGRST201',
              message: 'Embed practice_slots via practice_slots!practice_slot_id',
            };
          }
          slotEmbed = { column: hint, key: key || 'practice_slots' };
        }
      }
      // `practice_exceptions` has ONE foreign key to `practice_slots`
      // (`practice_slot_id`, 20260929000000), so an unhinted embed resolves and
      // only a hint naming another column is PGRST200 (8.6 3b PR 12c, plan R7).
      let exceptionSlotEmbed = null;
      if (table === 'practice_exceptions') {
        for (const [, key, bangs] of String(query || '').matchAll(PRACTICE_SLOT_EMBED)) {
          const hint = bangs
            .split('!')
            .map((w) => w.trim())
            .find((w) => w && w !== 'inner' && w !== 'left');
          if (hint && hint !== 'practice_slot_id') {
            embedError = {
              code: 'PGRST200',
              message: 'Embed practice_slots via practice_slots!practice_slot_id',
            };
          }
          exceptionSlotEmbed = { key: key || 'practice_slots' };
        }
      }
      // A saved game's embeds (its slot, sides, ground and score) are resolved through the schema's foreign keys, and
      // refused as PostgREST refuses them, whether or not a row matches (mockSavedGames.js).
      projectRow = null;
      if (table === 'game_assignments' && embedsOfSavedGames(query)) {
        const resolved = resolveSavedGameEmbeds(query, results || [], getMockData);
        if ('error' in resolved) embedError = resolved.error;
        else {
          results = resolved.rows;
          projectRow = resolved.project;
        }
      }
      if (results && results.length > 0 && queryContent) {
        if (table === 'practice_exceptions' && exceptionSlotEmbed) {
          // The slot with its ground, under the aliases the select names
          // (`field:fields(..., location:locations(...))`), as PostgREST returns them.
          const aliasOf = (name) =>
            new RegExp(`(\\w+)\\s*:\\s*${name}\\s*\\(`).exec(queryContent)?.[1] || name;
          const fieldKey = aliasOf('fields');
          const locationKey = aliasOf('locations');
          const slots = getMockData('practice_slots');
          const fields = getMockData('fields');
          const locations = getMockData('locations');
          results = results.map((item) => {
            const slot = slots.find((s) => String(s.id) === String(item.practice_slot_id));
            const field = slot ? fields.find((f) => String(f.id) === String(slot.field_id)) : null;
            const location = field
              ? locations.find((l) => String(l.id) === String(field.location_id)) || null
              : null;
            return {
              ...item,
              [exceptionSlotEmbed.key]: slot
                ? { ...slot, [fieldKey]: field ? { ...field, [locationKey]: location } : null }
                : null,
            };
          });
        }
        if (table === 'organization_members' && queryContent.includes('organizations')) {
          const orgs = getMockData('organizations');
          results = results.map((item) => ({
            ...item,
            organizations: orgs.find((o) => String(o.id) === String(item.organization_id)) || null,
          }));
        }
        if (table === 'organization_members') {
          if (queryContent.includes('organizations')) {
            const orgs = getMockData('organizations');
            results = results.map((item) => {
              const org = orgs.find((o) => String(o.id) === String(item.organization_id));
              return { ...item, organizations: org || null };
            });
          }
        }
        if (table === 'fields') {
          if (queryContent.includes('field_subunits')) {
            const subunits = getMockData('field_subunits');
            results = results.map((item) => ({
              ...item,
              field_subunits: subunits.filter((s) => String(s.field_id) === String(item.id)) || [],
            }));
          }
          if (queryContent.includes('practice_slots')) {
            const slots = getMockData('practice_slots');
            results = results.map((item) => ({
              ...item,
              practice_slots: slots.filter((s) => String(s.field_id) === String(item.id)) || [],
            }));
          }
        }
        if (
          table === 'team_players' &&
          (queryContent.includes('players') || queryContent.includes('player'))
        ) {
          const players = getMockData('players');
          results = results.map((item) => {
            const player = players.find((p) => String(p.id) === String(item.player_id)) || null;
            return { ...item, player: player, players: player };
          });
        }
        if (table === 'players' && queryContent.includes('divisions(name)')) {
          const byId = new Map(
            getMockData('divisions').map((division) => [division.id, division.name])
          );
          results = results.map((row) => ({
            ...row,
            divisions: byId.has(row.division_id) ? { name: byId.get(row.division_id) } : null,
          }));
        }
        if (table === 'teams' && queryContent.includes('divisions!inner(season_settings_id)')) {
          const divisions = new Map(getMockData('divisions').map((row) => [row.id, row]));
          results = results
            .filter((row) => divisions.has(row.division_id))
            .map((row) => ({ ...row, divisions: divisions.get(row.division_id) }));
        }
        if (table === 'teams' && queryContent.includes('season:season_settings')) {
          // `division:divisions (..., season:season_settings (...))`, as the
          // team portal reads it: the team's division and that division's
          // season, whose `timezone` the portal places every practice on.
          const divisions = getMockData('divisions');
          const seasons = getMockData('season_settings');
          results = results.map((item) => {
            const division = divisions.find((d) => String(d.id) === String(item.division_id));
            const season = division
              ? seasons.find((s) => String(s.id) === String(division.season_settings_id))
              : null;
            return { ...item, division: division ? { ...division, season: season || null } : null };
          });
        }
        if (table === 'practice_assignments' && (slotEmbed || queryContent.includes('teams'))) {
          const slots = getMockData('practice_slots');
          const fields = getMockData('fields');
          const locations = getMockData('locations');
          const teams = getMockData('teams');
          const divisions = getMockData('divisions');
          // The slot's ground under the aliases the select names, as PostgREST
          // returns it (`field:fields(name, location:locations(name))` on the
          // team page, `fields(name, locations(name))` in the feed), as the
          // exceptions embed above does (admin focus R7: the schedule exports
          // and the calendar name the ground). Only under the key the select
          // names: a reader reading `fields` after selecting `field:fields`
          // gets nothing from PostgREST, so it gets nothing here either.
          const aliasOf = (name) =>
            new RegExp(`(\\w+)\\s*:\\s*${name}\\s*\\(`).exec(queryContent)?.[1] || name;
          const fieldKey = aliasOf('fields');
          const locationKey = aliasOf('locations');
          const embedsLocation = /\blocations\s*\(/.test(queryContent);

          results = results.map((item) => {
            const slot = slots.find((s) => String(s.id) === String(item[slotEmbed?.column]));
            const team = teams.find((t) => String(t.id) === String(item.team_id));

            let enrichedSlot = slot ? { ...slot } : null;
            if (enrichedSlot) {
              const field = fields.find((f) => String(f.id) === String(slot.field_id)) || null;
              const location =
                field && embedsLocation
                  ? locations.find((l) => String(l.id) === String(field.location_id)) || null
                  : undefined;
              enrichedSlot[fieldKey] =
                field && embedsLocation ? { ...field, [locationKey]: location } : field;
            }

            let enrichedTeam = team ? { ...team } : null;
            if (enrichedTeam) {
              enrichedTeam.divisions =
                divisions.find(
                  (d) =>
                    String(d.id) === String(team.division_id) ||
                    String(d.name) === String(team.division)
                ) || null;
            }

            return {
              ...item,
              [slotEmbed?.key || 'practice_slots']: enrichedSlot,
              teams: enrichedTeam,
            };
          });
        }
      }
      return proxy;
    },
    eq: (col, val) => {
      results = results.filter((item) => {
        // Handle JSONB path navigation (e.g. 'metadata->user_id')
        if (col.includes('->')) {
          const parts = col.split('->');
          let current = item;
          for (const part of parts) {
            current = current?.[part];
          }
          return String(current) === String(val);
        }
        // An embedded-resource filter (`teams.divisions.season_settings_id`),
        // as PostgREST applies it to a `!inner` embed the select populated.
        if (item[col] === undefined && col.includes('.')) {
          let current = item;
          for (const part of col.split('.')) current = current?.[part];
          return current !== undefined && String(current) === String(val);
        }
        const itemVal = item[col] !== undefined ? String(item[col]) : 'undefined';
        return itemVal === String(val);
      });
      return proxy;
    },
    not: (col, op, val) => {
      results = results.filter((item) => {
        let current = item;
        if (col.includes('->')) {
          const parts = col.split('->');
          for (const part of parts) {
            current = current?.[part];
          }
        } else {
          current = item[col];
        }

        if (op === 'is' && val === null) {
          return current !== null && current !== undefined;
        }
        return String(current) !== String(val);
      });
      return proxy;
    },
    range: (from, to) => {
      results = results.slice(from, to + 1);
      return proxy;
    },
    lte: (col, val) => {
      results = results.filter((item) => {
        if (item[col] === undefined) return false;
        const itemDate = new Date(item[col]).getTime();
        const valDate = new Date(val).getTime();
        if (!isNaN(itemDate) && !isNaN(valDate)) {
          return itemDate <= valDate;
        }
        return item[col] <= val;
      });
      return proxy;
    },
    neq: (col, val) => {
      results = results.filter((item) => String(item[col]) !== String(val));
      return proxy;
    },
    // PostgREST `gte`, by instant when both sides are dates (the Dashboard's upcoming games), else by value.
    gte: (col, val) => {
      results = results.filter((item) => {
        if (item[col] === undefined || item[col] === null) return false;
        const a = new Date(item[col]).getTime();
        const b = new Date(val).getTime();
        return !isNaN(a) && !isNaN(b) ? a >= b : item[col] >= val;
      });
      return proxy;
    },
    // PostgREST `is`: `null` matches a NULL (or, in the mock, absent) column.
    is: (col, val) => {
      results = results.filter((item) =>
        val === null ? item[col] == null : String(item[col]) === String(val)
      );
      return proxy;
    },
    in: (col, vals) => {
      const valStrings = Array.isArray(vals) ? vals.map(String) : [];
      results = results.filter((item) => valStrings.includes(String(item[col])));
      return proxy;
    },
    order: (col, { ascending = true, nullsFirst = !ascending } = {}) => {
      sortKeys.push({ col, ascending, nullsFirst });
      results = [...results].sort((a, b) => {
        for (const key of sortKeys) {
          const left = a[key.col];
          const right = b[key.col];
          if (left == null && right != null) return key.nullsFirst ? -1 : 1;
          if (right == null && left != null) return key.nullsFirst ? 1 : -1;
          if (left < right) return key.ascending ? -1 : 1;
          if (left > right) return key.ascending ? 1 : -1;
        }
        return 0;
      });
      return proxy;
    },
    limit: (n) => {
      results = results.slice(0, n);
      return proxy;
    },
    or: (condition) => {
      const matchesClause = (item, { column, operator, value }) => {
        const current = item[column];
        if (operator === 'eq') return String(current) === String(value);
        if (operator === 'neq') return String(current) !== String(value);
        if (operator === 'is') {
          if (value === 'null') return current === null || current === undefined;
          if (value === 'not.null') return current !== null && current !== undefined;
          return String(current) === String(value);
        }
        if (operator === 'in') {
          const values = value
            .replace(/^\(/, '')
            .replace(/\)$/, '')
            .split(',')
            .map((entry) => entry.trim());
          return values.includes(String(current));
        }

        logger.warn(`[Mock Supabase] Unsupported OR operator "${operator}" in ${condition}`);
        return true;
      };

      // A comma inside `in.(a,b)` belongs to the list, not between clauses.
      const clauses = String(condition || '')
        .split(/,(?![^(]*\))/)
        .map((clause) => clause.trim())
        .filter(Boolean)
        .map((clause) => {
          const [column, operator, ...valueParts] = clause.split('.');
          return {
            column,
            operator,
            value: valueParts.join('.'),
          };
        })
        .filter(({ column, operator, value }) => column && operator && value);

      if (clauses.length === 0) return proxy;

      results = results.filter(
        (item) =>
          clauses.every(({ column }) => !(column in item)) ||
          clauses.some((clause) => matchesClause(item, clause))
      );
      return proxy;
    },
    abortSignal: () => proxy,
    single: () => {
      isSingle = true;
      return proxy;
    },
    maybeSingle: () => {
      isMaybeSingle = true;
      return proxy;
    },
    then: (onFulfilled, onRejected) => {
      const matched = results.length;
      // The server's row cap, on a list read (a single row is never cut).
      const served =
        !isSingle && !isMaybeSingle && matched > MOCK_MAX_ROWS
          ? results.slice(0, MOCK_MAX_ROWS)
          : results;
      const shaped = projectRow && !embedError ? served.map(projectRow) : served;
      let finalData = embedError ? null : JSON.parse(JSON.stringify(shaped));
      let error = embedError;

      if (error) {
        // An embed PostgREST refuses returns no data, single or not.
      } else if (isSingle) {
        if (results.length > 0) {
          finalData = projectRow ? finalData[0] : results[0];
        } else {
          finalData = null;
          error = { code: 'PGRST116', message: 'No rows found' };
        }
      } else if (isMaybeSingle) {
        finalData = results.length === 0 ? null : projectRow ? finalData[0] : results[0];
      }

      if (headOnly) finalData = null;
      const response = { data: finalData, error };
      if (wantsCount) response.count = error ? null : matched;
      return Promise.resolve(response).then(onFulfilled, onRejected);
    },
    catch: (onRejected) =>
      Promise.resolve({ data: null, error: 'Mock error' }).then(null, onRejected),
  };
  return proxy;
};

// ── Mock Supabase Client ────────────────────────────────────────────────────

/**
 * The one password the mock accepts, for every demo account. A fixed value,
 * not a credential: it unlocks only this in-memory mock, and E2E's
 * `tests/e2e/steps/auth_setup.ts` types the same default. It was read from
 * `VITE_TEST_PASSWORD`, which put a password-named variable into the client
 * bundle (audit finding 8.4); real-backend test credentials stay at the Node
 * layer (`TEST_PASSWORD` and `TEST_*_EMAIL`, read by the E2E steps).
 */
const MOCK_PASSWORD = 'test-password-123';

/** @type {any} */
export const mockSupabase = {
  // The facility-permits bucket (migration 20261102010000); mockFacilityPermits.js says what it mirrors.
  storage: createMockStorage({
    getDB,
    saveDB,
    currentUserId: () => mockSessionUserId() ?? 'mock-admin-id',
  }),
  auth: {
    signInWithPassword: async ({ email, password }) => {
      if (password === MOCK_PASSWORD) {
        const role = email.split('@')[0];
        const userId = `mock-${role}-id`;
        // A demo account named for a role that signs in (admin, staff) is
        // seeded into the demo organization with it; any other (an old
        // coach@, parent@ or player@, an outsider@) is not seeded, and lands
        // with no organization rather than as a privileged member
        // (20261024010000; no coach signs in, docs/changes/2026-10-27-admin-only.md).
        const seededRole = ASSIGNABLE_ROLES.includes(role) ? role : null;
        const session = {
          user: {
            id: userId,
            email,
            user_metadata: { full_name: `Mock ${role.charAt(0).toUpperCase() + role.slice(1)}` },
            app_metadata: { role: seededRole },
          },
          access_token: 'mock-token',
        };

        const db = (typeof window !== 'undefined' && window.__MOCK_DB__) || initialMockData;

        const typedDb = /** @type {any} */ (db);

        if (!typedDb.profiles.find((p) => p.id === userId)) {
          typedDb.profiles.push({
            id: userId,
            full_name: session.user.user_metadata.full_name,
            role: session.user.app_metadata.role,
          });
        }

        // **Seeding, not reinstatement.** This push exists so a demo user who
        // was never a member lands somewhere; it hardcodes `MOCK_ORG_ID`, so for the
        // demo organisation it re-creates the exact composite key
        // `admin_remove_member` tombstones. Pushing it back would silently
        // reverse a removal AND hand the user `app_metadata.role` rather than
        // the role the admin had assigned. A removed member signs in with no
        // organisation, which is what real Supabase does.
        const seededMembership = { organization_id: MOCK_ORG_ID, profile_id: userId };
        if (
          seededRole &&
          !typedDb.organization_members.find((m) => m.profile_id === userId) &&
          !isMockDeleted(
            typedDb,
            'organization_members',
            tombstoneKey('organization_members', seededMembership)
          )
        ) {
          typedDb.organization_members.push({
            ...seededMembership,
            role: session.user.app_metadata.role,
          });
        }

        if (typeof window !== 'undefined') {
          sessionStorage.setItem('__MOCK_SESSION__', JSON.stringify(session));
          // **Through `saveDB`, not past it.** This wrote `window.__MOCK_DB__`
          // directly, which skips the tombstone lift -- so a member removed by
          // `admin_remove_member` and then re-pushed by this very block came
          // back tombstoned, and the user signed in with no organisation. It
          // also never reached sessionStorage, so the rows it adds were lost
          // on the next reload.
          saveDB(db);
        }

        setTimeout(() => triggerAuthEvent('SIGNED_IN', session), 50);
        return { data: { session, user: session.user }, error: null };
      }
      return { data: { session: null, user: null }, error: { message: 'Invalid credentials' } };
    },
    // An anonymous session, as GoTrue's signInAnonymously gives one (D4). The captcha token, when
    // the caller sends one, is accepted and ignored: the mock has no CAPTCHA to pass.
    signInAnonymously: async (_credentials) => {
      const session = makeAnonymousSession(mockId);
      const db = (typeof window !== 'undefined' && window.__MOCK_DB__) || initialMockData;
      const typedDb = /** @type {any} */ (db);
      typedDb.profiles = typedDb.profiles || [];
      typedDb.profiles.push({ id: session.user.id, email: null, full_name: null, role: 'user' });
      if (typeof window !== 'undefined') {
        sessionStorage.setItem('__MOCK_SESSION__', JSON.stringify(session));
        saveDB(db);
      }
      setTimeout(() => triggerAuthEvent('SIGNED_IN', session), 50);
      return { data: { session, user: session.user }, error: null };
    },
    signOut: async () => {
      if (typeof window !== 'undefined') {
        sessionStorage.removeItem('__MOCK_SESSION__');
      }
      setTimeout(() => triggerAuthEvent('SIGNED_OUT', null), 50);
      return { error: null };
    },
    onAuthStateChange: (callback) => {
      mockSubscriptionCallbacks.add(callback);
      let session = null;
      if (typeof window !== 'undefined') {
        const stored = sessionStorage.getItem('__MOCK_SESSION__');
        if (stored) session = JSON.parse(stored);
      }
      setTimeout(() => callback(session ? 'SIGNED_IN' : 'INITIAL_SESSION', session), 0);
      return {
        data: {
          subscription: {
            unsubscribe: () => {
              mockSubscriptionCallbacks.delete(callback);
            },
          },
        },
      };
    },
    getSession: async () => {
      let session = null;
      if (typeof window !== 'undefined') {
        const stored = sessionStorage.getItem('__MOCK_SESSION__');
        if (stored) session = JSON.parse(stored);
      }
      return { data: { session }, error: null };
    },
    getUser: async () => {
      let session = null;
      if (typeof window !== 'undefined') {
        const stored = sessionStorage.getItem('__MOCK_SESSION__');
        if (stored) session = JSON.parse(stored);
      }
      return { data: { user: session?.user || null }, error: null };
    },
    signUp: async ({ email, password, options: _options }) => {
      if (password.length < 12) {
        return {
          data: { user: null, session: null },
          error: {
            message: 'Password must be at least 12 characters long.',
          },
        };
      }
      // Simple mock signup
      return { data: { user: { id: 'new-user', email }, session: null }, error: null };
    },
    updateUser: async ({ password, current_password: currentPassword }) => {
      if (currentPassword !== undefined && currentPassword !== MOCK_PASSWORD) {
        return {
          data: { user: null },
          error: {
            code: 'current_password_invalid',
            message: 'The current password is incorrect.',
          },
        };
      }
      if (password && password.length < 12) {
        return {
          data: { user: null },
          error: {
            message: 'Password must be at least 12 characters long.',
          },
        };
      }
      return { data: { user: { id: 'mock-admin-id' } }, error: null };
    },
  },
  from: (table) => {
    const query = createMockQuery(table);
    return {
      ...query,
      insert: (records) => {
        const db = getDB();
        const insertRefused = scheduleWriteRefusal(
          db,
          table,
          Array.isArray(records) ? records : [records]
        );
        if (insertRefused) return refusedWrite(insertRefused);
        const newRecords = (Array.isArray(records) ? records : [records]).map((r) => {
          const id = r.id || mockId();
          if (table === 'fields' && r.supports_halves) {
            db.field_subunits = db.field_subunits || [];
            db.field_subunits.push({
              id: `sub-${id}-a`,
              field_id: id,
              label: 'A',
              organization_id: r.organization_id || MOCK_ORG_ID,
            });
            db.field_subunits.push({
              id: `sub-${id}-b`,
              field_id: id,
              label: 'B',
              organization_id: r.organization_id || MOCK_ORG_ID,
            });
          }
          const built = { id, created_at: new Date().toISOString(), ...r };
          if (table === 'fields') applyFieldRetirementTrigger(built);
          return built;
        });
        db[table] = [...(db[table] || []), ...newRecords];
        saveDB(db);
        const res = { data: Array.isArray(records) ? newRecords : newRecords[0], error: null };
        const chainable = {
          select: () => chainable,
          single: () =>
            Promise.resolve({
              data: newRecords[0] || null,
              error: null,
            }),
          maybeSingle: () =>
            Promise.resolve({
              data: newRecords[0] || null,
              error: null,
            }),
          then: (onFulfilled, onRejected) => Promise.resolve(res).then(onFulfilled, onRejected),
        };
        return chainable;
      },
      upsert: (records) => {
        const db = getDB();
        const upsertRows = Array.isArray(records) ? records : [records];
        const upsertRefused = scheduleWriteRefusal(db, table, [
          ...upsertRows,
          ...(db[table] || []).filter((item) =>
            upsertRows.some((r) => String(r.id) === String(item.id))
          ),
        ]);
        if (upsertRefused) return refusedWrite(upsertRefused);
        // The Published guard (migration 20261119010000): an upsert onto a Published row is an UPDATE of it.
        const publishedUpsertRefused = publishedWriteRefusal(
          table,
          upsertRows
            .map((r) => ({
              before: (db[table] || []).find((item) => String(item.id) === String(r.id)),
              after: r,
            }))
            .filter((pair) => pair.before)
            .map((pair) => ({ before: pair.before, after: { ...pair.before, ...pair.after } })),
          db
        );
        if (publishedUpsertRefused) return refusedWrite(publishedUpsertRefused);
        const newRecords = (Array.isArray(records) ? records : [records]).map((r) => ({
          id: r.id || mockId(),
          created_at: r.created_at || new Date().toISOString(),
          ...r,
        }));
        const existing = db[table] || [];
        const eventsToFire = [];

        newRecords.forEach((rec) => {
          const idx = existing.findIndex((item) => String(item.id) === String(rec.id));

          const oldRecord = idx >= 0 ? { ...existing[idx] } : null;
          if (idx >= 0) {
            existing[idx] = { ...existing[idx], ...rec };
            if (table === 'fields') applyFieldRetirementTrigger(existing[idx]);
          } else {
            if (table === 'fields') applyFieldRetirementTrigger(rec);
            existing.push(rec);
          }

          eventsToFire.push({
            table,
            event: idx >= 0 ? 'UPDATE' : 'INSERT',
            payload: { new: rec, old: oldRecord },
          });

          if (table === 'fields' && rec.supports_halves !== undefined) {
            if (rec.supports_halves) {
              db.field_subunits = db.field_subunits || [];
              if (!db.field_subunits.some((s) => String(s.field_id) === String(rec.id))) {
                db.field_subunits.push({
                  id: `sub-${rec.id}-a`,
                  field_id: rec.id,
                  label: 'A',
                  organization_id: rec.organization_id || MOCK_ORG_ID,
                });
                db.field_subunits.push({
                  id: `sub-${rec.id}-b`,
                  field_id: rec.id,
                  label: 'B',
                  organization_id: rec.organization_id || MOCK_ORG_ID,
                });
              }
            } else {
              dropMockFieldSubunits(db, rec.id);
            }
          }
        });

        db[table] = existing;
        saveDB(db);

        eventsToFire.forEach((e) => triggerRealtimeEvent(e.table, e.event, e.payload));

        const res = { data: newRecords, error: null };
        const chainable = {
          select: () => chainable,
          single: () =>
            Promise.resolve({
              data: newRecords[0] || null,
              error: null,
            }),
          maybeSingle: () =>
            Promise.resolve({
              data: newRecords[0] || null,
              error: null,
            }),
          then: (onFulfilled, onRejected) => Promise.resolve(res).then(onFulfilled, onRejected),
        };
        return chainable;
      },
      update: (updates) => {
        return {
          eq: (col, val) => {
            const db = getDB();
            let updatedItem = null;
            const matching = (db[table] || []).filter((item) => String(item[col]) === String(val));
            const updateRefused = scheduleWriteRefusal(db, table, [
              ...matching,
              ...matching.map((item) => ({ ...item, ...updates })),
            ]);
            if (updateRefused) return refusedWrite(updateRefused);
            // The Published guard (migration 20261119010000), judged on the row as it stands.
            const publishedRefused = publishedWriteRefusal(
              table,
              matching.map((item) => ({ before: item, after: { ...item, ...updates } })),
              db
            );
            if (publishedRefused) return refusedWrite(publishedRefused);
            if (db[table]) {
              db[table] = db[table].map((item) => {
                if (String(item[col]) === String(val)) {
                  updatedItem = { ...item, ...updates };
                  if (table === 'fields') applyFieldRetirementTrigger(updatedItem);

                  if (table === 'fields' && updates.supports_halves !== undefined) {
                    if (updates.supports_halves) {
                      db.field_subunits = db.field_subunits || [];
                      if (!db.field_subunits.some((s) => String(s.field_id) === String(item.id))) {
                        const subA = {
                          id: `sub-${item.id}-a`,
                          field_id: item.id,
                          label: 'A',
                          organization_id: item.organization_id || MOCK_ORG_ID,
                        };
                        const subB = {
                          id: `sub-${item.id}-b`,
                          field_id: item.id,
                          label: 'B',
                          organization_id: item.organization_id || MOCK_ORG_ID,
                        };
                        db.field_subunits.push(subA, subB);
                        triggerRealtimeEvent('field_subunits', 'INSERT', { new: subA, old: null });
                        triggerRealtimeEvent('field_subunits', 'INSERT', { new: subB, old: null });
                      }
                    } else {
                      dropMockFieldSubunits(db, item.id);
                    }
                  }
                  return updatedItem;
                }
                return item;
              });
              saveDB(db);
            }
            const res = { data: updatedItem, error: null };
            const chainable = {
              select: () => chainable,
              single: () => Promise.resolve({ data: updatedItem, error: null }),
              maybeSingle: () => Promise.resolve({ data: updatedItem, error: null }),
              then: (onFulfilled, onRejected) => Promise.resolve(res).then(onFulfilled, onRejected),
            };
            return chainable;
          },
        };
      },
      delete: () => {
        // **Only `.eq()` exists here, and that is deliberate rather than
        // silent.** Any other PostgREST filter (`.neq`, `.in`, `.match`,
        // `.like`, ...) is absent from this object, so chaining one throws
        // `... is not a function` naming the method -- a loud failure, which
        // is what we want until a caller needs it. The one genuinely silent
        // shape was `await from(t).delete()` with NO filter: the builder is
        // not a promise, so awaiting it resolved to the builder itself and
        // deleted nothing without an error. `then` below turns that into a
        // named error instead.
        return {
          eq: (col, val) => {
            const db = getDB();
            if (db[table]) {
              const doomed = db[table].filter((item) => String(item[col]) === String(val));
              const deleteRefused = scheduleWriteRefusal(db, table, doomed);
              if (deleteRefused) return Promise.resolve(deleteRefused);
              // The Published guard (migration 20261119010000): a Published row is not deleted.
              const publishedDeleteRefused = publishedWriteRefusal(
                table,
                doomed.map((item) => ({ before: item, after: null })),
                db
              );
              if (publishedDeleteRefused) return Promise.resolve(publishedDeleteRefused);
              // A hard delete with no tombstone resurrects: `getDB()` rebuilds
              // from `initialMockData` and `mergeSource` only adds or updates.
              // The RPCs tombstone; this generic path did not, so a direct
              // delete of a SEEDED row came straight back on the next read.
              markMockDeleted(
                db,
                table,
                doomed.map((item) => tombstoneKey(table, item))
              );
              db[table] = db[table].filter((item) => String(item[col]) !== String(val));
              saveDB(db);
            }
            return Promise.resolve({ data: [], error: null });
          },
          then: (onFulfilled, onRejected) =>
            Promise.resolve({
              data: null,
              error: {
                message: `[Mock Supabase] delete() on '${table}' was awaited with no filter; only .eq(column, value) is implemented`,
              },
            }).then(onFulfilled, onRejected),
        };
      },
    };
  },
  channel: (name) => {
    const table = name.split(':')[0];
    return {
      on: (type, config, callback) => {
        realtimeCallbacks.push({
          table: config.table || table,
          event: config.event || '*',
          callback,
        });
        return {
          subscribe: () => ({
            unsubscribe: () => {
              const idx = realtimeCallbacks.findIndex((cb) => cb.callback === callback);
              if (idx >= 0) realtimeCallbacks.splice(idx, 1);
            },
          }),
        };
      },
      send: ({ type, event, payload }) => {
        realtimeCallbacks.forEach((cb) => {
          // If the listener is for this channel name (or table) and event type
          if (cb.table === name || cb.table === table) {
            cb.callback({ event, payload, type });
          }
        });
        return Promise.resolve('ok');
      },
      subscribe: (statusCallback) => {
        if (statusCallback) setTimeout(() => statusCallback('SUBSCRIBED'), 0);
        return {
          unsubscribe: () => {
            // Cleanup if needed
          },
        };
      },
    };
  },
  removeChannel: (channel) => {
    if (channel && channel.unsubscribe) channel.unsubscribe();
  },
  rpc: async (name, params) => {
    const db = getDB();
    const storedSession =
      typeof window !== 'undefined' ? sessionStorage.getItem('__MOCK_SESSION__') : null;
    const currentUserId = storedSession
      ? JSON.parse(storedSession)?.user?.id || 'mock-admin-id'
      : 'mock-admin-id';
    const isOrgAdmin = (organizationId) => {
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(organizationId) &&
          String(item.profile_id) === String(currentUserId)
      );
      return ADMIN_ROLES.includes(String(member?.role || ''));
    };

    if (name === 'get_season_availability_exclusions') {
      const org = params.p_organization_id;
      const season = params.p_season_settings_id;
      if (
        !mockSessionUserId() ||
        !(db.organization_members ?? []).some(
          (m) => m.organization_id === org && m.profile_id === currentUserId
        )
      ) {
        return {
          data: null,
          error: { code: '42501', message: 'Organization membership required' },
        };
      }
      if (!(db.season_settings ?? []).some((s) => s.id === season && s.organization_id === org)) {
        return {
          data: null,
          error: { code: '22023', message: 'Choose a season in this organization' },
        };
      }
      const calendars = new Map(
        (db.season_settings ?? []).filter((s) => s.organization_id === org).map((s) => [s.id, s])
      );
      const scopes = new Map(
        (db.availability_scopes ?? [])
          .filter((s) => s.organization_id === org)
          .map((s) => [s.id, s])
      );
      const target = calendars.get(season);
      const mayUse = (r) => {
        if (!r.availability_scope_id) return true;
        const scope = scopes.get(r.availability_scope_id);
        if (!scope) return false;
        if (scope.origin_season_id === season) return true;
        const origin = calendars.get(scope.origin_season_id);
        const first = r.slot_date ?? r.valid_from ?? r.blackout_from;
        const last = r.slot_date ?? r.valid_until ?? r.blackout_until;
        const civil = !r.blackout_from || r.start_minutes != null;
        if (
          r.division_id ||
          !origin?.season_start ||
          !origin.season_end ||
          !origin.timezone ||
          !target.season_start ||
          !target.season_end ||
          !target.timezone ||
          (civil && origin.timezone !== target.timezone) ||
          (first && first > target.season_end) ||
          (last && last < target.season_start)
        )
          return false;
        return (
          scope.mode === 'organization' ||
          (scope.mode === 'selected' &&
            (db.availability_scope_seasons ?? []).some(
              (m) => m.scope_id === scope.id && m.organization_id === org && m.season_id === season
            ))
        );
      };
      const ids = (rows) =>
        (rows ?? [])
          .filter((r) => r.organization_id === org && !mayUse(r))
          .map((r) => r.id)
          .sort();
      return {
        data: {
          gameSlots: ids(db.game_slots),
          practiceSlots: ids(db.practice_slots),
          blackouts: ids(db.field_blackouts),
        },
        error: null,
      };
    }

    // The four RPCs that used to fall through to the silent catch-all below.
    // Outside the DEV/mock guard on purpose: the catch-all now refuses, and it
    // runs in every mock session -- including a production build that fell
    // back to the mock for missing credentials, where the guard is false. Kept
    // behind the guard, these four would have gone from a silent success to
    // PGRST202 there. The module ships with `unmockedRpcError` regardless.
    const adminWrite = handleAdminWriteRpc(db, name, params, {
      currentUserId,
      sessionUserId: storedSession ? currentUserId : null,
      isOrgAdmin,
    });
    if (adminWrite) {
      if (!adminWrite.error) saveDB(db);
      return adminWrite;
    }

    if (MOCK_CAPABLE_BUILD) {
      const history = handleMockLeagueHistory(db, name, params || {}, {
        currentUserId: storedSession ? currentUserId : null,
        isOrgAdmin,
        checkSeason: (table, rows) => scheduleWriteRefusal(db, table, rows),
        markDeleted: markMockDeleted,
      });
      if (history) {
        if (!history.error && name === 'apply_league_record_restore') saveDB(db, true);
        return history;
      }
      // Programs (migration 20261101020000): the four writers, refusals included.
      const programs = handleProgramRpc(db, name, params, {
        currentUserId,
        isOrgAdmin,
        markDeleted: markMockDeleted,
      });
      if (programs) {
        if (!programs.error) saveDB(db);
        return programs;
      }
      // Seasons rolled over (migration 20261111010000): the four season writers, refusals included.
      const seasons = handleSeasonRpc(db, name, params, { currentUserId, isOrgAdmin });
      if (seasons) {
        if (!seasons.error) saveDB(db);
        return seasons;
      }
      // The settings cascade (migration 20261124010000): the scoped setter and the division practice setter.
      const scoped = handleScopedSettingRpc(db, name, params, { currentUserId, isOrgAdmin });
      if (scoped) {
        if (!scoped.error) saveDB(db);
        return scoped;
      }
      // Field and venue permits (migration 20261102010000): the five RPCs, refusals included.
      const permits = handleFacilityPermitRpc(db, name, params, {
        currentUserId,
        isOrgAdmin,
        markDeleted: markMockDeleted,
      });
      if (permits) {
        if (!permits.error) saveDB(db);
        return permits;
      }
      // Coach practice preferences (migration 20260927000000): the three RPCs,
      // refusals included. Behind the DEV/mock guard like the other late arms,
      // so a production build eliminates the call and the module with it.
      const handled = handleCoachPreferenceRpc(db, name, params, { currentUserId });
      if (handled) {
        if (!handled.error) saveDB(db);
        return handled;
      }
      // Portable-lighting overrides (migration 20261003000000): the four RPCs,
      // refusals included (self-decide, overlap, coach scoping).
      const lighting = handleLightingOverrideRpc(db, name, params, { currentUserId });
      if (lighting) {
        if (!lighting.error) saveDB(db);
        return lighting;
      }
      // Server-side reads (migration 20261021010000, without the guardian
      // since 20261024010000 and the contact surfaces since 20261025010000):
      // the roster and staff reads, admin-only, refusals included.
      const reads = handleServerSideReadRpc(db, name, params, {
        currentUserId: storedSession ? currentUserId : null,
      });
      if (reads) {
        if (!reads.error) saveDB(db);
        return reads;
      }
      // The TIME TBD list (migration 20261108020000): the admin read, refusals included.
      const tbd = handleScheduleTbdRpc(db, name, params, { isOrgAdmin });
      if (tbd) return tbd;
      // The Published switch and its audit log (migration 20261119010000), refusals included.
      const publishedSwitch = handleGamePublishedRpc(db, name, params, {
        currentUserId: storedSession ? currentUserId : null,
        isOrgAdmin,
      });
      if (publishedSwitch) {
        if (!publishedSwitch.error) saveDB(db);
        return publishedSwitch;
      }
      // The game save (migration 20261120010000): a game named by its id is updated in place; refusals included.
      if (name === 'persist_game_schedule') {
        const savedGames = mockPersistGameSchedule(db, params?.run_data, params?.assignments, {
          currentUserId: storedSession ? currentUserId : null,
          isOrgAdmin,
        });
        if (!savedGames.error) saveDB(db);
        return savedGames;
      }
      // The evaluations import's finalizer (migration 20261113010000), dry run and refusals included.
      const evaluation = handleEvaluationImportRpc(db, name, params, { isOrgAdmin, currentUserId });
      if (evaluation) {
        if (!evaluation.error && evaluation.data?.dry_run !== true) saveDB(db);
        return evaluation;
      }
      // The games import: map, preview and apply, roll back, and the slot a game is placed in (migration
      // 20261121010000), refusals included.
      const gameImport = handleGameImportRpc(db, name, params, {
        isOrgAdmin,
        currentUserId: storedSession ? currentUserId : null,
      });
      if (gameImport) {
        if (!gameImport.error && gameImport.data?.dry_run !== true) saveDB(db);
        return gameImport;
      }
      // The practice schedule import: map, preview and apply, roll back (migration 20261123010000), refusals included.
      const practiceImport = handlePracticeImportRpc(db, name, params, {
        isOrgAdmin,
        currentUserId: storedSession ? currentUserId : null,
      });
      if (practiceImport) {
        if (!practiceImport.error && practiceImport.data?.dry_run !== true) saveDB(db);
        return practiceImport;
      }
      // Heat forecast settings (migration 20261006000000), refusals included.
      const heat = handleHeatSettingsRpc(db, name, params, { currentUserId });
      if (heat) {
        if (!heat.error) saveDB(db);
        return heat;
      }
      // 8.6 3b PR 11c: the writer fingerprint and the enact wrapper RPC
      // (migrations 20260929000000, 20261004000000); `mockPracticeEnact.js`
      // lists what is mirrored and what is not.
      const enacted = handlePracticeEnactRpc(db, name, params, {
        currentUserId,
        isOrgAdmin,
        newId: () => globalThis.crypto.randomUUID(),
      });
      if (enacted) {
        if (!enacted.error) saveDB(db);
        return enacted;
      }
    }

    if (name === 'admin_set_season_timezone') {
      // Mirrors `admin_set_season_timezone` in
      // `20260913000000_season_timezone_writer.sql`, as amended by
      // `20260917000000_season_timezone_actor_context.sql`. The Settings
      // control used to write only localStorage, so `season_settings.timezone`
      // had no writer anywhere and every season read as having no clock
      // (GAP-30).
      //
      // **Including the refusals, not just the happy path** (LESSONS_LEARNED
      // #13). The first version of this mock accepted a non-object
      // `p_actor_context` and wrote any truthy `target_user_id` verbatim,
      // while the RPC raises 22023 for both -- so a test asserting the refusal
      // would have passed here and failed against Postgres, which is the one
      // thing a mock must never do.
      const { p_organization_id, p_season_settings_id, p_timezone, p_actor_context } = params || {};
      if (!p_organization_id) {
        return { data: null, error: { message: 'p_organization_id is required' } };
      }
      if (!p_season_settings_id) {
        return { data: null, error: { message: 'p_season_settings_id is required' } };
      }
      const zone = typeof p_timezone === 'string' ? p_timezone.trim() : '';
      if (!zone) {
        return { data: null, error: { message: 'p_timezone is required' } };
      }
      // The real function validates against `pg_timezone_names`; `Intl` is the
      // closest thing the browser has, and refusing a typo here rather than
      // storing it is the same "refuse, do not guess" rule.
      try {
        new Intl.DateTimeFormat('en-US', { timeZone: zone });
      } catch {
        return { data: null, error: { message: `Unknown IANA timezone: ${zone}` } };
      }
      if (!isOrgAdmin(p_organization_id)) {
        return {
          data: null,
          error: {
            message: `Access denied: caller is not an admin of organization ${p_organization_id}`,
          },
        };
      }
      const season = (db.season_settings || []).find(
        (row) => String(row.id) === String(p_season_settings_id)
      );
      if (!season) {
        return {
          data: null,
          error: { message: `Season settings not found in organization ${p_organization_id}` },
        };
      }
      if (String(season.organization_id) !== String(p_organization_id)) {
        return {
          data: null,
          error: { message: `Season settings do not belong to organization ${p_organization_id}` },
        };
      }
      // Mirrors 20260917000000: ONE audit row, carrying both the value half
      // and -- when the caller is viewing as another profile -- the
      // impersonation half. `impersonated_by` and `admin_email` are derived
      // here as they are in the RPC, never taken from the caller.
      const context = p_actor_context ?? {};
      if (typeof context !== 'object' || Array.isArray(context)) {
        return { data: null, error: { message: 'p_actor_context must be a JSON object' } };
      }
      const target = String(context.target_user_id ?? '').trim();
      // The RPC casts to uuid and raises 22023 on failure rather than dropping
      // the key: an impersonated change recorded without its target reads as a
      // direct one.
      if (target && !UUID_PATTERN.test(target)) {
        return {
          data: null,
          error: { message: `p_actor_context.target_user_id is not a uuid: ${target}` },
        };
      }
      const actorEmail = (db.profiles || []).find(
        (row) => String(row.id) === String(currentUserId)
      )?.email;
      // `jsonb_strip_nulls` in the RPC OMITS a key it has no value for. An
      // `undefined` property is not the same thing -- it survives in memory
      // and vanishes across the sessionStorage round-trip, so `'admin_email'
      // in metadata` would depend on when you asked.
      const actor = target
        ? {
            target_user_id: target,
            impersonated_by: currentUserId,
            ...(actorEmail ? { admin_email: actorEmail } : {}),
          }
        : {};
      const previous = season.timezone ?? null;
      season.timezone = zone;
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: p_organization_id,
        action: 'settings.timezone_updated',
        user_id: currentUserId,
        metadata: { timezone: zone, previous_timezone: previous, ...actor },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return {
        data: {
          season_settings_id: p_season_settings_id,
          timezone: zone,
          previous_timezone: previous,
          changed: previous !== zone,
        },
        error: null,
      };
    }

    // The demo's twin (D4): start_demo_session. The mock never expires it by itself; the client's
    // own timer does, as the real one must (the row is invisible to its visitor after expiry).
    const demoResult = handleDemoRpc(db, name, {
      session: storedSession ? JSON.parse(storedSession) : null,
      mockId,
      lifespanMs:
        typeof window !== 'undefined'
          ? Number(sessionStorage.getItem('__MOCK_DEMO_MS__')) || undefined
          : undefined,
      failure: typeof window !== 'undefined' ? sessionStorage.getItem('__MOCK_DEMO_FAIL__') : null,
      playerCount:
        typeof window !== 'undefined'
          ? Number(sessionStorage.getItem('__MOCK_DEMO_PLAYERS__')) || undefined
          : undefined,
      params,
    });
    if (demoResult) {
      if (!demoResult.error) saveDB(db);
      return demoResult;
    }

    if (name === 'initialize_new_tenant') {
      const { p_name, p_slug, p_timezone, p_season_year } = params || {};
      const storedSession =
        typeof window !== 'undefined' ? sessionStorage.getItem('__MOCK_SESSION__') : null;
      const userId = storedSession ? JSON.parse(storedSession)?.user?.id : 'mock-admin-id';

      if (!userId) {
        return { data: null, error: { message: 'User authentication is required' } };
      }
      if (!p_name || typeof p_name !== 'string' || !p_name.trim()) {
        return { data: null, error: { message: 'Organization name is required' } };
      }
      if (
        !p_slug ||
        typeof p_slug !== 'string' ||
        !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(p_slug.trim())
      ) {
        return { data: null, error: { message: 'Organization slug format is invalid' } };
      }
      if (!p_timezone || typeof p_timezone !== 'string' || !p_timezone.trim()) {
        return { data: null, error: { message: 'Organization timezone is required' } };
      }
      if (!Number.isInteger(p_season_year) || p_season_year < 2000 || p_season_year > 3000) {
        return { data: null, error: { message: 'Season year must be between 2000 and 3000' } };
      }

      const normalizedSlug = p_slug.trim();
      const existing = (db.organizations || []).some(
        (org) => String(org.slug || '').toLowerCase() === normalizedSlug.toLowerCase()
      );
      if (existing) {
        return { data: null, error: { message: 'duplicate key value' } };
      }

      const orgId = mockId();
      const seasonId = mockId();
      db.organizations = db.organizations || [];
      db.organization_members = db.organization_members || [];
      db.season_settings = db.season_settings || [];
      db.audit_log = db.audit_log || [];

      db.organizations.push({
        id: orgId,
        name: p_name.trim(),
        slug: normalizedSlug,
        contact_info: { timezone: p_timezone.trim() },
      });
      db.organization_members.push({ organization_id: orgId, profile_id: userId, role: 'admin' });
      db.season_settings.push({
        id: seasonId,
        organization_id: orgId,
        name: `${p_season_year} Season`,
        status: 'active',
        season_year: p_season_year,
        season_label: `${p_season_year} Season`,
        // The season's clock. Mirrors `initialize_new_tenant` in
        // `20260913000000_season_timezone_writer.sql`: a season created without
        // one has no clock to place a slot on and the game scheduler refuses
        // (GAP-30). The mock drifting from the real schema here is exactly
        // LESSONS_LEARNED #13.
        timezone: p_timezone.trim(),
        created_at: new Date().toISOString(),
      });
      db.audit_log.push({
        id: mockId(),
        organization_id: orgId,
        action: 'settings.updated',
        user_id: userId,
        metadata: { action: 'initialization', creator: userId },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: orgId, error: null };
    }

    if (name === 'get_organization_members') {
      const { p_organization_id } = params || {};
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const caller = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      // Admins and staff only (20261025010000): the list carries every
      // member's sign-in email.
      if (!caller || !ADMIN_ROLES.includes(String(caller.role || ''))) {
        return {
          data: null,
          error: { message: 'Access denied: admin required', code: '42501' },
        };
      }
      const rows = (db.organization_members || [])
        .filter((item) => String(item.organization_id) === String(p_organization_id))
        .map((item) => {
          const profile = (db.profiles || []).find((p) => String(p.id) === String(item.profile_id));
          return {
            profile_id: item.profile_id,
            role: item.role,
            created_at: item.created_at || new Date().toISOString(),
            email: profile?.email ?? null,
            full_name: profile?.full_name ?? null,
            first_name: profile?.first_name ?? null,
            last_name: profile?.last_name ?? null,
          };
        });
      return { data: rows, error: null };
    }

    if (name === 'revoke_org_invite') {
      const { p_invite_id: inviteId, p_organization_id: orgId } = params || {};
      const invite = db.organization_invites?.find(({ id }) => id === inviteId);

      if (!invite || invite.organization_id !== orgId || invite.used_at) {
        return { data: null, error: { message: 'Invite cannot be revoked' } };
      }

      db.organization_invites = db.organization_invites.filter(({ id }) => id !== inviteId);
      // Without the tombstone a revoked invite comes back on the next
      // `getDB()` -- an invitation an admin revoked becomes usable again.
      markMockDeleted(db, 'organization_invites', [tombstoneKey('organization_invites', invite)]);
      saveDB(db);

      return { data: inviteId, error: null };
    }

    if (MOCK_CAPABLE_BUILD && name === 'admin_upsert_organization_schema') {
      const p = params || {};
      const entityType = String(p.p_entity_type || '')
        .trim()
        .toLowerCase();
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p.p_organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );

      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Admin role is required' } };
      }
      if (!SCHEMA_ENTITIES.has(entityType)) {
        return { data: null, error: { message: `Invalid schema entity type: ${p.p_entity_type}` } };
      }
      if (
        !p.p_schema_definition ||
        Array.isArray(p.p_schema_definition) ||
        typeof p.p_schema_definition !== 'object'
      ) {
        return { data: null, error: { message: 'Schema definition must be a JSON object' } };
      }

      const normalized = {};
      for (const [fieldName, rawType] of Object.entries(p.p_schema_definition)) {
        if (!String(fieldName).trim()) {
          return { data: null, error: { message: 'Schema field names must not be blank' } };
        }
        if (RESERVED_KEYS.has(fieldName)) {
          return { data: null, error: { message: `Schema field ${fieldName} is reserved` } };
        }
        if (typeof rawType !== 'string') {
          return { data: null, error: { message: `Schema field ${fieldName} must map to text` } };
        }
        const fieldType = rawType.trim().toLowerCase();
        if (!SCHEMA_VALUE_TYPES.has(fieldType)) {
          return {
            data: null,
            error: { message: `Schema field ${fieldName} has unsupported type ${fieldType}` },
          };
        }
        normalized[fieldName] = fieldType;
      }

      const rows = db.organization_schemas || (db.organization_schemas = []);
      let row = rows.find(
        (item) =>
          String(item.organization_id) === String(p.p_organization_id) &&
          String(item.entity_type) === entityType
      );
      let changed = true;

      if (!row) {
        row = {
          id: mockId(),
          organization_id: p.p_organization_id,
          entity_type: entityType,
        };
        rows.push(row);
      } else {
        changed = stableSchemaKey(row.schema_definition) !== stableSchemaKey(normalized);
      }
      row.schema_definition = normalized;

      if (changed) {
        db.audit_log = db.audit_log || [];
        db.audit_log.push({
          id: mockId(),
          organization_id: p.p_organization_id,
          user_id: session?.user?.id,
          action: 'settings.updated',
          resource_type: 'organization_schema',
          resource_id: row.id,
          metadata: {
            setting: 'organization_schema',
            entity_type: entityType,
            current: normalized,
          },
          created_at: new Date().toISOString(),
        });
      }
      saveDB(db);

      return { data: { ...row, changed }, error: null };
    }

    if (MOCK_CAPABLE_BUILD && name === 'desktop_publication_comparison_ids') {
      const org = params?.p_organization_id;
      const member = db.organization_members.some(
        (row) => row.organization_id === org && row.profile_id === currentUserId
      );
      if (!storedSession || !member)
        return {
          data: null,
          error: { code: '42501', message: 'Organization membership required' },
        };
      const exists = db.publication_baselines?.some(
        (row) => row.organization_id === org && row.id === params.p_baseline_id
      );
      if (!exists) return { data: null, error: { code: 'P0002', message: 'Unknown publication' } };
      // Mock publications originate on this deployment. An ordinary publication has no translated IDs.
      return { data: { teamIds: {}, fieldIds: {} }, error: null };
    }

    if (MOCK_CAPABLE_BUILD && name === 'admin_publish_schedule_baseline') {
      // Mirrors `admin_publish_schedule_baseline` in
      // `20260920000000_publication_baselines.sql` -- **including the
      // refusals**, not just the happy path (LESSONS_LEARNED #13). A mock
      // looser than the database lets a defect the database would refuse pass
      // every test, and this RPC's whole job is refusing documents.
      //
      // **Behind the same DEV/mock guard the facility RPCs use, and that is a
      // measured decision rather than a copied idiom.** This client is a
      // static import of `supabaseClient.js`, so everything in it ships in the
      // main entry chunk -- which `config/bundle-budget.json`'s own rationale
      // names as the reason that chunk is as large as it is. Measured: the arm
      // adds 1.18 KB gzipped to `assets/index-*.js`, taking it from 135.77 KB
      // to 136.95 KB against a 136.72 KB cap, so ungated it fails
      // `npm run check:bundle`. The guard folds to `false` in a production
      // build and the branch is eliminated; under Vitest and `vite dev` it is
      // live, which is everywhere the mock is actually used. The budget doc is
      // explicit that the default response is to fix the cause rather than
      // loosen the cap.
      const { p_organization_id: orgId, p_document: document } = params || {};
      if (!orgId) {
        return { data: null, error: { code: '22023', message: 'p_organization_id is required' } };
      }
      if (!isOrgAdmin(orgId)) {
        return {
          data: null,
          error: {
            code: '42501',
            message: `Access denied: caller is not an admin of organization ${orgId}`,
          },
        };
      }
      if (!(db.organizations || []).some((org) => String(org.id) === String(orgId))) {
        return { data: null, error: { code: 'P0002', message: `Organization ${orgId} not found` } };
      }

      // `publication_baseline_document_problem()`, in the mock's own words.
      // The literals are this arm's statement of the contract and are compared
      // with the SQL's by `tests/publicationBaselineStore.test.js`, never with
      // each other.
      const problem = (() => {
        if (!document || typeof document !== 'object' || Array.isArray(document)) {
          return 'document must be a JSON object';
        }
        const declared = [
          'version',
          'snapshotId',
          'label',
          'channel',
          'publishedAt',
          'publishedBy',
          'notes',
          'columns',
          'rows',
          'digest',
        ];
        const keys = Object.keys(document).sort();
        if (keys.join(',') !== [...declared].sort().join(',')) {
          return `document keys are ${keys.join(',')}; PublicationSnapshotDocumentSchema is strict and declares ${[...declared].sort().join(',')}`;
        }
        if (document.version !== 1) {
          return `document version is ${document.version}; this store reads version 1`;
        }
        for (const field of ['snapshotId', 'label', 'channel', 'publishedBy', 'digest']) {
          if (typeof document[field] !== 'string' || document[field].trim().length === 0) {
            return `${field} must be a non-empty string`;
          }
        }
        if (!/^[0-9a-f]{16}$/.test(document.digest)) {
          return `digest "${document.digest}" is not 16 lowercase hex characters from publicationDigest()`;
        }
        if (
          typeof document.publishedAt !== 'string' ||
          !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$/.test(document.publishedAt)
        ) {
          return `publishedAt "${document.publishedAt}" is not a naive YYYY-MM-DDTHH:MM:SS stamp`;
        }
        if (
          document.notes !== null &&
          (typeof document.notes !== 'string' || document.notes.trim().length === 0)
        ) {
          return 'notes must be null or a non-empty string';
        }
        if (!Array.isArray(document.columns) || document.columns.length === 0) {
          return 'columns must be a non-empty array';
        }
        if (document.columns.some((c) => typeof c !== 'string' || c.trim().length === 0)) {
          return 'every column must be a non-empty string';
        }
        if (new Set(document.columns).size !== document.columns.length) {
          return 'columns carries a duplicate; a row cannot hold one column twice';
        }
        if (!Array.isArray(document.rows) || document.rows.length === 0) {
          return 'rows must be a non-empty array; a snapshot of zero rows is not a publication';
        }
        const wanted = [...document.columns].sort().join(',');
        for (let index = 0; index < document.rows.length; index += 1) {
          const row = document.rows[index];
          if (!row || typeof row !== 'object' || Array.isArray(row)) {
            return `row ${index} is not an object`;
          }
          if (Object.keys(row).sort().join(',') !== wanted) {
            return `row ${index} carries keys ${Object.keys(row).sort().join(',')}; the document declares columns ${wanted}`;
          }
          if (Object.values(row).some((cell) => typeof cell !== 'string')) {
            return `row ${index} carries a non-string cell; export cells are text`;
          }
        }
        return null;
      })();
      if (problem !== null) {
        return {
          data: null,
          error: {
            code: '22023',
            message: `publication baseline document is not valid: ${problem}`,
          },
        };
      }

      db.publication_baselines = db.publication_baselines || [];
      const mine = db.publication_baselines.filter(
        (row) => String(row.organization_id) === String(orgId)
      );
      // `publication_baselines_snapshot_unique`.
      if (mine.some((row) => String(row.snapshot_id) === String(document.snapshotId))) {
        return {
          data: null,
          error: {
            code: '23505',
            message:
              'duplicate key value violates unique constraint "publication_baselines_snapshot_unique"',
          },
        };
      }
      const baselineVersion = mine.reduce((max, row) => Math.max(max, row.baseline_version), 0) + 1;
      const baseline = {
        id: mockId(),
        organization_id: orgId,
        baseline_version: baselineVersion,
        document_version: document.version,
        snapshot_id: document.snapshotId,
        label: document.label,
        channel: document.channel,
        published_at: document.publishedAt,
        published_by: document.publishedBy,
        notes: document.notes,
        export_columns: document.columns,
        export_rows: document.rows,
        row_count: document.rows.length,
        digest: document.digest,
        recorded_at: new Date().toISOString(),
        recorded_by: currentUserId,
      };

      // Before/after phases, matching the RPC, and the before row carries no
      // payload for the same reason the SQL's does not: a megabyte of
      // duplicated schedule per publication.
      const auditBaseline = (phase, resourceId, metadata) => {
        db.audit_log = db.audit_log || [];
        db.audit_log.push({
          id: mockId(),
          organization_id: orgId,
          user_id: currentUserId,
          action: 'publication.baseline_recorded',
          resource_type: 'publication_baseline',
          resource_id: resourceId,
          metadata: { operation: 'admin_publish_schedule_baseline', phase, ...metadata },
          created_at: new Date().toISOString(),
        });
      };
      auditBaseline('before', null, {
        requested: {
          snapshot_id: baseline.snapshot_id,
          label: baseline.label,
          channel: baseline.channel,
          published_at: baseline.published_at,
          published_by: baseline.published_by,
          row_count: baseline.row_count,
          digest: baseline.digest,
          baseline_version: baselineVersion,
        },
      });
      db.publication_baselines.push(baseline);
      auditBaseline('after', baseline.id, {
        after: {
          id: baseline.id,
          baseline_version: baseline.baseline_version,
          document_version: baseline.document_version,
          snapshot_id: baseline.snapshot_id,
          label: baseline.label,
          channel: baseline.channel,
          published_at: baseline.published_at,
          published_by: baseline.published_by,
          row_count: baseline.row_count,
          digest: baseline.digest,
          recorded_at: baseline.recorded_at,
        },
      });
      saveDB(db);

      // The row WITHOUT its payload, exactly as the RPC returns it. A mock
      // that handed the rows back would let a caller read them from the write
      // result and never exercise the read path.
      return {
        data: {
          id: baseline.id,
          organization_id: baseline.organization_id,
          baseline_version: baseline.baseline_version,
          document_version: baseline.document_version,
          snapshot_id: baseline.snapshot_id,
          label: baseline.label,
          channel: baseline.channel,
          published_at: baseline.published_at,
          published_by: baseline.published_by,
          notes: baseline.notes,
          row_count: baseline.row_count,
          digest: baseline.digest,
          recorded_at: baseline.recorded_at,
        },
        error: null,
      };
    }

    // **admin_set_location_coordinates (20260930000000), mirrored.** Its own
    // arm because it takes no p_organization_id: the organisation is the
    // location's, read from the row, exactly as the real RPC reads it. The
    // refusals keep the real codes and order: 23502, P0002, 42501, then the
    // half pair and the range (22023, judged before rounding), then the
    // 2-decimal round and the location.coordinates_set audit row.
    if (MOCK_CAPABLE_BUILD && name === 'admin_set_location_coordinates') {
      const p = params || {};
      if (!p.p_location_id) {
        return { data: null, error: { code: '23502', message: 'p_location_id is required' } };
      }
      const location = (db.locations || []).find(
        (item) => String(item.id) === String(p.p_location_id)
      );
      if (!location) {
        return {
          data: null,
          error: { code: 'P0002', message: `location ${p.p_location_id} not found` },
        };
      }
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(location.organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { code: '42501', message: 'Admin role is required' } };
      }
      const lat = p.p_latitude ?? null;
      const lng = p.p_longitude ?? null;
      if ((lat === null) !== (lng === null)) {
        return {
          data: null,
          error: {
            code: '22023',
            message: 'latitude and longitude are both given or both NULL (NULL, NULL clears them)',
          },
        };
      }
      const inRange = (value, bound) =>
        typeof value === 'number' && Number.isFinite(value) && value >= -bound && value <= bound;
      if (lat !== null && !(inRange(lat, 90) && inRange(lng, 180))) {
        return {
          data: null,
          error: {
            code: '22023',
            message: 'coordinates out of range: latitude must be -90..90 and longitude -180..180',
          },
        };
      }
      // Postgres round() on numeric: half away from zero, to 2 decimals. The
      // exponent shift through a string keeps 1.005 from becoming 100.4999...
      // Anything under 0.005 rounds to 0, and returning early keeps the shift
      // away from values JavaScript prints in exponent form (1e-7 -> "1e-7e2").
      const round2 = (value) => {
        if (value === null) return null;
        const abs = Math.abs(value);
        if (abs < 0.005) return 0;
        return Math.sign(value) * Number(`${Math.round(Number(`${abs}e2`))}e-2`);
      };
      const before = { latitude: location.latitude ?? null, longitude: location.longitude ?? null };
      const now = new Date().toISOString();
      location.latitude = round2(lat);
      location.longitude = round2(lng);
      location.coordinates_set_at = now;
      location.coordinates_set_by = session?.user?.id ?? null;
      location.updated_at = now;
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: location.organization_id,
        user_id: session?.user?.id,
        action: 'location.coordinates_set',
        resource_type: 'location',
        resource_id: location.id,
        metadata: {
          operation: lat === null ? 'cleared' : 'set',
          before,
          after: { latitude: location.latitude, longitude: location.longitude },
        },
        created_at: now,
      });
      saveDB(db);
      return {
        data: {
          id: location.id,
          organization_id: location.organization_id,
          latitude: location.latitude,
          longitude: location.longitude,
          coordinates_set_at: location.coordinates_set_at,
          coordinates_set_by: location.coordinates_set_by,
        },
        error: null,
      };
    }

    if (
      MOCK_CAPABLE_BUILD &&
      [
        'admin_create_location',
        'admin_create_field',
        'admin_update_field',
        'admin_delete_field',
        'admin_retire_field',
        'admin_unretire_field',
        'admin_create_field_blackout',
        'admin_update_field_blackout',
        'admin_delete_field_blackout',
        'admin_retire_location',
        'admin_unretire_location',
        'admin_retire_field_subunit',
        'admin_unretire_field_subunit',
      ].includes(name)
    ) {
      const p = params || {};
      const orgId = p.p_organization_id;
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(orgId) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Admin role is required' } };
      }

      // **The retirement trigger, mirrored.** Without this an ordinary field
      // edit un-retires ground in the mock while the real database silently
      // refuses -- and PR 3's UI would be built against the fiction.
      const todayIso = () => new Date().toISOString().slice(0, 10);

      // `public.field_is_live_on(p_effective_to)` with the default `p_on`.
      // Inclusive on the end date; NULL means unbounded and therefore live.
      const fieldIsLiveOn = (effectiveTo) =>
        effectiveTo === null || effectiveTo === undefined || String(effectiveTo) >= todayIso();

      // Delegates to the module-scope producer rather than reimplementing it;
      // two copies of a trigger is how one write path came to have it and the
      // others did not.
      const applyRetirementTrigger = applyFieldRetirementTrigger;

      const audit = (resourceType, resourceId, operation, payload) => {
        db.audit_log = db.audit_log || [];
        db.audit_log.push({
          id: mockId(),
          organization_id: orgId,
          user_id: session?.user?.id,
          action: 'settings.updated',
          resource_type: resourceType,
          resource_id: resourceId,
          metadata: { setting: `facility.${resourceType}`, operation, ...payload },
          created_at: new Date().toISOString(),
        });
      };

      if (name === 'admin_create_location') {
        const locationName = String(p.p_name || '').trim();
        if (!locationName) {
          return { data: null, error: { message: 'location name is required' } };
        }
        const location = {
          id: mockId(),
          organization_id: orgId,
          name: locationName,
          address: p.p_address || null,
          lighting_available: Boolean(p.p_lighting_available),
          created_at: new Date().toISOString(),
          updated_at: new Date().toISOString(),
        };
        db.locations = db.locations || [];
        db.locations.push(location);
        audit('location', location.id, 'created', { current: location });
        saveDB(db);
        return { data: location, error: null };
      }

      const location = (db.locations || []).find(
        (item) =>
          String(item.id) === String(p.p_location_id) &&
          String(item.organization_id) === String(orgId)
      );
      // **Only the RPCs that take a location are held to one.** This guard used
      // to be "every name in the block except admin_delete_field", which was
      // correct while the block held four names that all carried a
      // p_location_id. The 8.4 lifecycle RPCs do not: a retirement names a
      // field, and a blackout may be scoped to a field instead. Naming the
      // RPCs that require a location is the reading that stays true as the
      // block grows.
      const REQUIRES_LOCATION = ['admin_create_field', 'admin_update_field'];
      if (REQUIRES_LOCATION.includes(name) && !location) {
        return { data: null, error: { message: 'Location is outside organization' } };
      }

      if (name === 'admin_create_field') {
        const fieldName = String(p.p_name || '').trim();
        if (!fieldName) return { data: null, error: { message: 'field name is required' } };
        const priorityRating = p.p_priority_rating ?? 1;
        if (priorityRating < 1) {
          return { data: null, error: { message: 'priority_rating must be at least 1' } };
        }
        const field = {
          id: mockId(),
          organization_id: orgId,
          location_id: p.p_location_id,
          name: fieldName,
          surface_type: p.p_surface_type || null,
          size: p.p_size || null,
          supports_halves: Boolean(p.p_supports_halves),
          priority_rating: priorityRating,
          active: p.p_active !== false,
          created_at: new Date().toISOString(),
          updated_at: new Date().toISOString(),
        };
        db.fields = db.fields || [];
        db.fields.push(field);
        const subunitsCreated = syncMockFieldSubunits(db, field, field.supports_halves);
        audit('field', field.id, 'created', { current: field, subunits_created: subunitsCreated });
        saveDB(db);
        return { data: field, error: null };
      }

      if (name === 'admin_create_field_blackout') {
        // Mirrors the RPC's scope rule: exactly one of location or field. The
        // mock enforces it because the E2E suite is the only place this path
        // runs, so a mock that accepted both would let a defect the database
        // would refuse pass every test.
        const scopeCount = [p.p_location_id, p.p_field_id].filter(
          (value) => value !== null && value !== undefined
        ).length;
        if (scopeCount !== 1) {
          return {
            data: null,
            error: {
              code: '22023',
              message: 'exactly one of p_location_id and p_field_id must be set',
            },
          };
        }
        if (
          p.p_location_id &&
          !(db.locations || []).some(
            (item) =>
              String(item.id) === String(p.p_location_id) &&
              String(item.organization_id) === String(orgId)
          )
        ) {
          return {
            data: null,
            error: { code: 'P0002', message: 'Location not found in organization' },
          };
        }
        if (
          p.p_field_id &&
          !(db.fields || []).some(
            (item) =>
              String(item.id) === String(p.p_field_id) &&
              String(item.organization_id) === String(orgId)
          )
        ) {
          return {
            data: null,
            error: { code: 'P0002', message: 'Field not found in organization' },
          };
        }
        // **The table's constraints, mirrored -- all of them.** The E2E suite is
        // the only place this path runs, and the mock is the contract PR 3 is
        // written against, so a mock looser than the database is a defect
        // generator for the next PR. The first draft mirrored three CHECKs and
        // missed the reason enum and the NOT NULL dates.
        if (!p.p_blackout_from || !p.p_blackout_until) {
          return {
            data: null,
            error: { code: '22023', message: 'blackout_from and blackout_until are required' },
          };
        }
        const REASONS = ['maintenance', 'weather', 'event', 'permit', 'closed', 'other'];
        if (p.p_reason !== null && p.p_reason !== undefined && !REASONS.includes(p.p_reason)) {
          return {
            data: null,
            error: { code: '23514', message: `reason must be one of ${REASONS.join(', ')}` },
          };
        }
        if (String(p.p_blackout_until) < String(p.p_blackout_from)) {
          return {
            data: null,
            error: { code: '23514', message: 'blackout_until must not precede blackout_from' },
          };
        }
        const timeCount = [p.p_start_minutes, p.p_end_minutes].filter(
          (value) => value !== null && value !== undefined
        ).length;
        if (timeCount === 1) {
          return {
            data: null,
            error: { code: '23514', message: 'start_minutes and end_minutes are both-or-neither' },
          };
        }
        if (
          timeCount === 2 &&
          !(
            p.p_start_minutes >= 0 &&
            p.p_start_minutes <= 1440 &&
            p.p_end_minutes >= 0 &&
            p.p_end_minutes <= 1440 &&
            p.p_end_minutes > p.p_start_minutes
          )
        ) {
          return {
            data: null,
            error: { code: '23514', message: 'blackout times must be within 0..1440 and ordered' },
          };
        }
        const hasTimes =
          p.p_start_minutes !== null &&
          p.p_start_minutes !== undefined &&
          p.p_end_minutes !== null &&
          p.p_end_minutes !== undefined;
        const blackout = {
          id: mockId(),
          organization_id: orgId,
          location_id: p.p_location_id ?? null,
          field_id: p.p_field_id ?? null,
          blackout_from: p.p_blackout_from,
          blackout_until: p.p_blackout_until,
          start_minutes: hasTimes ? p.p_start_minutes : null,
          end_minutes: hasTimes ? p.p_end_minutes : null,
          reason: p.p_reason || 'other',
          note: p.p_note ?? null,
          // The migration's column, which the mock omitted -- a row shape the
          // database produces and the mock did not.
          created_by: session?.user?.id ?? null,
          created_at: new Date().toISOString(),
          updated_at: new Date().toISOString(),
        };
        db.field_blackouts = db.field_blackouts || [];
        // Before/after phases, matching the RPC. The mock recorded a single
        // undifferentiated entry, so nothing exercised the audit shape the
        // migration is explicit about.
        audit('field_blackout', null, 'created', {
          operation: 'admin_create_field_blackout',
          phase: 'before',
          requested: {
            location_id: p.p_location_id ?? null,
            field_id: p.p_field_id ?? null,
            blackout_from: p.p_blackout_from,
            blackout_until: p.p_blackout_until,
          },
        });
        db.field_blackouts.push(blackout);
        audit('field_blackout', blackout.id, 'created', {
          operation: 'admin_create_field_blackout',
          phase: 'after',
          current: blackout,
        });
        saveDB(db);
        return { data: blackout, error: null };
      }

      if (name === 'admin_update_field_blackout') {
        // **The mock's own literals, not the SQL's.** Both arms are compared
        // with `tests/fixtures/fieldLifecycleScenarios.json`, never with each
        // other, so the codes below are this arm's statement of the contract
        // and a divergence has the table to fail against.
        const existing = (db.field_blackouts || []).find(
          (item) =>
            String(item.id) === String(p.p_blackout_id) &&
            String(item.organization_id) === String(orgId)
        );
        if (!existing) {
          // **Frozen and absent are different answers.** Org-scoped first, so
          // another organisation's window is "not found" rather than confirmed
          // to exist -- the same ordering the SQL body uses.
          const imported = (db.field_blackout_windows || []).some(
            (item) =>
              String(item.id) === String(p.p_blackout_id) &&
              String(item.organization_id) === String(orgId)
          );
          if (imported) {
            return {
              data: null,
              error: {
                code: '0A000',
                message:
                  'this window came from a field-availability import and is owned by the frozen field_blackout_windows',
              },
            };
          }
          return {
            data: null,
            error: { code: 'P0002', message: 'Blackout not found in organization' },
          };
        }
        // The table's CHECK constraints, mirrored -- the same set the create
        // arm mirrors, because an edit is judged by exactly the constraints a
        // create is. Scope is absent from both the parameters and the checks:
        // this RPC cannot move a window to other ground.
        //
        // **Its own wording, deliberately unlike the create arm's.** Two arms
        // sharing a message string is not "one contract": it makes every plant
        // aimed at either of them ANCHOR-MISS -- which is exactly what the
        // first version of this arm did to the pre-existing
        // `blackout refusals lose their SQLSTATE` plant. What the two arms must
        // share is the CODE, and that is what the scenario table adjudicates.
        if (!p.p_blackout_from || !p.p_blackout_until) {
          return {
            data: null,
            error: { code: '22023', message: 'an edited window still needs both of its dates' },
          };
        }
        const EDIT_REASONS = ['maintenance', 'weather', 'event', 'permit', 'closed', 'other'];
        if (p.p_reason !== null && p.p_reason !== undefined && !EDIT_REASONS.includes(p.p_reason)) {
          return {
            data: null,
            error: {
              code: '23514',
              message: `an edited reason must be one of ${EDIT_REASONS.join(', ')}`,
            },
          };
        }
        if (String(p.p_blackout_until) < String(p.p_blackout_from)) {
          return {
            data: null,
            error: { code: '23514', message: 'an edit must not put the last day before the first' },
          };
        }
        const editTimes = [p.p_start_minutes, p.p_end_minutes].filter(
          (value) => value !== null && value !== undefined
        ).length;
        if (editTimes === 1) {
          return {
            data: null,
            error: { code: '23514', message: 'an edited window needs both times or neither' },
          };
        }
        if (
          editTimes === 2 &&
          !(
            p.p_start_minutes >= 0 &&
            p.p_start_minutes <= 1440 &&
            p.p_end_minutes >= 0 &&
            p.p_end_minutes <= 1440 &&
            p.p_end_minutes > p.p_start_minutes
          )
        ) {
          return {
            data: null,
            error: { code: '23514', message: 'edited times must be within 0..1440 and ordered' },
          };
        }
        const previous = { ...existing };
        // **In place, so the id survives** -- the whole point of the RPC. This
        // is also why there is no table write to tombstone: nothing is removed.
        // **And NULL means NULL.** Writing `p.p_x ?? existing.x` here would
        // make the mock unable to express "all day" or "no note" while the
        // database can, which is the divergence the scenario table would then
        // be the only thing standing between.
        Object.assign(existing, {
          blackout_from: p.p_blackout_from,
          blackout_until: p.p_blackout_until,
          start_minutes: editTimes === 2 ? p.p_start_minutes : null,
          end_minutes: editTimes === 2 ? p.p_end_minutes : null,
          reason: p.p_reason || 'other',
          // NULL is NULL here too; `?? existing.note` would be the partial
          // update the SQL body's header argues against.
          note: p.p_note ?? null,
          updated_at: new Date().toISOString(),
        });
        // ONE entry carrying both halves, diverging from the create/delete
        // pair for the reason the migration header gives: an update has both.
        audit('field_blackout', existing.id, 'updated', {
          operation: 'admin_update_field_blackout',
          phase: 'update',
          before: previous,
          after: { ...existing },
        });
        saveDB(db);
        return { data: { ...existing }, error: null };
      }

      if (name === 'admin_delete_field_blackout') {
        const existing = (db.field_blackouts || []).find(
          (item) =>
            String(item.id) === String(p.p_blackout_id) &&
            String(item.organization_id) === String(orgId)
        );
        if (!existing) {
          return { data: null, error: { message: 'Blackout not found in organization' } };
        }
        // **Tombstoned, like every other hard delete.** `getDB()` re-merges the
        // seed on each read and only `markMockDeleted` survives it, so a
        // blackout that came from an E2E injection resurrected on the next
        // call. `admin_delete_field` got this fix and its blackout twin did
        // not -- the same sibling gap, one function along.
        markMockDeleted(db, 'field_blackouts', [tombstoneKey('field_blackouts', existing)]);
        db.field_blackouts = (db.field_blackouts || []).filter(
          (item) => String(item.id) !== String(p.p_blackout_id)
        );
        audit('field_blackout', existing.id, 'deleted', {
          operation: 'admin_delete_field_blackout',
          phase: 'before',
          previous: existing,
        });
        audit('field_blackout', existing.id, 'deleted', {
          operation: 'admin_delete_field_blackout',
          phase: 'after',
          deleted: true,
        });
        saveDB(db);
        return { data: { deleted: true, blackout: existing }, error: null };
      }

      // ---------------------------------------------------------------
      // 8.4 gap B: the venue and sub-surface lifecycle arms
      // ---------------------------------------------------------------
      //
      // **These sit ABOVE the `p_field_id` resolution below deliberately.**
      // That block answers "Field not found in organization" for every RPC
      // after it, and neither of these takes a field. Falling through to it
      // would have made a venue retirement fail with the wrong noun and the
      // wrong code -- the mock disagreeing with the database about WHY it
      // refused, which the scenario table pins with `expect.sqlstate`.
      if (name === 'admin_retire_location' || name === 'admin_unretire_location') {
        // **The DATE is refused before the lookup, because that is the order
        // the SQL takes** (20260911000000: the `p_effective_to IS NULL` raise
        // precedes the `SELECT ... FOR UPDATE`). The mock had the lookup
        // first, so a call with an unknown id AND a null date answered P0002
        // here and 22023 in Postgres -- two arms disagreeing on an input the
        // scenario table does not vary in combination. Caught by
        // /code-review at high.
        if (name === 'admin_retire_location' && !p.p_effective_to) {
          return {
            data: null,
            error: {
              code: '22023',
              message:
                'p_effective_to is required; retiring with no end date is a deletion, not a retirement',
            },
          };
        }
        const node = (db.locations || []).find(
          (item) =>
            String(item.id) === String(p.p_location_id) &&
            String(item.organization_id) === String(orgId)
        );
        // Org-scoped lookup, so a stranger's venue is NOT FOUND rather than
        // forbidden-by-another-name -- the same order the SQL takes.
        if (!node) {
          return {
            data: null,
            error: { code: 'P0002', message: 'Location not found in organization' },
          };
        }
        const previous = { ...node };

        if (name === 'admin_unretire_location') {
          // `null` for the date: no date is being applied, so no child can be
          // `already_retired` by this call, and a child with its own window
          // stays retired by that window rather than being claimed as restored.
          const contained = mockEstateContainedNodes(db, orgId, node.id, null);
          audit('location', node.id, 'admin_unretire_location', {
            phase: 'before',
            contained,
            before: previous,
          });
          Object.assign(node, { effective_to: null, updated_at: new Date().toISOString() });
          audit('location', node.id, 'admin_unretire_location', {
            phase: 'after',
            contained,
            after: { ...node },
          });
          saveDB(db);
          return { data: { retired: false, contained, location: node }, error: null };
        }

        const effectiveTo = String(p.p_effective_to);
        // **The venue-scoped question, asked of the SHARED producer.** Not a
        // second enumerator: the scope is a parameter, so a correction to who
        // counts as booked reaches all three depths at once.
        const affected = mockFieldBookings(db, orgId, node.id, effectiveTo, 'location').map(
          ({ cascades: _cascades, ...row }) => row
        );
        const contained = mockEstateContainedNodes(db, orgId, node.id, effectiveTo);
        const containedCount = contained.filter((row) => !row.already_retired).length;

        // `p_confirm` NULL or undefined reads as UNCONFIRMED, matching
        // `NOT COALESCE(p_confirm, false)`.
        //
        // **BOTH halves gate, as of 20260912000000.** The venue arm computes
        // and returns a booking list AND a containment report, and until that
        // migration it refused on the bookings alone -- so a venue with live
        // pitches and nothing booked committed on the first call and the
        // containment report was returned to nobody. `containedCount` counts
        // only the NOT-already-retired nodes, so a venue that holds nothing,
        // and a venue whose children all already end by then, still commit
        // unconfirmed exactly as `admin_delete_field` does with nothing to
        // take.
        //
        // The two reasons stay two: the existing literal keeps meaning
        // "bookings stand after this date", and the new one is reached only
        // when the bookings half is empty.
        if ((affected.length > 0 || containedCount > 0) && p.p_confirm !== true) {
          const reason =
            affected.length > 0
              ? 'bookings_after_effective_to'
              : 'contained_estate_after_effective_to';
          audit('location', node.id, 'admin_retire_location', {
            phase: 'refused',
            reason,
            effective_to: effectiveTo,
            affected_count: affected.length,
            affected: mockFieldBookingsDigest(affected),
            contained_count: containedCount,
            contained,
            before: previous,
          });
          saveDB(db);
          return {
            data: {
              retired: false,
              reason,
              affected_count: affected.length,
              affected,
              contained_count: containedCount,
              contained,
            },
            error: null,
          };
        }

        audit('location', node.id, 'admin_retire_location', {
          phase: 'before',
          effective_to: effectiveTo,
          confirmed: p.p_confirm === true,
          affected_count: affected.length,
          affected: mockFieldBookingsDigest(affected),
          contained_count: containedCount,
          contained,
          before: previous,
        });
        // **Only the venue's own row.** No date is copied down and no child
        // flag is flipped; containment is resolved on read. An implementation
        // that pushed the date onto the children would pass every other
        // assertion in the suite and fail the `expect.childDates` cases in
        // `tests/fieldLifecycleScenarios.test.js`. (This named a file that has
        // never existed -- a guard cited as coverage that was not there.
        // Caught by /code-review at high.)
        Object.assign(node, {
          effective_to: effectiveTo,
          updated_at: new Date().toISOString(),
        });
        audit('location', node.id, 'admin_retire_location', {
          phase: 'after',
          effective_to: effectiveTo,
          confirmed: p.p_confirm === true,
          affected_count: affected.length,
          contained_count: containedCount,
          contained,
          after: { ...node },
        });
        saveDB(db);
        return {
          data: {
            retired: true,
            affected_count: affected.length,
            affected,
            contained_count: containedCount,
            contained,
            location: node,
          },
          error: null,
        };
      }

      if (name === 'admin_retire_field_subunit' || name === 'admin_unretire_field_subunit') {
        // The date before the lookup, as above and for the same reason.
        if (name === 'admin_retire_field_subunit' && !p.p_effective_to) {
          return {
            data: null,
            error: {
              code: '22023',
              message:
                'p_effective_to is required; retiring with no end date is a deletion, not a retirement',
            },
          };
        }
        const node = (db.field_subunits || []).find(
          (item) =>
            String(item.id) === String(p.p_field_subunit_id) &&
            String(item.organization_id) === String(orgId)
        );
        if (!node) {
          return {
            data: null,
            error: { code: 'P0002', message: 'Sub-surface not found in organization' },
          };
        }
        const previous = { ...node };

        if (name === 'admin_unretire_field_subunit') {
          audit('field_subunit', node.id, 'admin_unretire_field_subunit', {
            phase: 'before',
            before: previous,
          });
          Object.assign(node, { effective_to: null, updated_at: new Date().toISOString() });
          audit('field_subunit', node.id, 'admin_unretire_field_subunit', {
            phase: 'after',
            after: { ...node },
          });
          saveDB(db);
          return { data: { retired: false, field_subunit: node }, error: null };
        }

        const effectiveTo = String(p.p_effective_to);
        // **Narrower than the parent pitch.** Only rows that NAME this
        // sub-surface. A game on the full pitch is not a booking on its half,
        // and reporting it as one would refuse a retirement that strands
        // nothing.
        const affected = mockFieldBookings(db, orgId, node.id, effectiveTo, 'subunit').map(
          ({ cascades: _cascades, ...row }) => row
        );

        if (affected.length > 0 && p.p_confirm !== true) {
          audit('field_subunit', node.id, 'admin_retire_field_subunit', {
            phase: 'refused',
            reason: 'bookings_after_effective_to',
            effective_to: effectiveTo,
            affected_count: affected.length,
            affected: mockFieldBookingsDigest(affected),
            before: previous,
          });
          saveDB(db);
          return {
            data: {
              retired: false,
              reason: 'bookings_after_effective_to',
              affected_count: affected.length,
              affected,
            },
            error: null,
          };
        }

        audit('field_subunit', node.id, 'admin_retire_field_subunit', {
          phase: 'before',
          effective_to: effectiveTo,
          confirmed: p.p_confirm === true,
          affected_count: affected.length,
          affected: mockFieldBookingsDigest(affected),
          before: previous,
        });
        Object.assign(node, {
          effective_to: effectiveTo,
          updated_at: new Date().toISOString(),
        });
        audit('field_subunit', node.id, 'admin_retire_field_subunit', {
          phase: 'after',
          effective_to: effectiveTo,
          confirmed: p.p_confirm === true,
          affected_count: affected.length,
          after: { ...node },
        });
        saveDB(db);
        return {
          data: {
            retired: true,
            affected_count: affected.length,
            affected,
            field_subunit: node,
          },
          error: null,
        };
      }

      const field = (db.fields || []).find(
        (item) =>
          String(item.id) === String(p.p_field_id) && String(item.organization_id) === String(orgId)
      );
      if (!field) {
        return {
          data: null,
          error: { code: 'P0002', message: 'Field not found in organization' },
        };
      }

      // The three producers above live at module scope so that
      // `rollback_field_import_job` -- outside this block -- reaches the same
      // answer. These bind the two this block's callers use to its `db` and
      // `orgId`; they are not a second implementation.
      const fieldBookings = (fieldId, after) => mockFieldBookings(db, orgId, fieldId, after);
      const fieldBookingsDigest = mockFieldBookingsDigest;

      if (name === 'admin_retire_field') {
        if (!p.p_effective_to) {
          return { data: null, error: { message: 'p_effective_to is required' } };
        }
        // **The refusal is here, not in the UI.** A slot with no start date
        // cannot be judged against the retirement date, so it counts as
        // affected rather than being dropped -- the same reading the SQL takes.
        // The enumeration itself is the shared one above, so a correction to
        // who counts as booked reaches retire and delete together.
        // The shared enumerator, then the six keys retire's payload carries:
        // `cascades` is the producer's answer to "would a delete destroy this",
        // which a retirement has no use for and whose SQL twin never emits.
        //
        // **`field_id` is dropped here and KEPT by the venue and sub-surface
        // arms, and that asymmetry is the SQL's.** The producer reports the
        // pitch because at venue scope an affected list without it is
        // unattributable. A FIELD-scoped caller already knows the pitch -- it
        // is the argument -- so `admin_retire_field`'s SQL builds its jsonb
        // without the key, and emitting it here would be the mock inventing a
        // seventh key its twin never sends.
        const affected = fieldBookings(p.p_field_id, String(p.p_effective_to)).map(
          ({ cascades: _cascades, field_id: _fieldId, ...row }) => row
        );
        // `p_confirm` NULL or undefined reads as UNCONFIRMED, matching
        // `NOT COALESCE(p_confirm, false)`. The SQL used a bare `NOT p_confirm`
        // until this PR, so `p_confirm => NULL` retired booked ground with
        // nobody confirming while the mock refused it -- the two arms
        // disagreeing on the one input that turns the guard off.
        if (affected.length > 0 && p.p_confirm !== true) {
          audit('field', field.id, 'updated', {
            operation: 'admin_retire_field',
            phase: 'refused',
            affected_count: affected.length,
            affected: fieldBookingsDigest(affected),
            previous: { ...field },
          });
          saveDB(db);
          return {
            data: {
              retired: false,
              reason: 'bookings_after_effective_to',
              affected_count: affected.length,
              affected,
            },
            error: null,
          };
        }
        const previous = { ...field };
        audit('field', field.id, 'updated', {
          operation: 'admin_retire_field',
          phase: 'before',
          effective_to: p.p_effective_to,
          confirmed: Boolean(p.p_confirm),
          affected_count: affected.length,
          affected: fieldBookingsDigest(affected),
          before: previous,
        });
        // **A retirement can only ever REMOVE activity. It never grants it.**
        // `v_before.active AND field_is_live_on(p_effective_to)`, exactly as
        // the SQL writes it. This said `active: true` unconditionally, so
        // retiring an ALREADY-DEACTIVATED field with a future date handed it
        // back to the scheduler -- while `docs/sql/20260906000000_smoke.sql`
        // asserted the opposite in Postgres. The mock was the arm that did not
        // get round 2's fix.
        Object.assign(field, {
          effective_to: p.p_effective_to,
          active: previous.active !== false && fieldIsLiveOn(p.p_effective_to),
          updated_at: new Date().toISOString(),
        });
        applyRetirementTrigger(field);
        audit('field', field.id, 'updated', {
          operation: 'admin_retire_field',
          phase: 'after',
          effective_to: p.p_effective_to,
          confirmed: Boolean(p.p_confirm),
          affected_count: affected.length,
          previous,
          current: field,
        });
        saveDB(db);
        return {
          // **The successful retirement reports what it stranded, too.** Its
          // SQL twin returns `'affected', v_affected` on this path as well as
          // on the refusal, and dropping the key here left a confirmed
          // retirement unable to tell the operator WHICH bookings it just
          // closed over -- the same list, one confirmation later. Found by the
          // mechanism census: every site writing `affected`, not the twin of
          // any one fix.
          data: { retired: true, affected_count: affected.length, affected, field },
          error: null,
        };
      }

      if (name === 'admin_unretire_field') {
        const previous = { ...field };
        audit('field', field.id, 'updated', {
          operation: 'admin_unretire_field',
          phase: 'before',
          before: previous,
        });
        // **Unretiring clears the date and leaves `active` exactly as it was.**
        // `active = v_before.active` in the SQL. This wrote `active: true`, so
        // unretiring an ORDINARILY deactivated field -- one nobody ever retired
        // -- silently reactivated it. Worse than a divergence: the suite
        // asserted `after.active === true` right after an unretire, so a
        // passing test certified the bug rather than catching it.
        Object.assign(field, {
          effective_to: null,
          active: previous.active !== false,
          updated_at: new Date().toISOString(),
        });
        applyRetirementTrigger(field);
        audit('field', field.id, 'updated', {
          operation: 'admin_unretire_field',
          phase: 'after',
          previous,
          current: field,
        });
        saveDB(db);
        return { data: { retired: false, field }, error: null };
      }

      if (name === 'admin_update_field') {
        const fieldName = String(p.p_name || '').trim();
        if (!fieldName) return { data: null, error: { message: 'field name is required' } };
        const priorityRating = p.p_priority_rating ?? 1;
        if (priorityRating < 1) {
          return { data: null, error: { message: 'priority_rating must be at least 1' } };
        }
        const previous = { ...field };
        Object.assign(field, {
          location_id: p.p_location_id,
          name: fieldName,
          surface_type: p.p_surface_type || null,
          size: p.p_size || null,
          supports_halves: Boolean(p.p_supports_halves),
          priority_rating: priorityRating,
          active: p.p_active !== false,
          updated_at: new Date().toISOString(),
        });
        applyRetirementTrigger(field);
        const subunitsCreated = syncMockFieldSubunits(db, field, field.supports_halves);
        audit('field', field.id, 'updated', {
          previous,
          current: field,
          subunits_created: subunitsCreated,
        });
        saveDB(db);
        return { data: field, error: null };
      }

      // **Named, not reached by falling off the end of the block.** This arm
      // used to be the implicit `else`: every RPC name in the list above that
      // no branch had claimed performed a field DELETE. It was correct while
      // the list held four names; PR 2 added four more, and the only reason
      // none of them deleted a field is that each happened to return first. A
      // silent default arm on a destructive operation is not a thing to leave
      // standing, so the name is checked and an unclaimed one is a loud error.
      if (name === 'admin_delete_field') {
        // **What deleting the field does to each row: ONE rule, no kind list.**
        // The SQL is `CASE WHEN b.cascades THEN 'deleted' ELSE 'unassigned' END`
        // -- it asks the producer and never asks which table the row came from.
        // This arm used to re-derive the same answer from two hard-coded kind
        // lists, which is a second answer to the question the migration header
        // argues must have exactly one: the lists and `cascades` could drift,
        // and a sixth kind would land in neither list. `cascades` already
        // encodes the whole schema fact -- slots and `games` are reached only by
        // CASCADE so it is always true for them; the assignment tables reach the
        // field twice, SET NULL on field_id and CASCADE through their slot
        // columns, so it is per row.
        //
        // What remains worth checking is that the producer ANSWERED. A row
        // arriving with `cascades` undefined would read as `unassigned` and tell
        // the operator a booking survives a delete that destroys it, which is
        // the original defect wearing a different hat.
        //
        // No date: a deletion takes everything on the ground. Games and
        // via-slot assignments are delete-only, so retire never sees them.
        const affected = fieldBookings(p.p_field_id, null).map((row) => {
          // `cascades` is stripped on EVERY arm. Leaving it on put a key in the
          // payload that the SQL never emits -- the same leak as retire's, and
          // caught only once something asserted the key set. `field_id` goes
          // the same way and for the same reason: a field-scoped caller was
          // given the pitch and `admin_delete_field`'s SQL does not echo it
          // back.
          const { cascades, field_id: _fieldId, ...rest } = row;
          if (typeof cascades !== 'boolean') {
            throw new Error(
              `the producer returned no cascades for a ${row.kind} row; ` +
                'its deletion consequence is unknown and must not be guessed'
            );
          }
          return { ...rest, disposition: cascades ? 'deleted' : 'unassigned' };
        });
        // 20261102010000: the permits scoped to this field are listed too, as 'unlinked' (the scope
        // goes with the field; the permit, a document that outlives the ground, stays).
        const bookingCount = affected.length;
        affected.push(...permitsUnlinkedBy(db, orgId, p.p_field_id));
        const refusalReason = bookingCount > 0 ? 'bookings_exist' : 'permits_linked';

        // **The refusal, in the same shape admin_retire_field uses**: it
        // RETURNS rather than raising, and it records the decision it refused.
        // A caller that only checks PostgREST's `error` sees this as success,
        // which is why `useFields.deleteField` reads `data.deleted`.
        if (affected.length > 0 && p.p_confirm !== true) {
          audit('field', field.id, 'deleted', {
            operation: 'admin_delete_field',
            phase: 'refused',
            reason: refusalReason,
            affected_count: affected.length,
            affected: fieldBookingsDigest(affected),
            previous: { ...field },
          });
          saveDB(db);
          return {
            data: {
              deleted: false,
              reason: refusalReason,
              affected_count: affected.length,
              affected,
            },
            error: null,
          };
        }

        // **The guard at the cascade** (20261122010000; it was unmirrored for a Published game too). The database
        // deletes the field's slots and, by the cascade, their games, and nulls the field of a game that keeps its
        // slot; the guard trigger refuses either for a held game (Published or scored) of a signed-in caller, and the
        // whole call fails with nothing written. Asked before the first write here, in the guard's own words.
        const guardedByDelete = publishedWriteRefusal(
          'game_assignments',
          (db.game_assignments || [])
            .map((before) => {
              const deleted = affected.some(
                (row) =>
                  row.kind === 'game_assignment' &&
                  row.disposition === 'deleted' &&
                  String(row.id) === String(before.id)
              );
              if (deleted) return { before, after: null };
              return String(before.field_id) === String(p.p_field_id)
                ? { before, after: { ...before, field_id: null } }
                : null;
            })
            .filter(Boolean),
          db
        );
        if (guardedByDelete) return guardedByDelete;

        const previous = { ...field };
        audit('field', field.id, 'deleted', {
          operation: 'admin_delete_field',
          phase: 'before',
          confirmed: Boolean(p.p_confirm),
          affected_count: affected.length,
          affected: fieldBookingsDigest(affected),
          previous,
        });

        // **The schema's own consequences, mirrored.** The mock removed the
        // field and its blackouts and left everything else pointing at it, so
        // a confirmed delete looked harmless here and lost a schedule in
        // Postgres -- the fiction PR 3's UI would have been built against.
        // `field_subunits`, `field_blackouts`, `game_slots` and
        // `practice_slots` are ON DELETE CASCADE; `game_assignments` and
        // `practice_assignments` are ON DELETE SET NULL, so the booking
        // survives with its venue visibly gone.
        //
        // **Every cascade is TOMBSTONED, and that is not tidiness.** `getDB()`
        // re-merges the seed on every read and only `markMockDeleted` survives
        // it, so a delete that merely filtered the array resurrected any
        // SEEDED row on the next call. The previous arm did exactly that: it
        // reported `deleted: true` for a seeded field that was still there
        // afterwards, and nothing noticed because the only test that deleted a
        // field deleted one it had just created.
        const destroy = (table, doomed) => {
          if (doomed.length === 0) return;
          const ids = new Set(doomed.map((item) => String(item.id)));
          markMockDeleted(
            db,
            table,
            doomed.map((item) => tombstoneKey(table, item))
          );
          db[table] = (db[table] || []).filter((item) => !ids.has(String(item.id)));
        };
        const onField = (table) =>
          (db[table] || []).filter((item) => String(item.field_id) === String(p.p_field_id));
        // The rows the RPC just reported as `deleted` are the rows destroyed
        // here -- read out of `affected` rather than recomputed, so the report
        // and the effect cannot disagree.
        //
        // Keyed by KIND, not pooled into one id set: a pooled set is correct
        // only while ids never collide across `game_assignments` and
        // `practice_assignments`, which is an assumption about test fixtures
        // rather than a property of the data.
        const TABLE_FOR_KIND = {
          game_slot: 'game_slots',
          practice_slot: 'practice_slots',
          game_assignment: 'game_assignments',
          practice_assignment: 'practice_assignments',
          availability_profile: 'field_availability_profiles',
        };
        /** @type {Record<string, Set<string>>} */
        const doomedByTable = {};
        for (const row of affected) {
          if (row.disposition !== 'deleted') continue;
          const table = TABLE_FOR_KIND[row.kind];
          if (table === undefined) throw new Error(`no table known for booking kind "${row.kind}"`);
          (doomedByTable[table] ??= new Set()).add(String(row.id));
        }
        const reported = (table) =>
          (db[table] || []).filter((item) => doomedByTable[table]?.has(String(item.id)));

        destroy('field_subunits', onField('field_subunits'));
        destroy('field_blackouts', onField('field_blackouts'));
        // The permit scopes naming the field cascade (the permits themselves stay).
        destroy('facility_permit_scopes', onField('facility_permit_scopes'));
        destroy('game_assignments', reported('game_assignments'));
        destroy('practice_assignments', reported('practice_assignments'));
        destroy('game_slots', onField('game_slots'));
        destroy('practice_slots', onField('practice_slots'));

        // **The profile, and the four tables that are its own parts.**
        // 20260909000000 made `field_availability_profiles.field_id` ON DELETE
        // CASCADE -- it was SET NULL, and the mock mirrored that by moving the
        // profile to the "survives, venueless" list below. That state is the
        // LIVE-3 defect: a profile describing ground that no longer exists,
        // with its blackout windows attached, surfaced by `field_closures`
        // with a NULL scope and reported to the operator as nothing at all.
        //
        // The profile's own dependents are keyed on `profile_id`, so they are
        // destroyed by the profile rather than by the field, and they are not
        // separate booking kinds: the `availability_profile` row in `affected`
        // is what reports all five. The set is derived from the closure and
        // held to it by docs/sql/20260909000000_smoke.sql section 3.
        // Read BEFORE anything is destroyed: the cascade removes the
        // membership rows that say which scenarios these profiles belonged to.
        const scenarioIds = mockScenarioIdsOnField(db, orgId, p.p_field_id);
        const doomedProfiles = reported('field_availability_profiles');
        destroy('field_availability_profiles', doomedProfiles);
        const doomedProfileIds = new Set(doomedProfiles.map((row) => String(row.id)));
        for (const table of [
          'field_availability_profile_formats',
          'field_availability_scenario_members',
          'field_blackout_windows',
          'field_equipment_requirements',
        ]) {
          destroy(
            table,
            (db[table] || []).filter((row) => doomedProfileIds.has(String(row.profile_id)))
          );
        }

        // Whatever survived keeps its row and loses its venue. That is the two
        // free-standing assignment shapes and nothing else now: their
        // `field_id` is the only edge from `fields` in the closure that is
        // still ON DELETE SET NULL.
        for (const table of ['game_assignments', 'practice_assignments']) {
          for (const row of db[table] || []) {
            if (String(row.field_id) === String(p.p_field_id)) row.field_id = null;
          }
        }
        // ... and pruned after, on the narrow contract
        // `rollback_field_availability_import_job` already uses: a scenario
        // left with no members is still listed by
        // get_field_availability_scenarios and still activatable by
        // admin_select_field_availability_scenario.
        const deletedScenarios = mockPruneEmptyScenarios(db, orgId, scenarioIds, destroy);

        markMockDeleted(db, 'fields', [tombstoneKey('fields', field)]);
        db.fields = (db.fields || []).filter((item) => String(item.id) !== String(p.p_field_id));

        audit('field', field.id, 'deleted', {
          operation: 'admin_delete_field',
          phase: 'after',
          confirmed: Boolean(p.p_confirm),
          affected_count: affected.length,
          deleted_availability_scenarios: deletedScenarios,
          deleted: true,
          previous,
        });
        saveDB(db);
        return {
          data: {
            id: field.id,
            organization_id: orgId,
            deleted: true,
            affected_count: affected.length,
            deleted_availability_scenarios: deletedScenarios,
            affected,
          },
          error: null,
        };
      }

      throw new Error(`mock facility RPC "${name}" is listed but has no arm`);
    }

    if (MOCK_CAPABLE_BUILD && name === 'update_game_score') {
      // 20261122010000: a score names a SAVED game (mockGameScores.js). An id that names anything else, a row of the
      // legacy `games` table included, is "Game not found", as the database answers.
      const scored = mockUpdateSavedGameScore(db, params, {
        currentUserId: storedSession ? currentUserId : null,
        isOrgAdmin,
        isOrgMember: (org) =>
          (db.organization_members || []).some(
            (item) =>
              String(item.organization_id) === String(org) &&
              String(item.profile_id) === String(currentUserId)
          ),
        seasonRefusal: (rows) => scheduleWriteRefusal(db, 'game_scores', rows),
        newId: () => mockId('audit-score-'),
      });
      if (!scored.error) saveDB(db);
      return scored;
    }

    if (name === 'record_audit_event') {
      const { p_organization_id, p_action, p_user_id, p_metadata } = params;

      const event = {
        id: mockId(),
        organization_id: p_organization_id,
        action: p_action,
        user_id: p_user_id,
        metadata: p_metadata,
        created_at: new Date().toISOString(),
      };

      db.audit_log = db.audit_log || [];
      db.audit_log.push(event);
      saveDB(db);

      return { data: true, error: null };
    }

    if (name === 'create_import_job') {
      const { p_organization_id, p_import_type, p_file_name, p_season_settings_id } = params || {};
      const importType = String(p_import_type || '')
        .trim()
        .toLowerCase();
      const fileName = String(p_file_name || '')
        .trim()
        .replace(/[/\\:]+/g, '_');

      if (!p_organization_id) {
        return { data: null, error: { message: 'organization_id is required' } };
      }
      if (!isOrgAdmin(p_organization_id)) {
        return {
          data: null,
          error: { message: 'Only organization admins can create import jobs' },
        };
      }
      if (
        ![
          'players',
          'coaches',
          'fields',
          'field_availability',
          'practice_preferences',
          'evaluations',
          'games',
          'practice_schedule',
        ].includes(importType)
      ) {
        return { data: null, error: { message: `invalid import type: ${p_import_type}` } };
      }
      if (!fileName) {
        return { data: null, error: { message: 'file_name is required' } };
      }
      // 20261101010000: the season the import adds to is fixed now: the one named (the
      // organization's, not completed), else the organization's active season.
      let jobSeasonId = null;
      if (p_season_settings_id) {
        const named = (db.season_settings || []).find(
          (item) =>
            String(item.id) === String(p_season_settings_id) &&
            String(item.organization_id) === String(p_organization_id)
        );
        if (!named) {
          return {
            data: null,
            error: {
              code: '42501',
              message: `season ${p_season_settings_id} does not belong to organization ${p_organization_id}`,
            },
          };
        }
        if (named.status === 'completed') {
          return {
            data: null,
            error: {
              code: '22023',
              message: `season ${p_season_settings_id} is completed and takes no import`,
              details: 'season_completed',
            },
          };
        }
        // 20261111010000: the active season or a draft takes a player, coach or (20261112010000)
        // practice preference import; a field import stays with the active season. 20261113010000:
        // an evaluations import updates a draft's players as it does the active season's.
        if (
          named.status !== 'active' &&
          (named.status !== 'draft' ||
            !['players', 'coaches', 'practice_preferences', 'evaluations'].includes(importType))
        ) {
          return { data: null, error: seasonNotActiveError(named.id, named.status, 'season') };
        }
        jobSeasonId = named.id;
      } else {
        jobSeasonId =
          (db.season_settings || []).find(
            (item) =>
              String(item.organization_id) === String(p_organization_id) && item.status === 'active'
          )?.id ?? null;
      }

      const now = new Date().toISOString();
      const jobType =
        importType === 'fields'
          ? 'fields'
          : importType === 'field_availability'
            ? 'field_availability'
            : importType === 'evaluations'
              ? 'evaluations'
              : importType === 'games'
                ? 'games'
                : importType === 'practice_schedule'
                  ? 'practice_schedule'
                  : 'registration';
      const job = {
        id: mockId('import-job-'),
        organization_id: p_organization_id,
        job_type: jobType,
        storage_path: `imports/${currentUserId}/${fileName}`,
        status: 'importing',
        total_rows: 0,
        processed_rows: 0,
        progress_percent: 0,
        error_summary: {},
        warning_summary: {},
        efficiency_metadata: {},
        created_by: currentUserId,
        started_at: now,
        created_at: now,
        completed_at: null,
        last_heartbeat_at: now,
        season_settings_id: jobSeasonId,
      };

      db.import_jobs = db.import_jobs || [];
      db.import_jobs.push(job);
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId('audit-import-started-'),
        organization_id: p_organization_id,
        action: 'import.started',
        user_id: currentUserId,
        resource_type: 'import_job',
        resource_id: job.id,
        metadata: {
          import_type: importType,
          job_type: jobType,
          status: 'importing',
        },
        created_at: now,
      });
      saveDB(db);

      return { data: job, error: null };
    }

    if (name === 'update_import_job_progress') {
      const {
        p_import_job_id,
        p_progress_percent,
        p_processed_rows,
        p_total_rows,
        p_efficiency_metadata,
      } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );

      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }
      if (!isOrgAdmin(job.organization_id)) {
        return {
          data: null,
          error: { message: 'Only organization admins can update import job progress' },
        };
      }
      if (!['queued', 'processing', 'importing'].includes(job.status)) {
        return { data: null, error: { message: `Import job is ${job.status}, not active` } };
      }
      if (
        p_progress_percent !== null &&
        p_progress_percent !== undefined &&
        (p_progress_percent < 0 || p_progress_percent > 100)
      ) {
        return { data: null, error: { message: 'progress_percent must be between 0 and 100' } };
      }
      if (p_processed_rows !== null && p_processed_rows !== undefined && p_processed_rows < 0) {
        return { data: null, error: { message: 'processed_rows cannot be negative' } };
      }
      if (p_total_rows !== null && p_total_rows !== undefined && p_total_rows < 0) {
        return { data: null, error: { message: 'total_rows cannot be negative' } };
      }
      if (
        p_efficiency_metadata !== null &&
        p_efficiency_metadata !== undefined &&
        (Array.isArray(p_efficiency_metadata) || typeof p_efficiency_metadata !== 'object')
      ) {
        return { data: null, error: { message: 'efficiency_metadata must be an object' } };
      }

      const nextTotalRows =
        p_total_rows !== null && p_total_rows !== undefined ? p_total_rows : job.total_rows || 0;
      const nextProcessedRows =
        p_processed_rows !== null && p_processed_rows !== undefined
          ? p_processed_rows
          : job.processed_rows || 0;
      if (nextTotalRows > 0 && nextProcessedRows > nextTotalRows) {
        return { data: null, error: { message: 'processed_rows cannot exceed total_rows' } };
      }

      Object.assign(job, {
        progress_percent:
          p_progress_percent !== null && p_progress_percent !== undefined
            ? p_progress_percent
            : job.progress_percent,
        processed_rows: nextProcessedRows,
        total_rows: nextTotalRows,
        efficiency_metadata:
          p_efficiency_metadata !== null && p_efficiency_metadata !== undefined
            ? p_efficiency_metadata
            : job.efficiency_metadata,
        last_heartbeat_at: new Date().toISOString(),
      });
      saveDB(db);

      return { data: job, error: null };
    }

    if (name === 'fail_import_job') {
      const { p_import_job_id, p_message, p_error_summary } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      const message = String(p_message || '').trim();
      const errorSummary =
        p_error_summary && !Array.isArray(p_error_summary) && typeof p_error_summary === 'object'
          ? p_error_summary
          : {};

      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }
      if (!isOrgAdmin(job.organization_id)) {
        return { data: null, error: { message: 'Only organization admins can fail import jobs' } };
      }
      if (!message) {
        return { data: null, error: { message: 'failure message is required' } };
      }
      if (['completed', 'completed_with_warnings'].includes(job.status)) {
        return { data: null, error: { message: 'Completed import job cannot be failed' } };
      }

      const now = new Date().toISOString();
      const previousStatus = job.status;
      Object.assign(job, {
        status: 'failed',
        completed_at: now,
        last_heartbeat_at: now,
        error_summary: {
          ...(job.error_summary || {}),
          ...errorSummary,
          message,
        },
      });
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId('audit-import-failed-'),
        organization_id: job.organization_id,
        action: 'import.failed',
        user_id: currentUserId,
        resource_type: 'import_job',
        resource_id: p_import_job_id,
        metadata: {
          stage: errorSummary.stage || 'client_lifecycle',
          previous_status: previousStatus,
          message,
          failed_at: now,
        },
        created_at: now,
      });
      saveDB(db);

      return { data: job, error: null };
    }

    if (name === 'fail_stale_import_jobs') {
      const { p_organization_id, p_stale_before } = params || {};
      if (!p_organization_id) {
        return { data: null, error: { message: 'Organization id is required' } };
      }

      const staleBefore = p_stale_before
        ? new Date(p_stale_before)
        : new Date(Date.now() - 5 * 60 * 1000);
      const now = new Date().toISOString();
      const failedJobIds = [];

      db.import_jobs = db.import_jobs || [];
      db.import_jobs.forEach((job) => {
        if (String(job.organization_id) !== String(p_organization_id)) return;
        if (!['queued', 'processing', 'importing'].includes(job.status)) return;

        const heartbeat = new Date(
          job.last_heartbeat_at || job.started_at || job.created_at || now
        );
        if (!(heartbeat < staleBefore)) return;

        const cleanup = {
          status: 'failed',
          previous_status: job.status,
          last_heartbeat_at: heartbeat.toISOString(),
          stale_before: staleBefore.toISOString(),
          failed_at: now,
          message: 'Import job heartbeat expired and was marked failed for retry',
        };

        job.status = 'failed';
        job.completed_at = now;
        job.error_summary = {
          ...(job.error_summary || {}),
          stale_cleanup: cleanup,
        };
        failedJobIds.push(job.id);
      });

      const result = {
        status: 'completed',
        failed_jobs: failedJobIds.length,
        job_ids: failedJobIds,
        stale_before: staleBefore.toISOString(),
        cleaned_at: now,
      };

      if (failedJobIds.length > 0) {
        db.audit_log = db.audit_log || [];
        db.audit_log.push({
          id: mockId('audit-stale-'),
          organization_id: p_organization_id,
          action: 'import.failed',
          user_id: 'mock-admin-id',
          resource_type: 'import_job',
          resource_id: null,
          metadata: {
            stage: 'stale_cleanup',
            failed_jobs: failedJobIds.length,
            job_ids: failedJobIds,
            stale_before: staleBefore.toISOString(),
            cleaned_at: now,
          },
          created_at: now,
        });

        saveDB(db);
      }

      return { data: result, error: null };
    }

    if (name === 'rotate_calendar_token') {
      // As 20261021020000, admin-only (docs/changes/2026-10-27-admin-only.md): an
      // admin or staff member; an unknown team and a refused caller answer alike.
      const teamId = params?.p_team_id;
      const team = (db.teams || []).find((t) => String(t.id) === String(teamId));
      if (!team || !isOrgAdmin(team.organization_id)) {
        return { data: { status: 'error', message: 'Access denied' }, error: null };
      }
      const newToken = mockId('mock-calendar-token-');
      const expiresAt = new Date(Date.now() + 90 * 86400000).toISOString();
      db.team_calendar_tokens = db.team_calendar_tokens || [];
      const row = db.team_calendar_tokens.find((r) => String(r.team_id) === String(team.id));
      if (row) Object.assign(row, { token: newToken, expires_at: expiresAt });
      else
        db.team_calendar_tokens.push({ team_id: team.id, token: newToken, expires_at: expiresAt });
      saveDB(db);
      return {
        data: { status: 'success', calendar_token: newToken, expires_at: expiresAt },
        error: null,
      };
    }

    if (name === 'update_org_feature_flags') {
      // As the SQL: an org admin replaces the organization's flags. Stored, so
      // the RPCs that read a setting (update_game_score's `score_entry`,
      // 20261028010000) see it, as org_flag does. Not mirrored: its audit row.
      if (!isOrgAdmin(params?.p_org_id)) {
        return {
          data: null,
          error: {
            message:
              'Unauthorized: You must be an organization administrator to update feature flags.',
          },
        };
      }
      const flagOrg = (db.organizations || []).find(
        (org) => String(org.id) === String(params?.p_org_id)
      );
      if (flagOrg) {
        flagOrg.feature_flags = params?.p_flags ?? {};
        saveDB(db);
      }
      return { data: true, error: null };
    }

    if (name === 'log_telemetry_event') {
      return { data: true, error: null };
    }

    if (name === 'finalize_onboarding') {
      return { data: true, error: null };
    }

    if (name === 'get_settings_audit_log') {
      // As the RPC: is_org_admin() gates it.
      if (!isOrgAdmin(params?.p_organization_id)) {
        return {
          data: null,
          error: { message: 'Access denied. Organization admin role required.', code: '42501' },
        };
      }
      const logs = (db.audit_log || [])
        .filter((e) => String(e.organization_id) === String(params?.p_organization_id))
        .map((e) => ({
          actor_name: 'Mock Admin',
          actor_email: 'admin@example.com',
          action: e.action,
          metadata: e.metadata,
          created_at: e.created_at,
        }));
      return { data: logs, error: null };
    }

    if (name === 'mark_import_job_ready_to_apply') {
      const { p_import_job_id, p_import_type, p_validation_errors } = params || {};
      const importType = String(p_import_type || '').toLowerCase();
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }
      if (
        ![
          'coaches',
          'fields',
          'field_availability',
          'practice_preferences',
          'evaluations',
          'games',
          'practice_schedule',
        ].includes(importType)
      ) {
        return {
          data: null,
          error: {
            message:
              'Only coach, field, field_availability, practice_preferences, evaluations, games, and practice_schedule imports support deferred apply',
          },
        };
      }
      if (
        ['coaches', 'practice_preferences'].includes(importType) &&
        job.job_type !== 'registration'
      ) {
        return { data: null, error: { message: 'Import job is not registration' } };
      }
      if (importType === 'evaluations' && job.job_type !== 'evaluations') {
        return { data: null, error: { message: 'Import job is not evaluations' } };
      }
      if (importType === 'games' && job.job_type !== 'games') {
        return { data: null, error: { message: 'Import job is not games' } };
      }
      if (importType === 'practice_schedule' && job.job_type !== 'practice_schedule') {
        return { data: null, error: { message: 'Import job is not practice_schedule' } };
      }
      if (importType === 'fields' && job.job_type !== 'fields') {
        return { data: null, error: { message: 'Import job is not fields' } };
      }
      if (importType === 'field_availability' && job.job_type !== 'field_availability') {
        return { data: null, error: { message: 'Import job is not field_availability' } };
      }
      if (['completed', 'completed_with_warnings', 'failed'].includes(job.status)) {
        return { data: null, error: { message: `Import job is ${job.status}` } };
      }

      const validationErrors = Array.isArray(p_validation_errors) ? p_validation_errors : [];
      const stagedRows = (db.staging_import_rows || []).filter(
        (row) =>
          String(row.import_job_id) === String(p_import_job_id) && row.import_type === importType
      ).length;
      const result = {
        status: 'ready_to_apply',
        import_type: importType,
        staged_rows: stagedRows,
        validation_error_rows: validationErrors.length,
        ready_at: new Date().toISOString(),
      };

      Object.assign(job, {
        status: 'ready_to_apply',
        processed_rows: stagedRows,
        progress_percent: 100,
        completed_at: null,
        error_summary: { rowErrors: validationErrors },
        warning_summary: {
          ...(job.warning_summary || {}),
          deferred_apply: result,
        },
      });
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId('audit-ready-'),
        organization_id: job.organization_id,
        action: 'import.validated',
        user_id: 'mock-admin-id',
        resource_type: 'import_job',
        resource_id: p_import_job_id,
        metadata: result,
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: result, error: null };
    }

    if (name === 'cancel_ready_import_job') {
      const { p_import_job_id, p_import_type } = params || {};
      const importType = String(p_import_type || '').toLowerCase();
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }
      if (
        ![
          'coaches',
          'fields',
          'field_availability',
          'practice_preferences',
          'evaluations',
          'games',
          'practice_schedule',
        ].includes(importType)
      ) {
        return {
          data: null,
          error: {
            message:
              'Only coach, field, field_availability, practice_preferences, evaluations, games, and practice_schedule imports support deferred cancellation',
          },
        };
      }
      if (importType === 'evaluations' && job.job_type !== 'evaluations') {
        return { data: null, error: { message: 'Import job is not evaluations' } };
      }
      if (importType === 'games' && job.job_type !== 'games') {
        return { data: null, error: { message: 'Import job is not games' } };
      }
      if (importType === 'practice_schedule' && job.job_type !== 'practice_schedule') {
        return { data: null, error: { message: 'Import job is not practice_schedule' } };
      }
      // 20261122010000: only a staged import that has not been applied is cancelled, as the SQL now says (it marked
      // ANY job of the right type `failed`, an applied one too, and the mock mirrored that while it did).
      if (job.status !== 'ready_to_apply') {
        return {
          data: null,
          error: {
            code: '22023',
            message: `Import job ${p_import_job_id} is ${job.status}, not ready_to_apply: only a staged import that has not been applied can be cancelled`,
            details: 'import_not_ready_to_apply',
          },
        };
      }

      const stagedRows = (db.staging_import_rows || []).filter(
        (row) =>
          String(row.import_job_id) === String(p_import_job_id) && row.import_type === importType
      ).length;
      const result = {
        status: 'canceled',
        import_type: importType,
        staged_rows: stagedRows,
        canceled_at: new Date().toISOString(),
      };

      Object.assign(job, {
        status: 'failed',
        completed_at: result.canceled_at,
        error_summary: {
          ...(job.error_summary || {}),
          deferred_apply: result,
        },
        warning_summary: {
          ...(job.warning_summary || {}),
          deferred_apply: result,
        },
      });
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId('audit-cancel-'),
        organization_id: job.organization_id,
        action: 'import.canceled',
        user_id: 'mock-admin-id',
        resource_type: 'import_job',
        resource_id: p_import_job_id,
        metadata: result,
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: result, error: null };
    }

    if (name === 'upsert_division_for_import') {
      const { p_organization_id, p_season_settings_id, p_name, p_gender, p_min_age, p_max_age } =
        params || {};
      // 20261101010000: a completed season is history; no import adds to it.
      const upsertSeason = (db.season_settings || []).find(
        (item) => String(item.id) === String(p_season_settings_id)
      );
      if (upsertSeason?.status === 'completed') {
        return {
          data: null,
          error: {
            code: '22023',
            message: `season ${p_season_settings_id} is completed and takes no division`,
            details: 'season_completed',
          },
        };
      }
      db.divisions = db.divisions || [];
      const seasonDivisions = db.divisions.filter(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.season_settings_id) === String(p_season_settings_id)
      );
      const canonical = seasonDivisions.find(
        (item) => item.name.toLowerCase() === String(p_name).trim().toLowerCase()
      );
      const resolved = canonical
        ? { division: canonical }
        : mockDivisionAlias(seasonDivisions, p_name, p_gender);
      if (resolved.error) return { data: null, error: resolved.error };
      let division = resolved.division;
      if (division) {
        // 20261111010000: the band of a division that bears a window is part of the age rule, fixed
        // once the season has players or while an import is pending (refused, never ignored); the
        // arguments left out change nothing (COALESCE).
        const nextBand = {
          min_age: p_min_age ?? division.min_age ?? null,
          max_age: p_max_age ?? division.max_age ?? null,
        };
        const bandRefusal = divisionBandRefusal(db, division, nextBand);
        if (bandRefusal) return bandRefusal;
        division.min_age = nextBand.min_age;
        division.max_age = nextBand.max_age;
        division.gender_policy = importGenderPolicy(p_gender) ?? 'coed';
      } else {
        division = {
          id: mockId(),
          organization_id: p_organization_id,
          season_settings_id: p_season_settings_id,
          name: p_name,
          gender_policy: importGenderPolicy(p_gender) ?? 'coed',
          // The trigger on divisions (20261101020000): a new division joins its season's default program.
          program_id: defaultProgramOf(db, p_season_settings_id)?.id ?? null,
          // The column defaults (20261105010000): one practice a week, any slot length.
          practices_per_week: 1,
          practice_minutes: null,
          created_at: new Date().toISOString(),
        };
        db.divisions.push(division);
      }
      if (params.p_birthdate_start != null || params.p_birthdate_end != null) {
        const { error } = handleSeasonRpc(
          db,
          'admin_set_division_birthdate_window',
          {
            p_division_id: division.id,
            p_birthdate_start: params.p_birthdate_start ?? division.birthdate_start,
            p_birthdate_end: params.p_birthdate_end ?? division.birthdate_end,
          },
          { currentUserId, isOrgAdmin }
        );
        if (error) return { data: null, error };
      }
      saveDB(db);
      return { data: { ...division }, error: null };
    }

    if (name === 'admin_set_player_age_exception') {
      const {
        p_organization_id: org,
        p_season_id: seasonId,
        p_player_id: playerId,
        p_division_id: divisionId,
        p_enabled: enabled,
      } = params;
      if (!isOrgAdmin(org))
        return { data: null, error: { message: 'Organization administration access required.' } };
      const player = (db.players || []).find(
        (row) =>
          row.id === playerId &&
          row.organization_id === org &&
          row.season_settings_id === seasonId &&
          row.division_id === divisionId
      );
      const division = (db.divisions || []).find(
        (row) =>
          row.id === divisionId &&
          row.organization_id === org &&
          row.season_settings_id === seasonId
      );
      const season = (db.season_settings || []).find(
        (row) => row.id === seasonId && row.organization_id === org
      );
      if (
        !player ||
        !division ||
        !season ||
        season.status === 'completed' ||
        typeof enabled !== 'boolean'
      ) {
        return {
          data: null,
          error: { message: 'Choose a player registered in this division and editable season.' },
        };
      }
      const prior = player.age_exception ?? false;
      if (prior !== enabled) {
        player.age_exception = enabled;
        db.audit_log = db.audit_log || [];
        db.audit_log.push({
          id: mockId(),
          organization_id: org,
          user_id: currentUserId,
          action: 'player.updated',
          entity_id: playerId,
          metadata: {
            setting: 'age_exception',
            seasonId,
            divisionId,
            before: prior,
            after: enabled,
          },
          created_at: new Date().toISOString(),
        });
        saveDB(db);
      }
      return { data: enabled, error: null };
    }

    if (name === 'admin_update_player') {
      const { p_player_id, p_patch } = params || {};
      const player = (db.players || []).find((item) => String(item.id) === String(p_player_id));
      if (!player) {
        return { data: null, error: { message: `player ${p_player_id} not found` } };
      }
      const rejected = rejectedPlayerPatchField(p_patch);
      if (rejected) {
        return { data: null, error: { message: `field ${rejected} is not editable` } };
      }
      // 20261111010000: a completed season is read-only.
      const readOnly = completedSeasonRefusal(db, [player]);
      if (readOnly) return readOnly;
      const patch = { ...(p_patch || {}) };
      const has = (key) => Object.prototype.hasOwnProperty.call(patch, key);
      // Mirror admin_update_player: changing division invalidates the team
      // unless the patch names a replacement, and a team must belong to the
      // player's effective division.
      if (
        has('division_id') &&
        !has('team_id') &&
        String(patch.division_id ?? '') !== String(player.division_id ?? '')
      ) {
        patch.team_id = null;
      }
      if (patch.team_id) {
        const effectiveDivision = has('division_id') ? patch.division_id : player.division_id;
        const team = (db.teams || []).find((t) => String(t.id) === String(patch.team_id));
        if (!team || String(team.division_id ?? '') !== String(effectiveDivision ?? '')) {
          return {
            data: null,
            error: { message: "team does not belong to the player's division" },
          };
        }
      }
      // 20261108010000 (apply_player_patch): a division or team outside the player's season.
      const seasonRefusal = playerPatchSeasonRefusal(db, player, patch);
      if (seasonRefusal) return seasonRefusal;
      if (has('division_id') && patch.division_id !== player.division_id)
        player.age_exception = false;
      Object.assign(player, patch, { updated_at: new Date().toISOString() });
      // Mirror apply_player_patch: team_players is the relational roster
      // source of truth, kept in sync with the denormalized team_id.
      if (has('team_id')) {
        // The rows this drops are SEEDED (`team_players` has no `id`, so they
        // key on `team_id:player_id`): without the tombstone the old roster
        // row returns on the next read and the player is on two teams. The
        // tombstone is lifted again by `saveDB` if the player moves back.
        markMockDeleted(
          db,
          'team_players',
          (db.team_players || [])
            .filter((row) => String(row.player_id) === String(p_player_id))
            .map((row) => tombstoneKey('team_players', row))
        );
        db.team_players = (db.team_players || []).filter(
          (row) => String(row.player_id) !== String(p_player_id)
        );
        if (patch.team_id) {
          db.team_players.push({
            team_id: patch.team_id,
            player_id: player.id,
            organization_id: player.organization_id,
            role: 'player',
            source: 'manual',
          });
        }
      }
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: player.organization_id,
        action: 'player.updated',
        metadata: { patch: p_patch, player_id: p_player_id },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: { ...player }, error: null };
    }

    if (name === 'admin_bulk_update_players') {
      const { p_player_ids, p_patch } = params || {};
      const rejected = rejectedPlayerPatchField(p_patch);
      if (rejected) {
        return { data: null, error: { message: `field ${rejected} is not editable` } };
      }
      const ids = (p_player_ids || []).map(String);
      const bulkReadOnly = completedSeasonRefusal(
        db,
        (db.players || []).filter((player) => ids.includes(String(player.id)))
      );
      if (bulkReadOnly) return bulkReadOnly;
      let count = 0;
      (db.players || []).forEach((player) => {
        if (ids.includes(String(player.id))) {
          if ('division_id' in p_patch && p_patch.division_id !== player.division_id)
            player.age_exception = false;
          Object.assign(player, p_patch, { updated_at: new Date().toISOString() });
          count += 1;
        }
      });
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: MOCK_ORG_ID,
        action: 'player.bulk_updated',
        metadata: { patch: p_patch, player_count: count },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: count, error: null };
    }

    if (name === 'admin_create_player') {
      const { p_organization_id, p_fields, p_season_settings_id } = params || {};
      const rejected = rejectedPlayerPatchField(p_fields);
      if (rejected) {
        return { data: null, error: { message: `field ${rejected} is not editable` } };
      }
      // 20261108010000: a player belongs to one season. None named is the active season; a named
      // one must be this organization's and not completed.
      let season;
      if (p_season_settings_id) {
        season = (db.season_settings || []).find(
          (item) =>
            String(item.id) === String(p_season_settings_id) &&
            String(item.organization_id) === String(p_organization_id)
        );
        if (!season) {
          return {
            data: null,
            error: {
              code: '42501',
              message: `season ${p_season_settings_id} does not belong to organization ${p_organization_id}`,
            },
          };
        }
        if (season.status === 'completed') {
          return enrollmentRefusal(
            `season ${season.id} is completed and takes no new player`,
            'season_completed'
          );
        }
      } else {
        season = activeSeasonOf(db, p_organization_id);
        if (!season) {
          return enrollmentRefusal(
            `Organization ${p_organization_id} has no active season to add a player to`,
            'season_missing'
          );
        }
      }
      const seasonRefusal = playerPatchSeasonRefusal(
        db,
        { season_settings_id: season.id },
        p_fields || {}
      );
      if (seasonRefusal) return seasonRefusal;
      const now = new Date().toISOString();
      const player = {
        id: mockId(),
        organization_id: p_organization_id,
        season_settings_id: season.id,
        first_name: p_fields?.first_name || 'New',
        last_name: p_fields?.last_name || 'Player',
        status: p_fields?.status || 'pending',
        created_at: now,
        updated_at: now,
        ...p_fields,
      };
      db.players = db.players || [];
      db.players.push(player);
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: p_organization_id,
        action: 'player.created',
        metadata: { fields: p_fields, season_settings_id: season.id },
        created_at: now,
      });
      saveDB(db);
      return { data: { ...player }, error: null };
    }

    if (name === 'admin_delete_players') {
      const { p_player_ids } = params || {};
      const ids = (p_player_ids || []).map(String);
      const before = (db.players || []).length;
      const doomedPlayers = (db.players || []).filter((player) => ids.includes(String(player.id)));
      const deleteReadOnly = completedSeasonRefusal(db, doomedPlayers);
      if (deleteReadOnly) return deleteReadOnly;
      db.players = (db.players || []).filter((player) => !ids.includes(String(player.id)));
      markMockDeleted(
        db,
        'team_players',
        (db.team_players || [])
          .filter((row) => ids.includes(String(row.player_id)))
          .map((row) => tombstoneKey('team_players', row))
      );
      db.team_players = (db.team_players || []).filter(
        (row) => !ids.includes(String(row.player_id))
      );
      markMockDeleted(
        db,
        'players',
        doomedPlayers.map((player) => tombstoneKey('players', player))
      );
      const count = before - db.players.length;
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: MOCK_ORG_ID,
        action: 'player.deleted',
        metadata: { player_count: count, player_ids: ids },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: count, error: null };
    }

    if (name === 'finalize_import_job') {
      const { p_import_job_id, p_validation_errors } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }

      const validationErrors = Array.isArray(p_validation_errors) ? p_validation_errors : [];
      const now = new Date().toISOString();
      const stagedRows = (db.staging_players || []).filter(
        (row) => String(row.import_job_id) === String(p_import_job_id) && !row.promoted_at
      );

      let insertedPlayers = 0;
      let updatedPlayers = 0;
      db.players = db.players || [];

      // Org division format ('split' default): derived division names are
      // gendered (U8B/U8G) under split, age-only (U8) under coed.
      const orgRow = (db.organizations || []).find(
        (item) => String(item.id) === String(job.organization_id)
      );
      const genderModel = orgRow?.feature_flags?.gender_model === 'coed' ? 'coed' : 'split';
      const waitlistEnabled = orgRow?.feature_flags?.waitlist !== false;
      // 20261101010000: the job's own season, else (a job made before jobs carried one) the
      // organization's active season; a completed season takes no import.
      const seasonRow = importSeasonOf(db, job);
      // 20261108010000: a player belongs to one season, so an import needs one to add to.
      if (!seasonRow) return importSeasonMissing(job.organization_id);
      if (seasonRow?.status === 'completed') {
        return {
          data: null,
          error: {
            code: '22023',
            message: `Season ${seasonRow.id} is completed and takes no import`,
            details: 'season_completed',
          },
        };
      }
      // The ages were counted under the rule stamped on the job when the file was validated.
      const ageRuleRefused = ageRuleChangedRefusal(db, job, seasonRow);
      if (ageRuleRefused) return ageRuleRefused;

      const deriveDivision = (payload) => {
        const ageText = String(payload.age_group ?? payload['age group'] ?? payload.age ?? '');
        if (!/^[0-9]+$/.test(ageText)) return null;
        const base = `U${Number(ageText) + 1}`;
        if (genderModel === 'coed') return { name: base, gender_policy: 'coed' };
        const g = String(payload.gender || '')
          .toLowerCase()
          .charAt(0);
        if (g === 'm' || g === 'b') return { name: `${base}B`, gender_policy: 'boys' };
        if (g === 'f' || g === 'g') return { name: `${base}G`, gender_policy: 'girls' };
        return { name: base, gender_policy: 'coed' };
      };

      const truthy = (value) =>
        ['true', 't', 'yes', 'y', '1'].includes(String(value ?? '').toLowerCase());
      const naturalAgeText = (text) =>
        text !== null &&
        /^[0-9]{1,2}$/.test(text) &&
        Number(text) >= NATURAL_AGE_MIN &&
        Number(text) <= NATURAL_AGE_MAX
          ? Number(text)
          : null;
      const storedNaturalAge = (payload) =>
        naturalAgeText(importPayloadText(payload, ['natural_age'])) ??
        naturalAgeText(importPayloadText(payload, ['age group', 'age_group', 'age']));

      for (const row of stagedRows) {
        const payload = row.normalized_payload || {};
        const externalId =
          payload.external_registration_id ||
          payload.gotsport_id ||
          payload.registration_id ||
          payload.player_id ||
          null;
        const derived = deriveDivision(payload);
        const explicitName = importPayloadText(payload, [
          'division_name',
          'division',
          'group',
          'program',
        ]);
        const namedDivision = explicitName
          ? {
              name: explicitName,
              gender_policy: /^U[0-9]+B$/i.test(explicitName)
                ? 'boys'
                : /^U[0-9]+G$/i.test(explicitName)
                  ? 'girls'
                  : 'coed',
            }
          : derived;
        // 20261108010000: every division match is in the destination season, an explicit id
        // from another season included (it matches nothing).
        const seasonDivisions = (db.divisions || []).filter(
          (item) =>
            String(item.organization_id) === String(job.organization_id) &&
            String(item.season_settings_id) === String(seasonRow.id)
        );
        const explicitId = importPayloadText(payload, ['division_id']);
        const byName = (name) =>
          name && seasonDivisions.find((item) => item.name?.toLowerCase() === name.toLowerCase());
        let division =
          seasonDivisions.find((item) => item.id === explicitId) || byName(namedDivision?.name);
        if (!division && !explicitId) {
          const resolved = mockDivisionAlias(seasonDivisions, namedDivision?.name, payload.gender);
          if (resolved.error) return { data: null, error: resolved.error };
          division = resolved.division;
        }
        if (!division && explicitId) division = byName(derived?.name);
        if (!division && namedDivision && !explicitId && seasonRow) {
          division = {
            id: mockId(),
            organization_id: job.organization_id,
            season_settings_id: seasonRow.id,
            name: namedDivision.name,
            gender_policy: namedDivision.gender_policy,
            program_id: defaultProgramOf(db, seasonRow.id)?.id ?? null,
            practices_per_week: 1,
            practice_minutes: null,
          };
          db.divisions = db.divisions || [];
          db.divisions.push(division);
        }
        const existing =
          externalId &&
          db.players.find(
            (player) =>
              String(player.organization_id) === String(job.organization_id) &&
              String(player.season_settings_id) === String(seasonRow.id) &&
              String(player.external_registration_id) === String(externalId)
          );
        const willingToCoach = [
          'true',
          't',
          'yes',
          'y',
          '1',
          'maybe',
          'coach',
          'head coach',
          'assistant coach',
          'volunteer',
          'willing',
        ].includes(String(payload.willing_to_coach || '').toLowerCase());
        const yearsText = String(payload.years_played ?? '');
        // As the SQL (20261022010000, 20261106010000): no contact, guardian or payment
        // value is read; custom_attributes is the declared fields, team placement and the
        // coaching answer. The play-up column is the request, `play_up_requested`.
        const playerSchema = (db.organization_schemas || []).find(
          (item) =>
            String(item.organization_id) === String(job.organization_id) &&
            item.entity_type === 'player'
        );
        // The SQL reads each with import_payload_text: the first key present
        // with a non-blank value, trimmed.
        const teamPlacement = Object.fromEntries(
          [
            ['team_name', importPayloadText(payload, ['team name'])],
            ['team_age', importPayloadText(payload, ['team age'])],
            ['team_gender', importPayloadText(payload, ['team gender'])],
          ].filter(([, value]) => value !== null)
        );
        const playUp = importPayloadText(payload, [
          'play_up',
          'play up',
          'are you coaching so this player can play up a division?',
        ]);
        // As the SQL: the column's presence is the key itself, since a blank cell reads as no
        // text exactly as a missing key does.
        const playUpPresent = [
          'play_up',
          'play up',
          'are you coaching so this player can play up a division?',
        ].some((key) => Object.prototype.hasOwnProperty.call(payload, key));
        const coachingAnswer = importPayloadText(payload, [
          'willing_to_coach',
          'coach_volunteer',
          "can you coach for this player's team?",
        ])?.toLowerCase();
        const customAttributes = {
          ...declaredAttributes(playerSchema?.schema_definition, payload),
          ...teamPlacement,
          ...(coachingAnswer ? { coaching_answer: coachingAnswer } : {}),
        };
        const basePlayer = {
          organization_id: job.organization_id,
          season_settings_id: seasonRow.id,
          division_id: division?.id || existing?.division_id || null,
          first_name: payload.first_name,
          last_name: payload.last_name,
          preferred_name: payload.preferred_name || payload.nickname || null,
          external_registration_id: externalId,
          // As the SQL (20261026010000): the natural age import-validation computed, else the age
          // group the export states; no birth date is stored.
          natural_age: storedNaturalAge(payload),
          grade: payload.grade || null,
          gender: payload.gender || null,
          skill_tier: ['novice', 'developing', 'advanced'].includes(
            String(payload.skill_tier || '').toLowerCase()
          )
            ? String(payload.skill_tier).toLowerCase()
            : null,
          years_played: /^[0-9]{1,2}$/.test(yearsText) ? Number(yearsText) : null,
          status: waitlistEnabled && truthy(payload.waitlist) ? 'waitlist' : 'active',
          coach_volunteer: willingToCoach,
          willing_to_coach: willingToCoach,
          buddy_request: payload.buddy_request || null,
          mutual_buddy_code: payload.mutual_buddy_code || payload.buddy_code || null,
          // An existing player's undeclared keys go too (as the SQL).
          custom_attributes: {
            ...keptPlayerAttributes(playerSchema?.schema_definition, existing?.custom_attributes),
            ...customAttributes,
          },
          // As the SQL: a present column sets the request (yes, true, y, t, 1 or x is a yes,
          // anything else, a blank cell included, no); an absent one leaves a re-imported
          // player's request alone.
          ...(playUpPresent || !existing
            ? {
                play_up_requested: ['true', 't', 'yes', 'y', '1', 'x'].includes(
                  String(playUp ?? '').toLowerCase()
                ),
              }
            : {}),
          import_source: 'gotsport',
          last_imported_at: now,
        };

        if (existing) {
          Object.assign(existing, basePlayer);
          updatedPlayers += 1;
        } else {
          db.players.push({
            id: mockId(),
            created_at: now,
            ...basePlayer,
          });
          insertedPlayers += 1;
        }

        row.promoted_at = now;
        row.promoted_by = 'mock-admin-id';
      }

      const status = validationErrors.length > 0 ? 'completed_with_warnings' : 'completed';
      Object.assign(job, {
        status,
        processed_rows: stagedRows.length,
        progress_percent: 100,
        completed_at: now,
        error_summary: { rowErrors: validationErrors },
        warning_summary: {
          ...(job.warning_summary || {}),
          finalize: {
            staged_rows: stagedRows.length,
            valid_staged_rows: stagedRows.length,
            promoted_rows: stagedRows.length,
            inserted_players: insertedPlayers,
            updated_players: updatedPlayers,
            validation_error_rows: validationErrors.length,
            status,
            total_promoted_rows: (db.staging_players || []).filter(
              (row) => String(row.import_job_id) === String(p_import_job_id) && row.promoted_at
            ).length,
          },
        },
      });

      saveDB(db);
      return { data: job.warning_summary.finalize, error: null };
    }

    if (name === 'materialize_import_buddy_pairs') {
      const { p_import_job_id } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }
      if (job.job_type !== 'registration') {
        return { data: null, error: { message: 'Import job is not registration' } };
      }

      const normalizeKey = (value) =>
        String(value || '')
          .trim()
          .toLowerCase();
      const readPayload = (payload, keys) => {
        for (const key of keys) {
          const value = payload?.[key];
          if (value !== undefined && String(value).trim() !== '') return String(value).trim();
        }
        return '';
      };
      const promotedRows = (db.staging_players || []).filter(
        (row) =>
          String(row.import_job_id) === String(p_import_job_id) &&
          String(row.organization_id) === String(job.organization_id) &&
          row.promoted_at
      );
      const promotedPayloads = promotedRows.map((row) => {
        const payload = row.normalized_payload || {};
        return {
          row,
          externalKey: normalizeKey(
            readPayload(payload, [
              'external_registration_id',
              'gotsport_id',
              'registration_id',
              'player_id',
            ])
          ),
          buddyRequestKey: normalizeKey(
            readPayload(payload, [
              'buddy_request',
              'buddy_id',
              'buddy_external_registration_id',
              'buddy_registration_id',
              'friend_request',
            ])
          ),
          mutualCodeKey: normalizeKey(
            readPayload(payload, ['mutual_buddy_code', 'buddy_code', 'friend_code'])
          ),
        };
      });
      // 20261108010000: a registration id names a player of the job's season only.
      const jobSeasonRow = importSeasonOf(db, job);
      const matchedSources = promotedPayloads
        .map((source) => {
          const player = (db.players || []).find(
            (item) =>
              String(item.organization_id) === String(job.organization_id) &&
              String(item.season_settings_id) === String(jobSeasonRow?.id) &&
              normalizeKey(item.external_registration_id) === source.externalKey
          );
          if (!player || (!source.buddyRequestKey && !source.mutualCodeKey)) return null;
          return {
            ...source,
            playerId: player.id,
            divisionId: player.division_id || null,
          };
        })
        .filter(Boolean);
      const byExternalKey = new Map(matchedSources.map((source) => [source.externalKey, source]));
      const pairKeys = new Map();
      let unmatchedRequestRows = 0;
      let selfRequestRows = 0;
      let nonreciprocalRequestRows = 0;
      let crossDivisionRequestRows = 0;

      matchedSources.forEach((source) => {
        if (!source.buddyRequestKey) return;
        const buddy = byExternalKey.get(source.buddyRequestKey);
        if (!buddy) {
          unmatchedRequestRows += 1;
          return;
        }
        if (String(buddy.playerId) === String(source.playerId)) {
          selfRequestRows += 1;
          return;
        }
        if (buddy.buddyRequestKey !== source.externalKey) {
          nonreciprocalRequestRows += 1;
          return;
        }
        if (String(buddy.divisionId || '') !== String(source.divisionId || '')) {
          crossDivisionRequestRows += 1;
          return;
        }
        const ids = [source.playerId, buddy.playerId].sort();
        pairKeys.set(ids.join(':'), ids);
      });

      const codeGroups = new Map();
      matchedSources.forEach((source) => {
        if (!source.mutualCodeKey) return;
        const group = codeGroups.get(source.mutualCodeKey) || [];
        group.push(source);
        codeGroups.set(source.mutualCodeKey, group);
      });

      let invalidCodeGroups = 0;
      for (const group of codeGroups.values()) {
        const uniqueByPlayer = Array.from(
          new Map(group.map((source) => [String(source.playerId), source])).values()
        );
        const divisions = new Set(uniqueByPlayer.map((source) => String(source.divisionId || '')));
        if (uniqueByPlayer.length !== 2 || divisions.size !== 1) {
          invalidCodeGroups += 1;
          continue;
        }
        const ids = uniqueByPlayer.map((source) => source.playerId).sort();
        pairKeys.set(ids.join(':'), ids);
      }

      db.player_buddies = db.player_buddies || [];
      let insertedRelationships = 0;
      for (const ids of pairKeys.values()) {
        const directional = [
          { player_id: ids[0], buddy_player_id: ids[1] },
          { player_id: ids[1], buddy_player_id: ids[0] },
        ];
        directional.forEach((relationship) => {
          const exists = db.player_buddies.some(
            (item) =>
              String(item.player_id) === String(relationship.player_id) &&
              String(item.buddy_player_id) === String(relationship.buddy_player_id)
          );
          if (!exists) {
            db.player_buddies.push({
              ...relationship,
              organization_id: job.organization_id,
              source_import_job: p_import_job_id,
              is_mutual: true,
              created_at: new Date().toISOString(),
            });
            insertedRelationships += 1;
          }
        });
      }

      const requestedRows = matchedSources.length;
      const missingExternalIdRows = promotedPayloads.filter(
        (source) => (source.buddyRequestKey || source.mutualCodeKey) && !source.externalKey
      ).length;
      const unmatchedPromotedRows = promotedPayloads.filter(
        (source) =>
          source.externalKey &&
          (source.buddyRequestKey || source.mutualCodeKey) &&
          !matchedSources.some((matched) => matched.externalKey === source.externalKey)
      ).length;
      const warningCount =
        missingExternalIdRows +
        unmatchedPromotedRows +
        unmatchedRequestRows +
        selfRequestRows +
        nonreciprocalRequestRows +
        crossDivisionRequestRows +
        invalidCodeGroups;
      const candidateRelationships = pairKeys.size * 2;
      const result = {
        status: warningCount > 0 ? 'completed_with_warnings' : 'completed',
        promoted_rows: promotedPayloads.length,
        requested_rows: requestedRows,
        materialized_pairs: pairKeys.size,
        candidate_relationships: candidateRelationships,
        inserted_relationships: insertedRelationships,
        existing_relationships: candidateRelationships - insertedRelationships,
        missing_external_id_rows: missingExternalIdRows,
        unmatched_promoted_rows: unmatchedPromotedRows,
        unmatched_request_rows: unmatchedRequestRows,
        self_request_rows: selfRequestRows,
        nonreciprocal_request_rows: nonreciprocalRequestRows,
        cross_division_request_rows: crossDivisionRequestRows,
        invalid_code_groups: invalidCodeGroups,
      };

      Object.assign(job, {
        status: warningCount > 0 ? 'completed_with_warnings' : job.status,
        warning_summary: {
          ...(job.warning_summary || {}),
          buddy_pairs: result,
        },
      });
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId('audit-buddy-'),
        organization_id: job.organization_id,
        action: 'import.completed',
        user_id: 'mock-admin-id',
        resource_type: 'import_job',
        resource_id: p_import_job_id,
        metadata: { ...result, stage: 'buddy_pairs' },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: result, error: null };
    }

    if (name === 'finalize_coach_import_job') {
      const { p_import_job_id, p_validation_errors } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }

      // 20261108010000: a coach row belongs to one season, as a player row does.
      const coachSeason = importSeasonOf(db, job);
      if (!coachSeason) return importSeasonMissing(job.organization_id);
      if (coachSeason.status === 'completed') {
        return enrollmentRefusal(
          `Season ${coachSeason.id} is completed and takes no import`,
          'season_completed'
        );
      }

      const validationErrors = Array.isArray(p_validation_errors) ? p_validation_errors : [];
      const now = new Date().toISOString();
      const stagedRows = (db.staging_import_rows || []).filter(
        (row) =>
          String(row.import_job_id) === String(p_import_job_id) &&
          row.import_type === 'coaches' &&
          !row.applied_at &&
          (!row.validation_errors || row.validation_errors.length === 0)
      );

      db.coaches = db.coaches || [];
      db.import_application_records = db.import_application_records || [];

      let insertedCoaches = 0;
      let updatedCoaches = 0;
      let invalidRows = 0;
      // As the SQL (20261104010000, S7): a coach's children, named by player registration id.
      let linkedChildren = 0;
      let unmatchedChildIdCount = 0;
      const unmatchedChildIds = [];
      db.coach_team_requests = db.coach_team_requests || [];

      // As the SQL (20261022010000): no phone is stored, contact_info carries
      // the sign-in email, and custom_attributes is the declared fields only.
      const coachSchema = (db.organization_schemas || []).find(
        (item) =>
          String(item.organization_id) === String(job.organization_id) &&
          item.entity_type === 'coach'
      );

      stagedRows.forEach((row) => {
        const payload = row.normalized_payload || {};
        const customAttributes = declaredAttributes(coachSchema?.schema_definition, payload);
        const email = String(payload.email || '')
          .trim()
          .toLowerCase();
        const fullName = String(payload.full_name || '').trim();
        const status = String(payload.status || 'active').toLowerCase();

        if (
          !email ||
          !fullName ||
          !['active', 'pending-confirmation', 'inactive'].includes(status)
        ) {
          invalidRows += 1;
          row.validation_errors = [
            {
              message: 'Coach row is missing full_name/email or has an invalid status',
              source_row_number: row.source_row_number,
            },
          ];
          return;
        }

        // One coach per organization and email (20261104010000): the same address in another
        // organization is another coach, never a conflict.
        const existing = db.coaches.find(
          (coach) =>
            String(coach.organization_id) === String(job.organization_id) &&
            String(coach.season_settings_id) === String(coachSeason.id) &&
            String(coach.email || '').toLowerCase() === email
        );
        const hasChildColumn = Object.hasOwn(payload, 'child_registration_id');
        let appliedCoach = null;

        if (existing) {
          const previous = { ...existing };
          if (hasChildColumn) {
            // The links this row is about to replace, kept for the rollback.
            previous.child_links = db.coach_team_requests
              .filter(
                (link) =>
                  String(link.organization_id) === String(job.organization_id) &&
                  String(link.coach_id) === String(existing.id) &&
                  link.player_id
              )
              .sort((a, b) => a.slot - b.slot)
              .map((link) => ({ player_id: link.player_id, slot: link.slot }));
          }
          const canCoachMultipleTeams =
            payload.can_coach_multiple_teams === undefined
              ? Boolean(existing.can_coach_multiple_teams)
              : ['true', 'yes', '1', 'y'].includes(
                  String(payload.can_coach_multiple_teams || '').toLowerCase()
                );
          const { phone: _droppedPhone, ...existingContact } = existing.contact_info || {};
          Object.assign(existing, {
            full_name: fullName,
            email,
            status,
            can_coach_multiple_teams: canCoachMultipleTeams,
            contact_info: { ...existingContact, email },
            import_source: 'coach_csv',
            last_imported_at: now,
            custom_attributes: {
              ...declaredAttributes(coachSchema?.schema_definition, existing.custom_attributes),
              ...customAttributes,
            },
            updated_at: now,
          });
          db.import_application_records.push({
            id: mockId(),
            organization_id: job.organization_id,
            import_job_id: p_import_job_id,
            import_type: 'coaches',
            target_table: 'coaches',
            target_id: existing.id,
            operation: 'updated',
            previous_payload: previous,
            applied_payload: { ...existing },
            applied_at: now,
            applied_by: 'mock-admin-id',
            rolled_back_at: null,
          });
          appliedCoach = existing;
          updatedCoaches += 1;
        } else {
          const coach = {
            id: mockId(),
            organization_id: job.organization_id,
            season_settings_id: coachSeason.id,
            full_name: fullName,
            email,
            phone: null,
            status,
            can_coach_multiple_teams: ['true', 'yes', '1', 'y'].includes(
              String(payload.can_coach_multiple_teams || '').toLowerCase()
            ),
            contact_info: { email },
            import_source: 'coach_csv',
            last_imported_at: now,
            custom_attributes: customAttributes,
            created_at: now,
            updated_at: now,
          };
          db.coaches.push(coach);
          appliedCoach = coach;
          db.import_application_records.push({
            id: mockId(),
            organization_id: job.organization_id,
            import_job_id: p_import_job_id,
            import_type: 'coaches',
            target_table: 'coaches',
            target_id: coach.id,
            operation: 'inserted',
            previous_payload: null,
            applied_payload: { ...coach },
            applied_at: now,
            applied_by: 'mock-admin-id',
            rolled_back_at: null,
          });
          insertedCoaches += 1;
        }

        // S7: a file with the column makes the coach's links exactly the children that match a
        // player of THIS organization, in the order listed; an id that matches none is reported
        // and writes nothing; a file without the column leaves the links alone.
        if (hasChildColumn && appliedCoach) {
          dropCoachLinks(
            db,
            (link) =>
              String(link.organization_id) === String(job.organization_id) &&
              String(link.coach_id) === String(appliedCoach.id)
          );
          const listed = [];
          for (const part of String(payload.child_registration_id ?? '').split(/[;,]/)) {
            const registrationId = part.trim();
            if (registrationId && !listed.includes(registrationId)) listed.push(registrationId);
          }
          let slot = 0;
          listed.forEach((registrationId) => {
            const player = (db.players || [])
              .filter(
                (item) =>
                  String(item.organization_id) === String(job.organization_id) &&
                  String(item.season_settings_id) === String(coachSeason.id) &&
                  String(item.external_registration_id) === registrationId
              )
              .sort((a, b) =>
                String(b.updated_at || '').localeCompare(String(a.updated_at || ''))
              )[0];
            if (!player) {
              unmatchedChildIdCount += 1;
              if (unmatchedChildIds.length < 200) {
                unmatchedChildIds.push({
                  coach_id: appliedCoach.id,
                  registration_id: registrationId.slice(0, 100),
                });
              }
              return;
            }
            slot += 1;
            db.coach_team_requests.push({
              id: mockId(),
              organization_id: job.organization_id,
              coach_id: appliedCoach.id,
              player_id: player.id,
              slot,
              created_at: now,
            });
            linkedChildren += 1;
          });
        }

        row.applied_at = now;
        row.applied_by = 'mock-admin-id';
      });

      const status =
        validationErrors.length > 0 || invalidRows > 0 || unmatchedChildIdCount > 0
          ? 'completed_with_warnings'
          : 'completed';
      const result = {
        status,
        staged_rows: (db.staging_import_rows || []).filter(
          (row) =>
            String(row.import_job_id) === String(p_import_job_id) && row.import_type === 'coaches'
        ).length,
        inserted_coaches: insertedCoaches,
        updated_coaches: updatedCoaches,
        invalid_rows: invalidRows,
        blocked_assignment_rows: 0,
        linked_children: linkedChildren,
        unmatched_child_id_count: unmatchedChildIdCount,
        unmatched_child_ids: unmatchedChildIds,
        validation_error_rows: validationErrors.length,
        total_applied_rows: (db.import_application_records || []).filter(
          (record) =>
            String(record.import_job_id) === String(p_import_job_id) &&
            record.import_type === 'coaches'
        ).length,
      };

      Object.assign(job, {
        status,
        processed_rows: result.total_applied_rows,
        progress_percent: 100,
        completed_at: now,
        error_summary: { rowErrors: validationErrors },
        warning_summary: {
          ...(job.warning_summary || {}),
          coach_finalize: result,
        },
      });

      saveDB(db);
      return { data: result, error: null };
    }

    if (name === 'rollback_coach_import_job') {
      const { p_import_job_id } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }

      const now = new Date().toISOString();
      const records = (db.import_application_records || []).filter(
        (record) =>
          String(record.import_job_id) === String(p_import_job_id) &&
          record.import_type === 'coaches' &&
          !record.rolled_back_at
      );
      if (records.length === 0) {
        return {
          data: null,
          error: { message: 'Import job has no coach application records to roll back' },
        };
      }

      let deletedCoaches = 0;
      let restoredCoaches = 0;

      records
        .slice()
        .reverse()
        .forEach((record) => {
          if (record.operation === 'inserted') {
            markMockDeleted(db, 'coaches', [tombstoneKey('coaches', { id: record.target_id })]);
            db.coaches = (db.coaches || []).filter(
              (coach) => String(coach.id) !== String(record.target_id)
            );
            // ON DELETE CASCADE: an inserted coach's links go with it.
            dropCoachLinks(db, (link) => String(link.coach_id) === String(record.target_id));
            deletedCoaches += 1;
          } else if (record.operation === 'updated') {
            const coach = (db.coaches || []).find(
              (item) => String(item.id) === String(record.target_id)
            );
            if (coach && record.previous_payload) {
              const { child_links: previousLinks, ...previousCoach } = record.previous_payload;
              Object.assign(coach, previousCoach, { updated_at: now });
              if (previousLinks) {
                // The links the import replaced: put back those whose player is still here.
                dropCoachLinks(db, (link) => String(link.coach_id) === String(record.target_id));
                previousLinks.forEach((link) => {
                  const player = (db.players || []).find(
                    (item) =>
                      String(item.id) === String(link.player_id) &&
                      String(item.organization_id) === String(job.organization_id)
                  );
                  if (player) {
                    db.coach_team_requests.push({
                      id: mockId(),
                      organization_id: job.organization_id,
                      coach_id: record.target_id,
                      player_id: link.player_id,
                      slot: link.slot,
                      created_at: now,
                    });
                  }
                });
              }
              restoredCoaches += 1;
            }
          }
          record.rolled_back_at = now;
          record.rolled_back_by = 'mock-admin-id';
        });

      const result = {
        status: 'rolled_back',
        deleted_coaches: deletedCoaches,
        restored_coaches: restoredCoaches,
        blocked_assigned_coaches: 0,
      };
      Object.assign(job, {
        status: 'needs_fix',
        warning_summary: {
          ...(job.warning_summary || {}),
          coach_rollback: result,
        },
      });

      saveDB(db);
      return { data: result, error: null };
    }

    if (name === 'finalize_field_import_job') {
      const { p_import_job_id, p_validation_errors } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }

      const validationErrors = Array.isArray(p_validation_errors) ? p_validation_errors : [];
      const now = new Date().toISOString();
      const stagedRows = (db.staging_import_rows || []).filter(
        (row) =>
          String(row.import_job_id) === String(p_import_job_id) &&
          row.import_type === 'fields' &&
          !row.applied_at &&
          (!row.validation_errors || row.validation_errors.length === 0)
      );

      db.locations = db.locations || [];
      db.fields = db.fields || [];
      db.field_subunits = db.field_subunits || [];
      db.practice_slots = db.practice_slots || [];
      db.game_slots = db.game_slots || [];
      db.import_application_records = db.import_application_records || [];

      let insertedLocations = 0;
      let insertedFields = 0;
      let insertedSubunits = 0;
      let insertedPracticeSlots = 0;
      let updatedPracticeSlots = 0;
      let insertedGameSlots = 0;
      let invalidRows = 0;
      // The practice slot a row updates, as the SQL finds it: the same field,
      // subunit (or none), weekday, start and valid-from (20261029010000 made
      // the mock update it, where it inserted a duplicate).
      const matchingPracticeSlot = (fieldId, subunitId, dayCode, startTime, from) =>
        db.practice_slots.find(
          (slot) =>
            String(slot.organization_id) === String(job.organization_id) &&
            String(slot.field_id) === String(fieldId) &&
            (subunitId
              ? String(slot.field_subunit_id) === String(subunitId)
              : !slot.field_subunit_id) &&
            String(slot.day_of_week).slice(0, 3) === dayCode &&
            String(slot.start_time).slice(0, 5) === String(startTime).slice(0, 5) &&
            String(slot.valid_from) === String(from)
        ) ?? null;

      const makeId = () => mockId();
      const boolFromText = (value, fallback = false) => {
        if (value === undefined || value === null || value === '') return fallback;
        return ['true', 't', 'yes', 'y', '1'].includes(String(value).trim().toLowerCase());
      };
      const ledger = (targetTable, target, operation, previousPayload = null) => {
        if (
          db.import_application_records.some(
            (record) =>
              String(record.import_job_id) === String(p_import_job_id) &&
              record.target_table === targetTable &&
              String(record.target_id) === String(target.id)
          )
        ) {
          return;
        }
        db.import_application_records.push({
          id: makeId(),
          organization_id: job.organization_id,
          import_job_id: p_import_job_id,
          import_type: 'fields',
          target_table: targetTable,
          target_id: target.id,
          operation,
          previous_payload: previousPayload,
          applied_payload: { ...target },
          applied_at: now,
          applied_by: 'mock-admin-id',
          rolled_back_at: null,
        });
      };

      // 20261029010000: the season a practice row's Division is named in, as the SQL chooses
      // it. As of 20261101010000 that is the job's own season, or, for a job made before jobs
      // carried one, the organization's active season; a completed season takes no import.
      const importSeason =
        (db.season_settings || []).find(
          (s) =>
            String(s.organization_id) === String(job.organization_id) &&
            (job.season_settings_id
              ? String(s.id) === String(job.season_settings_id)
              : s.status === 'active')
        ) ?? null;
      if (importSeason?.status === 'completed') {
        return {
          data: null,
          error: {
            code: '22023',
            message: `Season ${importSeason.id} is completed and takes no import`,
            details: 'season_completed',
          },
        };
      }
      if (importSeason && importSeason.status !== 'active') {
        return {
          data: null,
          error: seasonNotActiveError(importSeason.id, importSeason.status, 'Season'),
        };
      }
      const failRow = (row, error) => {
        invalidRows += 1;
        row.validation_errors = [{ ...error, source_row_number: row.source_row_number }];
      };

      stagedRows.forEach((row) => {
        const payload = row.normalized_payload || {};
        const locationName = String(payload.location || payload.location_name || '').trim();
        const fieldName = String(payload.name || payload.field || payload.field_name || '').trim();
        const slotType = String(payload.type || payload.slot_type || '').toLowerCase();
        const start = String(payload.start || payload.start_time || '').trim();
        const end = String(payload.end || payload.end_time || '').trim();
        const day = String(payload.day || payload.day_of_week || '')
          .trim()
          .toLowerCase();
        const validFrom = payload.valid_from || payload.start_date || '';
        const validUntil = payload.valid_until || payload.end_date || '';
        const slotDate = payload.slot_date || payload.date || validFrom || '';

        if (
          !locationName ||
          !fieldName ||
          !['practice', 'game'].includes(slotType) ||
          !start ||
          !end ||
          (slotType === 'practice' && (!day || !validFrom || !validUntil)) ||
          (slotType === 'game' && !slotDate)
        ) {
          invalidRows += 1;
          row.validation_errors = [
            {
              message: 'Field row is missing required location/field/slot data or slot window',
              source_row_number: row.source_row_number,
            },
          ];
          return;
        }

        // 20261029010000: a practice row's Division, within the season; an
        // unknown name fails the row before anything is written.
        let practiceDivisionId = null;
        const divisionText = String(payload.division || payload.division_name || '').trim();
        if (slotType === 'practice' && payload.division_id) {
          practiceDivisionId = payload.division_id;
        } else if (slotType === 'practice' && divisionText) {
          const division = (db.divisions || []).find(
            (d) =>
              String(d.organization_id) === String(job.organization_id) &&
              importSeason &&
              String(d.season_settings_id) === String(importSeason.id) &&
              String(d.name || '').toLowerCase() === divisionText.toLowerCase()
          );
          if (!division) {
            failRow(row, {
              message: importSeason
                ? `Practice row names division ${divisionText}, which season ${importSeason.name} does not have`
                : `Practice row names division ${divisionText}, but the organization has no season to find it in`,
              reason: 'division_unknown',
              division: divisionText,
            });
            return;
          }
          practiceDivisionId = division.id;
        }

        // 20261029010000: overlap and turnover on the same surface, refused
        // before anything is written (the twin of practice_slot_conflicts).
        if (slotType === 'practice') {
          const existingLocation = db.locations.find(
            (item) =>
              String(item.organization_id) === String(job.organization_id) &&
              String(item.name || '').toLowerCase() === locationName.toLowerCase()
          );
          const existingField =
            existingLocation &&
            db.fields.find(
              (item) =>
                String(item.organization_id) === String(job.organization_id) &&
                String(item.location_id) === String(existingLocation.id) &&
                String(item.name || '').toLowerCase() === fieldName.toLowerCase()
            );
          if (existingField) {
            const existingSubunit = payload.subunit
              ? (db.field_subunits.find(
                  (item) =>
                    String(item.field_id) === String(existingField.id) &&
                    String(item.label || '').toLowerCase() === String(payload.subunit).toLowerCase()
                ) ?? { id: '00000000-0000-0000-0000-000000000000' })
              : null;
            const clash = mockPracticeSlotConflict(db.practice_slots, {
              organizationId: job.organization_id,
              fieldId: existingField.id,
              fieldSubunitId: existingSubunit?.id ?? null,
              day: day.slice(0, 3),
              start,
              end,
              validFrom,
              validUntil,
              excludeSlotId:
                matchingPracticeSlot(
                  existingField.id,
                  existingSubunit?.id ?? null,
                  day.slice(0, 3),
                  start,
                  validFrom
                )?.id ?? null,
            });
            if (clash) {
              failRow(row, {
                message: `Practice slot ${day.slice(0, 3)} ${start}-${end} on ${locationName} ${fieldName} overlaps the practice slot at ${String(clash.start_time).slice(0, 5)}-${String(clash.end_time).slice(0, 5)} on the same ground`,
                reason: 'practice_slot_conflict',
                conflicting_slot_id: clash.id,
              });
              return;
            }
          }
        }

        let location = db.locations.find(
          (item) =>
            String(item.organization_id) === String(job.organization_id) &&
            String(item.name || '').toLowerCase() === locationName.toLowerCase()
        );
        if (!location) {
          location = {
            id: makeId(),
            organization_id: job.organization_id,
            name: locationName,
            address: payload.address || null,
            lighting_available: boolFromText(payload.lighting_available, false),
            created_at: now,
            updated_at: now,
          };
          db.locations.push(location);
          ledger('locations', location, 'inserted');
          insertedLocations += 1;
        }

        let field = db.fields.find(
          (item) =>
            String(item.organization_id) === String(job.organization_id) &&
            String(item.location_id) === String(location.id) &&
            String(item.name || '').toLowerCase() === fieldName.toLowerCase()
        );
        if (!field) {
          field = {
            id: makeId(),
            organization_id: job.organization_id,
            location_id: location.id,
            name: fieldName,
            surface_type: payload.surface_type || payload.surface || null,
            size: payload.size || null,
            supports_halves:
              Boolean(payload.subunit) || boolFromText(payload.supports_halves, false),
            max_age: payload.max_age || null,
            priority_rating: Number.parseInt(String(payload.priority_rating || '1'), 10) || 1,
            active: boolFromText(payload.active, true),
            created_at: now,
            updated_at: now,
          };
          db.fields.push(field);
          ledger('fields', field, 'inserted');
          insertedFields += 1;
        }

        let subunit = null;
        if (payload.subunit) {
          subunit = db.field_subunits.find(
            (item) =>
              String(item.field_id) === String(field.id) &&
              String(item.label || '').toLowerCase() === String(payload.subunit).toLowerCase()
          );
          if (!subunit) {
            subunit = {
              id: makeId(),
              organization_id: job.organization_id,
              field_id: field.id,
              label: String(payload.subunit),
              created_at: now,
              updated_at: now,
            };
            db.field_subunits.push(subunit);
            ledger('field_subunits', subunit, 'inserted');
            insertedSubunits += 1;
          }
        }

        const updatable =
          slotType === 'practice'
            ? matchingPracticeSlot(field.id, subunit?.id ?? null, day.slice(0, 3), start, validFrom)
            : null;
        if (updatable) {
          const previousSlot = { ...updatable };
          Object.assign(updatable, {
            end_time: end,
            capacity: Number.parseInt(String(payload.capacity || '1'), 10) || 1,
            valid_until: validUntil,
            label: payload.label || updatable.label || null,
            // A blank Division keeps the reservation, as the SQL's COALESCE.
            division_id: practiceDivisionId ?? updatable.division_id ?? null,
            updated_at: now,
          });
          ledger('practice_slots', updatable, 'updated', previousSlot);
          updatedPracticeSlots += 1;
        } else if (slotType === 'practice') {
          const slot = {
            id: makeId(),
            organization_id: job.organization_id,
            field_id: field.id,
            field_subunit_id: subunit?.id || null,
            day_of_week: day.slice(0, 3),
            start_time: start,
            end_time: end,
            capacity: Number.parseInt(String(payload.capacity || '1'), 10) || 1,
            valid_from: validFrom,
            valid_until: validUntil,
            label: payload.label || null,
            division_id: practiceDivisionId,
            created_at: now,
            updated_at: now,
          };
          db.practice_slots.push(slot);
          ledger('practice_slots', slot, 'inserted');
          insertedPracticeSlots += 1;
        } else {
          const slot = {
            id: makeId(),
            organization_id: job.organization_id,
            field_id: field.id,
            division_id: payload.division_id || null,
            slot_date: slotDate,
            start_time: start,
            end_time: end,
            week_index: Number.parseInt(String(payload.week_index || '1'), 10) || 1,
            capacity: Number.parseInt(String(payload.capacity || '1'), 10) || 1,
            created_at: now,
            updated_at: now,
          };
          db.game_slots.push(slot);
          ledger('game_slots', slot, 'inserted');
          insertedGameSlots += 1;
        }

        row.applied_at = now;
        row.applied_by = 'mock-admin-id';
      });

      const status =
        validationErrors.length > 0 || invalidRows > 0 ? 'completed_with_warnings' : 'completed';
      const result = {
        status,
        staged_rows: (db.staging_import_rows || []).filter(
          (row) =>
            String(row.import_job_id) === String(p_import_job_id) && row.import_type === 'fields'
        ).length,
        inserted_locations: insertedLocations,
        updated_locations: 0,
        inserted_fields: insertedFields,
        updated_fields: 0,
        inserted_field_subunits: insertedSubunits,
        inserted_practice_slots: insertedPracticeSlots,
        updated_practice_slots: updatedPracticeSlots,
        inserted_game_slots: insertedGameSlots,
        updated_game_slots: 0,
        invalid_rows: invalidRows,
        validation_error_rows: validationErrors.length,
        total_applied_rows: (db.import_application_records || []).filter(
          (record) =>
            String(record.import_job_id) === String(p_import_job_id) &&
            record.import_type === 'fields'
        ).length,
      };

      Object.assign(job, {
        status,
        processed_rows: result.total_applied_rows,
        progress_percent: 100,
        completed_at: now,
        error_summary: { rowErrors: validationErrors },
        warning_summary: {
          ...(job.warning_summary || {}),
          field_finalize: result,
        },
      });

      saveDB(db);
      return { data: result, error: null };
    }

    if (name === 'finalize_field_availability_import_job') {
      const { p_import_job_id, p_validation_errors } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) return { data: null, error: { message: 'Import job not found' } };
      const now = new Date().toISOString();
      const stagedRows = (db.staging_import_rows || []).filter(
        (row) =>
          String(row.import_job_id) === String(p_import_job_id) &&
          row.import_type === 'field_availability' &&
          !row.applied_at
      );
      db.field_availability_profiles = db.field_availability_profiles || [];
      db.field_availability_profile_formats = db.field_availability_profile_formats || [];
      db.field_blackout_windows = db.field_blackout_windows || [];
      db.field_equipment_requirements = db.field_equipment_requirements || [];
      db.field_availability_scenarios = db.field_availability_scenarios || [];
      db.field_availability_scenario_members = db.field_availability_scenario_members || [];
      db.import_application_records = db.import_application_records || [];

      const parseMonthWindows = (text) => {
        const t = String(text || '').toLowerCase();
        const out = [];
        if (/\baug(ust)?\b/.test(t)) out.push(['2026-08-01', '2026-08-31']);
        if (/\bsep(t|tember)?\b/.test(t)) out.push(['2026-09-01', '2026-09-30']);
        if (/\boct(ober)?\b/.test(t)) out.push(['2026-10-01', '2026-10-31']);
        if (/\bnov(ember)?\b/.test(t)) out.push(['2026-11-01', '2026-11-30']);
        return out;
      };
      const norm = (v) =>
        String(v || '')
          .trim()
          .toLowerCase()
          .replace(/[-\s]+/g, '_');
      const normApproval = (v, record) => {
        const n = norm(v);
        if (['approved', 'pending', 'not_approved', 'not_applicable'].includes(n)) return n;
        if (['notapproved'].includes(n)) return 'not_approved';
        if (['potential', 'conditional'].includes(norm(record))) return 'pending';
        return 'approved';
      };
      const normRecord = (v) => {
        const n = norm(v);
        return ['active', 'inactive', 'potential', 'conditional', 'excluded'].includes(n)
          ? n
          : 'active';
      };
      const normReq = (v) => {
        const n = norm(v);
        if (
          [
            'required',
            'recommended',
            'blocked',
            'not_approved',
            'needs_purchase',
            'available',
          ].includes(n)
        )
          return n;
        if (['needs_purchase', 'needssturdygoals', 'needs_sturdy_goals'].includes(n))
          return 'needs_purchase';
        if (['needed'].includes(n)) return 'required';
        return n || null;
      };

      let inserted = 0;
      let invalid = 0;
      let formats = 0;
      let blackouts = 0;
      let reqs = 0;
      let members = 0;
      let unresolved = 0;

      /**
       * The SQL's field resolution, in JavaScript: a case-insensitive
       * location/field_name match inside the job's organisation, oldest field
       * first, first match wins.
       *
       * **This arm previously did not resolve at all** -- it wrote
       * `field_id: null` on every profile it created, unconditionally, so in
       * mock mode 100% of imported profiles were field-less while the SQL
       * resolved most of them. The two arms were not two implementations of
       * one contract; one of them had no implementation.
       *
       * `created_at` is the SQL's first ORDER BY key and is NOT NULL there;
       * seeded mock fields may carry none, so a missing value sorts last and
       * the id breaks the remaining tie. Any case that depends on which of two
       * same-named fields wins must seed `created_at` on both, on both arms.
       */
      const resolveFieldId = (location, fieldName) => {
        const lc = String(location ?? '').toLowerCase();
        const fc = String(fieldName ?? '').toLowerCase();
        // **Locations are matched by NAME only, and fields by organisation.**
        // That is the SQL's shape exactly -- `fields f JOIN locations l ON
        // l.id = f.location_id WHERE f.organization_id = <job org> AND
        // lower(l.name) = ... AND lower(f.name) = ...` puts the tenant filter
        // on the field, not on the location. Filtering both here read as
        // harmless extra safety and was not: it made the field-side filter
        // unreachable, so removing it from this arm changed no test while the
        // same removal in the SQL would leak another organisation's pitch.
        const locIds = new Set(
          (db.locations || [])
            .filter((l) => String(l.name ?? '').toLowerCase() === lc)
            .map((l) => String(l.id))
        );
        if (locIds.size === 0) return null;
        const matches = (db.fields || []).filter(
          (f) =>
            String(f.organization_id) === String(job.organization_id) &&
            locIds.has(String(f.location_id)) &&
            String(f.name ?? '').toLowerCase() === fc
        );
        if (matches.length === 0) return null;
        matches.sort((a, b) => {
          const at = a.created_at ?? '\uffff';
          const bt = b.created_at ?? '\uffff';
          if (at !== bt) return at < bt ? -1 : 1;
          return String(a.id) < String(b.id) ? -1 : 1;
        });
        return matches[0].id;
      };

      stagedRows.forEach((row) => {
        const payload = row.normalized_payload || {};
        // **Trimmed, because `import_payload_text` btrims every value it
        // returns and the SQL resolves and stores the trimmed form.** This arm
        // used the raw value, so `"Alder Park "` resolved against real Supabase
        // and was refused as field_unresolved in mock and E2E mode -- the two
        // arms disagreeing on the very contract they were made to share. The
        // production edge function also trims when it stages, so this matters
        // for rows staged any other way, which is every test in this suite.
        const payloadText = (value) => {
          const text = value === null || value === undefined ? '' : String(value).trim();
          return text === '' ? null : text;
        };
        const location = payloadText(payload.location);
        const fieldName = payloadText(payload.field_name) || payloadText(payload.name);
        const af = payload.available_from;
        const au = payload.available_until;
        const t1 = af ? Date.parse(af) : NaN;
        const t2 = au ? Date.parse(au) : NaN;
        const tph = payload.teams_per_hour ? parseInt(payload.teams_per_hour, 10) : null;
        const atph = payload.aggregate_teams_per_hour
          ? parseInt(payload.aggregate_teams_per_hour, 10)
          : null;
        const rowErrors = [];
        if (
          !location ||
          !fieldName ||
          !af ||
          !au ||
          Number.isNaN(t1) ||
          Number.isNaN(t2) ||
          t2 < t1 ||
          (tph !== null && tph < 1) ||
          (atph !== null && atph < 1)
        ) {
          rowErrors.push({
            message:
              'Availability row missing required location/field/date range or has invalid capacities',
            source_row_number: row.source_row_number,
          });
        }

        // **Resolve before anything is written, and refuse the row if it does
        // not resolve.** A profile that matches no field carries blackout
        // windows that no field-scoped query can attribute to ground; the row
        // is refused and left replayable instead. Same disposition, same
        // `reason` key, same counters AND the same prose as the SQL -- the
        // message below is asserted byte for byte on both arms, because that
        // claim used to be made in this comment and was false: the SQL built
        // its names with `%L`, which single-quotes and doubles apostrophes.
        // See
        // supabase/migrations/20260908000000_field_availability_profile_field_resolution.sql
        // for why refusing beats creating it and marking it.
        let fieldId = null;
        if (location && fieldName) {
          fieldId = resolveFieldId(location, fieldName);
          if (!fieldId) {
            unresolved += 1;
            rowErrors.push({
              message:
                `No field named "${fieldName}" at location "${location}" in this organization -- ` +
                'import or create the field first, or correct the spelling, then re-run the import.',
              reason: 'field_unresolved',
              location,
              field_name: fieldName,
              source_row_number: row.source_row_number,
            });
          }
        }

        if (rowErrors.length > 0) {
          invalid += 1;
          row.validation_errors = rowErrors;
          return;
        }
        const profile = {
          id: mockId(),
          organization_id: job.organization_id,
          season_label: payload.season_label || 'Unspecified Season',
          field_id: fieldId,
          location,
          field_name: fieldName,
          surface_type: payload.surface_type || null,
          record_status: normRecord(payload.record_status),
          approval_status: normApproval(payload.approval_status, payload.record_status),
          available_from: af,
          available_until: au,
          availability_rule: payload.availability_rule || null,
          teams_per_hour: tph,
          aggregate_teams_per_hour: atph,
          capacity_basis: payload.capacity_basis || null,
          lighted: payload.lighted || null,
          restroom_potty: payload.restroom_potty || null,
          goal_status: payload.goal_status || null,
          use_context: payload.use_context || null,
          day_constraints: payload.day_constraints || null,
          move_to_location: payload.move_to_location || null,
          current_app_import_status: payload.current_app_import_status || null,
          notes: payload.notes || null,
          created_at: now,
          updated_at: now,
        };
        db.field_availability_profiles.push(profile);
        if (payload.primary_format) {
          db.field_availability_profile_formats.push({
            id: mockId(),
            organization_id: job.organization_id,
            profile_id: profile.id,
            format_code: payload.primary_format,
            format_quantity: parseInt(payload.format_quantity || '1', 10),
            format_order: 1,
          });
          formats += 1;
        }
        if (payload.secondary_format) {
          db.field_availability_profile_formats.push({
            id: mockId(),
            organization_id: job.organization_id,
            profile_id: profile.id,
            format_code: payload.secondary_format,
            format_quantity: parseInt(payload.format_quantity || '1', 10),
            format_order: 2,
          });
          formats += 1;
        }
        parseMonthWindows(payload.blackout_months).forEach(([from, to]) => {
          db.field_blackout_windows.push({
            id: mockId(),
            organization_id: job.organization_id,
            profile_id: profile.id,
            blackout_from: from,
            blackout_until: to,
            reason: String(payload.blackout_months),
          });
          blackouts += 1;
        });
        if (payload.goal_equipment || payload.goal_status) {
          db.field_equipment_requirements.push({
            id: mockId(),
            organization_id: job.organization_id,
            profile_id: profile.id,
            goal_equipment: payload.goal_equipment || null,
            requirement_status: normReq(payload.goal_status),
            notes: null,
          });
          reqs += 1;
        }
        if (payload.scenario_name) {
          let scenario = db.field_availability_scenarios.find(
            (s) =>
              String(s.organization_id) === String(job.organization_id) &&
              s.season_label === (payload.season_label || 'Unspecified Season') &&
              s.name === payload.scenario_name
          );
          if (!scenario) {
            scenario = {
              id: mockId(),
              organization_id: job.organization_id,
              season_label: payload.season_label || 'Unspecified Season',
              name: payload.scenario_name,
              exclusivity_group: payload.scenario_group || null,
              is_active: false,
              created_at: now,
            };
            db.field_availability_scenarios.push(scenario);
          }
          db.field_availability_scenario_members.push({
            id: mockId(),
            organization_id: job.organization_id,
            scenario_id: scenario.id,
            profile_id: profile.id,
            membership_status: 'included',
            created_at: now,
          });
          members += 1;
        }
        db.import_application_records.push({
          id: mockId(),
          organization_id: job.organization_id,
          import_job_id: p_import_job_id,
          import_type: 'field_availability',
          target_table: 'field_availability_profiles',
          target_id: profile.id,
          operation: 'inserted',
          previous_payload: null,
          applied_payload: { ...profile },
          applied_at: now,
          applied_by: 'mock-admin-id',
          rolled_back_at: null,
        });
        row.applied_at = now;
        row.applied_by = 'mock-admin-id';
        // Clear the refusal a previous run may have left, exactly as the SQL
        // does: a replayed row that keeps its field_unresolved entry reads as
        // applied AND refused at once.
        row.validation_errors = [];
        inserted += 1;
      });
      const status =
        (Array.isArray(p_validation_errors) && p_validation_errors.length) || invalid > 0
          ? 'completed_with_warnings'
          : 'completed';
      Object.assign(job, {
        status,
        completed_at: now,
        progress_percent: 100,
        // **Accumulated, as the SQL does** (`COALESCE(processed_rows,0) + …`).
        // Overwriting was unreachable while a job was only ever finalized once;
        // the replay this PR introduces reaches it, and the two arms would then
        // report different progress for the same job.
        processed_rows: (Number(job.processed_rows) || 0) + inserted,
        // The SQL writes this summary and this arm did not, so an operator
        // reading the JOB rather than the RPC result learned nothing about a
        // refused row in mock mode.
        warning_summary: {
          ...(job.warning_summary || {}),
          availability_finalize: { invalid_rows: invalid, unresolved_field_rows: unresolved },
        },
      });
      saveDB(db);
      return {
        data: {
          status,
          inserted_profiles: inserted,
          inserted_formats: formats,
          inserted_blackouts: blackouts,
          inserted_requirements: reqs,
          inserted_scenario_members: members,
          invalid_rows: invalid,
          unresolved_field_rows: unresolved,
        },
        error: null,
      };
    }

    if (name === 'rollback_field_availability_import_job') {
      const { p_import_job_id } = params || {};
      const job = (db.import_jobs || []).find((item) => item.id === p_import_job_id);
      if (!job) return { data: null, error: { message: 'Import job not found' } };
      const now = new Date().toISOString();
      const records = (db.import_application_records || []).filter(
        (r) =>
          String(r.import_job_id) === String(p_import_job_id) &&
          r.import_type === 'field_availability' &&
          !r.rolled_back_at
      );
      records.forEach((record) => {
        // Every table here is a hard delete, so every one needs the tombstone
        // `getDB()`'s re-merge respects -- the profile by its own id, the four
        // children by `profile_id`. `rollback_field_import_job`'s `drop()`
        // helper is the same contract; this sibling filtered without it.
        const dropByProfile = (table, column) => {
          const doomed = (db[table] || []).filter(
            (row) => String(row[column]) === String(record.target_id)
          );
          if (doomed.length === 0) return;
          markMockDeleted(
            db,
            table,
            doomed.map((row) => tombstoneKey(table, row))
          );
          db[table] = (db[table] || []).filter(
            (row) => String(row[column]) !== String(record.target_id)
          );
        };
        dropByProfile('field_availability_profiles', 'id');
        dropByProfile('field_availability_profile_formats', 'profile_id');
        dropByProfile('field_blackout_windows', 'profile_id');
        dropByProfile('field_equipment_requirements', 'profile_id');
        dropByProfile('field_availability_scenario_members', 'profile_id');
        record.rolled_back_at = now;
      });
      const receipt = { deleted_profiles: records.length };
      job.status = 'needs_fix';
      job.warning_summary = { ...job.warning_summary, availability_rollback: receipt };
      saveDB(db);
      return { data: { status: 'rolled_back', ...receipt }, error: null };
    }

    if (name === 'rollback_field_import_job') {
      const { p_import_job_id } = params || {};
      const job = (db.import_jobs || []).find(
        (item) => String(item.id) === String(p_import_job_id)
      );
      if (!job) {
        return { data: null, error: { message: 'Import job not found' } };
      }

      const now = new Date().toISOString();
      const rollbackOrg = job.organization_id;
      // **Org-scoped, as the SQL is.** Every other read in this arm goes
      // through `owned()` below; this one selected on the job id and the
      // import type alone, so a ledger row belonging to another organisation
      // but carrying this job id would be processed here and skipped in
      // Postgres. The hunk that introduced org-scoping is the place to close
      // the one read it left out.
      const records = (db.import_application_records || []).filter(
        (record) =>
          String(record.import_job_id) === String(p_import_job_id) &&
          String(record.organization_id) === String(rollbackOrg) &&
          record.import_type === 'fields' &&
          !record.rolled_back_at
      );
      if (records.length === 0) {
        return {
          data: null,
          error: { message: 'Import job has no field application records to roll back' },
        };
      }

      /** Rows of `table` belonging to this job's organisation. */
      const owned = (table) =>
        (db[table] || []).filter((row) => String(row.organization_id) === String(rollbackOrg));

      let deletedLocations = 0;
      let deletedFields = 0;
      let deletedSubunits = 0;
      let deletedPracticeSlots = 0;
      let deletedGameSlots = 0;
      let restoredRecords = 0;
      /** @type {Array<Record<string, any>>} */
      const blocked = [];
      const order = {
        game_slots: 1,
        practice_slots: 2,
        field_subunits: 3,
        fields: 4,
        locations: 5,
      };

      // **The guards this arm did not have at all.** The SQL refused a field
      // whose ground was booked -- badly, on two tables of six, which is
      // LIVE-3 -- and the mock refused nothing: it deleted every inserted row
      // unconditionally and returned a hard-coded `blocked_records: 0`. That
      // is not two implementations of one contract drifting, it is one
      // implementation and a placeholder that agreed with a broken result,
      // the same shape LIVE-2 found in the availability import. A parity
      // mechanism assumes both arms exist.
      //
      // The field guard is `mockFieldBookings`, the module-scope producer the
      // other two field RPCs read, called with `after = null` because a
      // rollback removes the ground outright and no date applies. It is NOT a
      // third list.
      /** @param {Record<string, any>} record */
      const blockedReason = (record) => {
        if (record.target_table === 'game_slots') {
          // **Both CASCADE columns, matching the SQL and the practice arm one
          // branch down.** `game_assignments` reaches a slot through
          // `game_slot_id` AND `slot_id`, and this read only the first.
          const inUse = owned('game_assignments').some(
            (ga) =>
              String(ga.game_slot_id) === String(record.target_id) ||
              String(ga.slot_id) === String(record.target_id)
          );
          return inUse ? { reason: 'game_slot_in_use' } : null;
        }
        if (record.target_table === 'practice_slots') {
          const inUse = owned('practice_assignments').some(
            (pa) =>
              String(pa.slot_id) === String(record.target_id) ||
              String(pa.practice_slot_id) === String(record.target_id)
          );
          return inUse ? { reason: 'practice_slot_in_use' } : null;
        }
        if (record.target_table === 'field_subunits') {
          // A COMPLETE cut of the subunit closure, not a narrower guard:
          // `practice_slots.field_subunit_id` is the only edge into it, and
          // `practice_assignments` hangs off the slot. See the migration
          // header and docs/sql/20260909000000_smoke.sql section 2.
          const inUse = owned('practice_slots').some(
            (ps) => String(ps.field_subunit_id) === String(record.target_id)
          );
          return inUse ? { reason: 'subunit_in_use' } : null;
        }
        if (record.target_table === 'fields') {
          const affected = mockFieldBookings(db, rollbackOrg, record.target_id, null);
          return affected.length > 0
            ? { reason: 'bookings_exist', affected_count: affected.length }
            : null;
        }
        if (record.target_table === 'locations') {
          const inUse = owned('fields').some(
            (f) => String(f.location_id) === String(record.target_id)
          );
          return inUse ? { reason: 'location_has_fields' } : null;
        }
        return undefined;
      };

      /** @type {{ code: string, message: string } | null} */
      let fatal = null;

      records
        .slice()
        .sort((a, b) => (order[a.target_table] || 99) - (order[b.target_table] || 99))
        .forEach((record) => {
          if (fatal) return;
          if (record.operation === 'inserted') {
            const refusal = blockedReason(record);
            if (refusal === undefined) {
              // **The arm that used to be missing, on both runners.** Falling
              // through here stamped the ledger `{deleted: true}` for a table
              // nothing had deleted from. Defensive rather than reachable
              // through the apply path, and the SQL raises 22023 for the same
              // reason: a ledger that disagrees with its own import type must
              // not be half rolled back.
              fatal = {
                code: '22023',
                message: `rollback_field_import_job cannot undo an insert into ${record.target_table}; the field import applies only locations, fields, field_subunits, practice_slots and game_slots (record ${record.id})`,
              };
              return;
            }
            if (refusal !== null) {
              // `kind`/`id`, the names the affected rows of the other two
              // field RPCs already carry, and the names
              // `field_bookings_digest` counts by.
              blocked.push({
                kind: record.target_table,
                id: record.target_id,
                ...refusal,
              });
              // Left replayable: `rolled_back_at` stays unset, so clearing the
              // booking and re-running rolls this record back.
              return;
            }
            // **A hard delete that does not TOMBSTONE resurrects.**
            // `getDB()` rebuilds from `initialMockData` and `mergeSource` only
            // adds or updates, so a filtered-out row that is part of the seed
            // comes back on the next read -- and `initialMockData` seeds
            // locations, fields, game_slots and practice_slots, which is every
            // arm of this switch. The sibling `destroy()` in
            // `admin_delete_field` calls `markMockDeleted` for exactly this
            // reason and has a plant of its own; this helper was written
            // without it, so the rollback reported `deleted_fields: 1` for a
            // seeded field that was still there on the next `getMockData`.
            // Reproduced before it was fixed. Same contract as the sibling.
            const drop = (table) => {
              const doomed = (db[table] || []).filter(
                (item) =>
                  String(item.id) === String(record.target_id) &&
                  String(item.organization_id) === String(rollbackOrg)
              );
              if (doomed.length === 0) return;
              const ids = new Set(doomed.map((item) => String(item.id)));
              markMockDeleted(
                db,
                table,
                doomed.map((item) => tombstoneKey(table, item))
              );
              db[table] = (db[table] || []).filter((item) => !ids.has(String(item.id)));
            };
            if (record.target_table === 'game_slots') {
              drop('game_slots');
              deletedGameSlots += 1;
            } else if (record.target_table === 'practice_slots') {
              drop('practice_slots');
              deletedPracticeSlots += 1;
            } else if (record.target_table === 'field_subunits') {
              drop('field_subunits');
              deletedSubunits += 1;
            } else if (record.target_table === 'fields') {
              drop('fields');
              deletedFields += 1;
            } else {
              drop('locations');
              deletedLocations += 1;
            }
            record.rolled_back_at = now;
            record.rolled_back_by = 'mock-admin-id';
            record.rollback_payload = { deleted: true };
            return;
          }

          if (record.operation !== 'updated') return;

          // **The restore, which this arm reported and never performed.**
          // `restored_records` was the literal `0` and no column was ever put
          // back, so an operator rolling back an import that UPDATED an
          // existing field kept the imported values in the mock and got the
          // originals in Postgres. Nothing diverged loudly because nothing
          // read it: the counter agreed with an empty implementation.
          const previous = record.previous_payload || {};
          const target = (db[record.target_table] || []).find(
            (item) =>
              String(item.id) === String(record.target_id) &&
              String(item.organization_id) === String(rollbackOrg)
          );
          // **Each column carries the DEFAULT its SQL twin restores it
          // with.** The migration writes `COALESCE((v_previous->>'active')
          // ::boolean, true)` and four more like it; mapping every missing key
          // to `null` here made a payload with no `active` restore a field the
          // UI reads as inactive under the mock and active in Postgres -- the
          // same class of divergence this PR exists to remove. `null` is the
          // default only where the SQL's `->>` or `NULLIF(..., '')` genuinely
          // yields NULL.
          const restored = (value, fallback) =>
            value === '' || value === undefined || value === null ? fallback : value;
          const RESTORE_COLUMNS = {
            locations: { name: null, address: null, lighting_available: false },
            fields: {
              location_id: null,
              name: null,
              surface_type: null,
              size: null,
              supports_halves: false,
              max_age: null,
              priority_rating: 1,
              active: true,
            },
            practice_slots: {
              field_id: null,
              field_subunit_id: null,
              day_of_week: null,
              start_time: null,
              end_time: null,
              capacity: 1,
              valid_from: null,
              valid_until: null,
              label: null,
            },
            game_slots: {
              field_id: null,
              division_id: null,
              slot_date: null,
              start_time: null,
              end_time: null,
              week_index: null,
              capacity: 1,
            },
          };
          const columns = RESTORE_COLUMNS[record.target_table];
          if (columns === undefined) {
            // `field_subunits` is genuinely absent: the apply path inserts a
            // subunit or leaves it, and never updates one, which is why this
            // union is four where the insert union above is five.
            fatal = {
              code: '22023',
              message: `rollback_field_import_job cannot restore an update to ${record.target_table}; the field import updates only locations, fields, practice_slots and game_slots (record ${record.id})`,
            };
            return;
          }
          if (target) {
            for (const [column, fallback] of Object.entries(columns)) {
              target[column] = restored(previous[column], fallback);
            }
            // 20261029010000: the reservation the import replaced comes back; a
            // snapshot without the key keeps the slot's, and a division deleted
            // since restores none.
            if (record.target_table === 'practice_slots' && 'division_id' in previous) {
              target.division_id =
                (db.divisions || []).some(
                  (d) =>
                    String(d.id) === String(previous.division_id) &&
                    String(d.organization_id) === String(rollbackOrg)
                ) && previous.division_id
                  ? previous.division_id
                  : null;
            }
            target.updated_at = now;
          }
          record.rolled_back_at = now;
          record.rolled_back_by = 'mock-admin-id';
          record.rollback_payload = previous;
          restoredRecords += 1;
        });

      if (fatal) {
        return { data: null, error: { code: fatal.code, message: fatal.message } };
      }

      const result = {
        status: blocked.length > 0 ? 'completed_with_warnings' : 'rolled_back',
        deleted_locations: deletedLocations,
        deleted_fields: deletedFields,
        deleted_field_subunits: deletedSubunits,
        deleted_practice_slots: deletedPracticeSlots,
        deleted_game_slots: deletedGameSlots,
        restored_records: restoredRecords,
        blocked_records: blocked.length,
        // **Bounded here as in the database.** The SQL writes
        // `field_bookings_digest(v_blocked)` into warning_summary and the
        // audit row and RETURNS the whole list, because one job's ledger can
        // hold a row per CSV line. Writing the raw array into the stored
        // summary while the database wrote a digest is the divergence
        // PR #378's review found one refusal path along.
        blocked: mockFieldBookingsDigest(blocked),
      };
      Object.assign(job, {
        status: blocked.length > 0 ? 'completed_with_warnings' : 'needs_fix',
        warning_summary: {
          ...(job.warning_summary || {}),
          field_rollback: result,
        },
      });

      saveDB(db);
      // The caller renders every refusal, so it gets all of them.
      return { data: { ...result, blocked }, error: null };
    }

    if (name === 'admin_delete_coaches') {
      const { p_coach_ids } = params || {};
      const ids = (p_coach_ids || []).map(String);
      if (ids.length === 0) {
        return { data: null, error: { message: 'p_coach_ids must be a non-empty array' } };
      }

      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const idSet = new Set(ids);
      const targets = (db.coaches || []).filter((coach) => idSet.has(String(coach.id)));
      const orgIds = new Set(targets.map((coach) => String(coach.organization_id)));
      if (orgIds.size !== 1) {
        return {
          data: null,
          error: { message: 'coaches must belong to exactly one organization' },
        };
      }
      const orgId = [...orgIds][0];
      const coachDeleteReadOnly = completedSeasonRefusal(db, targets);
      if (coachDeleteReadOnly) return coachDeleteReadOnly;
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === orgId &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied: admin role required' } };
      }

      // 8.8: unassignment is END-DATING, through the single writer's twin.
      // Every team naming a deleted coach in either column or in an open row.
      const affectedTeams = (db.teams || [])
        .filter(
          (team) =>
            idSet.has(String(team.coach_id)) ||
            (team.assistant_coach_ids || []).some((coachId) => idSet.has(String(coachId))) ||
            (db.team_coach_assignments || []).some(
              (row) =>
                String(row.team_id) === String(team.id) &&
                row.effective_to == null &&
                idSet.has(String(row.coach_id))
            )
        )
        .sort((a, b) => String(a.id).localeCompare(String(b.id)));
      for (const team of affectedTeams) {
        const result = await mockSetTeamCoaches(
          db,
          team,
          idSet.has(String(team.coach_id)) ? null : (team.coach_id ?? null),
          (team.assistant_coach_ids || []).filter((coachId) => !idSet.has(String(coachId))),
          mockToday(),
          'admin_delete_coaches',
          session?.user?.id
        );
        if (result.error) return { data: null, error: result.error };
      }
      const droppedRequests = (db.coach_team_requests || []).filter((row) =>
        idSet.has(String(row.coach_id))
      );
      markMockDeleted(
        db,
        'coach_team_requests',
        droppedRequests.map((row) => tombstoneKey('coach_team_requests', row))
      );
      db.coach_team_requests = (db.coach_team_requests || []).filter(
        (row) => !idSet.has(String(row.coach_id))
      );
      const before = (db.coaches || []).length;
      const droppedCoaches = (db.coaches || []).filter((coach) => idSet.has(String(coach.id)));
      markMockDeleted(
        db,
        'coaches',
        droppedCoaches.map((coach) => tombstoneKey('coaches', coach))
      );
      db.coaches = (db.coaches || []).filter((coach) => !idSet.has(String(coach.id)));
      const count = before - db.coaches.length;

      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: orgId,
        user_id: session?.user?.id,
        action: 'coach.deleted',
        resource_type: 'coach',
        metadata: { coach_count: count, coach_ids: ids },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: count, error: null };
    }

    if (name === 'admin_update_coach_status') {
      const { p_organization_id, p_coach_id, p_status } = params || {};
      const validStatuses = new Set(['active', 'pending-confirmation', 'inactive', 'interested']);
      if (!validStatuses.has(p_status)) {
        return { data: null, error: { message: `invalid coach status: ${p_status}` } };
      }

      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied: admin role required' } };
      }

      const coach = (db.coaches || []).find(
        (item) =>
          String(item.id) === String(p_coach_id) &&
          String(item.organization_id) === String(p_organization_id)
      );
      if (!coach) {
        return { data: null, error: { message: 'Coach not found in organization' } };
      }
      const coachStatusReadOnly = completedSeasonRefusal(db, [coach]);
      if (coachStatusReadOnly) return coachStatusReadOnly;

      const assignedTeamCount = (db.teams || []).filter(
        (team) =>
          String(team.organization_id) === String(p_organization_id) &&
          String(team.coach_id) === String(p_coach_id)
      ).length;
      if (['inactive', 'interested'].includes(p_status) && assignedTeamCount > 0) {
        return {
          data: null,
          error: { message: `Cannot set an assigned coach to status ${p_status}` },
        };
      }

      const previousStatus = coach.status;
      coach.status = p_status;
      coach.updated_at = new Date().toISOString();
      db.audit_log = db.audit_log || [];
      if (previousStatus !== p_status) {
        db.audit_log.push({
          id: mockId(),
          organization_id: p_organization_id,
          user_id: session?.user?.id,
          action:
            previousStatus === 'interested' && p_status === 'active'
              ? 'coach.promoted'
              : 'coach.status_updated',
          resource_type: 'coach',
          resource_id: p_coach_id,
          metadata: {
            coach_id: p_coach_id,
            previous_status: previousStatus,
            status: p_status,
            assigned_team_count: assignedTeamCount,
          },
          created_at: new Date().toISOString(),
        });
      }
      saveDB(db);
      return {
        data: {
          coach_id: p_coach_id,
          organization_id: p_organization_id,
          previous_status: previousStatus,
          status: p_status,
          changed: previousStatus !== p_status,
        },
        error: null,
      };
    }

    if (name === 'admin_assign_team_coach') {
      const { p_organization_id, p_team_id, p_coach_id, p_effective_on } = params || {};
      const effectiveOn = p_effective_on || mockToday();
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied: admin role required' } };
      }

      const team = (db.teams || []).find(
        (item) =>
          String(item.id) === String(p_team_id) &&
          String(item.organization_id) === String(p_organization_id)
      );
      if (!team) {
        return { data: null, error: { message: 'Team not found in organization' } };
      }
      const coachScheduleRefused = scheduleWriteRefusal(db, 'teams', [team]);
      if (coachScheduleRefused) return coachScheduleRefused;

      const previousCoachId = team.coach_id || null;
      if (p_coach_id) {
        const coach = (db.coaches || []).find(
          (item) =>
            String(item.id) === String(p_coach_id) &&
            String(item.organization_id) === String(p_organization_id)
        );
        if (!coach) {
          return { data: null, error: { message: 'Coach not found in organization' } };
        }
        if (!['active', 'pending-confirmation'].includes(String(coach.status))) {
          return {
            data: null,
            error: { message: 'Coach must be active or pending-confirmation before assignment' },
          };
        }
        // 20261108010000: a team's coach is of the team's season.
        const coachSeasonRefusal = coachTeamSeasonRefusal(db, p_coach_id, p_team_id);
        if (coachSeasonRefusal) return coachSeasonRefusal;

        const otherAssignments = (db.teams || []).filter(
          (item) =>
            String(item.organization_id) === String(p_organization_id) &&
            String(item.coach_id) === String(p_coach_id) &&
            String(item.id) !== String(p_team_id)
        );
        if (!coach.can_coach_multiple_teams && otherAssignments.length > 0) {
          return { data: null, error: { message: 'Coach is already assigned to another team' } };
        }
      }

      if (String(previousCoachId || '') === String(p_coach_id || '')) {
        return {
          data: {
            team_id: p_team_id,
            organization_id: p_organization_id,
            previous_coach_id: previousCoachId,
            coach_id: p_coach_id || null,
            changed: false,
          },
          error: null,
        };
      }

      // 8.8: through the single writer's twin; assistants left as they are.
      const written = await mockSetTeamCoaches(
        db,
        team,
        p_coach_id || null,
        null,
        effectiveOn,
        'admin_assign_team_coach',
        session?.user?.id
      );
      if (written.error) return { data: null, error: written.error };
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: p_organization_id,
        user_id: session?.user?.id,
        action: p_coach_id
          ? previousCoachId
            ? 'team.coach_swapped'
            : 'team.coach_assigned'
          : 'team.coach_unassigned',
        resource_type: 'team',
        resource_id: p_team_id,
        metadata: {
          team_id: p_team_id,
          previous_coach_id: previousCoachId,
          coach_id: p_coach_id || null,
          effective_on: effectiveOn,
        },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return {
        data: {
          team_id: p_team_id,
          organization_id: p_organization_id,
          previous_coach_id: previousCoachId,
          coach_id: p_coach_id || null,
          effective_on: effectiveOn,
          changed: true,
        },
        error: null,
      };
    }

    if (name === 'persist_evaluation_run') {
      return { data: { id: mockId('eval-') }, error: null };
    }

    if (name === 'get_latest_team_runs_per_division') {
      // Org/season scope, then defer to the shared mirror of the SQL DISTINCT ON
      // (newest run per division; empty-results runs skipped; selectedProgramId →
      // first team's division/division_id) so mock and tests share one contract.
      const orgId = params?.p_organization_id;
      const seasonId = params?.p_season_settings_id ?? null;
      const runs = (db.scheduler_runs || []).filter(
        (run) =>
          run.run_type === 'team' &&
          String(run.organization_id) === String(orgId) &&
          (seasonId === null ||
            String(run.season_settings_id) === String(seasonId) ||
            String(run.season_id) === String(seasonId))
      );
      return { data: selectLatestTeamRunsPerDivision(runs), error: null };
    }

    if (name === 'admin_remove_member') {
      const { p_organization_id, p_profile_id } = params || {};
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      if (String(session?.user?.id) === String(p_profile_id)) {
        return { data: null, error: { message: 'Cannot remove yourself' } };
      }
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied: admin role required' } };
      }
      const target = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.profile_id) === String(p_profile_id)
      );
      if (!target) return { data: null, error: { message: 'Member not found' } };
      if (ADMIN_ROLES.includes(target.role)) {
        const adminCount = (db.organization_members || []).filter(
          (item) =>
            String(item.organization_id) === String(p_organization_id) &&
            ADMIN_ROLES.includes(item.role)
        ).length;
        if (adminCount <= 1) {
          return { data: null, error: { message: 'Cannot remove the last admin' } };
        }
      }
      db.organization_members = (db.organization_members || []).filter(
        (item) =>
          !(
            String(item.organization_id) === String(p_organization_id) &&
            String(item.profile_id) === String(p_profile_id)
          )
      );
      markMockDeleted(db, 'organization_members', [tombstoneKey('organization_members', target)]);
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: p_organization_id,
        user_id: session?.user?.id,
        action: 'member.removed',
        resource_type: 'organization_member',
        resource_id: p_profile_id,
        metadata: { removed_role: target.role },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: null, error: null };
    }

    if (name === 'admin_change_member_role') {
      const { p_organization_id, p_profile_id, p_role } = params || {};
      // As the SQL, in its order: the arguments (23502), then its whitelist,
      // which refuses parent and player (20261024010000), then the admin check.
      if (!p_organization_id || !p_profile_id) {
        return {
          data: null,
          error: {
            message: `${p_organization_id ? 'p_profile_id' : 'p_organization_id'} is required`,
            code: '23502',
          },
        };
      }
      if (!ASSIGNABLE_ROLES.includes(p_role)) {
        return { data: null, error: { message: `invalid role: ${p_role}`, code: '22023' } };
      }
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied: admin role required' } };
      }
      const target = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(p_organization_id) &&
          String(item.profile_id) === String(p_profile_id)
      );
      if (!target) return { data: null, error: { message: 'Member not found' } };
      if (ADMIN_ROLES.includes(target.role) && !ADMIN_ROLES.includes(p_role)) {
        const adminCount = (db.organization_members || []).filter(
          (item) =>
            String(item.organization_id) === String(p_organization_id) &&
            ADMIN_ROLES.includes(item.role)
        ).length;
        if (adminCount <= 1) {
          return { data: null, error: { message: 'Cannot demote the last admin' } };
        }
      }
      const previousRole = target.role;
      target.role = p_role;
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: p_organization_id,
        user_id: session?.user?.id,
        action: 'member.role_changed',
        resource_type: 'organization_member',
        resource_id: p_profile_id,
        metadata: { previous_role: previousRole, new_role: p_role },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: null, error: null };
    }

    if (name === 'admin_cancel_game_assignment') {
      const { p_assignment_id } = params || {};
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const assignment = (db.game_assignments || []).find(
        (a) => String(a.id) === String(p_assignment_id)
      );
      if (!assignment) return { data: null, error: { message: 'Game assignment not found' } };
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(assignment.organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied' } };
      }
      // 20261119010000: a Published game is cancelled only after changes to it are allowed.
      const gamePublishedRefused = publishedRpcRefusal(db, { kind: 'cancel', id: p_assignment_id });
      if (gamePublishedRefused) return gamePublishedRefused;
      const gameCancelRefused = scheduleWriteRefusal(db, 'game_assignments', [assignment]);
      if (gameCancelRefused) return gameCancelRefused;
      db.game_assignments = (db.game_assignments || []).filter(
        (a) => String(a.id) !== String(p_assignment_id)
      );
      markMockDeleted(db, 'game_assignments', [tombstoneKey('game_assignments', assignment)]);
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: assignment.organization_id,
        user_id: session?.user?.id,
        action: 'game.cancelled',
        resource_type: 'game_assignment',
        resource_id: p_assignment_id,
        metadata: {},
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: null, error: null };
    }

    if (name === 'admin_cancel_practice_assignment') {
      const { p_assignment_id } = params || {};
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const assignment = (db.practice_assignments || []).find(
        (a) => String(a.id) === String(p_assignment_id)
      );
      if (!assignment) return { data: null, error: { message: 'Practice assignment not found' } };
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(assignment.organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied' } };
      }
      const practiceCancelRefused = scheduleWriteRefusal(db, 'practice_assignments', [assignment]);
      if (practiceCancelRefused) return practiceCancelRefused;
      db.practice_assignments = (db.practice_assignments || []).filter(
        (a) => String(a.id) !== String(p_assignment_id)
      );
      markMockDeleted(db, 'practice_assignments', [
        tombstoneKey('practice_assignments', assignment),
      ]);
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: assignment.organization_id,
        user_id: session?.user?.id,
        action: 'practice.cancelled',
        resource_type: 'practice_assignment',
        resource_id: p_assignment_id,
        metadata: {},
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: null, error: null };
    }

    if (name === 'admin_update_team') {
      const { p_team_id, p_patch } = params || {};
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const team = (db.teams || []).find((t) => String(t.id) === String(p_team_id));
      if (!team) return { data: null, error: { message: 'Team not found' } };
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(team.organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied: admin role required' } };
      }
      const teamUpdateRefused = scheduleWriteRefusal(db, 'teams', [team]);
      if (teamUpdateRefused) return teamUpdateRefused;
      const patch = p_patch || {};
      const allowed = ['name', 'notes'];
      for (const key of Object.keys(patch)) {
        if (!allowed.includes(key)) {
          return { data: null, error: { message: `Disallowed patch key: ${key}` } };
        }
      }
      if (Object.keys(patch).length === 0) {
        return { data: null, error: { message: 'p_patch must contain at least one field' } };
      }
      if ('name' in patch) {
        const nextName = String(patch.name || '').trim();
        if (!nextName) {
          return { data: null, error: { message: 'team name must not be empty' } };
        }
        const duplicate = (db.teams || []).some(
          (t) =>
            String(t.division_id) === String(team.division_id) &&
            String(t.id) !== String(p_team_id) &&
            String(t.name) === nextName
        );
        if (duplicate) {
          return {
            data: null,
            error: { message: `a team named "${nextName}" already exists in this division` },
          };
        }
        team.name = nextName;
      }
      if ('notes' in patch) team.notes = patch.notes;
      team.updated_at = new Date().toISOString();
      db.audit_log = db.audit_log || [];
      db.audit_log.push({
        id: mockId(),
        organization_id: team.organization_id,
        user_id: session?.user?.id,
        action: 'team.updated',
        resource_type: 'teams',
        resource_id: p_team_id,
        metadata: { patch },
        created_at: new Date().toISOString(),
      });
      saveDB(db);
      return { data: { id: p_team_id }, error: null };
    }

    if (name === 'admin_delete_team') {
      const { p_team_id } = params || {};
      const session =
        typeof window !== 'undefined'
          ? JSON.parse(sessionStorage.getItem('__MOCK_SESSION__') || 'null')
          : null;
      const team = (db.teams || []).find((t) => String(t.id) === String(p_team_id));
      if (!team) return { data: null, error: { message: 'Team not found' } };
      const member = (db.organization_members || []).find(
        (item) =>
          String(item.organization_id) === String(team.organization_id) &&
          String(item.profile_id) === String(session?.user?.id)
      );
      if (!ADMIN_ROLES.includes(String(member?.role || ''))) {
        return { data: null, error: { message: 'Access denied: admin role required' } };
      }
      // 20261119010000: a team with a Published game is deleted only after changes to its games are allowed.
      const teamPublishedRefused = publishedRpcRefusal(db, { kind: 'team', id: p_team_id });
      if (teamPublishedRefused) return teamPublishedRefused;
      const teamDeleteRefused = scheduleWriteRefusal(db, 'teams', [team]);
      if (teamDeleteRefused) return teamDeleteRefused;
      // As 20261108020000 (20261022030000 with the TIME TBD rows counted; that is 20261021030000
      // without RSVPs or team chat): the
      // team's practice exceptions are withdrawn, audited and archived, each
      // series is audited as cancelled, players lose the team id, and
      // team.deleted records what each table lost. Every row the database's
      // cascade removes is removed and tombstoned here too, so the mock never
      // shows a deleted team's dependants.
      const sameTeam = (value) => String(value) === String(p_team_id);
      const now = new Date().toISOString();
      const userId = session?.user?.id ?? null;
      db.audit_log = db.audit_log || [];
      const audit = (action, resourceType, resourceId, metadata) =>
        db.audit_log.push({
          id: mockId(),
          organization_id: team.organization_id,
          user_id: userId,
          action,
          resource_type: resourceType,
          resource_id: resourceId,
          metadata,
          created_at: now,
        });
      const cascadeDoomed = (table, matches) => {
        const doomed = (db[table] || []).filter(matches);
        if (doomed.length === 0) return doomed;
        markMockDeleted(
          db,
          table,
          doomed.map((row) => tombstoneKey(table, row))
        );
        db[table] = (db[table] || []).filter((row) => !matches(row));
        return doomed;
      };

      const seriesIds = new Set(
        (db.practice_assignments || []).filter((a) => sameTeam(a.team_id)).map((a) => String(a.id))
      );
      const ownException = (e) => sameTeam(e.team_id) || seriesIds.has(String(e.assignment_id));
      const withdrawn = [];
      for (const exception of db.practice_exceptions || []) {
        if (!ownException(exception) || exception.withdrawn_at) continue;
        exception.withdrawn_at = now;
        exception.withdrawn_by = userId;
        withdrawn.push({ ...exception });
        audit('practice.exception_withdrawn', 'practice_exception', exception.id, {
          reason: 'team_deleted',
          team_id: p_team_id,
          assignment_id: exception.assignment_id,
          row: { ...exception },
        });
      }
      const archived = cascadeDoomed('practice_exceptions', ownException).map((row) => ({
        ...row,
      }));
      for (const run of db.scheduler_runs || []) {
        const mine = archived.filter((row) => String(row.run_id) === String(run.id));
        if (mine.length === 0) continue;
        run.results = {
          ...(run.results || {}),
          archived_exceptions: [...(run.results?.archived_exceptions || []), ...mine],
        };
      }
      const series = cascadeDoomed('practice_assignments', (a) => sameTeam(a.team_id));
      for (const before of series) {
        const ofSeries = (row) => String(row.assignment_id) === String(before.id);
        audit('practice.cancelled', 'practice_assignments', before.id, {
          reason: 'team_deleted',
          team_id: p_team_id,
          assignment_id: before.id,
          before,
          withdrawn_exception_ids: withdrawn.filter(ofSeries).map((row) => row.id),
          archived_exceptions: archived.filter(ofSeries),
        });
      }

      const playerIds = (db.players || [])
        .filter((player) => sameTeam(player.team_id))
        .map((player) => player.id)
        .sort();
      for (const player of db.players || []) {
        if (sameTeam(player.team_id)) player.team_id = null;
      }
      const counts = {
        practice_exceptions_deleted: archived.length,
        practice_assignments_deleted: series.length,
        // 20261122010000 (F11 decision D5): the scores of the team's games go first and are counted. A property before
        // the games' own, so it reads them while they still stand.
        game_scores_deleted: cascadeDoomed('game_scores', (score) =>
          (db.game_assignments || []).some(
            (a) =>
              String(a.id) === String(score.game_id) &&
              (sameTeam(a.home_team_id) || sameTeam(a.away_team_id))
          )
        ).length,
        game_assignments_deleted: cascadeDoomed(
          'game_assignments',
          (a) => sameTeam(a.home_team_id) || sameTeam(a.away_team_id)
        ).length,
        team_players_deleted: cascadeDoomed('team_players', (tp) => sameTeam(tp.team_id)).length,
        team_coach_assignments_deleted: cascadeDoomed('team_coach_assignments', (a) =>
          sameTeam(a.team_id)
        ).length,
        team_calendar_tokens_deleted: cascadeDoomed('team_calendar_tokens', (t) =>
          sameTeam(t.team_id)
        ).length,
        // 20261108020000: the TIME TBD rows (as the practice team, or either side of a game).
        schedule_tbd_deleted: cascadeDoomed(
          'schedule_tbd',
          (row) => sameTeam(row.team_id) || sameTeam(row.home_team_id) || sameTeam(row.away_team_id)
        ).length,
        // 20261112010000: the practice preference rules the cascade takes.
        coach_practice_preferences_deleted: cascadeDoomed('coach_practice_preferences', (row) =>
          sameTeam(row.team_id)
        ).length,
      };
      db.teams = (db.teams || []).filter((t) => !sameTeam(t.id));
      markMockDeleted(db, 'teams', [tombstoneKey('teams', team)]);
      audit('team.deleted', 'teams', p_team_id, {
        name: team.name,
        division_id: team.division_id,
        ...counts,
        player_ids_unassigned: playerIds,
        withdrawn_exception_ids: withdrawn.map((row) => row.id),
        archived_exceptions: archived,
      });
      saveDB(db);
      return { data: null, error: null };
    }

    // No arm for this RPC. This used to return `{ data: null, error: null }`:
    // every unmocked write "succeeded" without happening, and an E2E run over
    // it passed. It now refuses the way PostgREST refuses a function it does
    // not have, so the missing arm is the failure a test sees.
    return unmockedRpcError(name);
  },
  functions: {
    invoke: async (name, options) => {
      if (name === 'import-validation' && options?.body?.import_type === 'games') {
        // The games arm (PR 6): its own request shape, staged by core's `stageScheduleChunk`, and the confirm with
        // its preview-stale check (`mockGameImport.js` says what is mirrored).
        const db = getDB();
        const storedSession =
          typeof window !== 'undefined' ? sessionStorage.getItem('__MOCK_SESSION__') : null;
        const currentUserId = storedSession
          ? JSON.parse(storedSession)?.user?.id || 'mock-admin-id'
          : null;
        const { wrote, ...answer } = handleGameImportFunction(db, options.body, {
          currentUserId,
          isOrgAdmin: (organizationId) =>
            ADMIN_ROLES.includes(
              String(
                (db.organization_members || []).find(
                  (item) =>
                    String(item.organization_id) === String(organizationId) &&
                    String(item.profile_id) === String(currentUserId)
                )?.role || ''
              )
            ),
        });
        if (wrote) saveDB(db);
        return answer;
      }
      if (name === 'import-validation' && options?.body?.import_type === 'practice_schedule') {
        // The practice schedule arm (PR 11): the whole file staged by core's `stagePracticeFile`
        // (`mockPracticeImport.js` says what is mirrored).
        const db = getDB();
        const storedSession =
          typeof window !== 'undefined' ? sessionStorage.getItem('__MOCK_SESSION__') : null;
        const currentUserId = storedSession
          ? JSON.parse(storedSession)?.user?.id || 'mock-admin-id'
          : null;
        const { wrote, ...answer } = handlePracticeImportFunction(db, options.body, {
          currentUserId,
          isOrgAdmin: (organizationId) =>
            ADMIN_ROLES.includes(
              String(
                (db.organization_members || []).find(
                  (item) =>
                    String(item.organization_id) === String(organizationId) &&
                    String(item.profile_id) === String(currentUserId)
                )?.role || ''
              )
            ),
        });
        if (wrote) saveDB(db);
        return answer;
      }
      if (name === 'import-validation') {
        const body = options?.body || {};
        const aliases = HEADER_ALIASES;
        const requiredFields = {
          players: ['first_name', 'last_name', 'date_of_birth'],
          coaches: ['full_name', 'email'],
          practice_preferences: ['email'],
          fields: ['location', 'name', 'type', 'start', 'end'],
          field_availability: [
            'season_label',
            'location',
            'name',
            'available_from',
            'available_until',
          ],
        };
        // As the Edge Function does: the alias, else the header lower-cased
        // and trimmed (the allowlist and the finalizers read that key).
        const normalizeHeader = (header) => {
          const lower = String(header).toLowerCase().trim();
          return aliases[lower] || lower;
        };
        // The cleaner the Edge function calls (utils/importRows.js, twin of _shared/import-rows.ts).
        const sanitize = (value) => sanitizeImportText(value);

        const validatedData = [];
        const stagedRows = [];
        const stagedImportRows = [];
        const validationErrors = [];
        const required = requiredFields[body.import_type] || [];

        // As the Edge Function does: people imports drop sensitive columns,
        // then keep only the allowlisted ones (the finalizer's keys, team
        // placement, the organization's declared fields), before anything is
        // validated or staged.
        const schemaRow = (getDB().organization_schemas || []).find(
          (item) =>
            String(item.organization_id) === String(body.organization_id) &&
            item.entity_type === ALLOWLIST_ENTITY_TYPES[body.import_type]
        );
        const declaredFields = Object.keys(schemaRow?.schema_definition || {});
        // As the Edge Function does (R5): a player's natural age is counted in the season the
        // finalizer attaches divisions to (the mock's active one), and no birth key is staged.
        // E1: the season the job adds to (its own, else the organization's active one).
        // As the Edge Function does: the rule and its revision come from one read, which also
        // stamps the job; the ages below are counted from what it returned and nothing else.
        let ageRule = null;
        if (body.import_type === 'players') {
          const ruleDb = getDB();
          ageRule = ageRuleForImport(
            ruleDb,
            body.organization_id,
            body.import_job_id ?? null,
            (body.row_offset || 0) === 0
          );
          saveDB(ruleDb);
        }
        const importSeasonRow = ageRule?.season ?? null;
        filterImportRows(
          body.import_type,
          canonicalizeForUpload(body.import_type, body.rows || []),
          declaredFields
        ).forEach((rawRow, index) => {
          const normalized = normalizeImportRow(rawRow, normalizeHeader, sanitize);
          // As the Edge Function does: a declared field whose header is also
          // a global alias is carried under its own identity too.
          let row = withDeclaredColumns(
            body.import_type,
            body.import_type === 'coaches' ? composeFullName(normalized, sanitize) : normalized,
            rawRow,
            normalizeHeader,
            declaredFields,
            sanitize
          );
          if (body.import_type === 'players') {
            // Never read from the file, as the Edge Function does.
            const rest = { ...row };
            delete rest.natural_age;
            const naturalAge = importNaturalAge({
              ageGroup: ['age group', 'age_group', 'age']
                .map((key) => rest[key])
                .find((value) => value != null && String(value).trim() !== ''),
              dob: rest.date_of_birth,
              seasonYear: importSeasonRow?.season_year ?? null,
              cutoffMode: importSeasonRow?.age_cutoff_mode ?? null,
              cutoffMonth: importSeasonRow?.age_cutoff_month ?? null,
              cutoffDay: importSeasonRow?.age_cutoff_day ?? null,
              // As the Edge Function does (20261111010000): the season's divisions with a
              // birth-date window, so a birth date in one counts as that division's age.
              divisions: ageRule?.divisions ?? [],
            });
            row = naturalAge === null ? rest : { ...rest, natural_age: String(naturalAge) };
          }

          required.forEach((field) => {
            if (!row[field]) {
              validationErrors.push({
                row: index + 1,
                field,
                message: `Missing required field: ${field}`,
              });
            }
          });

          // E3c: a registration id, and each value within its range (utils/importEvaluations.js,
          // the Edge Function's rules).
          if (body.import_type === 'evaluations') {
            validateEvaluationRow(row).forEach((error) => {
              validationErrors.push({
                row: index + 1,
                field: error.field,
                message: error.message,
              });
            });
          }

          if (body.import_type === 'players' && row.date_of_birth) {
            const dob = new Date(row.date_of_birth);
            if (Number.isNaN(dob.getTime())) {
              validationErrors.push({
                row: index + 1,
                field: 'date_of_birth',
                message: 'Invalid date format',
              });
            }
          }

          const hasRowError = validationErrors.some((error) => error.row === index + 1);
          if (!hasRowError) {
            validatedData.push(row);
            if (body.import_type === 'players' && body.import_job_id) {
              stagedRows.push({
                id: mockId(),
                organization_id: body.organization_id,
                import_job_id: body.import_job_id,
                source_row_number: (body.row_offset || 0) + index + 1,
                raw_payload: withoutBirthKeys('players', rawRow, normalizeHeader),
                normalized_payload: withoutBirthKeys('players', row, normalizeHeader),
                validation_errors: [],
                created_at: new Date().toISOString(),
              });
            } else if (body.import_type !== 'players' && body.import_job_id) {
              stagedImportRows.push({
                id: mockId(),
                organization_id: body.organization_id,
                import_job_id: body.import_job_id,
                import_type: body.import_type,
                source_row_number: (body.row_offset || 0) + index + 1,
                raw_payload: rawRow,
                normalized_payload: row,
                validation_errors: [],
                created_at: new Date().toISOString(),
              });
            }
          }
        });

        if (stagedRows.length > 0 || stagedImportRows.length > 0) {
          const db = getDB();
          if (stagedRows.length > 0) {
            const rowNumbers = new Set(stagedRows.map((row) => String(row.source_row_number)));
            const supersededPlayers = (db.staging_players || []).filter(
              (row) =>
                String(row.import_job_id) === String(body.import_job_id) &&
                rowNumbers.has(String(row.source_row_number))
            );
            // A re-stage REPLACES the previous rows for these row numbers with
            // new ids. Without the tombstone the superseded rows come back
            // beside their replacements and the job stages each row twice.
            markMockDeleted(
              db,
              'staging_players',
              supersededPlayers.map((row) => tombstoneKey('staging_players', row))
            );
            db.staging_players = (db.staging_players || []).filter(
              (row) =>
                String(row.import_job_id) !== String(body.import_job_id) ||
                !rowNumbers.has(String(row.source_row_number))
            );
            db.staging_players.push(...stagedRows);
          }
          if (stagedImportRows.length > 0) {
            const rowNumbers = new Set(
              stagedImportRows.map((row) => String(row.source_row_number))
            );
            const supersededRows = (db.staging_import_rows || []).filter(
              (row) =>
                String(row.import_job_id) === String(body.import_job_id) &&
                rowNumbers.has(String(row.source_row_number))
            );
            markMockDeleted(
              db,
              'staging_import_rows',
              supersededRows.map((row) => tombstoneKey('staging_import_rows', row))
            );
            db.staging_import_rows = (db.staging_import_rows || []).filter(
              (row) =>
                String(row.import_job_id) !== String(body.import_job_id) ||
                !rowNumbers.has(String(row.source_row_number))
            );
            db.staging_import_rows.push(...stagedImportRows);
          }
          saveDB(db);
        }

        return {
          data: {
            status: 'success',
            import_type: body.import_type,
            total_rows: body.rows?.length || 0,
            valid_rows: validatedData.length,
            error_rows: validationErrors.length,
            staged_rows: stagedRows.length + stagedImportRows.length,
            validated_data: validatedData,
            validation_errors: validationErrors,
          },
          error: null,
        };
      }
      // Return a plausible empty success for any edge function call
      return { data: null, error: null };
    },
  },
};
