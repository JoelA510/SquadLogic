import React, { Suspense, lazy, useState, useEffect, useCallback, useMemo, useRef } from 'react';
import { useDashboardData } from '../hooks/useDashboardData.js';
import { useSeasonTeamDirectory } from '../hooks/useSeasonTeamDirectory.js';
import DataErrorBanner from '../components/ui/DataErrorBanner.jsx';
import PracticeAssignmentList from '../components/PracticeAssignmentList.jsx';
import PracticeOverridePanel from '../components/PracticeOverridePanel.jsx';
import AutoSchedulerPanel from '../components/scheduling/AutoSchedulerPanel.jsx';
import PracticeReadinessPanel from '../components/PracticeReadinessPanel.jsx';
import Button from '../components/ui/Button.jsx';
import { Edit2, Save, Sparkles, Calendar, CheckCircle, RotateCcw } from 'lucide-react';
import EvaluationPanel from '../components/EvaluationPanel.jsx';
import GameConflictBanner from '../components/scheduling/GameConflictBanner.jsx';
import { findBlackoutConflicts } from '@squadlogic/core/fieldAdmin/index.js';
import { useFieldClosures } from '../hooks/useFieldClosures.js';
import { eligibleSeasonRows, loadSeasonAvailability } from '../lib/seasonAvailability.js';
import { toBlackoutWarnings, toClosureInputs, toFieldBookings } from '../utils/fieldBookings.js';
import { requireZonedInstant, seasonCalendarDate } from '@squadlogic/core/timing/index.js';
import { buildPracticeRunResults } from '@squadlogic/core/utils/practiceRunResults.js';
import { practiceRangeBounds } from '@squadlogic/core/utils/practiceOccurrences.js';
import { calendarDayNumber } from '@squadlogic/core/utils/practiceLiveDates.js';
import {
  describeTimingFindings,
  describeUnplaceableSlots,
  isSeasonClockLoading,
} from '../utils/seasonClockSlots.js';
import { describeDaylightReport } from '../utils/daylightReport.js';
import { describeLockReport } from '../utils/lockReport.js';
import { overrideSlotLoad } from '../utils/overrideSlotLoad.js';
import { supabase } from '../lib/supabaseClient.js';
import { logger } from '../lib/logger.js';
import { refreshScheduleTbd } from '../utils/scheduleTbdClient.js';
import { useOrganization } from '../contexts/OrganizationContext.jsx';
import { useSeasonReadOnly } from '../hooks/useSeasonReadOnly.js';
import SeasonReadOnlyNote from '../components/chrome/SeasonReadOnlyNote.jsx';
import { autoSchedulerConfig, isDemoOrganization } from '../lib/demo.js';
import { PERMISSIONS } from '../constants/permissions.js';
import { useAutoScheduler } from '../hooks/useAutoScheduler.js';
import { useSeasonPracticeAssignments } from '../hooks/useSeasonPracticeAssignments.js';
import { useSeasonPracticeExceptions } from '../hooks/useSeasonPracticeExceptions.js';
import { useAutoRunOnNavigate } from '../hooks/useAutoRunOnNavigate.js';
import {
  PRACTICE_SCHEDULE_STALE,
  persistPracticeRepair,
  persistPracticeScheduleReview,
} from '../utils/practicePersistenceClient.js';
import { isUnknownPersistenceOutcome } from '../lib/persistenceRequest.js';
import { loadSeasonPracticeAssignments } from '@squadlogic/core/practiceSupabase.js';
import GridOverrideDialog from '../components/scheduling/GridOverrideDialog.jsx';
import LeagueVersionHistory from '../components/scheduling/LeagueVersionHistory.jsx';
import Modal from '../components/ui/Modal.jsx';
import {
  gridOverrideCloses,
  gridOverrideCutWindows,
  gridOverridePlan,
  gridOverrideReason,
  gridOverrideUndatable,
  gridOverrideUnlock,
  samePruneSet,
} from '../utils/gridOverridePrompt.js';
import {
  describePracticeLockRefusal,
  parsePracticeLockRefusal,
} from '../utils/practiceLockRefusal.js';
import {
  buildPracticeApplyStatus,
  buildTeamsWithoutPracticeWarnings,
} from '../utils/practiceApplyStatus.js';

// Lazy, as the page's other parts that only some visits need: the capacity-against-demand check and
// its model are loaded when the page renders, in a chunk of their own (schedule expansion, PR 13).
const PracticeCapacityDemandPanel = lazy(
  () => import('../components/scheduling/PracticeCapacityDemandPanel.jsx')
);

const DAY_LABELS = {
  sun: 'Sunday',
  sunday: 'Sunday',
  mon: 'Monday',
  monday: 'Monday',
  tue: 'Tuesday',
  tuesday: 'Tuesday',
  wed: 'Wednesday',
  wednesday: 'Wednesday',
  thu: 'Thursday',
  thursday: 'Thursday',
  fri: 'Friday',
  friday: 'Friday',
  sat: 'Saturday',
  saturday: 'Saturday',
};

const DAY_INDEX = {
  sunday: 0,
  monday: 1,
  tuesday: 2,
  wednesday: 3,
  thursday: 4,
  friday: 5,
  saturday: 6,
};

function normalizeDay(value) {
  const normalized = String(value ?? '')
    .trim()
    .toLowerCase();
  return DAY_LABELS[normalized] ?? value ?? 'Practice Day';
}

function normalizeTime(value) {
  const trimmed = String(value ?? '').trim();
  if (!trimmed) return null;
  const [hours = '00', minutes = '00', seconds = '00'] = trimmed.split(':');
  return `${hours.padStart(2, '0')}:${minutes.padStart(2, '0')}:${seconds.padStart(2, '0')}`;
}

/**
 * Compose a `practice_slots` wall reading onto the season's clock.
 *
 * ## LIVE-7
 *
 * This returned `` `${date}T${time}` `` -- a naive wall reading with no zone --
 * and those strings were shipped to the `auto-scheduler` Edge Function, which
 * did `new Date(s.start)` on them. That is the **host's** zone, and the
 * Supabase edge runtime is UTC, so every practice instant was a function of
 * where the code ran rather than of the season. The request even carried
 * `timezone`; the function contained zero occurrences of the string.
 *
 * Identical to `buildDateTime` in `GameSchedulingPage.jsx`, deliberately: the
 * two pages compose the same kind of value and the twin-arm shape -- a fix
 * landing on one and not its sibling -- is what this codebase keeps paying for.
 * Both call `requireZonedInstant`, which throws a `SeasonClockError` carrying a
 * reason code rather than inventing an instant.
 *
 * @param {string|null|undefined} date - `YYYY-MM-DD`
 * @param {string|null|undefined} time - `HH:MM[:SS]`
 * @param {string|null|undefined} timezone - the season's IANA zone
 * @returns {string|null} an ISO instant carrying the season's offset, or `null`
 *   when there is no wall reading to compose.
 * @throws {import('@squadlogic/core/timing/index.js').SeasonClockError} when a
 *   wall reading exists but cannot be placed.
 */
function buildDateTime(date, time, timezone) {
  if (!date || !time) return null;
  return requireZonedInstant({ date, time, timeZone: timezone, label: 'practice slot time' });
}

function parseDateOnly(date) {
  const [year, month, day] = String(date).split('-').map(Number);
  if (!year || !month || !day) return null;
  return new Date(Date.UTC(year, month - 1, day));
}

function getSlotDateForDay(effectiveFrom, day) {
  const baseDate = parseDateOnly(effectiveFrom);
  const dayIndex = DAY_INDEX[String(day ?? '').toLowerCase()];

  if (!baseDate || dayIndex == null) {
    return effectiveFrom;
  }

  const delta = (dayIndex - baseDate.getUTCDay() + 7) % 7;
  baseDate.setUTCDate(baseDate.getUTCDate() + delta);
  return baseDate.toISOString().slice(0, 10);
}

function getSeasonDateRange(seasonSetting) {
  return {
    start: seasonSetting?.season_start ?? seasonSetting?.seasonStart ?? null,
    end: seasonSetting?.season_end ?? seasonSetting?.seasonEnd ?? null,
  };
}

/**
 * The season-local calendar date a slot row actually falls on.
 *
 * The same two steps `normalizePracticeSlot` takes before it composes, so a
 * refusal and the banner that reports it name the same day. Returns `null`
 * rather than guessing when the row has no effective start at all.
 *
 * @param {Record<string, any>} row
 * @param {Record<string, any>|null|undefined} seasonSetting
 * @returns {string|null} `YYYY-MM-DD`
 */
function slotDateOf(row, seasonSetting) {
  const effectiveFrom =
    row?.valid_from ?? row?.validFrom ?? getSeasonDateRange(seasonSetting).start ?? null;
  if (!effectiveFrom) return null;
  return getSlotDateForDay(effectiveFrom, normalizeDay(row?.day_of_week ?? row?.dayOfWeek));
}

/**
 * @param {Record<string, any>} row
 * @param {Record<string, any>|null|undefined} seasonSetting
 * @param {string|null|undefined} timezone - the season's IANA zone. A parameter
 *   rather than a lookup off `seasonSetting`, so the one caller decides where
 *   the clock comes from and a per-venue override would be a call-site change.
 */
function normalizePracticeSlot(row, seasonSetting, timezone) {
  const seasonRange = getSeasonDateRange(seasonSetting);
  const effectiveFrom = row.valid_from ?? row.validFrom ?? seasonRange.start;
  const effectiveUntil = row.valid_until ?? row.validUntil ?? seasonRange.end;
  const startTime = normalizeTime(row.start_time ?? row.startTime);
  const endTime = normalizeTime(row.end_time ?? row.endTime);
  const day = normalizeDay(row.day_of_week ?? row.dayOfWeek);

  if (!row.id || !effectiveFrom || !effectiveUntil || !startTime || !endTime) {
    throw new Error('Practice slots must include an id, time window, and effective date range.');
  }

  const slotDate = getSlotDateForDay(effectiveFrom, day);

  return {
    id: row.id,
    day,
    start: buildDateTime(slotDate, startTime, timezone),
    end: buildDateTime(slotDate, endTime, timezone),
    startTime,
    endTime,
    capacity: Math.max(1, Number(row.capacity ?? row.slotCapacity ?? 1)),
    effectiveFrom,
    effectiveUntil,
    baseSlotId: row.base_slot_id ?? row.baseSlotId ?? row.id,
    fieldId: row.field_id ?? row.fieldId ?? null,
    fieldSubunitId: row.field_subunit_id ?? row.fieldSubunitId ?? null,
    fieldName: row.fields?.name ?? row.fieldName ?? null,
  };
}

