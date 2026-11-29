/**
 * Edge Function: auto-scheduler
 *
 * Phase 8 — Intelligent Auto-Scheduler.
 * Runs a Hill Climbing optimization loop on the server, scoring candidates
 * via `_shared/engines/scoring-engine.ts` and persisting the best result via
 * the persist_evaluation_run RPC.
 *
 * That engine used to be described here as "the isomorphic scoring-engine",
 * which was never true and hid a real divergence for months. It is a second,
 * narrower implementation of `packages/core`'s `evaluatePracticeSchedule`
 * (core publishes thirteen top-level keys, this one six), written separately
 * because an Edge Function cannot import `packages/core`. What the two arms
 * actually promise each other is stated and enforced in
 * `tests/scoringEngineDrift.test.js`, which runs both over one vector table.
 *
 * Security: JWT auth, org membership verification, rate limiting, IDOR prevention.
 * Governance: Every run produces an evaluation_run record and audit trail.
 *
 * The lock (8.6 PR 3b PR 7, operator ruling 2): every practice already
 * assigned is locked. This function loads the season's current
 * `practice_assignments` itself, AS THE CALLER through RLS, locks every row,
 * refuses the run if the client's `lockedAssignments` disagrees, and places
 * only roster teams with no row -- never a team whose series is TIME TBD
 * (decision 4). It returns only those new placements. A live `relocated`
 * exception's slot is held season-wide (8.6 3b PR 11d-0). See
 * `_shared/engines/practice-lock.ts` and `_shared/engines/auto-scheduler-solver.ts`.
 *
 * The date model (M4.8, `docs/PLAN_SOLVER_DATE_MODEL.md`): every run slot is
 * dated from the store -- its first and last date and its wall window, the
 * daylight pass's own reading (`toDaylightSlot`) -- and the solver judges
 * dated occupancy: a new placement is live from `max(slot first date,
 * liveFrom)`, a locked row inside its own range. `liveFrom` is today on the
 * season's clock, the date the daylight pass judges from, and the response
 * carries it so the page writes the range the solver judged (Q7). A slot the
 * solver cannot date refuses the run (422 `SLOT_DATING_UNREADABLE`, Q3); the
 * page's payload is unchanged (§3.6).
 *
 * Practice preference rules (Phase D C1; 8.6 PR 3b PR 8, plan §4 and §5 decision 3): the
 * `coach_practice_preferences` rules in force (one row, one rule for one team), with coaches from
 * `team_coach_assignments` current on the season's date, are loaded here -- AS THE CALLER through
 * RLS, never from the request body. Every rule for a team, asked by one of its coaches and in
 * window, is judged against each practice: a `must` rule is a hard filter on new placements (a
 * team it leaves with no legal slot is unplaced with reason `coach-preference`, naming the rules);
 * a `prefer` rule is a lexicographic tiebreak, fewer unmet rules first. Locked rows are never
 * judged; keep-current rules keep what the team's saved practices hold. A failed or partial read
 * refuses the run. See `_shared/engines/coach-preference-load.ts`.
 *
 * Daylight (8.9 PR 6, plan §3): each venue's `lighting_available` and
 * coordinates are loaded by `fieldId` (fields -> locations) -- AS THE CALLER
 * through RLS, never from the request body; a failed read refuses the run.
 * The solver's post-pass flags each NEW placement that has a date past
 * `floor(sunset)` on unlit ground and keeps it whole (past sunset is flagged,
 * never blocked: owner, 2026-10-27; it used to truncate there and call the
 * remainder TIME TBD, D8); an unlit venue with no coordinates is flagged and
 * counted, not refused (D4); a locked row past sunset is reported with a
 * proposed fix, never changed.
 * See `_shared/engines/practice-daylight.ts`.
 *
 * Portable-lighting overrides (8.9 D14 PR C): approved
 * `practice_lighting_overrides` on the run's slots, loaded as the caller
 * through RLS and never from the body, exempt their dates from the daylight
 * pass. A failed read refuses the run; a partial read (a coach sees only the
 * slots they coach) only removes exemptions, so it fails safe and runs, and
 * the response and audit say whose view it was (`lightingOverrideRead`). See
 * `_shared/engines/practice-lighting-overrides.ts`.
 *
 * Division reservations (D2, migration 20261029010000): each run slot's
 * `practice_slots.division_id` and each team's division, loaded as the caller
 * through RLS and never from the body. A reserved slot is its division's only,
 * and a division with a reserved slot in the run uses only those
 * (`checkHardConstraints`); locked rows are never judged. A failed read, or a
 * run slot the read does not return, refuses the run (503
 * `SLOT_RESERVATIONS_UNREADABLE`). See `_shared/engines/practice-reservations.ts`.
 *
 * Practices per division (Phase D PR B, migration 20261105010000): each team's
 * division says how many practices a week it gets and how long each is, read as
 * the caller through RLS and never from the body (503
 * `DIVISION_PRACTICE_SETTINGS_UNREADABLE` when it cannot be read in full). The
 * run places a team for the practices it is short of (its division's count less
 * the rows it holds), each on a different weekday and in a slot of the division's
 * length, and a practice it cannot place comes back unplaced with a reason, one
 * entry per missing practice (`practice-length`, `not-enough-days`, ...). A
 * division at one a week with no length runs as it did before. See
 * `_shared/engines/practice-division-settings.ts` and `practice-lock.ts`.
 *
 * Past sunset is flagged, never blocked (owner, 2026-10-27): the daylight pass
 * keeps a placement that runs past sunset on unlit ground whole and reports it in
 * `daylight.pastSunset` (it used to cut it short and call the rest TIME TBD).
 *
 * Three modes (Phase D PR D, `docs/changes/2026-10-27-phase-d-scheduling.md` section D), chosen by
 * the body's `mode`:
 *
 * - `solve` (the default, and what a body with no `mode` is): the run above -- the server searches,
 *   within its compute cap, and persists the evaluation run.
 * - `prepare`: loads every input exactly as `solve` does (the same reads, as the caller through
 *   RLS, the same refusals) and answers with the solver's input and a digest of it, for the
 *   browser's Web Worker (`frontend/src/workers/practiceOptimizer.worker.js`) to search for as
 *   long as it needs. It searches nothing, persists nothing and audits nothing but a refusal.
 * - `verify`: takes the worker's placements and that digest, LOADS EVERYTHING AGAIN ITSELF (the
 *   body carries no lock, preference, reservation, daylight or division setting that is read), and
 *   refuses 409 `INPUT_CHANGED` when the digest of what it loaded is not the one the worker
 *   searched. Otherwise it seats the placements in sorted order through the same `admissible` the
 *   search uses, runs the daylight pass, scores with `scoring-engine.ts`, persists the evaluation
 *   run, and answers in `solve`'s shape: the worker's result is a proposal, this is the check. A
 *   placement that fails is returned unplaced (`verify-refused`, with its rule), never dropped.
 *   See `verifyPracticePlacements` in `_shared/engines/auto-scheduler-solver.ts` and
 *   `_shared/engines/solver-input.ts`.
 */

