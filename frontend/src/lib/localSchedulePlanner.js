import {
  buildDivisionRoundRobins,
  savedSides,
  scheduleGames,
} from '@squadlogic/core/gameScheduling.js';
import { carryGameIds, isHeld } from '@squadlogic/core/gameIdentity.js';
import {
  clockToMinutes,
  findBlackoutConflicts,
  fromDayNumber,
  isoDayOfWeek,
  toDayNumber,
} from '@squadlogic/core/fieldAdmin/index.js';
import { requireZonedInstant, seasonCalendarDate } from '@squadlogic/core/timing/seasonClock.js';
import { z } from 'zod';
import { localPracticePreferenceGate } from './localPracticePreferenceGate.js';
import { localApprovedLighting, localPracticeBookings } from './localPracticeOccurrenceClient.js';

const days = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

function conflicts(facilities, kind) {
  const durations = (s) => ({
    id: s.id,
    fieldId: s.field_id,
    label: '',
    startMinutes: clockToMinutes(s.start_time),
    endMinutes: clockToMinutes(s.end_time),
  });
  const { findings } = findBlackoutConflicts({
    closures: facilities.closures.map((c) => ({
      id: c.id,
      source: 'field_blackouts',
      closesLocationId: c.scope === 'location' ? c.scopeId : null,
      closesFieldId: c.scope === 'field' ? c.scopeId : null,
      blackoutFrom: c.blackoutFrom,
      blackoutUntil: c.blackoutUntil,
      startMinutes: c.startMinutes ?? null,
      endMinutes: c.endMinutes ?? null,
    })),
    fields: facilities.fields.map((f) => ({ id: f.id, locationId: f.location_id })),
    dated:
      kind === 'games'
        ? facilities.gameSlots.map((s) => ({ ...durations(s), kind: 'game', onDate: s.slot_date }))
        : [],
    recurring:
      kind === 'practices'
        ? facilities.practiceSlots.map((s) => ({
            ...durations(s),
            kind: 'practice',
            dayOfWeek: days.indexOf(s.day_of_week) + 1,
            validFrom: s.valid_from ?? null,
            validUntil: s.valid_until ?? null,
          }))
        : [],
  });
  return findings.map((f) => ({
    code: 'blackout-conflict',
    slotId: f.details.bookingId,
    recordId: f.details.closureId,
  }));
}

function teamsFor(snapshot) {
  const divisions = new Map(snapshot.divisions.map((d) => [d.id, d]));
  return snapshot.teams.map((team) => {
    const division = divisions.get(team.divisionId);
    if (!division) throw new Error('A saved team has no division in this season.');
    return {
      id: team.id,
      name: team.name,
      division: division.id,
      divisionId: division.id,
      coachId: team.leadCoachId ?? null,
      assistantCoachIds: team.assistantCoachIds ?? [],
      coachIds: [team.leadCoachId, ...(team.assistantCoachIds ?? [])].filter(Boolean),
      playsGames: division.practice_only !== true,
      practicesPerWeek: division.practices_per_week ?? 1,
      practiceMinutes: division.practice_minutes ?? null,
      practicePairs: division.practice_pairs ?? [],
    };
  });
}