/**
 * A placed slot's dating, as the scoring engines read it (M4.7,
 * `docs/PLAN_SCORING_DATE_MODEL.md` §3.5): its first occurrence (the date its
 * `start` was composed on), the end of its validity, inclusive, and its wall
 * window. Sent with every slot, so the engines compare dated occurrences
 * rather than first-occurrence instants; a slot without them would make the
 * whole call undated, and a mix is refused.
 *
 * @param {{ effectiveFrom: string, effectiveUntil: string, day: string, startTime: string, endTime: string }} slot
 *   a `partitionPracticeSlots` scheduler slot
 * @returns {{ firstDate: string, lastDate: string, startTime: string, endTime: string }}
 */
export function slotDating(slot) {
  return {
    firstDate: getSlotDateForDay(slot.effectiveFrom, slot.day),
    lastDate: slot.effectiveUntil,
    startTime: slot.startTime,
    endTime: slot.endTime,
  };
}

/**
 * Split `practice_slots` rows into the ones that can be placed on a clock and
 * the ones that cannot.
 *
 * **Per row, never per page.** The page used to wrap the whole `map` in one
 * try/catch, so a single slot that could not be read returned no slots at all
 * and the operator lost four hundred good ones behind one bad one -- CLAUDE.md
 * §3's "never silently drop an unplaceable fixture" inverted into dropping
 * every placeable one. Putting `buildDateTime` on the season clock is what
 * makes that matter: a DST spring-forward slot now refuses where it used to
 * compose a naive string, so the per-page catch would have turned a
 * one-slot problem into a dead page.
 *
 * `GameSchedulingPage.partitionGameSlots` reached this shape first and this is
 * that contract, not a second one -- same entry fields, same `code`-is-the-
 * contract rule, same `SLOT_SHAPE_INVALID` fallback for the pre-existing shape
 * throws that carry no reason code.
 *
 * The season-wide case still blocks, and blocks by arithmetic rather than by a
 * special rule: a season with no timezone has no clock for *any* slot, so every
 * row lands in `unplaceableSlots`, `schedulerSlots` is empty, and the page's
 * existing `!schedulerSlots.length` guard disables the scheduler.
 *
 * Exported and pure so the partition can be tested without a render.
 *
 * @param {Array<Record<string, any>>} rows
 * @param {{ seasonSetting: Record<string, any>|null|undefined, timezone: string|null|undefined }} reference
 * @returns {{ schedulerSlots: Array<Object>, slotById: Map<any, Object>, unplaceableSlots: Array<Object> }}
 */
export function partitionPracticeSlots(rows, { seasonSetting, timezone }) {
  const schedulerSlots = [];
  const unplaceableSlots = [];
  for (const row of rows ?? []) {
    try {
      schedulerSlots.push(normalizePracticeSlot(row, seasonSetting, timezone));
    } catch (err) {
      unplaceableSlots.push({
        id: row?.id ?? null,
        // **The date that failed, not the row's `valid_from`.**
        // `normalizePracticeSlot` shifts `valid_from` forward to the slot's
        // weekday before composing, so a DST-gap Sunday slot with
        // `valid_from = 2026-03-01` refuses about 2026-03-08 -- and naming
        // 2026-03-01 in the banner points the operator at a date on which
        // nothing is wrong. Recomputed with the same helper the throwing call
        // used, so the two cannot disagree; `null` when even that is unknown.
        date: slotDateOf(row, seasonSetting),
        time: normalizeTime(row?.start_time ?? row?.startTime),
        code: err?.code ?? 'SLOT_SHAPE_INVALID',
        reason: err?.message ?? 'Practice slot could not be read.',
      });
    }
  }
  return {
    schedulerSlots,
    slotById: new Map(schedulerSlots.map((slot) => [slot.id, slot])),
    unplaceableSlots,
  };
}

export function normalizeTeam(team) {
  const id = team?.id ?? team?.teamId;
  if (!id) return null;
  const division =
    team.division ??
    team.divisionName ??
    team.division_id ??
    team.divisionId ??
    team.divisions?.name ??
    'Unassigned';

  return {
    id,
    name: team.name ?? `Team ${id}`,
    division,
    coachId: team.coachId ?? team.coach_id ?? team.coach?.id ?? null,
    // The auto-scheduler function reads `assistantCoachIds`; team rows carry either spelling.
    assistantCoachIds: team.assistantCoachIds ?? team.assistant_coach_ids ?? [],
    divisions: team.divisions ?? { name: division },
  };
}

function normalizeAssignmentSource(source) {
  return source === 'manual' || source === 'locked' ? 'manual' : 'auto';
}

function getAssignmentTeamId(assignment) {
  return assignment?.teamId ?? assignment?.team_id ?? assignment?.teams?.id ?? null;
}

function getAssignmentSlotId(assignment) {
  return (
    assignment?.slotId ??
    assignment?.slot_id ??
    assignment?.practiceSlotId ??
    assignment?.practice_slot_id ??
    assignment?.practiceSlots?.id ??
    null
  );
}

function buildDisplayAssignment({ assignment, index, runId, teamById, slotById }) {
  const teamId = getAssignmentTeamId(assignment);
  const slotId = getAssignmentSlotId(assignment);
  const team = teamById.get(teamId) ?? assignment.teams ?? {};
  const slot = slotById.get(slotId);
  const fallbackSlot = assignment.practiceSlots ?? {};
  const fieldName = slot?.fieldName ?? fallbackSlot.fields?.name ?? 'Unknown Field';

  return {
    ...assignment,
    id: assignment.id ?? `${runId ?? 'review'}-${teamId}-${slotId}-${index}`,
    // Synthetic ids (built above) don't exist in the DB, so row-level
    // mutations like cancel must be hidden for them.
    persisted: Boolean(assignment.id),
    runId: runId ?? assignment.runId ?? assignment.run_id ?? null,
    teamId,
    slotId,
    practiceSlotId: slotId,
    source: normalizeAssignmentSource(assignment.source),
    effectiveDateRange:
      assignment.effectiveDateRange ??
      assignment.effective_date_range ??
      (slot ? `[${slot.effectiveFrom},${slot.effectiveUntil}]` : 'Full Season'),
    teams: {
      ...team,
      id: teamId,
      name: team.name ?? 'Unknown Team',
      divisions: team.divisions ?? {
        name: team.division ?? team.divisionName ?? 'Unknown Division',
      },
    },
    practiceSlots: {
      ...fallbackSlot,
      id: slotId,
      dayOfWeek: fallbackSlot.dayOfWeek ?? fallbackSlot.day_of_week ?? slot?.day,
      startTime: fallbackSlot.startTime ?? fallbackSlot.start_time ?? slot?.startTime,
      endTime: fallbackSlot.endTime ?? fallbackSlot.end_time ?? slot?.endTime,
      fields: fallbackSlot.fields ?? {
        id: slot?.fieldId ?? null,
        name: fieldName,
      },
    },
  };
}

/**
 * One staged assignment as the writer and the auto-scheduler cross-check see
 * it (8.6 PR 3b plan §3). A persisted row keeps its own `id`, its exact
 * `effectiveDateRange` (so an ordinary save re-sends the row's key unchanged
 * and the v3 lock has nothing to refuse) and its `assignedVia` provenance. A
 * synthetic review id is not an assignment id and is never sent as one.
 *
 * `effectiveDateRange` and `assignedVia` are the stored values, verbatim --
 * the cross-check compares them with the rows the function loads. The
 * inclusive `effectiveFrom`/`effectiveUntil` the payload builder reads come
 * from core `practiceRangeBounds` (Postgres returns `[from,until+1)`); a range
 * it cannot bound (open-ended, empty) leaves them unset, and the v3 writer
 * then refuses the save rather than let the row be silently re-ranged.
 */
export function toPersistenceAssignment(assignment) {
  const effectiveDateRange =
    assignment.effectiveDateRange ?? assignment.effective_date_range ?? null;
  const bounds = practiceRangeBounds(effectiveDateRange);
  return {
    id: assignment.persisted === false ? null : (assignment.id ?? null),
    teamId: getAssignmentTeamId(assignment),
    slotId: getAssignmentSlotId(assignment),
    source: normalizeAssignmentSource(assignment.source),
    effectiveDateRange,
    assignedVia: assignment.assignedVia ?? assignment.assigned_via ?? null,
    effectiveFrom: bounds?.first,
    effectiveUntil: bounds?.last,
  };
}

/**
 * Where a NEW placement starts: max(slot.validFrom, today on the season's
 * clock). A practice placed mid-season does not claim the weeks already past.
 * `seasonToday` is the season's date, never the host's (`seasonCalendarDate`).
 *
 * @param {{ effectiveFrom: string, effectiveUntil: string }} slot
 * @param {string} seasonToday - `YYYY-MM-DD`
 * @returns {string} the placement's `effectiveDateRange`, inclusive
 */
export function newPlacementRange(slot, seasonToday, truncatedUntil = null) {
  const from = seasonToday > slot.effectiveFrom ? seasonToday : slot.effectiveFrom;
  // The auto-scheduler's daylight post-pass (8.9 PR 6) truncates a placement
  // at its first date past sunset; the remainder is TIME TBD, not this range.
  const until =
    truncatedUntil && truncatedUntil < slot.effectiveUntil ? truncatedUntil : slot.effectiveUntil;
  return `[${from},${until}]`;
}

/**
 * The date an auto-scheduler run judged its new placements from (M4.8 Q7):
 * the response's `liveFrom`, today on the season's clock as the server read it
 * when the run started. The review dates each new placement from it, so the
 * range written is the range the solver judged, even across midnight. `null`
 * when the response carries no readable date (a function deployed before
 * M4.8): the caller falls back to its own season clock.
 *
 * @param {{ liveFrom?: unknown } | null | undefined} result
 * @returns {string | null} `YYYY-MM-DD`
 */
export function runLiveFrom(result) {
  const value = result?.liveFrom;
  return typeof value === 'string' && calendarDayNumber(value) !== null ? value : null;
}

/**
 * The range an auto-scheduler run judged a new placement on (M4.8): the
 * `effectiveDateRange` the function returns with each placement, from the
 * store's slot dating at run time. The review writes exactly this, so the
 * range saved is the range judged even when a slot's dates changed after this
 * page loaded them. `null` when the placement carries no readable range (a
 * function deployed before M4.8): the caller falls back to
 * {@link newPlacementRange}.
 *
 * @param {{ effectiveDateRange?: unknown } | null | undefined} placement
 * @returns {string | null} `[first,last]`, inclusive
 */
export function judgedPlacementRange(placement) {
  const range = placement?.effectiveDateRange;
  if (typeof range !== 'string') return null;
  const bounds = practiceRangeBounds(range);
  return bounds ? `[${bounds.first},${bounds.last}]` : null;
}

/**
 * What the auto-scheduler's cross-check compares, and nothing else: every
 * field sent is one the function reads.
 */
function toLockedAssignment(assignment) {
  const { id, teamId, slotId, effectiveDateRange, assignedVia } =
    toPersistenceAssignment(assignment);
  return { id, teamId, slotId, effectiveDateRange, assignedVia };
}