import { serve } from 'https://deno.land/std@0.223.0/http/server.ts';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.45.3';
import {
  AutoSchedulerInputSchema,
  AutoSchedulerVerifySchema,
} from '../_shared/schemas/auto-scheduler.ts';
import { prepareTeam } from '../_shared/engines/practice-coaches.ts';
import { checkPracticeSeasonSlots } from '../_shared/engines/season-availability.ts';
import {
  loadCoachPreferenceContext,
  seasonCalendarDate,
  seasonRunDate,
} from '../_shared/engines/coach-preference-load.ts';
import { loadVenueDaylight, toDaylightSlot } from '../_shared/engines/practice-daylight.ts';
import { loadLightingOverrides } from '../_shared/engines/practice-lighting-overrides.ts';
import {
  applySlotReservations,
  loadSlotReservations,
} from '../_shared/engines/practice-reservations.ts';
import {
  CPU_CAP_MS,
  runPracticeOptimizer,
  SLOT_DATING_UNREADABLE,
  undatableSlotIds,
  unitIdOf,
  verifyPracticePlacements,
  type OptimizerResult,
  type PracticeSolverInput,
  type VerifyRefusal,
} from '../_shared/engines/auto-scheduler-solver.ts';
import {
  checkSolverInputDigest,
  digestEncodedInput,
  encodeSolverInput,
  INPUT_CHANGED,
  SOLVER_INPUT_UNENCODABLE,
} from '../_shared/engines/solver-input.ts';
import {
  crossCheckLockedAssignments,
  describeLockMismatch,
  loadSeasonPracticeLock,
  outsideHoldsFor,
  planTeamsForRun,
  TEAM_HOLDS_UNREADABLE,
  TIME_TBD_EXCLUDED_REASON,
} from '../_shared/engines/practice-lock.ts';
import {
  applyPracticeSettings,
  loadTeamPracticeSettings,
} from '../_shared/engines/practice-division-settings.ts';
import { anchorWallTimes, describeAnchorFailure } from '../_shared/timing/anchorWallTimes.ts';
import { readSeasonTimezone } from '../_shared/timing/seasonSettings.ts';
import {
  createUserClient,
  getUserFromRequest,
  verifyOrgAdmin,
  verifyOrgMembership,
  corsHeaders,
  jsonResponse,
  recordAudit,
  recordAuditNow,
  auditErrorText,
} from '../_shared/auth.ts';
import { checkRateLimit } from '../_shared/rateLimit.ts';
import { persistEvaluationRun } from '../_shared/evaluation-run.ts';
import { edgeLogger, logFailure, logRequest, withFailureLogging } from '../_shared/logtail.ts';

// ---------------------------------------------------------------------------
// HTTP handler
// ---------------------------------------------------------------------------