function groundLimits(facilities, teams, findings) {
  const fields = new Map(facilities.fields.map((f) => [f.id, f]));
  const venues = new Map(facilities.locations.map((v) => [v.id, v]));
  const subfields = new Map(
    (facilities.fieldSubunits ?? []).map((subfield) => [subfield.id, subfield])
  );
  const ages = new Map((facilities.fieldAgeLimits ?? []).map((a) => [a.fieldId, a]));
  const activeDivisions = [...new Set(teams.map((t) => t.divisionId))];
  return (slot, until) => {
    const field = fields.get(slot.field_id);
    const ending = [field, venues.get(field?.location_id), subfields.get(slot.field_subunit_id)]
      .filter((r) => r?.effective_to && r.effective_to < until)
      .sort((a, b) => a.effective_to.localeCompare(b.effective_to))[0];
    if (ending)
      findings.push({ code: 'ground-availability-ended', slotId: slot.id, recordId: ending.id });
    if (field?.max_age) {
      const agesForField = ages.get(field.id);
      const divisions = slot.division_id ? [slot.division_id] : activeDivisions;
      const eligible = divisions.filter((id) => agesForField?.eligibleDivisionIds.includes(id));
      const unknown = divisions.some((id) => agesForField?.unknownDivisionIds.includes(id));
      const code =
        !agesForField?.limit || unknown
          ? 'field-age-review-needed'
          : !eligible.length
            ? 'field-age-limit'
            : eligible.length !== divisions.length
              ? 'field-age-reservation-needed'
              : null;
      if (code) {
        findings.push({ code, slotId: slot.id, recordId: field.id });
        return { eligible: false, until: ending?.effective_to ?? until };
      }
    }
    return { eligible: true, until: ending?.effective_to ?? until };
  };
}

// For a recurring slot, capacity must hold on every matching date in the proposed series.
// Nonoverlapping bookings consume their maximum simultaneous capacity, not their sum.
function otherSeasonLoad(facilities, slot, start, end) {
  const changes = new Map();
  const mark = (day, amount) => changes.set(day, (changes.get(day) ?? 0) + amount);
  for (const b of facilities.otherSeasonBookings ?? []) {
    if (b.slotId !== slot.id) continue;
    const from = b.firstDate > start ? b.firstDate : start;
    const until = b.lastDate < end ? b.lastDate : end;
    if (from > until) continue;
    const weekday = days.indexOf(slot.day_of_week) + 1;
    const lo = toDayNumber(from) + (weekday ? (weekday - isoDayOfWeek(from) + 7) % 7 : 0);
    const hi = toDayNumber(until) - (weekday ? (isoDayOfWeek(until) - weekday + 7) % 7 : 0);
    if (lo > hi) continue;
    mark(lo, b.units ?? 1);
    mark(hi + 1, -(b.units ?? 1));
  }
  let count = 0,
    peak = 0;
  for (const [, delta] of [...changes].sort(([a], [b]) => a - b)) {
    count += delta;
    peak = Math.max(peak, count);
  }
  return peak;
}