/**
 * The saved row a locked refusal names, as the operator knows it: its team
 * and its series (weekday, time, inclusive dates). Read from this page's own
 * rows; a part it cannot resolve is left out, never replaced by the id.
 *
 * `rows` are the page's copies of that one row, the season read's first: it
 * carries the stored range, and a grid row may carry display placeholders.
 * The slot comes from every slot row the page read (`practiceSlotRows`), not
 * only the placeable ones. A display placeholder ("Unknown Team", or the
 * `Team <id>` fallback) is not a name.
 *
 * `field` is the slot's field name, for the override prompt's lines; the
 * refusal message does not use it.
 *
 * @returns {{ teamName: string|null, series: string|null, field: string|null } | null}
 */
function lockedRowOf(rows, { teamById, slotRows }) {
  const row = rows.find(Boolean);
  if (!row) return null;
  const teamId = getAssignmentTeamId(row);
  const slotId = getAssignmentSlotId(row);
  const slotRow = slotRows.find((slot) => slot?.id === slotId);
  const shown = rows.map((r) => r?.practiceSlots).find(Boolean) ?? {};
  const rawDay = slotRow?.day_of_week ?? shown.dayOfWeek ?? shown.day_of_week ?? null;
  const day = rawDay ? normalizeDay(rawDay) : null;
  const clock = (value) => normalizeTime(value)?.slice(0, 5) ?? null;
  const start = clock(slotRow?.start_time ?? shown.startTime ?? shown.start_time);
  const end = clock(slotRow?.end_time ?? shown.endTime ?? shown.end_time);
  const range = rows.map((r) => r?.effective_date_range ?? r?.effectiveDateRange).find(Boolean);
  const bounds = practiceRangeBounds(range);
  const when = day && start && end ? `${day} ${start}–${end}` : day;
  const series = [when, bounds ? `${bounds.first} to ${bounds.last}` : null]
    .filter(Boolean)
    .join(', ');
  const isName = (name) =>
    typeof name === 'string' &&
    name.trim() !== '' &&
    name !== 'Unknown Team' &&
    !name.includes(String(teamId));
  const teamName =
    [teamById.get(teamId)?.name, ...rows.map((r) => r?.teams?.name)].find(isName) ?? null;
  const field = slotRow?.fields?.name ?? shown.fields?.name ?? null;
  return { teamName, series: series || null, field };
}

/** One line of the override prompt: the series, and its field when known. */
function seriesLineOf(rows, lookups) {
  const row = lockedRowOf(rows, lookups);
  const line = row?.series ?? 'a practice whose series could not be read';
  return row?.field && row.field !== 'Unknown Field' ? `${line} · ${row.field}` : line;
}