const handler = withFailureLogging('auto-scheduler', async (req, logCtx) => {
  // The request's start, for the compute cap (`CPU_CAP_MS`): the platform's
  // 2 s of CPU is per request, so the cap runs from here, not from the search.
  const requestStartedAt = Date.now();

  // 1. CORS Preflight
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  // The lock is read AS THE CALLER (RLS decides), never with the service role.
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY')!;
  const supabase = createClient(supabaseUrl, serviceKey);
  // Every audit row is written AS THE CALLER: `record_audit_event` attributes
  // it to auth.uid(), which the service role does not have.
  const auditClient = createUserClient(req, supabaseUrl, anonKey);

  try {
    // 2. Auth
    const user = await getUserFromRequest(req, supabase);
    if (!user) {
      return jsonResponse({ error: 'Unauthorized' }, 401);
    }

    // 3. Rate limiting (10 req/min — optimizer is expensive)
    const {
      allowed,
      remaining: _remaining,
      retryAfterMs,
    } = checkRateLimit(user.id, {
      maxRequests: 10,
      windowMs: 60_000,
    });
    if (!allowed) {
      return jsonResponse({ error: 'Rate limit exceeded', retryAfterMs }, 429);
    }

    // 4. Parse & validate body
    let body: unknown;
    try {
      body = await req.json();
    } catch {
      return jsonResponse({ error: 'Invalid JSON body' }, 400);
    }

    const parseResult = AutoSchedulerInputSchema.safeParse(body);
    if (!parseResult.success) {
      return jsonResponse({ error: 'Validation failed', details: parseResult.error.format() }, 400);
    }

    const input = parseResult.data;

    // 4b. `verify` carries its claims (the worker's placements and digest) beside the same body a
    //     `solve` sends; they are checked below, never read as inputs.
    let verifyClaims: ReturnType<typeof AutoSchedulerVerifySchema.parse> | null = null;
    if (input.mode === 'verify') {
      const verifyParse = AutoSchedulerVerifySchema.safeParse(body);
      if (!verifyParse.success) {
        return jsonResponse(
          { error: 'Validation failed', details: verifyParse.error.format() },
          400
        );
      }
      verifyClaims = verifyParse.data;
    }

    // 5. Organization membership check (IDOR prevention)
    const isMember = await verifyOrgMembership(supabase, user.id, input.organizationId);
    if (!isMember) {
      return jsonResponse({ error: 'Not authorized for this organization' }, 403);
    }
    logCtx.organizationId = input.organizationId;

    // 5a. The lock is scoped by season (the writer's scope: teams whose
    //     division belongs to it). Without a season id this function cannot
    //     know which rows are locked, so it refuses rather than guess one.
    if (!input.seasonSettingsId) {
      return jsonResponse(
        {
          error:
            'A season is required: the practices already assigned in it are locked, and ' +
            'without one they cannot be read.',
          code: 'SEASON_REQUIRED_FOR_LOCK',
        },
        422
      );
    }
    const seasonSettingsId = input.seasonSettingsId;
    const scope = await createUserClient(req, supabaseUrl, anonKey).rpc(
      'get_season_availability_exclusions',
      {
        p_organization_id: input.organizationId,
        p_season_settings_id: seasonSettingsId,
      }
    );
    const availability = checkPracticeSeasonSlots(scope, input.slots);
    if (availability) {
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: { reason: availability.code, seasonSettingsId },
      });
      return jsonResponse(
        { error: availability.error, code: availability.code },
        availability.status
      );
    }

    // 5b. Place every slot on the SEASON's clock, before anything calls
    //     `new Date()` on it (LIVE-7).
    //
    // The zone is read from `season_settings` here rather than taken from the
    // request body. The body used to carry `timezone` and this file contained
    // zero occurrences of the string, so every practice instant was a function
    // of the Deno runtime's zone -- UTC on the edge -- instead of the season's.
    // Reading it server-side makes it authoritative as well as read; see
    // `_shared/timing/seasonSettings.ts`.
    //
    // This runs AFTER the membership check, so a caller cannot probe another
    // organization's season by sending its id.
    const season = await readSeasonTimezone(supabase, input.organizationId, seasonSettingsId);
    if (season.errored) {
      logRequest(logCtx, 'error', 'Auto-scheduler could not read the season timezone', {
        orgId: input.organizationId,
        seasonSettingsId,
        message: season.message,
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error: "The season's timezone could not be read, so practice times cannot be placed.",
          code: 'SEASON_SETTINGS_UNREADABLE',
        },
        503
      );
    }

    const anchored = anchorWallTimes(input.slots, season.timezone, 'slots');
    if (anchored.blocking.length > 0) {
      // A season with no timezone makes every slot unplaceable, so this is the
      // normal shape of the failure rather than an edge case. It is refused
      // with a reason code, never scheduled against a guessed zone.
      const failure = describeAnchorFailure(anchored.blocking);
      logRequest(logCtx, 'error', 'Auto-scheduler refused: slots could not be placed', {
        orgId: input.organizationId,
        timezone: season.timezone,
        slotCount: input.slots.length,
        refusedCount: anchored.blocking.length,
        byCode: failure.byCode,
      });
      // `recordAuditNow`, not `recordAudit`: this path returns immediately,
      // and `recordAudit` is fire-and-forget returning `void`, so awaiting it
      // waits for nothing and the isolate can be frozen before the insert
      // lands. A refusal is the audit row most worth keeping.
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: {
          reason: failure.code,
          byCode: failure.byCode,
          refusedCount: anchored.blocking.length,
          slotCount: input.slots.length,
        },
      });
      await edgeLogger.flush();
      return jsonResponse(failure, 422);
    }

    // 5c. THE LOCK (plan §3). Load the season's current practice_assignments
    //     as the calling user, through RLS, and lock every row.
    const lock = await loadSeasonPracticeLock(createUserClient(req, supabaseUrl, anonKey), {
      organizationId: input.organizationId,
      seasonSettingsId,
    });
    if (!lock.ok) {
      logRequest(logCtx, 'error', 'Auto-scheduler could not read the practice lock', {
        orgId: input.organizationId,
        seasonSettingsId,
        message: lock.message,
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            "The season's current practice assignments, or their saved temporary changes, " +
            'could not be read, so the run was refused rather than scheduled over practices ' +
            `that are locked (${lock.message}).`,
          code: 'PRACTICE_LOCK_UNREADABLE',
        },
        503
      );
    }

    //     The client's list is a cross-check only: a mismatch in either
    //     direction means the page is looking at a different schedule.
    const lockCheck = crossCheckLockedAssignments(lock.rows, input.lockedAssignments);
    if (!lockCheck.ok) {
      logRequest(logCtx, 'error', 'Auto-scheduler refused: locked assignments do not match', {
        orgId: input.organizationId,
        seasonSettingsId,
        missingFromClient: lockCheck.missingFromClient,
        unknownToServer: lockCheck.unknownToServer,
        differing: lockCheck.differing,
        withoutId: lockCheck.withoutId,
      });
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: {
          reason: 'LOCKED_ASSIGNMENTS_MISMATCH',
          lockedLoaded: lock.rows.length,
          lockedSentByClient: input.lockedAssignments.length,
          missingFromClient: lockCheck.missingFromClient,
          unknownToServer: lockCheck.unknownToServer,
          differing: lockCheck.differing,
          withoutId: lockCheck.withoutId,
        },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error: describeLockMismatch(lockCheck),
          code: 'LOCKED_ASSIGNMENTS_MISMATCH',
          missingFromClient: lockCheck.missingFromClient,
          unknownToServer: lockCheck.unknownToServer,
          differing: lockCheck.differing,
          withoutId: lockCheck.withoutId,
        },
        409
      );
    }

    // `anchored.rows` already carries `start`/`end` as instants on the season's
    // clock. `new Date(s.start)` here is what LIVE-7 was: a host-zone read of a
    // naive string.
    const slots = anchored.rows.map((s) => ({
      id: s.id,
      day: s.day ?? null,
      start: s.start,
      end: s.end,
      capacity: s.capacity,
      baseSlotId: s.baseSlotId,
    }));

    // 5c-bis. PRACTICES PER DIVISION (Phase D PR B). Each team's division's
    //     count and length, loaded as the caller through RLS -- never from the
    //     body. A failed read, or a division the table's checks would not hold,
    //     refuses the run: it never runs a division at a count nobody set.
    const practiceSettings = await loadTeamPracticeSettings(
      createUserClient(req, supabaseUrl, anonKey),
      { organizationId: input.organizationId, seasonSettingsId }
    );
    if (!practiceSettings.ok) {
      logRequest(logCtx, 'error', 'Auto-scheduler could not read the division practice settings', {
        orgId: input.organizationId,
        seasonSettingsId,
        code: practiceSettings.code,
        message: practiceSettings.message,
      });
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: {
          reason: practiceSettings.code,
          message: auditErrorText(practiceSettings.message),
        },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            "The divisions' practices per week and practice lengths could not be read, so the " +
            `run was refused rather than scheduled at one practice a week (${practiceSettings.message}).`,
          code: practiceSettings.code,
        },
        503
      );
    }
    const withSettings = applyPracticeSettings(input.teams, practiceSettings.byTeam);

    //     Every roster team lands in exactly one of: placeable (it is short of
    //     practices: its division's count less the rows it holds), locked (it
    //     has all it needs), TIME TBD (excluded; decision 4), or none wanted (a
    //     division at 0 practices a week).
    const classification = planTeamsForRun(
      input.teams.map((t) => t.id),
      lock.rows,
      lock.timeTbdTeamIds,
      new Map(withSettings.teams.map((t) => [t.id, t.practicesPerWeek]))
    );

    // 5d. COACH PREFERENCES (plan §4). Approved rows, and the coaches current
    //     on the season's date, loaded as the caller through RLS. A failed or
    //     partial read refuses the run: it never runs as if there were none.
    const preferences = await loadCoachPreferenceContext(
      createUserClient(req, supabaseUrl, anonKey),
      supabase,
      {
        organizationId: input.organizationId,
        runDate: seasonRunDate(Date.now(), season.timezone),
        placeableTeamIds: classification.placeable,
        slotIds: slots.map((s) => s.id),
        // What keep-current rules keep: the practices the season already holds.
        heldRows: lock.rows,
      }
    );
    if (!preferences.ok) {
      logRequest(logCtx, 'error', 'Auto-scheduler could not read coach preferences', {
        orgId: input.organizationId,
        seasonSettingsId,
        code: preferences.code,
        message: preferences.message,
      });
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: { reason: preferences.code, message: auditErrorText(preferences.message) },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            'Approved coach preferences could not be read in full, so the run was refused ' +
            `rather than scheduled as if there were none (${preferences.message}).`,
          code: preferences.code,
        },
        // Invisible rows are a permission condition, not an outage: retrying
        // cannot help; an org admin (who reads every row) can run it.
        preferences.code === 'COACH_PREFERENCES_NOT_VISIBLE' ? 403 : 503
      );
    }

    // 5e. DAYLIGHT (8.9 PR 6). Venue lighting and coordinates, by the slots'
    //     stored field (practice_slots -> fields -> locations), loaded as the
    //     caller through RLS -- never from the body. `toDaylightSlot` reads
    //     only the slot's instants and, where the store has no end date, its
    //     `effectiveUntil`, so a venue, coordinate or lighting key on a body
    //     slot is never seen (W9).
    const venueDaylight = await loadVenueDaylight(createUserClient(req, supabaseUrl, anonKey), {
      organizationId: input.organizationId,
      slotIds: anchored.rows.map((s) => s.id),
    });
    if (!venueDaylight.ok) {
      logRequest(logCtx, 'error', 'Auto-scheduler could not read venue lighting', {
        orgId: input.organizationId,
        seasonSettingsId,
        message: venueDaylight.message,
      });
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: { reason: venueDaylight.code, message: auditErrorText(venueDaylight.message) },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            "The practice venues' lighting and coordinates could not be read, so the run was " +
            `refused rather than scheduled without a daylight check (${venueDaylight.message}).`,
          code: venueDaylight.code,
        },
        503
      );
    }

    // 5e-bis. THE RUN'S DATING (M4.8, plan §3.1 and §3.7). Each slot's dates
    //     and wall window as the daylight pass reads them (the store first, the
    //     body only where the store is silent), and today on the season's clock.
    //     A slot the solver cannot date refuses the run, naming it: the solver
    //     never guesses a season for one slot (Q3).
    const liveFrom = seasonCalendarDate(Date.now(), season.timezone);
    const daylightSlots = new Map(
      anchored.rows.map((s) => [
        s.id,
        toDaylightSlot(s, season.timezone, venueDaylight.slots.get(s.id)),
      ])
    );
    const undatable =
      liveFrom === null
        ? anchored.rows.map((s) => s.id)
        : undatableSlotIds(
            anchored.rows.map((s) => s.id),
            daylightSlots
          );
    if (liveFrom === null || undatable.length > 0) {
      logRequest(logCtx, 'error', 'Auto-scheduler refused: slots could not be dated', {
        orgId: input.organizationId,
        seasonSettingsId,
        liveFrom,
        undatableCount: undatable.length,
      });
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: {
          reason: SLOT_DATING_UNREADABLE,
          liveFrom,
          slotIds: undatable.slice(0, 20),
          undatableCount: undatable.length,
        },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            liveFrom === null
              ? "Today's date on the season's clock could not be read, so no practice can be dated."
              : `${undatable.length} practice slot(s) have no readable first date, last date or ` +
                'start and end time, so the run was refused rather than scheduled on a guessed ' +
                `season: ${undatable.slice(0, 5).join(', ')}`,
          code: SLOT_DATING_UNREADABLE,
          slotIds: undatable,
        },
        422
      );
    }

    // 5e-ter. THE WEEKDAYS A TEAM ALREADY PRACTISES ON (Phase D PR B). A team that needs several
    //     practices must not be given one on a weekday a saved row of its own already holds, and a
    //     saved row may sit on a slot outside this run. Those rows are dated from the store (the
    //     organization's slots the venue read already returned); a hold that cannot be dated
    //     refuses the run, naming the team, rather than running blind to it and having the
    //     writer's weekday rule refuse the apply. Teams needing a second practice use the holds for placement.
    //     All paired teams use them to report saved weekdays outside their configured pairs.
    const outside = outsideHoldsFor(
      lock.rows,
      new Set(anchored.rows.map((s) => s.id)),
      venueDaylight.allSlots,
      new Set(
        Object.keys(classification.unitsNeeded).filter(
          (teamId) => classification.targets[teamId] > 1
        )
      ),
      new Set(withSettings.teams.filter((t) => t.practicePairs?.length).map((t) => t.id))
    );
    if (outside.unchecked.length > 0) {
      const teamIds = [...new Set(outside.unchecked.map((u) => u.teamId))].sort();
      logRequest(
        logCtx,
        'error',
        'Auto-scheduler refused: a team weekday hold could not be dated',
        {
          orgId: input.organizationId,
          seasonSettingsId,
          teamCount: teamIds.length,
        }
      );
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: { reason: TEAM_HOLDS_UNREADABLE, teamIds: teamIds.slice(0, 20) },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            `${teamIds.length} team(s) need more than one practice and already hold a practice ` +
            'whose slot could not be read, so the weekdays they are free on are unknown. The run ' +
            `was refused rather than scheduled blind to them: ${teamIds.slice(0, 5).join(', ')}`,
          code: TEAM_HOLDS_UNREADABLE,
          teamIds,
        },
        422
      );
    }

    // 5f. PORTABLE LIGHTING (8.9 D14 PR C). Approved overrides on the run's
    //     slots, loaded as the caller through RLS -- never from the body
    //     (W25). A failed read refuses (W26): it never runs as if there were
    //     none. A partial read is not refused: a row the caller cannot see
    //     only leaves its dates judged, so the run can come out stricter than
    //     the data allows, never looser.
    const lightingOverrides = await loadLightingOverrides(
      createUserClient(req, supabaseUrl, anonKey),
      { organizationId: input.organizationId, slotIds: anchored.rows.map((s) => s.id) }
    );
    if (!lightingOverrides.ok) {
      logRequest(logCtx, 'error', 'Auto-scheduler could not read lighting overrides', {
        orgId: input.organizationId,
        seasonSettingsId,
        message: lightingOverrides.message,
      });
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: {
          reason: lightingOverrides.code,
          message: auditErrorText(lightingOverrides.message),
        },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            'Approved portable-lighting overrides could not be read, so the run was refused ' +
            `rather than scheduled as if there were none (${lightingOverrides.message}).`,
          code: lightingOverrides.code,
        },
        503
      );
    }
    // 5g. DIVISION RESERVATIONS (D2, migration 20261029010000). Each run
    //     slot's division and each team's, loaded as the caller through RLS
    //     -- never from the body. A failed read, or a run slot the read does
    //     not return, refuses the run: it never runs as if a reserved slot
    //     were open to every division.
    const reservations = await loadSlotReservations(createUserClient(req, supabaseUrl, anonKey), {
      organizationId: input.organizationId,
      slotIds: anchored.rows.map((s) => s.id),
      teamIds: input.teams.map((t) => t.id),
    });
    if (!reservations.ok) {
      logRequest(logCtx, 'error', 'Auto-scheduler could not read slot reservations', {
        orgId: input.organizationId,
        seasonSettingsId,
        message: reservations.message,
      });
      await recordAuditNow(auditClient, logCtx, {
        organizationId: input.organizationId,
        action: 'scheduler.auto_refused',
        resourceType: 'practice_schedule',
        metadata: { reason: reservations.code, message: auditErrorText(reservations.message) },
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          error:
            "The practice slots' division reservations could not be read, so the run was " +
            `refused rather than scheduled as if every slot were open (${reservations.message}).`,
          code: reservations.code,
        },
        503
      );
    }

    //     Disclosed, not refused: an org admin's read is every approved row;
    //     anyone else's is the rows on slots they coach, so the run may be
    //     stricter than the data. Membership only -- no override content is
    //     read with the service role.
    const lightingOverrideRead = {
      loaded: lightingOverrides.rowsLoaded,
      onRunSlots: lightingOverrides.overrides.length,
      visibility: (await verifyOrgAdmin(supabase, user.id, input.organizationId))
        ? ('organization' as const)
        : ('caller-scoped' as const),
    };

    // 6. Prepare data (the slots were prepared at 5c-bis, before the preference load that judges
    //    them). D2: the store's reservations on both, so every placement the search makes -- and
    //    every placement `verify` seats -- is judged by them (`checkHardConstraints`). Built before
    //    anything is audited, because `prepare` and `verify` both need it: it is one object, the
    //    run's whole input, whichever mode uses it.
    const reserved = applySlotReservations(
      withSettings.teams.map((t) => ({
        ...prepareTeam(t),
        // The store's settings (5c-bis), never the body's.
        practicesPerWeek: t.practicesPerWeek,
        ...(t.practicePairs?.length ? { practicePairs: t.practicePairs } : {}),
        practiceMinutes: t.practiceMinutes,
      })),
      slots,
      reservations
    );
    const teams = reserved.teams;
    const solverInput: PracticeSolverInput = {
      teams,
      slots: teams.some((t) => t.practicePairs?.length)
        ? reserved.slots.map((slot) => ({
            ...slot,
            fieldId: venueDaylight.slots.get(slot.id)?.fieldId,
            subunitId: venueDaylight.slots.get(slot.id)?.subunitId ?? null,
          }))
        : reserved.slots,
      // Every loaded row -- a TIME TBD series' row included -- is fixed occupancy, one entry per
      // ROW.
      locked: lock.rows.map((row) => ({
        assignmentId: row.id,
        teamId: row.teamId,
        slotId: row.slotId,
        effectiveDateRange: row.effectiveDateRange,
      })),
      // 11d-0: the slots live relocations moved locked practices onto, held season-wide like a
      // locked row's own slot.
      relocated: lock.relocations,
      placeableTeamIds: classification.placeable,
      outsideHolds: outside.holds,
      unitsNeeded: classification.unitsNeeded,
      preferenceGate: preferences.gate,
      daylight: {
        slots: daylightSlots,
        venues: venueDaylight.venues,
        timeZone: season.timezone,
        today: liveFrom,
        lightingOverrides: lightingOverrides.overrides,
      },
      // M4.8: the same dating, and the same today, as the daylight pass.
      dating: { liveFrom, slots: daylightSlots },
    };
    const solverScope = { organizationId: input.organizationId, seasonSettingsId };

    // 6a. PREPARE (Phase D PR D): everything above was read exactly as `solve` reads it; the
    //     browser's worker searches it. Nothing is searched, persisted or audited here -- a
    //     refusal above was audited, and a run that is later verified audits itself.
    if (input.mode === 'prepare') {
      let encoded: ReturnType<typeof encodeSolverInput>;
      try {
        encoded = encodeSolverInput(solverInput, solverScope);
      } catch (error) {
        // The input cannot be written down, which `solve` never needed: the page runs that
        // instead, so a league the encoding refuses is still scheduled.
        logRequest(logCtx, 'error', 'Auto-scheduler could not encode the input for the browser', {
          orgId: input.organizationId,
          seasonSettingsId,
          message: auditErrorText(error),
        });
        await edgeLogger.flush();
        return jsonResponse(
          {
            error:
              "The season's data could not be handed to the browser, so the server will run the " +
              `search itself (${(error as Error).message}).`,
            code: SOLVER_INPUT_UNENCODABLE,
          },
          422
        );
      }
      const digest = await digestEncodedInput(encoded);
      logRequest(logCtx, 'info', 'Auto-scheduler prepared a browser run', {
        userId: user.id,
        orgId: input.organizationId,
        teamCount: input.teams.length,
        slotCount: input.slots.length,
        placeableTeams: classification.placeable.length,
        digest,
      });
      await edgeLogger.flush();
      return jsonResponse(
        {
          mode: 'prepare',
          digest,
          input: encoded,
          liveFrom,
          placeableTeams: classification.placeable.length,
          practiceUnitsToPlace: Object.values(classification.unitsNeeded).reduce(
            (a, b) => a + b,
            0
          ),
        },
        200
      );
    }

    // 6b. VERIFY (Phase D PR D): the worker searched the input `prepare` described; refuse unless
    //     the input just loaded -- by this function, from the store -- is that input, to the byte.
    //     The digest in the body is only ever compared with the server's own.
    if (verifyClaims) {
      const digestCheck = await checkSolverInputDigest(
        encodeSolverInput(solverInput, solverScope),
        verifyClaims.digest
      );
      if (!digestCheck.ok) {
        logRequest(logCtx, 'warn', 'Auto-scheduler refused: the inputs changed since prepare', {
          orgId: input.organizationId,
          seasonSettingsId,
          claimed: verifyClaims.digest,
          current: digestCheck.digest,
        });
        await recordAuditNow(auditClient, logCtx, {
          organizationId: input.organizationId,
          action: 'scheduler.auto_refused',
          resourceType: 'practice_schedule',
          metadata: {
            reason: INPUT_CHANGED,
            mode: 'verify',
            claimed: verifyClaims.digest,
            current: digestCheck.digest,
            placementsProposed: verifyClaims.placements.length,
          },
        });
        await edgeLogger.flush();
        return jsonResponse(
          {
            error:
              'The season changed (its practices, slots, teams, coaches, preferences or settings) ' +
              'after the browser began this run, so its result was not accepted. Run it again.',
            code: INPUT_CHANGED,
          },
          409
        );
      }
    }

    // 7. Audit + structured logging: scheduler started
    logRequest(logCtx, 'info', 'Auto-scheduler invoked', {
      userId: user.id,
      orgId: input.organizationId,
      mode: input.mode,
      teamCount: input.teams.length,
      slotCount: input.slots.length,
      lockedLoaded: lock.rows.length,
      relocatedLoaded: lock.relocations.length,
      placeableTeams: classification.placeable.length,
      maxIterations: input.config.maxIterations,
      timeBudgetMs: input.config.timeBudgetMs,
      cpuCapMs: CPU_CAP_MS,
    });
    await recordAuditNow(auditClient, logCtx, {
      organizationId: input.organizationId,
      action: 'scheduler.auto_started',
      resourceType: 'practice_schedule',
      metadata: {
        // Only a verify says its mode: a solve's record is what it always was.
        ...(verifyClaims
          ? { mode: input.mode, placementsProposed: verifyClaims.placements.length }
          : {}),
        teamCount: input.teams.length,
        slotCount: input.slots.length,
        lockedLoaded: lock.rows.length,
        relocatedLoaded: lock.relocations.length,
        placeableTeams: classification.placeable.length,
        timeTbdExcluded: classification.timeTbd.length,
        practiceUnitsToPlace: Object.values(classification.unitsNeeded).reduce((a, b) => a + b, 0),
        teamsWithNoPracticesWanted: classification.noPractices.length,
        teamsOverPracticeTarget: classification.overTarget.length,
        teamsWithoutPracticeSettings: withSettings.withoutSettings.length,
        approvedPreferencesLoaded: preferences.preferencesLoaded,
        teamsConstrainedByPreferences: preferences.teamsConstrained,
        coachAssignmentsLoaded: preferences.coachAssignmentsLoaded,
        lightingOverrideRead,
        reservedRunSlots: [...reservations.slotDivision.values()].filter(Boolean).length,
        config: input.config,
      },
    });

    // 8-9. SOLVE: greedy seed + hill climbing over the placeable teams only. VERIFY: the worker's
    //      placements, seated one at a time through the same admissibility check; what the worker
    //      reports of its own search stands in for the statistics only a search has, and the score
    //      is the server's. Both give the one result shape the rest of this function reads.
    let run: OptimizerResult;
    // `verify` only: the proposed placements the server refused (each is also unplaced below).
    let verifyRefused: VerifyRefusal[] = [];
    if (verifyClaims) {
      const verified = verifyPracticePlacements({
        ...solverInput,
        placements: verifyClaims.placements,
      });
      verifyRefused = verified.refused;
      run = {
        ...verified,
        seedScore: verifyClaims.browserRun.seedScore,
        iterations: verifyClaims.browserRun.iterations,
        restarts: verifyClaims.browserRun.restarts,
        elapsedMs: Math.round(verifyClaims.browserRun.elapsedMs),
        terminationReason: verifyClaims.browserRun.terminationReason,
      };
    } else {
      run = await runPracticeOptimizer({
        ...solverInput,
        config: input.config,
        // The server's compute cap: when it is the smaller budget the search
        // stops with `cpu-cap` and the run completes with its best schedule.
        requestStartedAt,
        onProgress: (progress) => {
          // Emit progress audit (fire-and-forget). `recordAudit` returns `void`
          // and swallows its own failures; the `.catch` that used to trail this
          // call was a TypeError on `undefined` at every 100th iteration.
          recordAudit(auditClient, logCtx, {
            organizationId: input.organizationId,
            action: 'scheduler.auto_progress',
            resourceType: 'practice_schedule',
            metadata: progress,
          });
        },
      });
    }
    const bestAssignments = run.placements;
    // A team whose division wants several practices a week carries that count on each practice it
    // is short of, so the run's report can say "1 of 2" per team (Phase D PR B).
    const bestUnassigned = run.unassigned.map((u) =>
      classification.targets[u.teamId] > 1 ? { ...u, target: classification.targets[u.teamId] } : u
    );
    const bestScore = run.bestScore;
    const iteration = run.iterations;
    const totalElapsedMs = run.elapsedMs;
    const terminationReason = run.terminationReason;
    // Always present: the solver was given a daylight context above.
    const daylight = run.daylight!;
    const warningCount =
      bestUnassigned.length +
      (run.heldOutsidePairs?.length ?? 0) +
      daylight.pastSunset.length +
      daylight.unknown.length +
      daylight.lockedPastSunset.length;
    // Per team that wants several practices a week: how many it holds, was given and is missing
    // (Phase D PR B). The subject set is the plan's (the roster and each division's count), never
    // the solver's output, so a team the solver dropped still appears with its shortfall.
    const placedByTeam = new Map<string, number>();
    for (const placement of bestAssignments) {
      placedByTeam.set(placement.teamId, (placedByTeam.get(placement.teamId) ?? 0) + 1);
    }
    const practiceTeams = Object.keys(classification.targets)
      .filter((teamId) => classification.targets[teamId] > 1)
      .sort()
      .map((teamId) => {
        const placed = placedByTeam.get(teamId) ?? 0;
        const held = classification.held[teamId] ?? 0;
        return {
          teamId,
          target: classification.targets[teamId],
          held,
          placed,
          missing: Math.max(classification.targets[teamId] - held - placed, 0),
        };
      });
    const timeTbdExcluded = classification.timeTbd.map((teamId) => ({
      teamId,
      reason: TIME_TBD_EXCLUDED_REASON,
    }));

    // 10. Persist evaluation run via RPC
    const runData = {
      organization_id: input.organizationId,
      admin_id: user.id,
      execution_time_ms: totalElapsedMs,
      scheduler_run_type: 'practice' as const,
      season_settings_id: seasonSettingsId,
      // A daylight finding (TIME TBD remainder, unknown sunset, locked row
      // past sunset) is a warning like an unplaced team.
      status: warningCount === 0 ? 'completed' : 'completed_with_warnings',
      findings_severity: warningCount > 0 ? 'warnings' : 'none',
      metrics_summary: {
        seedScore: run.seedScore,
        bestScore,
        improvement: bestScore - run.seedScore,
        iterations: iteration,
        restarts: run.restarts,
        terminationReason,
        teamCount: teams.length,
        lockedLoaded: lock.rows.length,
        placementsProposed: bestAssignments.length,
        timeTbdExcluded: timeTbdExcluded.length,
        assignedCount: bestAssignments.length,
        unassignedCount: bestUnassigned.length,
        approvedPreferencesLoaded: preferences.preferencesLoaded,
        preferKeepBreaches: run.preferKeepBreaches,
        daylight: daylight.meta,
        // A verified browser run says so, with what the server refused of it; a solve's record is
        // what it always was. `seedScore`, `iterations`, `restarts` and the termination reason
        // above are the worker's own report; `bestScore` is the server's.
        ...(verifyClaims
          ? {
              mode: 'verify',
              ranIn: 'browser',
              placementsProposed: verifyClaims.placements.length,
              verifyRefused: verifyRefused.length,
            }
          : {}),
      },
      input_snapshot: {
        teamCount: teams.length,
        slotCount: slots.length,
        lockedCount: lock.rows.length,
        seed: input.config.seed,
        ...(verifyClaims ? { mode: 'verify', digest: verifyClaims.digest } : {}),
      },
      created_by: user.id,
      started_at: new Date(Date.now() - totalElapsedMs).toISOString(),
      completed_at: new Date().toISOString(),
    };

    const findings = bestUnassigned.map((u) => ({
      severity: 'warning',
      finding_code:
        u.rule === 'pairing' && u.reason === 'coach-preference'
          ? 'PRACTICE_PAIR_COACH_PREFERENCE_CONFLICT'
          : 'UNASSIGNED_TEAM',
      description:
        (u.target
          ? `Team ${u.teamId} could not be given one of its ${u.target} practices a week`
          : `Team ${u.teamId} could not be assigned`) +
        (u.rule === 'pairing'
          ? u.reason === 'coach-preference'
            ? ": every available pair breaks a coach's must-keep preference"
            : ': no paired slot on the same ground and clock window'
          : `: ${u.reason}`) +
        // A verify-refused placement names the rule the server's check found it breaking.
        (u.rule ? ` (${u.rule})` : '') +
        (u.dimensions?.length ? ` (must_keep ${u.dimensions.join(', ')})` : ''),
      affected_entities: [
        {
          teamId: u.teamId,
          ...(u.target ? { unitId: u.unitId ?? u.teamId, target: u.target } : {}),
          reason: u.reason,
          ...(u.rule ? { rule: u.rule } : {}),
          dimensions: u.dimensions ?? [],
        },
      ],
    }));
    // Daylight: every placement past sunset (kept, flagged), unjudged sunset and
    // locked row past sunset is a finding, so the run's record carries what the
    // page shows.
    const daylightFindings = [
      ...daylight.pastSunset.map((past) => ({
        severity: 'warning',
        finding_code: 'PRACTICE_PAST_SUNSET',
        description:
          `Team ${past.teamId}'s practice in slot ${past.slotId} runs past sunset from ${past.date} ` +
          `(it ends at minute ${past.endMinutes}, the latest allowed is ${past.limitMinutes}); ` +
          'kept as placed, flagged for the admin to decide',
        affected_entities: [past],
      })),
      ...daylight.unknown.map((unknown) => ({
        severity: 'warning',
        finding_code: 'DAYLIGHT_UNKNOWN',
        description: `Sunset could not be judged for team ${unknown.teamId} in slot ${unknown.slotId}: ${unknown.cause}`,
        affected_entities: [unknown],
      })),
      ...daylight.lockedPastSunset.map((locked) => ({
        severity: 'warning',
        finding_code: 'LOCKED_PRACTICE_PAST_SUNSET',
        description:
          `Locked practice ${locked.assignmentId} (team ${locked.teamId}) runs past sunset from ` +
          `${locked.date}; proposed, not applied: ` +
          (locked.proposedFix.effectiveUntil
            ? `end it ${locked.proposedFix.effectiveUntil}`
            : 'make the whole row TIME TBD'),
        affected_entities: [locked],
      })),
    ];

    const metrics = [
      {
        metric_key: 'optimization_best_score',
        metric_value: bestScore,
        thresholds: { min: 0.8, target: 0.95 },
      },
      {
        metric_key: 'optimization_seed_score',
        metric_value: run.seedScore,
        thresholds: {},
      },
      {
        metric_key: 'execution_latency',
        metric_value: totalElapsedMs,
        thresholds: { max: 30000, target: 15000 },
      },
    ];

    // As the caller: the RPC refuses anyone who is not a member of the organization by
    // `auth.uid()`, and the service-role client has none, so it could never succeed. The helper
    // keys the write and retries it once when the first answer cannot say whether it committed.
    const { data: runId, error: persistError } = await persistEvaluationRun(
      createUserClient(req, supabaseUrl, anonKey),
      logCtx,
      {
        p_run_data: runData,
        p_findings: [
          ...findings,
          ...(run.heldOutsidePairs ?? []).map((teamId) => ({
            severity: 'warning',
            finding_code: 'PRACTICE_HELD_OUTSIDE_PAIR',
            description:
              'A saved practice falls outside all allowed weekday pairs and stays on its saved day.',
            affected_entities: [{ teamId }],
          })),
          ...daylightFindings,
        ],
        p_metrics: metrics,
      }
    );

    // A run whose record did not save fails, as fairness-scoring's does: the catch below logs it
    // with the request id (and the PostgREST code) and audits `scheduler.auto_failed`, rather
    // than auditing a completed run whose `resourceId` names no row.
    if (persistError) {
      throw Object.assign(new Error(`Persistence failed: ${persistError.message}`), {
        code: persistError.code,
      });
    }

    // 11. Audit: scheduler completed
    await recordAuditNow(auditClient, logCtx, {
      organizationId: input.organizationId,
      action: 'scheduler.auto_completed',
      resourceType: 'evaluation_run',
      resourceId: runId,
      metadata: {
        bestScore,
        iterations: iteration,
        elapsedMs: totalElapsedMs,
        terminationReason,
        teamCount: teams.length,
        // The lock, as this run saw it: rows loaded (every one locked) and the
        // placements proposed for teams with no row.
        lockedLoaded: lock.rows.length,
        placementsProposed: bestAssignments.length,
        timeTbdExcluded: timeTbdExcluded.length,
        lockedOutsideRun: run.lockedOutsideRun.length,
        relocatedLoaded: lock.relocations.length,
        relocatedOutsideRun: run.relocatedOutsideRun.length,
        // M4.8: the date new placements are live from, and the locked rows
        // that hold nothing from it (ended) or are held season-long (range
        // unreadable).
        liveFrom: run.liveFrom,
        lockedEndedRows: run.endedRows.length,
        lockedUnreadableRange: run.unreadableRange.map((row) => row.assignmentId),
        assignedCount: bestAssignments.length,
        unassignedCount: bestUnassigned.length,
        approvedPreferencesLoaded: preferences.preferencesLoaded,
        teamsConstrainedByPreferences: preferences.teamsConstrained,
        coachPreferenceTbd: bestUnassigned.filter((u) => u.reason === 'coach-preference').length,
        preferKeepBreaches: run.preferKeepBreaches,
        // The daylight post-pass, audited: its counts, every TIME TBD
        // remainder with its date, and every locked row it reported.
        daylight: daylight.meta,
        daylightPastSunset: daylight.pastSunset.map((p) => ({
          teamId: p.teamId,
          slotId: p.slotId,
          date: p.date,
          endMinutes: p.endMinutes,
          limitMinutes: p.limitMinutes,
          reason: p.reason,
        })),
        daylightLockedPastSunset: daylight.lockedPastSunset.map((l) => ({
          assignmentId: l.assignmentId,
          date: l.date,
        })),
        lightingOverrideRead,
        ...(verifyClaims
          ? {
              mode: 'verify',
              ranIn: 'browser',
              placementsProposed: verifyClaims.placements.length,
              verifyRefused: verifyRefused.map((r) => ({
                teamId: r.teamId,
                unitId: r.unitId,
                slotId: r.slotId,
                rule: r.rule,
              })),
            }
          : {}),
      },
    });

    // 12. Structured logging: completion
    logRequest(logCtx, 'info', 'Auto-scheduler completed', {
      bestScore,
      iterations: iteration,
      elapsedMs: totalElapsedMs,
      terminationReason,
      assignedCount: bestAssignments.length,
      unassignedCount: bestUnassigned.length,
      runId,
    });
    await edgeLogger.flush();

    // 13. Response
    return jsonResponse(
      {
        runId,
        // New placements ONLY, for roster teams with no current row. Locked
        // rows are never returned: the page keeps its own, unchanged. Each
        // carries the range it was judged on (M4.8), from the store's dating:
        // the page writes exactly that, not one rebuilt from slot dates it
        // loaded earlier and that may since have changed.
        assignments: bestAssignments.map((placement) => ({
          ...placement,
          effectiveDateRange: run.placementRanges[unitIdOf(placement)],
        })),
        unassigned: bestUnassigned,
        // Every roster team is accounted for: placed above, unplaced with a
        // reason above, locked (counted here), or TIME TBD (excluded, decision 4).
        lock: {
          lockedLoaded: lock.rows.length,
          lockedTeams: classification.locked.length,
          // Phase D PR B: teams whose division gives no practice and that hold none.
          noPracticesWanted: classification.noPractices.length,
          lockedOutsideRun: run.lockedOutsideRun.map((row) => row.assignmentId),
          // 11d-0: live relocations held (each one slot unit, season-wide), and
          // those whose slot this run holds no time for.
          relocatedLoaded: lock.relocations.length,
          relocatedOutsideRun: run.relocatedOutsideRun.map((r) => r.exceptionId),
          timeTbdExcluded,
          // M4.8: rows with no live date from `liveFrom` on, which therefore
          // hold nothing; and rows whose range could not be read, held on
          // their slot's whole validity (Q2). Both still locked.
          endedRows: run.endedRows.map((row) => row.assignmentId),
          unreadableRange: run.unreadableRange.map((row) => row.assignmentId),
        },
        // Phase D PR B: per team that wants several practices a week, how many it holds, was given
        // and is still missing; and the teams holding more rows than their division's count (the
        // count was lowered below saved rows: the rows stay, decision 10). `unassigned` above has
        // one entry per missing practice.
        practices: {
          teams: practiceTeams,
          overTarget: classification.overTarget,
          ...(run.heldOutsidePairs ? { heldOutsidePairs: run.heldOutsidePairs } : {}),
          // Teams whose division gives no practice and that hold none: nothing to place, nothing
          // missing. The page leaves them out of the run's report and the readiness counts.
          noPractices: classification.noPractices,
        },
        // M4.8 Q7: the date every new placement above is live from. The page
        // writes each one as `[max(slot first date, liveFrom), slot end]`, so
        // the range saved is the range this run judged, even across midnight.
        liveFrom: run.liveFrom,
        // The approved coach preferences this run honoured, as loaded
        // server-side: how many, the run date they were current on, the
        // prefer_keep breaches the placements carry, and every finding (a
        // conflict, or a preference with nothing to keep).
        approvedPreferences: {
          runDate: preferences.runDate,
          loaded: preferences.preferencesLoaded,
          teamsConstrained: preferences.teamsConstrained,
          preferKeepBreaches: run.preferKeepBreaches,
          findings: preferences.findings,
        },
        // The daylight post-pass (8.9 PR 6): counts, each TIME TBD remainder
        // (a truncated placement carries its new `effectiveUntil`), each
        // placement or locked row whose sunset is unknown (D4: flagged, never
        // allowed), and each locked row past sunset with its proposed,
        // unapplied fix. Always present.
        daylight,
        // The portable-lighting overrides the pass was given (8.9 D14 PR C):
        // approved rows read, those on this run's slots, and whose view.
        lightingOverrideRead,
        evaluation: run.evaluation,
        // Non-blocking timing findings -- today only WALL_TIME_AMBIGUOUS, a
        // wall time that occurs twice on a fall-back night and was resolved to
        // its first occurrence. Reported rather than swallowed: the instant is
        // real, and an operator scheduling into a repeated hour wants to know.
        // Always present (as `[]` when clean) so a consumer cannot mistake
        // "none" for "this build does not report them".
        timingFindings: anchored.findings,
        optimization: {
          seedScore: run.seedScore,
          bestScore,
          improvement: bestScore - run.seedScore,
          iterations: iteration,
          restarts: run.restarts,
          elapsedMs: totalElapsedMs,
          terminationReason,
        },
        // `verify` only (Phase D PR D): that the worker's schedule was checked, and every proposed
        // placement the check refused with its rule. Each one is also an `unassigned` entry above
        // (`verify-refused`), so it is TIME TBD, never dropped. Absent from a `solve`'s answer.
        ...(verifyClaims
          ? { verified: { digest: verifyClaims.digest, refused: verifyRefused } }
          : {}),
      },
      200
    );
  } catch (error) {
    await logFailure(logCtx, 'Auto-scheduler failed', error);

    // Audit the failure in the run's own organisation. `logCtx.organizationId`
    // is set only once the caller's membership of it was verified (step 5); a
    // failure before that has no organisation to attribute it to, and is
    // logged above but not audited. (This used to audit into the caller's
    // FIRST membership, whichever organisation that was -- harmless only
    // while every Edge audit write was failing.) `recordAuditNow` never
    // rejects.
    if (logCtx.organizationId) {
      await recordAuditNow(auditClient, logCtx, {
        organizationId: logCtx.organizationId,
        action: 'scheduler.auto_failed',
        metadata: { error: auditErrorText(error) },
      });
    }

    return jsonResponse({ error: 'Internal server error', message: (error as Error).message }, 500);
  }
});

serve(handler);