function prepareGames({ facilities, schedule }, teams, findings) {
  const held = schedule.games.filter((g) => g.imported || isHeld(g));
  const fileShortages = schedule.unplaced.games.filter((g) => g.reason === 'imported-without-time');
  const pairKey = (g) => [g.homeTeamId, g.awayTeamId].sort().join('/');
  const filePairs = new Set(fileShortages.map(pairKey));
  const heldSlots = new Set(held.map((g) => g.slotId));
  const blocked = new Set(findings.map((x) => x.slotId));
  const fields = new Map(facilities.fields.map((f) => [f.id, f]));
  const sections = new Map((facilities.fieldSubunits ?? []).map((s) => [s.id, s.label]));
  const limits = groundLimits(
    facilities,
    teams.filter((t) => t.playsGames),
    findings
  );
  const usable = facilities.gameSlots
    .filter((s) => {
      const { eligible, until } = limits(s, s.slot_date);
      return eligible && until >= s.slot_date;
    })
    .map((s) => {
      const outside = otherSeasonLoad(facilities, s, s.slot_date, s.slot_date);
      const capacity = Math.max(0, s.capacity - outside);
      if (outside && !capacity) findings.push({ code: 'other-season-booking', slotId: s.id });
      return { ...s, capacity };
    });
  const slots = usable
    .filter((s) => s.capacity > 0 || heldSlots.has(s.id))
    .filter((s) => heldSlots.has(s.id) || (fields.get(s.field_id)?.active && !blocked.has(s.id)))
    .map((s) => {
      if (!s.start || !s.end)
        throw new Error(
          'A dated game slot is missing its season clock. Review the season settings.'
        );
      return {
        id: s.id,
        weekIndex: s.week_index ?? 1,
        division: s.division_id ?? null,
        fieldId: s.field_id,
        groundSection:
          sections.get(s.field_subunit_id) === 'Full' ? null : (s.field_subunit_id ?? null),
        priority: fields.get(s.field_id)?.priority_rating ?? 1,
        start: s.start,
        end: s.end,
        capacity: fields.get(s.field_id)?.active && !blocked.has(s.id) ? s.capacity : 0,
      };
    });
  const known = new Map(schedule.games.map((g) => [g.id, g]));
  const source = [...schedule.games, ...schedule.unplaced.games];
  const { gameTeams, roundRobinByDivision } = buildDivisionRoundRobins(teams, {
    keepSides: savedSides(source),
  });
  // An imported dated shortage remains at its recorded date until the administrator places it.
  for (const weeks of Object.values(roundRobinByDivision))
    for (const week of weeks) {
      week.matchups = week.matchups.filter((g) => !filePairs.has(pairKey(g)));
    }
  const pinned = held.map(
    ({ score: _score, imported: _imported, externalRef: _externalRef, ...g }) => ({
      ...g,
      division: g.divisionId,
    })
  );
  const namedTeams = new Map(teams.map((t) => [t.id, t]));
  const solved = scheduleGames({
    teams: gameTeams.map((t) => namedTeams.get(t.id)),
    slots,
    roundRobinByDivision,
    pinned: pinned.length ? pinned : undefined,
  });
  const scheduled = carryGameIds(source, [...(solved.carried ?? []), ...solved.assignments]);
  const priorShortages = carryGameIds(
    source.filter(
      (g) => !held.some((h) => h.id === g.id) && !fileShortages.some((h) => h.id === g.id)
    ),
    solved.unscheduled.map((s) => ({
      ...s.matchup,
      weekIndex: s.weekIndex,
      divisionId: s.division,
      reason: s.reason,
    }))
  );
  const byId = new Map(slots.map((s) => [s.id, s]));
  return {
    kind: 'games',
    assignments: scheduled.map((g) => {
      const previous = known.get(g.id),
        slot = byId.get(g.slotId);
      return {
        id: g.id ?? crypto.randomUUID(),
        divisionId: g.division,
        homeTeamId: g.homeTeamId,
        awayTeamId: g.awayTeamId,
        weekIndex: g.weekIndex,
        slotId: g.slotId,
        start: previous && (previous.imported || isHeld(previous)) ? previous.start : slot.start,
        end: previous && (previous.imported || isHeld(previous)) ? previous.end : slot.end,
        published: previous?.published ?? false,
        scored: previous?.scored ?? false,
      };
    }),
    unplaced: [
      ...fileShortages,
      ...priorShortages.map((s) => ({ ...s, id: s.id ?? crypto.randomUUID() })),
    ],
    byes: solved.byes.map((b) => ({
      divisionId: b.division,
      weekIndex: b.weekIndex,
      teamId: b.teamId,
    })),
    findings,
  };
}