export default function PracticeSchedulingPage() {
  // `error` too. The page's own scheduler errors (`autoScheduler.error`,
  // `applyError`) are about a run the operator just started; this one is about
  // the schedule they are looking at, and neither surface could report it.
  const { practice, team, loading: dashboardLoading, errors } = useDashboardData();
  // This page's two sources, not the aggregate -- see the note on the game
  // page. A refused `game_assignments` read says nothing about practices.
  const dataError = errors.practice ?? errors.team;
  const {
    currentOrganization,
    currentSeasonSetting,
    permissions = [],
    loading: organizationLoading,
    seasonSettingsLoading,
  } = useOrganization();

  // The season's clock. Declared here rather than beside the other scheduler
  // inputs below because `normalizePracticeSlot` needs it, and that runs before
  // them. The season has one timezone, not the venue -- the ruling GAP-30 made.
  const timezone = currentSeasonSetting?.timezone ?? undefined;
  // **"No clock yet" and "no clock at all" are different facts.** The practice
  // slot read below is keyed only on `currentOrganization?.id`, so the season
  // row and the slots resolve in whichever order the network gives them; on the
  // losing order every slot is unplaceable with `SEASON_TIMEZONE_MISSING` and
  // the operator is told to set a timezone the season already has.
  const seasonClockLoading = isSeasonClockLoading({
    organizationLoading,
    seasonSettingsLoading,
    currentOrganization,
    currentSeasonSetting,
  });

  // The grid's rows: every current row of the season, the exports' read
  // (`useCurrentPracticeSchedule`). A latest-run read missed rows writer v3
  // keeps under older runs, and an Apply built on it was refused as locked.
  const [assignments, setAssignments] = useState(practice?.scheduleAssignments ?? []);
  const [reviewAssignments, setReviewAssignments] = useState(null);
  const [practiceSlotRows, setPracticeSlotRows] = useState([]);
  const { closures: fieldClosures } = useFieldClosures(currentSeasonSetting?.id);
  const [practiceSlotsLoading, setPracticeSlotsLoading] = useState(false);
  const [practiceSlotsError, setPracticeSlotsError] = useState(null);
  const [isEditMode, setIsEditMode] = useState(false);
  const [statusMessage, setStatusMessage] = useState(null);
  const [applyStatus, setApplyStatus] = useState('idle');
  const [applyError, setApplyError] = useState(null);
  // The ruling-2 override prompt (docs/PLAN_GRID_OVERRIDE_PROMPT.md §2): null
  // while closed; else the plan it shows, the fingerprint read when it opened,
  // why it cannot confirm (if so), its notice, and a key that remounts the
  // dialog whenever the list changes.
  const [overridePrompt, setOverridePrompt] = useState(null);
  // #64: one warning per season team the last save left with no practice.
  const [teamWarnings, setTeamWarnings] = useState([]);
  const [reviewedSchedulerRunId, setReviewedSchedulerRunId] = useState(null);
  // The run that placed nothing, once its TIME TBD list was brought up to date (see the effect below),
  // and the sentence to show when that failed.
  const tbdRefreshedForRun = useRef(null);
  const [tbdRefreshError, setTbdRefreshError] = useState(/** @type {string | null} */ (null));

  // A completed season is history: nothing is generated, applied, saved or cancelled in it
  // (the database refuses the write too, `season_completed`).
  const seasonReadOnly = useSeasonReadOnly();
  const canManageSchedule =
    !seasonReadOnly &&
    (permissions.includes(PERMISSIONS.MANAGE_SCHEDULE) ||
      permissions.includes(PERMISSIONS.MANAGE_ORGANIZATION));
  const canEditSchedule = canManageSchedule && isEditMode;
  // Cancelling is destructive and the RPC requires org admin, so the button
  // is gated tighter than general schedule editing.
  const canCancelAssignments =
    !seasonReadOnly && permissions.includes(PERMISSIONS.MANAGE_ORGANIZATION) && isEditMode;
  // #64: applying REPLACES the season's practice schedule, and the server lets
  // only an org admin do that. Offering anyone else an Apply that always ends
  // in a 403 is worse than saying so up front.
  const canApplySchedule = !seasonReadOnly && permissions.includes(PERMISSIONS.MANAGE_ORGANIZATION);

  const autoScheduler = useAutoScheduler({ organizationId: currentOrganization?.id });

  // The locked set: every current row of the SEASON, not of the latest run
  // (writer v3 is add-only, so earlier runs' rows stay in the season). The
  // auto-scheduler loads the same set with the same filter and refuses any
  // mismatch, so the run and its review are built from this read only.
  const seasonPractice = useSeasonPracticeAssignments({
    organizationId: currentOrganization?.id,
    seasonSettingsId: currentSeasonSetting?.id,
  });
  const seasonRows = seasonPractice.rows;
  const savedPracticeIds = useMemo(() => new Set(seasonRows.map((row) => row.id)), [seasonRows]);
  const [historySelection, setHistorySelection] = useState(null);
  const canViewHistory = permissions.includes(PERMISSIONS.MANAGE_ORGANIZATION);
  // The capacity panel reads the same saved practices for itself; every re-read of them here also
  // tells it to read again, so its "Held" and "Room left" are never those of before a save.
  const [capacityRefreshKey, setCapacityRefreshKey] = useState(0);
  const refetchSeasonPracticeRows = seasonPractice.refetch;
  const refetchSeasonPractice = useCallback(() => {
    refetchSeasonPracticeRows();
    setCapacityRefreshKey((key) => key + 1);
  }, [refetchSeasonPracticeRows]);
  // The season's live saved exceptions (relocated, TIME TBD), which the
  // evaluation applies (the M4.7 follow-up, plan Q1).
  const seasonExceptions = useSeasonPracticeExceptions({
    organizationId: currentOrganization?.id,
    seasonSettingsId: currentSeasonSetting?.id,
  });
  const refetchSeasonExceptions = seasonExceptions.refetch;
  const refetchPracticeSchedule = practice?.refetch;

  useEffect(() => {
    if (practice?.scheduleAssignments) {
      setAssignments(practice.scheduleAssignments);
    }
  }, [
    practice.scheduleAssignments,
    practice?.scheduleAssignments?.length,
    // `practice?.snapshot?.lastCalculated` stood here and could never change:
    // the snapshot is `run.results` verbatim and nothing writes that field.
    // `generatedAt` is the run timestamp the mapper really produces.
    practice?.generatedAt,
    practice?.runId,
  ]);

  useEffect(() => {
    let cancelled = false;

    async function fetchPracticeSlots() {
      if (!currentOrganization?.id) {
        setPracticeSlotRows([]);
        setPracticeSlotsError(null);
        return;
      }

      setPracticeSlotsLoading(true);
      setPracticeSlotsError(null);

      try {
        const [{ data, error }, seasonAvailability] = await Promise.all([
          supabase
            .from('practice_slots')
            .select(
              `
            id,
            day_of_week,
            start_time,
            end_time,
            capacity,
            valid_from,
            valid_until,
            field_id,
            field_subunit_id,
            fields (
              id,
              name,
              location_id
            )
          `
            )
            .eq('organization_id', currentOrganization.id)
            .order('day_of_week', { ascending: true })
            .order('start_time', { ascending: true }),
          loadSeasonAvailability(supabase, currentOrganization.id, currentSeasonSetting?.id),
        ]);

        if (cancelled) return;
        if (error) throw error;
        setPracticeSlotRows(eligibleSeasonRows(data ?? [], seasonAvailability, 'practiceSlots'));
      } catch (err) {
        if (cancelled) return;
        setPracticeSlotsError(err.message || 'Practice slots could not be loaded.');
        setPracticeSlotRows([]);
      } finally {
        if (!cancelled) setPracticeSlotsLoading(false);
      }
    }

    fetchPracticeSlots();

    return () => {
      cancelled = true;
    };
  }, [currentOrganization?.id, currentSeasonSetting?.id]);

  const schedulerTeams = useMemo(
    () => (team?.teams ?? []).map(normalizeTeam).filter(Boolean),
    [team?.teams]
  );
  const directory = useSeasonTeamDirectory();
  const currentTeamNames = useMemo(
    () => new Map(directory.map(({ id, name }) => [id, name])),
    [directory]
  );
  // The review shows current labels. Only the roster from the saved team run belongs in the scheduler.
  const displayTeams = useMemo(
    () =>
      schedulerTeams.map((team) => ({ ...team, name: currentTeamNames.get(team.id) ?? team.name })),
    [schedulerTeams, currentTeamNames]
  );

  const teamById = useMemo(() => {
    const map = new Map();
    for (const entry of schedulerTeams) {
      map.set(entry.id, entry);
    }
    for (const assignment of assignments) {
      const teamId = getAssignmentTeamId(assignment);
      if (teamId && assignment.teams && !map.has(teamId)) {
        map.set(teamId, normalizeTeam({ ...assignment.teams, id: teamId }));
      }
    }
    return map;
  }, [assignments, schedulerTeams]);

  const { schedulerSlots, slotById, unplaceableSlots } = useMemo(
    () =>
      partitionPracticeSlots(practiceSlotRows, { seasonSetting: currentSeasonSetting, timezone }),
    [currentSeasonSetting, practiceSlotRows, timezone]
  );

  // Held back until the season row has landed: before then every entry says
  // `SEASON_TIMEZONE_MISSING` about a season whose clock nobody has read yet,
  // and printing that tells the operator to set a timezone the season may
  // already have. `isSeasonClockLoading` states the three ways that happens.
  const unplaceableSlotMessage = useMemo(
    () => (seasonClockLoading ? null : describeUnplaceableSlots(unplaceableSlots)),
    [seasonClockLoading, unplaceableSlots]
  );

  useEffect(() => {
    if (autoScheduler.status !== 'completed' || !autoScheduler.result) return;
    const resultRunId = autoScheduler.result.runId ?? 'latest-auto-scheduler-result';
    if (reviewedSchedulerRunId === resultRunId) return;

    // The lock (8.6 PR 3b plan §3): the function returns NEW placements only,
    // for teams with no current row. The review is the persisted schedule,
    // unchanged, plus those placements -- which is also the payload an
    // ordinary save must carry for the v3 writer to have nothing to refuse.
    const placements = autoScheduler.result.assignments ?? [];
    // A team may be given more practices than it holds when its division wants several a week
    // (Phase D PR B): the function says how many each wants (`practices.teams`), one when it says
    // nothing. A team given more than that, counting the rows it already has, is a clash.
    const targetOf = new Map(
      (autoScheduler.result.practices?.teams ?? []).map((entry) => [entry.teamId, entry.target])
    );
    const heldCount = new Map();
    for (const row of seasonRows) {
      const id = getAssignmentTeamId(row);
      heldCount.set(id, (heldCount.get(id) ?? 0) + 1);
    }
    const newCount = new Map();
    for (const placement of placements) {
      newCount.set(placement.teamId, (newCount.get(placement.teamId) ?? 0) + 1);
    }
    const clash = placements.find(
      (placement) =>
        (heldCount.get(placement.teamId) ?? 0) + (newCount.get(placement.teamId) ?? 0) >
        (targetOf.get(placement.teamId) ?? 1)
    );
    // Each new placement is dated from the date the solver judged it from
    // (M4.8 Q7), else this page's own clock.
    const pageToday = seasonCalendarDate(Date.now(), timezone);
    const seasonToday = runLiveFrom(autoScheduler.result) ?? pageToday;
    // A placement in a slot whose window has already ended has no dates left
    // to hold -- nor has one the daylight pass truncated to end before today.
    // The dated solver (M4.8) never offers such a slot from its own today; but
    // a run reviewed after midnight can hold one whose last date was the
    // solver's today and is now past, so "ended" is judged on the later of the
    // two clocks. The range staged is still the one the solver judged.
    const endedBefore =
      pageToday && seasonToday && pageToday > seasonToday ? pageToday : seasonToday;
    const ended = endedBefore
      ? placements.filter((placement) => {
          // The judged range's end when the run sent one (M4.8), else the
          // slot's as this page loaded it.
          const judged = judgedPlacementRange(placement);
          if (judged) return practiceRangeBounds(judged).last < endedBefore;
          const slot = slotById.get(placement.slotId);
          return (
            Boolean(slot) &&
            (slot.effectiveUntil < endedBefore ||
              (Boolean(placement.effectiveUntil) && placement.effectiveUntil < endedBefore))
          );
        })
      : [];
    const refusal = clash
      ? `The scheduler proposed a practice for team ${clash.teamId}, which already has ` +
        ((targetOf.get(clash.teamId) ?? 1) === 1
          ? 'one. '
          : `its ${targetOf.get(clash.teamId)} practices a week. `) +
        'Assigned practices are locked, so nothing was staged.'
      : !seasonToday
        ? "Today's date on the season's clock is unknown, so new practices cannot be dated."
        : ended.length > 0
          ? `The scheduler placed ${ended.map((p) => p.teamId).join(', ')} in a practice slot ` +
            `whose dates end before today (${endedBefore}), so nothing was staged.`
          : null;
    if (refusal) {
      setReviewAssignments(null);
      setApplyStatus('error');
      setApplyError(refusal);
      // A clock still loading is not a verdict on this run: leave it
      // unreviewed so it is staged once the season's settings arrive.
      if (seasonToday) setReviewedSchedulerRunId(resultRunId);
      return;
    }

    const nextAssignments = [
      ...seasonRows.map((assignment, index) =>
        buildDisplayAssignment({ assignment, index, runId: null, teamById, slotById })
      ),
      ...placements.map((assignment, index) => {
        const slot = slotById.get(assignment.slotId);
        return buildDisplayAssignment({
          // A slot this page has not loaded keeps the display's own fallback;
          // Apply then refuses it by name (`missingSlot`).
          assignment: slot
            ? {
                ...assignment,
                effectiveDateRange:
                  judgedPlacementRange(assignment) ??
                  newPlacementRange(slot, seasonToday, assignment.effectiveUntil ?? null),
              }
            : assignment,
          index,
          runId: autoScheduler.result.runId,
          teamById,
          slotById,
        });
      }),
    ];

    setReviewAssignments(nextAssignments);
    setApplyStatus('review');
    setApplyError(null);
    setStatusMessage(null);
    setTeamWarnings([]);
    setReviewedSchedulerRunId(resultRunId);
  }, [
    autoScheduler.result,
    autoScheduler.status,
    reviewedSchedulerRunId,
    seasonRows,
    slotById,
    teamById,
    timezone,
  ]);

  // A run that places nothing has nothing to Apply (the Apply button and the writer both refuse an
  // empty review), so the practice save that rebuilds the TIME TBD list never runs for it, and the list
  // would still say what the run before it did. Bring the list up to date here, from the roster and the
  // saved assignments; the export does the same before it reads. The result is not needed (the export
  // reads the list); a failure is said, because the export would refuse until it is fixed.
  const seasonIdForTbd = currentSeasonSetting?.id ?? null;
  useEffect(() => {
    if (!canManageSchedule || !seasonIdForTbd) return;
    if (autoScheduler.status !== 'completed' || !autoScheduler.result) return;
    if ((autoScheduler.result.assignments ?? []).length > 0) return;
    const runKey = `${seasonIdForTbd}:${autoScheduler.result.runId ?? 'latest-auto-scheduler-result'}`;
    if (tbdRefreshedForRun.current === runKey) return;
    tbdRefreshedForRun.current = runKey;
    setTbdRefreshError(null);
    refreshScheduleTbd(supabase, seasonIdForTbd).catch((err) => {
      logger.error('TIME TBD refresh error:', err);
      setTbdRefreshError(
        `The list of practices not scheduled yet could not be brought up to date after this run (${err.message}). The master export tries again and will not make files until it can.`
      );
    });
  }, [autoScheduler.result, autoScheduler.status, canManageSchedule, seasonIdForTbd]);

  const localAssignments = reviewAssignments ?? assignments;
  const isColdStart = !schedulerTeams.length;

  // What the fairness panel evaluates: the shown assignments against the same
  // teams and slots the auto-scheduler is sent. It used to get `assignments`
  // alone, so `fairness-scoring` scored an empty roster and reported zero coach
  // conflicts for every schedule (audit 13.1, #364). Only the fields the Edge's
  // `ScoringInputSchema` reads are sent: each row's ids through the page's own
  // resolvers (a stored row may carry `practice_slot_id` alone), the teams'
  // head and assistant coaches, and the slots' instants on the season's clock.
  // Dated (M4.7): each slot also carries its dating (`slotDating`) and each row
  // its range -- the stored `effectiveDateRange`, or a staged placement's
  // `newPlacementRange` -- so a closed series and its successor are judged on
  // the dates each is live, not as one weekly instant. Saved exceptions (the
  // M4.7 follow-up): each stored row carries its `id`, and the season's live
  // exceptions are sent with them, so a relocated week is judged at its new
  // slot and a TIME TBD week is reported rather than counted. A staged
  // placement has no stored id, so no saved exception can name it.
  // `null` while a read is still landing or after one failed (the page reports
  // those failures itself), so the panel never scores a partial list as the
  // season's. Memoized so the panel's debounced request isn't restarted by
  // every render.
  const evaluationReadsPending = [
    dashboardLoading.team,
    dashboardLoading.practice,
    practiceSlotsLoading,
    seasonClockLoading,
    errors.team,
    errors.practice,
    practiceSlotsError,
    // Never scored as if the season had no exceptions when they were unread.
    seasonExceptions.loading,
    seasonExceptions.error,
  ].some(Boolean);
  const evaluationPracticeData = useMemo(
    () =>
      evaluationReadsPending
        ? null
        : {
            assignments: localAssignments.map((assignment) => ({
              // A display row's synthetic id is not a stored one (`persisted`).
              id: assignment.persisted === false ? null : (assignment.id ?? null),
              teamId: getAssignmentTeamId(assignment),
              slotId: getAssignmentSlotId(assignment),
              effectiveDateRange:
                assignment.effectiveDateRange ?? assignment.effective_date_range ?? null,
            })),
            exceptions: seasonExceptions.rows,
            teams: schedulerTeams.map(({ id, division, coachId, assistantCoachIds }) => ({
              id,
              division,
              coachId,
              assistantCoachIds,
            })),
            slots: schedulerSlots.map((slot) => ({
              id: slot.id,
              day: slot.day,
              capacity: slot.capacity,
              start: slot.start,
              end: slot.end,
              ...slotDating(slot),
            })),
          },
    [
      evaluationReadsPending,
      localAssignments,
      schedulerTeams,
      schedulerSlots,
      seasonExceptions.rows,
    ]
  );
  // Said, not only withheld: the panel falls silent without its inputs.
  const seasonExceptionsMessage = seasonExceptions.error
    ? "This season's saved practice changes (moved and TIME TBD practices) could not be read, " +
      `so the schedule is not evaluated (${seasonExceptions.error.message ?? 'unreadable'}).`
    : null;
  const schoolDayEnd =
    currentSeasonSetting?.school_day_end ?? currentSeasonSetting?.schoolDayEnd ?? undefined;

  // Every current row of the SEASON, whatever its source or run: all of them
  // are locked (ruling 2). The function loads the same set itself and uses
  // this list only as a cross-check, refusing the run on any mismatch -- so it
  // is the season read, never the latest run's rows or the staged review.
  const lockedAssignments = useMemo(() => seasonRows.map(toLockedAssignment), [seasonRows]);

  // Each slot's load on its busiest date from the season's today on (M4.7,
  // plan Q5): an override starts today, so a series that has already ended
  // does not take a place, and a past week's load is not this choice's.
  // Read on every render and passed as a dependency, so a page left open past
  // midnight recounts on its next render rather than clipping at yesterday.
  const overrideSeasonToday = seasonCalendarDate(Date.now(), timezone);
  const overrideBaseSlots = useMemo(() => {
    const load = overrideSlotLoad({
      slots: schedulerSlots.map((slot) => ({ id: slot.id, ...slotDating(slot) })),
      assignments: localAssignments.map((assignment) => ({
        slotId: getAssignmentSlotId(assignment),
        effectiveDateRange:
          assignment.effectiveDateRange ?? assignment.effective_date_range ?? null,
      })),
      seasonToday: overrideSeasonToday,
    });

    return schedulerSlots.map((slot) => ({
      baseSlotId: slot.id,
      day: slot.day,
      startLabel: slot.startTime.slice(0, 5),
      totalCapacity: slot.capacity,
      // A slot with no date left from today has no place to offer: shown full,
      // as the stage handler refuses it.
      totalAssigned: load.get(slot.id) ?? slot.capacity,
    }));
  }, [localAssignments, schedulerSlots, overrideSeasonToday]);

  // **Unplaceable slots no longer disable the scheduler by themselves.** They
  // used to (`Boolean(slotShapeError)`), back when one unreadable row emptied
  // the whole list; now a refusal is per row, so blocking on one would cost the
  // operator the other four hundred. The season-wide case still blocks, and
  // blocks by arithmetic rather than by a special rule: a season with no
  // timezone has no clock for any slot, so `schedulerSlots` is empty and the
  // `!schedulerSlots.length` arm fires. That is `GameSchedulingPage`'s
  // contract, not a second one.
  //
  // **`seasonClockLoading` is NOT redundant with that arm**, which is why it
  // stays and why `GameSchedulingPage` has now grown it too. The arithmetic
  // above covers reason (1) of `isSeasonClockLoading` -- no clock read yet, so
  // no slot places. It does not cover reason (3): after an organisation switch
  // the season row still in hand belongs to the one just left, so it HAS a
  // timezone, every slot places against it, and the count arm is false while
  // the clock is another tenant's.
  // Never run against a partial or missing lock set: until the season read
  // completes (or after it fails) the scheduler stays disabled, with a reason.
  const seasonPracticeUnread = !seasonPractice.loaded;
  const schedulerDisabled =
    seasonPracticeUnread ||
    dashboardLoading.practice ||
    practiceSlotsLoading ||
    seasonClockLoading ||
    isColdStart ||
    !schedulerSlots.length ||
    !canManageSchedule;

  /**
   * **"No slots" is a claim, and it was being made when it was false.**
   *
   * Two arms guard it, both taken from `composeSchedulerReadinessMessage` in
   * `GameSchedulingPage.jsx`:
   *
   * - While the season row is in flight, `seasonClockLoading` suppresses
   *   `unplaceableSlotMessage` -- correctly, since every entry would say
   *   `SEASON_TIMEZONE_MISSING` about a clock nobody has read yet -- but
   *   `schedulerSlots` is empty for the same reason, so the third arm fired
   *   and the operator was told there are no practice slots. There are; they
   *   have not been placed yet.
   * - Once it has landed, slots refused for a real reason are reported BY
   *   that reason. Saying "no slots are available" alongside "3 slots shown as
   *   TIME TBD" is two answers to one question, and the unhelpful one is the
   *   one that reads like a data problem.
   */
  /**
   * The Edge Function's non-blocking timing advisories, bucketed by **code**.
   *
   * Bucketed for the reason everything else in this change is: each finding's
   * `message` embeds that slot's own date and time, so one line per finding is
   * one line per slot, and the case that produces them at scale is a whole
   * season of practices on a fall-back night.
   */
  const timingFindingMessage = useMemo(
    () => describeTimingFindings(autoScheduler.result?.timingFindings),
    [autoScheduler.result]
  );
  /** The daylight post-pass's report (8.9 PR 6), one line per kind. */
  const daylightMessage = useMemo(
    () => describeDaylightReport(autoScheduler.result?.daylight),
    [autoScheduler.result]
  );
  // M4.8: saved practices the run held season-long (range unreadable) or
  // that have ended, so the operator sees why a slot was kept or offered.
  const lockMessage = useMemo(
    () => describeLockReport(autoScheduler.result?.lock),
    [autoScheduler.result]
  );

  const seasonPracticeMessage = seasonPractice.error
    ? "This season's current practices could not be read, so the scheduler cannot " +
      `honour them and will not run (${seasonPractice.error.message}).`
    : seasonPractice.loading
      ? "Loading this season's current practices…"
      : null;
  const schedulerReadinessMessage =
    seasonPracticeMessage ||
    practiceSlotsError ||
    (seasonClockLoading ? "Loading this season's settings…" : null) ||
    unplaceableSlotMessage ||
    (!practiceSlotsLoading && !schedulerSlots.length && !isColdStart && !unplaceableSlots.length
      ? 'No practice slots are available for this organization.'
      : null);

  const handleAutoGenerate = useCallback(async () => {
    if (!canManageSchedule || schedulerDisabled) return;

    setReviewAssignments(null);
    setReviewedSchedulerRunId(null);
    setApplyStatus('idle');
    setApplyError(null);
    setStatusMessage(null);

    // `timezone` is deliberately NOT sent. It used to be, and
    // `auto-scheduler/index.ts` contained zero occurrences of the string
    // (LIVE-7). The function now reads `season_settings.timezone` itself, which
    // makes the value authoritative as well as read; sending it too would be a
    // second answer to the same question. What goes over the wire is
    // `schedulerSlots`, whose `start`/`end` are already instants on that clock.
    //
    // `schoolDayEnd` is not sent either (#51): the function has no code for
    // it, so it was a field sent and ignored. The solver does not enforce it.
    // It is still read below, where `buildPracticeRunResults` hands it to core
    // `evaluatePracticeSchedule`, which reports school-hour warnings on Apply.
    await autoScheduler.trigger({
      teams: schedulerTeams,
      slots: schedulerSlots,
      lockedAssignments,
      scoringWeights: {},
      seasonSettingsId: currentSeasonSetting?.id,
      config: autoSchedulerConfig(isDemoOrganization(currentOrganization)),
    });
  }, [
    autoScheduler,
    canManageSchedule,
    currentOrganization,
    currentSeasonSetting?.id,
    lockedAssignments,
    schedulerDisabled,
    schedulerSlots,
    schedulerTeams,
  ]);

  // Auto-run when arriving from the dashboard "Run Practice Scheduling" button.
  // Fires once the page is ready (slots loaded, permission granted); otherwise
  // the readiness message explains what is missing.
  useAutoRunOnNavigate({
    intentKey: 'autoRunPractice',
    ready: !schedulerDisabled,
    onRun: handleAutoGenerate,
  });

  const cancelAutoScheduler = useCallback(() => {
    autoScheduler.cancel();
    setReviewAssignments(null);
    setApplyStatus('cancelled');
    setApplyError(null);
  }, [autoScheduler]);

  const resetAutoScheduler = useCallback(() => {
    autoScheduler.reset();
    setReviewAssignments(null);
    setReviewedSchedulerRunId(null);
    setApplyStatus('idle');
    setApplyError(null);
    setStatusMessage(null);
  }, [autoScheduler]);

  const discardReview = useCallback(() => {
    autoScheduler.reset();
    setReviewAssignments(null);
    setReviewedSchedulerRunId(null);
    setApplyStatus('discarded');
    setApplyError(null);
    setStatusMessage(null);
  }, [autoScheduler]);

  /**
   * The schedule fingerprint (Q4), read BEFORE the rows a prompt shows (as
   * `loadPracticeRepairSnapshot` reads it), so any change after that read is
   * refused by the writer as stale instead of unlocking a row nobody was
   * shown. Unreadable blocks Confirm: the override is never blind.
   */
  const readOverrideFingerprint = useCallback(async () => {
    try {
      const print = await supabase.rpc('practice_schedule_fingerprint', {
        p_season_settings_id: currentSeasonSetting?.id,
      });
      if (print?.error || typeof print?.data !== 'string' || print.data === '') {
        throw new Error(print?.error?.message ?? 'unreadable');
      }
      return { baseFingerprint: print.data, blocked: null };
    } catch {
      return {
        baseFingerprint: null,
        blocked:
          "The schedule's fingerprint could not be read, so a change made elsewhere while " +
          'this is open could not be detected. Close this and Apply again.',
      };
    }
  }, [currentSeasonSetting?.id]);

  /** The season's current rows, read now: the prompt never works from a cache. */
  const readSeasonRows = useCallback(
    () =>
      loadSeasonPracticeAssignments(supabase, {
        organizationId: currentOrganization?.id,
        seasonSettingsId: currentSeasonSetting?.id,
      }).catch((err) => ({ ok: false, message: err?.message ?? 'unreadable', rows: [] })),
    [currentOrganization?.id, currentSeasonSetting?.id]
  );

  /** Open (or reopen) the override prompt on `plan`, with the print read before it. */
  const openOverridePrompt = useCallback((plan, notice, print) => {
    setOverridePrompt((previous) => ({
      plan,
      baseFingerprint: print.baseFingerprint,
      blocked: print.blocked,
      notice,
      busy: false,
      key: (previous?.key ?? 0) + 1,
    }));
  }, []);

  /**
   * What the override prompt's Confirm accepted, handed to the next Apply and
   * consumed by it: null for the Apply button. (A ref, not a parameter, so
   * the Apply callback's signature -- and the rest of it -- stays as it was.)
   *
   * @type {React.MutableRefObject<{ prune: Array<Record<string, any>>,
   *   today: string|null, reasonCode: string, baseFingerprint: string|null } | null>}
   */
  const overrideConfirmation = useRef(null);

  const handleApplySchedule = useCallback(async () => {
    const confirmation = overrideConfirmation.current;
    overrideConfirmation.current = null;
    if (!canManageSchedule || !canApplySchedule || !reviewAssignments?.length) return;
    // A refusal while the override prompt is open is shown in it, not behind
    // its overlay (plan §2.9).
    const refuse = (text) => {
      if (confirmation) {
        setOverridePrompt(
          (prompt) => prompt && { ...prompt, busy: false, notice: { tone: 'alert', text } }
        );
        return;
      }
      setApplyError(text);
      setApplyStatus('error');
    };

    const persistenceAssignments = reviewAssignments.map(toPersistenceAssignment);
    const missingSlot = persistenceAssignments.find(
      (assignment) => !slotById.has(assignment.slotId)
    );

    if (missingSlot) {
      refuse('One or more staged assignments references a practice slot that no longer exists.');
      return;
    }

    // A placement past sunset on unlit ground is kept whole and only flagged (owner, 2026-10-27):
    // the auto-scheduler no longer cuts it short, so Apply records no daylight TIME TBD exception.

    const runId = autoScheduler.result?.runId ?? practice?.runId ?? undefined;
    const now = new Date().toISOString();

    // Operator ruling 2 (plan §2.1): every saved row this save would make the
    // writer remove is locked. The admin is asked first; nothing is sent
    // until they accept, and then exactly those rows go in `unlock`. The
    // auto-scheduler's review places only teams with no row, so it computes
    // an empty set and saves as before (§2.6).
    const stagedTeamIds = reviewAssignments
      .filter((assignment) => assignment.stagedOverride === true)
      .map(getAssignmentTeamId);
    // The plan keeps the read it was built from, so the prompt's "kept"
    // history is that read's too. The replaced series that started before
    // today are closed on yesterday, never deleted (operator decision, #546).
    const seasonToday = seasonCalendarDate(Date.now(), timezone);
    const planOf = (rows) => {
      const plan = gridOverridePlan({
        seasonRows: rows,
        assignments: persistenceAssignments,
        slotById,
        stagedTeamIds,
      });
      const closes = seasonToday ? gridOverrideCloses(plan.prune, seasonToday) : [];
      const undatable = seasonToday ? gridOverrideUndatable(plan.prune, seasonToday) : [];
      return { ...plan, closes, undatable, cuts: [], today: seasonToday, rows };
    };
    // The live exception windows the override would cut (the enact's
    // CLOSE_CUTS_LIVE_EXCEPTION contract), read for the replaced rows only.
    // Unreadable refuses: the override is never blind.
    const withCuts = async (plan) => {
      if (plan.prune.length === 0) return plan;
      const { data, error } = await supabase
        .from('practice_exceptions')
        .select('id, assignment_id, window, withdrawn_at')
        .in(
          'assignment_id',
          plan.prune.map((row) => row.id)
        );
      if (error) return null;
      return { ...plan, cuts: gridOverrideCutWindows(plan.prune, plan.closes, data ?? []) };
    };
    let unlock = [];
    let closes = [];
    let baseFingerprint = null;
    // Every judgement below is on a FRESH read, never the cached `seasonRows`
    // (empty while a refetch is in flight), with the fingerprint read first.
    if (confirmation) {
      setOverridePrompt((prompt) => prompt && { ...prompt, busy: true, notice: null });
    }
    const print = await readOverrideFingerprint();
    const fresh = await readSeasonRows();
    if (fresh.ok !== true) {
      refuse(
        "This season's current practices could not be read, so the save cannot tell which " +
          `saved practices it would replace. Nothing was saved (${fresh.message}).`
      );
      return;
    }
    const plan = await withCuts(planOf(fresh.rows));
    if (!plan) {
      refuse(
        "The replaced practices' saved exceptions could not be read, so the save cannot tell " +
          'whether ending them cuts one. Nothing was saved.'
      );
      return;
    }
    if (plan.prune.length > 0 && !seasonToday) {
      refuse(
        "Today's date on the season's clock is unknown, so the replaced practice cannot be " +
          'ended on yesterday. Nothing was saved.'
      );
      return;
    }
    // #546: a staged row dated before today (the date rolled over since it
    // was staged) would claim a past day. Never re-dated silently.
    if (
      reviewAssignments.some(
        (assignment) =>
          assignment.stagedOverride === true &&
          (practiceRangeBounds(assignment.effectiveDateRange)?.first ?? seasonToday) < seasonToday
      )
    ) {
      refuse(
        `The date has changed (today is ${seasonToday}) since the override was staged, so it ` +
          'would claim a day already past. Discard the review and stage it again.'
      );
      return;
    }
    if (!confirmation) {
      if (plan.prune.length > 0) {
        openOverridePrompt(plan, null, print);
        return;
      }
      if (plan.overlaps.length > 0) {
        refuse(
          'A staged practice double-books a saved practice of the same team on the same ' +
            'weekday and time, which cannot be saved. Choose another slot.'
        );
        return;
      }
    } else {
      // Recompute, not what the prompt opened with: a row added, removed or
      // re-ranged since then must be shown before it is unlocked (the
      // enact's `prompt-changed` rule).
      if (
        plan.strays.length > 0 ||
        !samePruneSet(plan.prune, confirmation.prune) ||
        plan.today !== confirmation.today
      ) {
        refetchSeasonPractice();
        if (plan.prune.length === 0) {
          setOverridePrompt(null);
          setStatusMessage(
            'The saved schedule changed while the override prompt was open, and nothing ' +
              'staged needs unlocking now. Nothing was saved; Apply again to save.'
          );
          return;
        }
        openOverridePrompt(
          plan,
          {
            tone: 'alert',
            text:
              'The saved schedule changed while this prompt was open, so nothing was saved. ' +
              'Check the practices below and confirm again.',
          },
          print
        );
        return;
      }
      if (plan.overlaps.length > 0 || plan.undatable.length > 0 || plan.cuts.length > 0) {
        refuse(
          'This override cannot be saved as shown: it would double-book a kept practice, ' +
            'remove a practice whose dates cannot be read, or cut a saved exception.'
        );
        return;
      }
      unlock = gridOverrideUnlock(
        plan.prune,
        gridOverrideReason({ runId, code: confirmation.reasonCode })
      );
      closes = plan.closes;
      baseFingerprint = confirmation.baseFingerprint;
    }

    setApplyStatus('applying');
    setApplyError(null);
    setTeamWarnings([]);

    // The core `practiceMetrics` report over the assignments actually being
    // applied -- which is the shape `practiceSummaryMapper`,
    // `PracticeReadinessPanel` and `seed.sql` all already expect, and the one
    // this call site alone used not to write. The Edge evaluator's report is
    // kept under `edgeEvaluation`, named for its producer so the two arms
    // cannot be confused. See `buildPracticeRunResults` for why hoisting it
    // instead would have been the wrong arm AND the wrong schedule.
    //
    // Built before the call rather than inline so the outcome can be read
    // back below: a run it could not measure has to reach the operator, not
    // just the JSON column.
    // Dated, as the panel is (M4.7, plan Q9): the persisted report must be
    // the answer the panel showed, not a first-occurrence one.
    const results = buildPracticeRunResults({
      assignments: persistenceAssignments,
      unassigned: autoScheduler.result?.unassigned ?? [],
      teams: schedulerTeams,
      noPracticeTeamIds: autoScheduler.result?.practices?.noPractices ?? [],
      slots: schedulerSlots.map((slot) => ({ ...slot, ...slotDating(slot) })),
      // Unread is not none: without a complete read the run records no
      // metrics and the Apply status says why (`metricsUnavailable`).
      exceptions: seasonExceptions.loaded ? seasonExceptions.rows : null,
      schoolDayEnd,
      timezone,
      edgeEvaluation: autoScheduler.result?.evaluation ?? null,
      optimization: autoScheduler.result?.optimization ?? null,
    });

    try {
      // Only a save with an accepted override carries a repair body: without
      // one the Edge sends the v2 argument set (#461). The assignments are the
      // staged payload either way; an override's replaced series are ended on
      // yesterday through `closes`.
      const persist =
        unlock.length > 0
          ? (request) =>
              persistPracticeRepair({
                ...request,
                unlock,
                closes,
                ...(baseFingerprint ? { baseFingerprint } : {}),
              })
          : persistPracticeScheduleReview;
      const result = await persist({
        assignments: persistenceAssignments,
        slots: schedulerSlots,
        runId,
        runMetadata: {
          runId,
          seasonSettingsId: currentSeasonSetting?.id,
          parameters: {
            organizationId: currentOrganization?.id,
            teamCount: schedulerTeams.length,
            slotCount: schedulerSlots.length,
            lockedCount: lockedAssignments.length,
            schoolDayEnd,
            timezone,
          },
          metrics: autoScheduler.result?.optimization ?? {},
          results,
          completedAt: now,
        },
      });

      const appliedRunId = result.runId ?? runId ?? null;
      setAssignments(
        reviewAssignments.map((assignment) => ({
          ...assignment,
          runId: appliedRunId,
          source: normalizeAssignmentSource(assignment.source),
          // Saved: no longer an override staged in THIS session (plan §2.1).
          stagedOverride: false,
        }))
      );
      setReviewAssignments(null);
      setOverridePrompt(null);
      setApplyStatus('applied');
      // The save created rows the page knows only by review ids. Re-read the
      // season so the next run's cross-check names them by their real ids,
      // its exceptions, which the save may have written or cut, and the
      // grid's rows, which replace the review rows above once they land: an
      // exception the save keyed to a new row's id names no review row, so
      // without this the evaluation reads it as `ROW_UNREAD` until a reload.
      refetchSeasonPractice();
      refetchSeasonExceptions();
      refetchPracticeSchedule?.();
      // The schedule was persisted either way -- this is not an error -- but
      // a run with no readiness metrics must say so here. The panel can only
      // fall silent (it gates on `summary.unassignedTeams`), and a silent
      // panel is indistinguishable from a season with nothing to report.
      setTeamWarnings(
        buildTeamsWithoutPracticeWarnings({
          teamsWithoutPractice: result.teamsWithoutPractice,
          unassigned: autoScheduler.result?.unassigned ?? [],
        })
      );
      setStatusMessage(
        buildPracticeApplyStatus({
          metricsUnavailableReason: results.metricsUnavailable
            ? results.metricsUnavailable.reason
            : null,
          supersededCount: result.supersededCount,
          retainedManualCount: result.retainedManualCount,
        })
      );
    } catch (err) {
      // A save that timed out, or answered 2xx with a body that could not be
      // read, may still have been written (the message says the outcome is not
      // known). Read the season again, the locked set and the grid's rows, so
      // neither the next run nor the grid is built on the read from before it.
      if (isUnknownPersistenceOutcome(err)) {
        refetchSeasonPractice();
        refetchSeasonExceptions();
        refetchPracticeSchedule?.();
      }
      // Writer v3's lock (ruling 2): a save that would replace a saved
      // practice it does not unlock is refused. Say which one in words; the
      // raw text names it only by id. Every other refusal keeps its message.
      const locked = parsePracticeLockRefusal(err);
      const isLockedRow = (row) =>
        Boolean(locked?.assignmentId) &&
        String(row?.id ?? '').toLowerCase() === locked.assignmentId.toLowerCase();
      const lockedRows = [seasonRows.find(isLockedRow), assignments.find(isLockedRow)];
      const message = locked
        ? describePracticeLockRefusal(
            lockedRowOf(lockedRows, { teamById, slotRows: practiceSlotRows }),
            locked.cause
          )
        : err.message || 'Practice schedule changes could not be applied.';
      if (confirmation) {
        // A refusal of an accepted override is shown in the prompt, which
        // keeps focus (plan §2.9). The staged review is left as it was.
        setApplyStatus('review');
        if (err?.code === PRACTICE_SCHEDULE_STALE) {
          // Q4: the schedule changed since the prompt opened. Re-read and
          // reopen on the fresh read; never resend on the old one.
          refetchSeasonPractice();
          const stalePrint = await readOverrideFingerprint();
          const reread = await readSeasonRows();
          const notice = {
            tone: 'alert',
            text:
              'The saved schedule changed since this prompt opened, so nothing was saved. ' +
              'It has been re-read: check the practices below and confirm again.',
          };
          if (reread.ok === true) {
            openOverridePrompt(
              (await withCuts(planOf(reread.rows))) ?? planOf(reread.rows),
              notice,
              stalePrint
            );
          } else {
            setOverridePrompt((prompt) => prompt && { ...prompt, busy: false, notice });
          }
          return;
        }
        // The writer's own admin-with-a-uid gate (plan §2.8).
        const text = String(err?.message ?? '').startsWith('unlock requires an org admin')
          ? 'Only an organization admin can replace a saved practice.'
          : message;
        setOverridePrompt(
          (prompt) => prompt && { ...prompt, busy: false, notice: { tone: 'alert', text } }
        );
        return;
      }
      setApplyError(message);
      setApplyStatus('error');
    }
  }, [
    assignments,
    autoScheduler.result,
    canApplySchedule,
    canManageSchedule,
    currentOrganization?.id,
    currentSeasonSetting?.id,
    lockedAssignments.length,
    openOverridePrompt,
    practice?.runId,
    practiceSlotRows,
    readOverrideFingerprint,
    readSeasonRows,
    refetchPracticeSchedule,
    refetchSeasonExceptions,
    refetchSeasonPractice,
    reviewAssignments,
    schedulerSlots,
    seasonExceptions.loaded,
    seasonExceptions.rows,
    // The array, not its length: the roster is now an input to the metrics
    // report this callback persists, so a change of membership at an
    // unchanged count has to re-create it.
    schedulerTeams,
    schoolDayEnd,
    seasonRows,
    slotById,
    teamById,
    timezone,
  ]);

  const handleToggleLock = useCallback(
    (assignmentId, nextSource) => {
      if (!canManageSchedule) return;

      const staged = localAssignments.map((assignment) =>
        assignment.id === assignmentId
          ? { ...assignment, source: normalizeAssignmentSource(nextSource) }
          : assignment
      );

      setReviewAssignments(staged);
      setApplyStatus('review');
      setApplyError(null);
      setStatusMessage('Manual-choice mark staged. Apply the schedule to persist it.');
    },
    [canManageSchedule, localAssignments]
  );

  const handleCancelPracticeAssignment = useCallback(async (assignment) => {
    const teamName = assignment.teams?.name ?? 'this team';
    if (!window.confirm(`Cancel the practice assignment for ${teamName}? This cannot be undone.`))
      return;
    const { error } = await supabase.rpc('admin_cancel_practice_assignment', {
      p_assignment_id: assignment.id,
    });
    if (error) {
      window.alert(error.message || 'Cancel failed');
    } else {
      setAssignments((prev) => prev.filter((a) => a.id !== assignment.id));
    }
  }, []);

  const handleStageManualAssignment = useCallback(
    (teamId, slotId) => {
      if (!canManageSchedule) return;

      // Operator decision on #546: an override never rewrites history. The
      // staged row starts TODAY on the season's clock (`newPlacementRange`,
      // as a run's new placement does) -- for every staged team, so a
      // re-stage or a team with no practice never claims weeks already past
      // -- and a replaced series is closed on yesterday at Apply.
      const seasonToday = seasonCalendarDate(Date.now(), timezone);
      const stagedSlot = slotById.get(slotId);
      const todayRange =
        stagedSlot && seasonToday ? newPlacementRange(stagedSlot, seasonToday) : null;
      if (!practiceRangeBounds(todayRange)) {
        setApplyError(
          !seasonToday
            ? "Today's date on the season's clock is unknown, so the override cannot be dated."
            : `That practice slot's dates end before today (${seasonToday}), so nothing was staged.`
        );
        return;
      }

      const nextAssignment = buildDisplayAssignment({
        assignment: {
          id: `staged-${teamId}-${slotId}`,
          teamId,
          slotId,
          source: 'manual',
          // The override prompt may unlock only a team staged here (plan
          // §2.1): the review row itself records it, so a review replaced by
          // a run or discarded carries no stale staged set.
          stagedOverride: true,
          effectiveDateRange: todayRange,
        },
        index: localAssignments.length,
        runId: autoScheduler.result?.runId ?? practice?.runId ?? null,
        teamById,
        slotById,
      });

      const isTeamRow = (assignment) => String(getAssignmentTeamId(assignment)) === String(teamId);
      const replaced = localAssignments.some(isTeamRow);
      // An override replaces the team's CURRENT series only. A series that
      // ended before today -- as a re-home's `closes` leaves it -- is history:
      // it stays in the payload as it is, so the writer keeps it by its key.
      // #546: decided by DATE, not by "ends before another series starts"
      // (#541's first rule): a series running through today is current, and
      // is closed on yesterday at Apply. Ranges are read with core
      // `practiceRangeBounds`, as `toPersistenceAssignment` reads them; a range
      // that does not read is treated as current, never as history.
      const boundsOf = (assignment) =>
        practiceRangeBounds(assignment.effectiveDateRange ?? assignment.effective_date_range);
      const isClosed = (assignment) => {
        const bounds = boundsOf(assignment);
        return Boolean(bounds && bounds.last < seasonToday);
      };
      // Several CURRENT series (two weekdays) are ambiguous: which day does the
      // override replace? Not guessed. Today's behaviour is kept: one staged
      // row, the team's other current rows dropped (the old per-row replace
      // sent one key for all of them).
      let stagedOnce = false;
      const staged = replaced
        ? localAssignments.flatMap((assignment) => {
            if (!isTeamRow(assignment) || isClosed(assignment)) return [assignment];
            if (stagedOnce) return [];
            stagedOnce = true;
            return [nextAssignment];
          })
        : [...localAssignments, nextAssignment];
      // Every row of the team was history (closed, or ended before today):
      // nothing current to replace, so the override is an addition.
      if (replaced && !stagedOnce) staged.push(nextAssignment);

      setReviewAssignments(staged);
      setApplyStatus('review');
      setApplyError(null);
      setStatusMessage('Manual override staged. Apply the schedule to persist it.');
    },
    [
      autoScheduler.result?.runId,
      canManageSchedule,
      localAssignments,
      practice?.runId,
      slotById,
      teamById,
      timezone,
    ]
  );

  /**
   * What the override prompt shows (plan §2.2), from its plan and the staged
   * review: per team the series replaced, the staged rows replacing them,
   * and the history kept; then the rows it cannot unlock, by name.
   */
  const overrideView = useMemo(() => {
    if (!overridePrompt) return null;
    const { plan } = overridePrompt;
    const lookups = { teamById, slotRows: practiceSlotRows };
    const lower = (value) => String(value ?? '').toLowerCase();
    const strayIds = new Set(plan.strays.map((row) => lower(row.id)));
    const pruneIds = new Set(plan.prune.map((row) => lower(row.id)));
    const nameOf = (rows) => lockedRowOf(rows, lookups)?.teamName ?? null;
    const teams = [];
    for (const row of plan.prune) {
      if (strayIds.has(lower(row.id))) continue;
      const teamId = String(getAssignmentTeamId(row));
      let team = teams.find((entry) => entry.teamId === teamId);
      if (!team) {
        const isTeam = (r) => lower(getAssignmentTeamId(r)) === lower(teamId);
        team = {
          teamId,
          teamName: nameOf([row]) ?? 'This team',
          past: null,
          replacing: [],
          replacement: (reviewAssignments ?? [])
            .filter((r) => r.stagedOverride === true && isTeam(r))
            .map((r) => seriesLineOf([r], lookups)),
          kept: plan.rows
            .filter((r) => isTeam(r) && !pruneIds.has(lower(r.id)))
            .map((r) => seriesLineOf([r], lookups)),
        };
        teams.push(team);
      }
      // #546: a series that started before today is ended on yesterday, its
      // past kept; one that has not started yet is replaced whole.
      const close = plan.closes.find((c) => lower(c.assignment_id) === lower(row.id));
      team.replacing.push(
        `${seriesLineOf([row], lookups)} (${
          close ? `ends on ${close.last_day}` : 'not started yet, so replaced whole'
        })`
      );
      if (close) {
        team.past =
          `Practices up to ${close.last_day} are kept; from ${plan.today} ${team.teamName} ` +
          `practises ${team.replacement.join(' and ') || 'nothing'}.`;
      }
    }
    const strays = plan.strays.map(
      (row) =>
        `${nameOf([row]) ?? 'A team'}’s practice (${seriesLineOf([row], lookups)}) would be removed`
    );
    // The writer's double-booking refusal (:920-956), told before Confirm.
    const overlap = plan.overlaps[0];
    const undatable = plan.undatable[0];
    const cut = plan.cuts[0];
    const cutRow = cut && plan.prune.find((r) => lower(r.id) === lower(cut.assignment_id));
    const blocked = overlap
      ? `The new practice for ${nameOf([overlap]) ?? 'this team'} overlaps its kept series ` +
        `(${seriesLineOf([overlap], lookups)}) on the same weekday and time, which cannot be ` +
        'saved. Cancel and choose another slot.'
      : undatable
        ? `${nameOf([undatable]) ?? 'A team'}’s practice (${seriesLineOf([undatable], lookups)}) ` +
          'is not current or its dates cannot be read, so the override cannot end it on ' +
          'yesterday. Nothing can be saved here.'
        : cut
          ? `${nameOf([cutRow]) ?? 'A team'}’s practice has a saved exception (${cut.window}) ` +
            'after the day it would end, and the grid does not withdraw exceptions. Withdraw ' +
            'it first, then Apply again.'
          : overridePrompt.blocked;
    return { teams, strays, blocked };
  }, [overridePrompt, practiceSlotRows, reviewAssignments, teamById]);

  const closeOverridePrompt = useCallback(() => setOverridePrompt(null), []);
  const confirmOverride = useCallback(
    (reasonCode) => {
      if (!overridePrompt) return;
      overrideConfirmation.current = {
        prune: overridePrompt.plan.prune,
        today: overridePrompt.plan.today,
        reasonCode,
        baseFingerprint: overridePrompt.baseFingerprint,
      };
      handleApplySchedule();
    },
    [handleApplySchedule, overridePrompt]
  );

  /**
   * Blackout conflicts for practices -- the other half of 8.4's second
   * acceptance criterion, rendered through the same banner the game page uses
   * rather than a second component that would drift from it.
   *
   * **The ground is enumerated from the slots' own embedded field rows**, not
   * from a separate registry read. That is safe in the direction the rule
   * cares about -- no slot can be missed, because every slot carries its field
   * -- and it is stated because the reverse enumeration would not be. What it
   * cannot do is reach a slot whose field row carries no `location_id` with a
   * VENUE-scoped closure; such a slot is still reached by a field-scoped one.
   */
  const blackoutWarnings = useMemo(() => {
    const { recurring, unreadable } = toFieldBookings({ practiceSlots: practiceSlotRows });
    const fieldRows = [];
    const seen = new Set();
    for (const row of practiceSlotRows) {
      const id = row?.fields?.id ?? row?.field_id;
      if (!id || seen.has(String(id))) continue;
      seen.add(String(id));
      fieldRows.push({
        id: String(id),
        locationId: row?.fields?.location_id ? String(row.fields.location_id) : null,
      });
    }
    const { findings } = findBlackoutConflicts({
      closures: toClosureInputs(fieldClosures),
      fields: fieldRows,
      dated: [],
      recurring,
    });
    return toBlackoutWarnings(findings, unreadable);
  }, [fieldClosures, practiceSlotRows]);

  return (
    <div className="animate-fadeIn space-y-8 max-w-[65ch] mx-auto w-full">
      <div className="flex justify-between items-start mb-8">
        <div>
          <h1 className="text-3xl font-display font-bold text-text-primary mb-2">
            Practice Scheduling
          </h1>
          <p className="text-text-muted">Configure and optimize team field assignments.</p>
        </div>
        {canManageSchedule && (
          <div className="flex gap-3">
            <Button
              variant={canEditSchedule ? 'primary' : 'secondary'}
              onClick={() => setIsEditMode(!isEditMode)}
              className="flex items-center gap-2"
            >
              {canEditSchedule ? <Save size={18} /> : <Edit2 size={18} />}
              {canEditSchedule ? 'Exit Manual Override' : 'Enter Manual Override'}
            </Button>
          </div>
        )}
      </div>

      {/* Above the conflict banner deliberately: blackout findings computed
          over a schedule that failed to load say nothing about the schedule.
          As on the game page, `dataError` is this page's own two sources
          rather than the hook's aggregate. */}
      <SeasonReadOnlyNote />

      <DataErrorBanner message={dataError} />

      <GameConflictBanner warnings={blackoutWarnings} />

      <Suspense
        fallback={
          <p className="text-sm text-text-muted" data-testid="capacity-unchecked">
            Slots against what each division needs: not checked yet.
          </p>
        }
      >
        <PracticeCapacityDemandPanel refreshKey={capacityRefreshKey} />
      </Suspense>

      <div className="grid grid-cols-1 lg:grid-cols-3 gap-8">
        <div className="lg:col-span-2">
          <AutoSchedulerPanel
            status={autoScheduler.status}
            progress={autoScheduler.progress}
            result={autoScheduler.result}
            error={autoScheduler.error}
            onTrigger={handleAutoGenerate}
            onCancel={cancelAutoScheduler}
            onReset={resetAutoScheduler}
            disabled={schedulerDisabled}
            teamNames={Object.fromEntries(displayTeams.map((team) => [team.id, team.name]))}
          />

          {schedulerReadinessMessage && (
            <div
              role="alert"
              className="mt-4 rounded-lg border border-amber-400/20 bg-amber-500/10 px-4 py-3 text-sm text-status-warning-text"
            >
              {schedulerReadinessMessage}
            </div>
          )}

          {/*
            Its own line, not appended to the readiness sentence: the run
            succeeded, so this is advice rather than a blocker, and appending
            it would make a completed run read like a failed one. `role="status"`
            for the same reason -- polite, not assertive.
          */}
          {timingFindingMessage && (
            <div
              role="status"
              className="mt-4 rounded-lg border border-border-subtle bg-bg-glass px-4 py-3 text-sm text-text-secondary"
            >
              {timingFindingMessage}
            </div>
          )}

          {daylightMessage && (
            <div
              role="status"
              className="mt-4 rounded-lg border border-border-subtle bg-bg-glass px-4 py-3 text-sm text-text-secondary"
            >
              {daylightMessage}
            </div>
          )}

          {lockMessage && (
            <div
              role="status"
              data-testid="auto-scheduler-lock-report"
              className="mt-4 rounded-lg border border-border-subtle bg-bg-glass px-4 py-3 text-sm text-text-secondary"
            >
              {lockMessage}
            </div>
          )}

          {applyStatus !== 'idle' && (
            <section
              aria-label="Practice schedule review"
              className="mt-4 rounded-xl border border-border-subtle bg-bg-glass p-4"
            >
              <div className="flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between">
                <div>
                  <h3 className="text-base font-semibold text-text-primary">
                    {applyStatus === 'applied'
                      ? 'Practice Schedule Applied'
                      : applyStatus === 'discarded'
                        ? 'Review Discarded'
                        : applyStatus === 'cancelled'
                          ? 'Optimization Cancelled'
                          : 'Review Practice Changes'}
                  </h3>
                  <p className="mt-1 text-sm text-text-muted">
                    {reviewAssignments?.length
                      ? `${reviewAssignments.length} assignments are staged for persistence.`
                      : 'No practice assignment changes are currently staged.'}
                  </p>
                </div>
                {reviewAssignments?.length > 0 && (
                  <div className="flex flex-wrap gap-2">
                    <Button
                      variant="primary"
                      size="sm"
                      onClick={handleApplySchedule}
                      loading={applyStatus === 'applying'}
                      disabled={applyStatus === 'applying' || !canApplySchedule}
                      aria-describedby={canApplySchedule ? undefined : 'practice-apply-admin-only'}
                      className="flex items-center gap-1"
                    >
                      <CheckCircle size={14} aria-hidden="true" />
                      Apply Schedule
                    </Button>
                    <Button
                      variant="ghost"
                      size="sm"
                      onClick={discardReview}
                      disabled={applyStatus === 'applying'}
                      className="flex items-center gap-1"
                    >
                      <RotateCcw size={14} aria-hidden="true" />
                      Discard Review
                    </Button>
                  </div>
                )}
              </div>
              {reviewAssignments?.length > 0 && !canApplySchedule && !seasonReadOnly && (
                <p id="practice-apply-admin-only" className="mt-3 text-sm text-text-muted">
                  Only an organization admin can apply a practice schedule.
                </p>
              )}
              {applyError && (
                <div role="alert" className="mt-3 text-sm text-status-error-text">
                  {applyError}
                </div>
              )}
              {applyStatus === 'applied' && teamWarnings.length > 0 && (
                <div
                  role="alert"
                  className="mt-4 rounded-lg border border-amber-400/20 bg-amber-500/10 px-4 py-3 text-sm text-status-warning-text"
                >
                  <p className="font-semibold">
                    {teamWarnings.length} team(s) have no practice after this save:
                  </p>
                  <ul className="mt-2 list-disc pl-5" aria-label="Teams without a practice">
                    {teamWarnings.map((warning) => (
                      <li key={warning.teamId}>
                        {warning.teamName}: {warning.message}
                      </li>
                    ))}
                  </ul>
                </div>
              )}
            </section>
          )}

          {isColdStart && (
            <div className="glass-panel p-12 text-center animate-fadeIn border-brand-400/20 relative overflow-hidden">
              <div className="absolute top-0 right-0 p-8 opacity-10 pointer-events-none">
                <Calendar size={120} className="text-text-accent" />
              </div>
              <div className="max-w-md mx-auto relative z-10">
                <h2 className="text-2xl font-display font-bold text-text-primary mb-4">
                  Ready to Schedule Practices?
                </h2>
                <p className="text-text-muted mb-8">
                  You haven&apos;t generated any teams yet. Practice scheduling requires assigned
                  teams to calculate field availability and distribution.
                </p>
                <div className="flex flex-col sm:flex-row gap-4 justify-center">
                  <Button
                    variant="primary"
                    size="lg"
                    className="flex items-center gap-2 mx-auto"
                    onClick={() => (window.location.hash = '#/teaming')}
                  >
                    Go to Team Generation <Sparkles size={18} />
                  </Button>
                </div>
              </div>
            </div>
          )}

          {seasonExceptionsMessage && (
            <div
              role="alert"
              className="mt-4 rounded-lg border border-status-warning/30 bg-status-warning-bg px-4 py-3 text-sm text-status-warning-text"
            >
              {seasonExceptionsMessage}
            </div>
          )}
          <EvaluationPanel practiceData={evaluationPracticeData} />

          <div className="bg-bg-glass border border-border-subtle rounded-xl overflow-hidden shadow-md mt-8">
            {statusMessage && (
              <div
                role="status"
                className="border-b border-blue-400/20 bg-blue-500/10 px-4 py-3 text-sm text-text-accent"
              >
                {statusMessage}
              </div>
            )}
            {tbdRefreshError && (
              <div
                role="alert"
                className="border-b border-status-error bg-status-error-bg px-4 py-3 text-sm text-status-error-text"
              >
                {tbdRefreshError}
              </div>
            )}
            <PracticeAssignmentList
              assignments={localAssignments}
              currentTeamNames={currentTeamNames}
              savedIds={savedPracticeIds}
              onViewHistory={
                canViewHistory
                  ? (id, name) =>
                      setHistorySelection({
                        id,
                        name,
                        org: currentOrganization.id,
                        season: currentSeasonSetting.id,
                      })
                  : undefined
              }
              onToggleLock={canEditSchedule ? handleToggleLock : undefined}
              onCancelAssignment={canCancelAssignments ? handleCancelPracticeAssignment : undefined}
              loading={dashboardLoading?.practice}
            />
          </div>
          {canEditSchedule && (
            <PracticeOverridePanel
              teams={displayTeams}
              baseSlots={overrideBaseSlots}
              stagedAssignments={reviewAssignments ?? []}
              onStageAssignment={handleStageManualAssignment}
            />
          )}
        </div>

        <div className="lg:col-span-1 space-y-6">
          <PracticeReadinessPanel
            practiceReadinessSnapshot={practice?.snapshot || {}}
            dashboardLoading={dashboardLoading || {}}
            generatedAt={practice?.generatedAt}
          />
        </div>
      </div>
      {canViewHistory &&
        historySelection &&
        historySelection.org === currentOrganization?.id &&
        historySelection.season === currentSeasonSetting?.id && (
          <Modal
            open
            title={`Practice history for ${historySelection.name}`}
            onClose={() => setHistorySelection(null)}
          >
            <LeagueVersionHistory
              initiallyOpen
              organizationId={historySelection.org}
              recordId={historySelection.id}
              subject="practice"
              label="practice versions"
            />
          </Modal>
        )}
      {overridePrompt && overrideView && (
        <GridOverrideDialog
          key={overridePrompt.key}
          open
          teams={overrideView.teams}
          strays={overrideView.strays}
          blocked={overrideView.blocked}
          busy={overridePrompt.busy}
          notice={overridePrompt.notice}
          onConfirm={confirmOverride}
          onClose={closeOverridePrompt}
        />
      )}
    </div>
  );
}