async function preparePractices(
  { snapshot, facilities, schedule, asOf, seed = 1 },
  teams,
  findings
) {
  const { runPracticeOptimizer, verifyPracticePlacements } =
    await import('../../../supabase/functions/_shared/engines/auto-scheduler-solver.ts');
  const { planTeamsForRun } =
    await import('../../../supabase/functions/_shared/engines/practice-lock.ts');
  const { league } = snapshot;
  const today = asOf ?? seasonCalendarDate(Date.now(), league.timeZone);
  if (!z.iso.date().safeParse(today).success)
    throw new Error('Choose a valid season date for practice generation.');
  const liveFrom = today > league.startDate ? today : league.startDate;
  // An ordinary run carries every applied series. A separate, named admin edit can move
  // an unlocked series. The hosted lock planner also counts ended rows towards its target.
  const locked = schedule.practices;
  const booked = localPracticeBookings(schedule, facilities);
  const fixed = new Set([...locked, ...booked].map((p) => p.slotId));
  const fields = new Map(facilities.fields.map((f) => [f.id, f]));
  const locations = new Map(facilities.locations.map((v) => [v.id, v]));
  const venues = new Map(
    facilities.fields.map((f) => {
      const v = locations.get(f.location_id);
      return [
        f.id,
        {
          fieldId: f.id,
          locationId: f.location_id,
          lit: v?.lighting_available ?? null,
          latitude: v?.latitude ?? null,
          longitude: v?.longitude ?? null,
        },
      ];
    })
  );
  const slots = [],
    dating = new Map();
  const limits = groundLimits(
    facilities,
    teams.filter((t) => t.practicesPerWeek > 0),
    findings
  );
  for (const s of facilities.practiceSlots) {
    if (!fields.get(s.field_id)?.active && !fixed.has(s.id)) continue;
    const firstBound = [s.valid_from, league.startDate].filter(Boolean).sort().at(-1);
    const bounds = limits(s, [s.valid_until, league.endDate].filter(Boolean).sort()[0]);
    if (!bounds.eligible && !fixed.has(s.id)) continue;
    const until = bounds.until;
    const weekday = days.indexOf(s.day_of_week);
    const firstDate = fromDayNumber(
      toDayNumber(firstBound) + ((weekday + 1 - isoDayOfWeek(firstBound) + 7) % 7)
    );
    if (firstDate > until && !fixed.has(s.id)) continue;
    const outside = otherSeasonLoad(
      facilities,
      s,
      liveFrom > firstDate ? liveFrom : firstDate,
      until
    );
    const capacity = bounds.eligible ? Math.max(0, s.capacity - outside) : 0;
    if (outside && !capacity) {
      findings.push({ code: 'other-season-booking', slotId: s.id });
      if (!fixed.has(s.id)) continue;
    }
    const instant = (time) =>
      new Date(
        requireZonedInstant({
          date: firstDate,
          time,
          timeZone: league.timeZone,
          label: 'Practice slot',
        })
      );
    const start = instant(s.start_time),
      end = instant(s.end_time);
    const startSeconds = clockToMinutes(s.start_time) * 60,
      endMinutes = clockToMinutes(s.end_time);
    dating.set(s.id, {
      id: s.id,
      firstDate,
      effectiveUntil: until,
      fieldId: s.field_id,
      startSeconds,
      endSeconds: endMinutes * 60,
      endMinutes,
    });
    slots.push({
      id: s.id,
      fieldId: s.field_id,
      subunitId: s.field_subunit_id ?? null,
      divisionId: s.division_id ?? null,
      day: ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][weekday],
      start,
      end,
      capacity: fields.get(s.field_id)?.active ? capacity : 0,
      baseSlotId: s.id,
    });
  }
  const reservations = new Set(
    slots
      .filter((s) => s.capacity > 0)
      .map((s) => s.divisionId)
      .filter(Boolean)
  );
  const prepared = teams.map((t) => ({ ...t, reservedDivisionIds: reservations }));
  const holds = locked.map((p) => ({
    id: p.id,
    teamId: p.teamId,
    slotId: p.slotId,
    assignedVia: null,
    effectiveDateRange: `[${p.firstDate},${p.lastDate}]`,
  }));
  const plan = planTeamsForRun(
    teams.map((t) => t.id),
    holds,
    [],
    new Map(teams.map((t) => [t.id, t.practicesPerWeek]))
  );
  const input = {
    teams: prepared,
    slots,
    locked: booked.map((p) => ({
      assignmentId: p.id,
      teamId: p.teamId,
      slotId: p.slotId,
      effectiveDateRange: `[${p.firstDate},${p.lastDate}]`,
    })),
    placeableTeamIds: plan.placeable,
    unitsNeeded: plan.unitsNeeded,
    preferenceGate: localPracticePreferenceGate({
      schedule,
      facilities,
      teams,
      placeableTeamIds: plan.placeable,
      slotIds: slots.map((s) => s.id),
      date: today,
      findings,
    }),
    dating: { liveFrom, slots: dating },
    daylight: {
      slots: dating,
      venues,
      timeZone: league.timeZone,
      today,
      lightingOverrides: localApprovedLighting(schedule.lightingOverrides ?? []),
    },
  };
  const result = await runPracticeOptimizer({
    ...input,
    config: { seed, maxIterations: 400, timeBudgetMs: 5000 },
  });
  const verified = verifyPracticePlacements({ ...input, placements: result.placements });
  const byId = new Map(teams.map((t) => [t.id, t]));
  const knownShortages = [...schedule.unplaced.practices];
  const take = (rows, predicate) => {
    const i = rows.findIndex(predicate);
    return i < 0 ? null : rows.splice(i, 1)[0];
  };
  const daylight = verified.daylight;
  if (daylight) {
    for (const { entries, code } of [
      { entries: daylight.pastSunset, code: 'past-sunset' },
      { entries: daylight.unknown, code: 'daylight-unknown' },
      { entries: daylight.lockedPastSunset, code: 'locked-past-sunset' },
    ]) {
      for (const item of entries) findings.push({ code, slotId: item.slotId, teamId: item.teamId });
    }
  }
  const assignments = verified.placements.map((p) => {
    const shortage = take(
      knownShortages,
      (r) => r.teamId === p.teamId && (!r.unitId || p.unitId === r.unitId)
    );
    const slot = dating.get(p.slotId);
    return {
      id: shortage?.id ?? crypto.randomUUID(),
      divisionId: byId.get(p.teamId).divisionId,
      teamId: p.teamId,
      slotId: p.slotId,
      firstDate: slot.firstDate > liveFrom ? slot.firstDate : liveFrom,
      lastDate: p.effectiveUntil ?? slot.effectiveUntil,
      locked: false,
    };
  });
  const unplaced = verified.unassigned.map((p) => ({
    id:
      take(knownShortages, (r) => r.teamId === p.teamId && (!r.unitId || r.unitId === p.unitId))
        ?.id ?? crypto.randomUUID(),
    divisionId: byId.get(p.teamId).divisionId,
    teamId: p.teamId,
    unitId: p.unitId ?? null,
    reason: p.reason,
    ...(p.dimensions?.length ? { dimensions: p.dimensions } : {}),
    ...(p.rules?.length ? { rules: p.rules } : {}),
  }));
  return {
    kind: 'practices',
    asOf: today,
    assignments: [...locked, ...assignments],
    unplaced,
    byes: [],
    findings,
  };
}

/**
 * @typedef {{snapshot:any,facilities:any,schedule:any,asOf?:string,seed?:number}} LocalScheduleInputs
 */
/**
 * @overload
 * @param {LocalScheduleInputs & {kind:'games'}} input
 * @returns {Promise<ReturnType<typeof prepareGames>>}
 */
/**
 * @overload
 * @param {LocalScheduleInputs & {kind:'practices'}} input
 * @returns {ReturnType<typeof preparePractices>}
 */
/**
 * @overload
 * @param {LocalScheduleInputs & {kind:'games'|'practices'}} input
 * @returns {Promise<ReturnType<typeof prepareGames>|Awaited<ReturnType<typeof preparePractices>>>}
 */
export async function prepareLocalSchedule(input) {
  const { kind, snapshot, facilities, schedule } = input;
  for (const data of [facilities, schedule])
    if (
      data.leagueId !== snapshot.league.id ||
      data.seasonId !== snapshot.league.seasonId ||
      data.revision !== snapshot.league.revision
    ) {
      throw new Error(
        'The selected league, season or revision changed. Reopen the current season before generating.'
      );
    }
  if (!snapshot.league.timeZone || !snapshot.league.startDate || !snapshot.league.endDate)
    throw new Error('Save the season dates and time zone before scheduling.');
  const teams = teamsFor(snapshot);
  if (!teams.length) throw new Error('Save rosters before generating the season schedule.');
  if (!['games', 'practices'].includes(kind))
    throw new Error('Choose games or practices to schedule.');
  const findings = conflicts(facilities, kind);
  return kind === 'games'
    ? prepareGames(input, teams, findings)
    : preparePractices(input, teams, findings);
}
