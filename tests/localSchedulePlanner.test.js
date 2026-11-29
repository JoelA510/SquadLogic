import { describe, it, expect } from 'vitest';
import { prepareLocalSchedule } from '../frontend/src/lib/localSchedulePlanner.js';
import { SYNTHETIC_HEAT_SITES } from './helpers/heatSyntheticSites.js';
const { latitude, longitude } = SYNTHETIC_HEAT_SITES[0];
const uid = (n) => `7a6fae69-fb6d-43bf-bb9e-${String(n).padStart(12, '0')}`;
const [leagueId, seasonId, divId, teamA, teamB, location, field, gameslot, practiceSlot] =
  Array.from({ length: 9 }, (_, i) => uid(i + 1));
const fixture = () => ({
  snapshot: {
    league: {
      id: leagueId,
      seasonId,
      revision: 3,
      timeZone: 'America/Los_Angeles',
      startDate: '2026-09-01',
      endDate: '2026-11-30',
    },
    divisions: [{ id: divId, name: 'U10', practice_only: false, practices_per_week: 1 }],
    teams: [
      { id: teamA, name: 'River', divisionId: divId },
      { id: teamB, name: 'West', divisionId: divId },
    ],
  },
  schedule: {
    leagueId,
    seasonId,
    revision: 3,
    games: [],
    practices: [],
    unplaced: { games: [], practices: [] },
  },
  facilities: {
    leagueId,
    seasonId,
    revision: 3,
    locations: [{ id: location, lighting_available: true, latitude, longitude }],
    fields: [{ id: field, location_id: location, priority_rating: 1, active: true }],
    gameSlots: [
      {
        id: gameslot,
        field_id: field,
        slot_date: '2026-09-12',
        start_time: '10:00',
        end_time: '11:00',
        start: '2026-09-12T17:00:00Z',
        end: '2026-09-12T18:00:00Z',
        week_index: 1,
        capacity: 1,
      },
    ],
    practiceSlots: [
      {
        id: practiceSlot,
        field_id: field,
        day_of_week: 'mon',
        start_time: '16:00',
        end_time: '17:00',
        valid_from: '2026-09-01',
        valid_until: '2026-11-30',
        capacity: 1,
      },
    ],
    closures: [],
  },
  asOf: '2026-09-01',
  seed: 7,
});
describe('offline season generation uses the live game and dated practice engines', () => {
  it('honors the inclusive venue date and identifies a field whose age limit excludes these teams', async () => {
    const f = fixture();
    Object.assign(f.facilities.locations[0], { effective_to: '2026-09-11' });
    const games = () => prepareLocalSchedule({ ...f, kind: 'games' });
    expect((await games()).assignments).toHaveLength(0);
    expect((await games()).findings).toContainEqual({
      code: 'ground-availability-ended',
      slotId: gameslot,
      recordId: location,
    });
    Object.assign(f.facilities.locations[0], { effective_to: '2026-09-12' });
    expect((await games()).assignments).toHaveLength(1);
    const practice = await prepareLocalSchedule({ ...f, kind: 'practices' });
    expect(practice.assignments[0].lastDate <= '2026-09-12').toBe(true);
    Object.assign(f.facilities.fields[0], { max_age: 'U8' });
    Object.assign(f.facilities, {
      fieldAgeLimits: [
        { fieldId: field, limit: 8, eligibleDivisionIds: [], unknownDivisionIds: [] },
      ],
    });
    expect((await games()).assignments).toHaveLength(0);
    expect((await games()).findings).toContainEqual({
      code: 'field-age-limit',
      slotId: gameslot,
      recordId: field,
    });
  });
  it('respects the selected subfield’s inclusive retirement date in games and practice series', async () => {
    const f = fixture();
    const half = { id: uid(70), field_id: field, label: 'Half A', effective_to: '2026-09-11' };
    Object.assign(f.facilities, { fieldSubunits: [half] });
    for (const slot of [f.facilities.gameSlots[0], f.facilities.practiceSlots[0]]) {
      Object.assign(slot, { field_subunit_id: half.id });
    }
    const games = () => prepareLocalSchedule({ ...f, kind: 'games' });
    const review = await games();
    expect(review.assignments).toHaveLength(0);
    expect(review.findings).toContainEqual({
      code: 'ground-availability-ended',
      slotId: gameslot,
      recordId: half.id,
    });
    const practice = await prepareLocalSchedule({ ...f, kind: 'practices' });
    expect(practice.assignments.length).toBeGreaterThan(0);
    for (const series of practice.assignments)
      expect(series.lastDate <= half.effective_to).toBe(true);
    half.effective_to = '2026-09-12';
    expect((await games()).assignments).toHaveLength(1);
  });
  it('requires a division reservation for mixed eligibility on an open field and honors an eligible reservation', async () => {
    const f = fixture(),
      older = uid(71);
    f.snapshot.divisions.push({ ...f.snapshot.divisions[0], id: older, name: 'U14' });
    f.snapshot.teams.push(
      { id: uid(72), divisionId: older, name: 'White' },
      { id: uid(73), divisionId: older, name: 'Green' }
    );
    Object.assign(f.facilities.fields[0], { max_age: 'U10' });
    Object.assign(f.facilities, {
      fieldAgeLimits: [
        { fieldId: field, limit: 10, eligibleDivisionIds: [divId], unknownDivisionIds: [] },
      ],
    });
    const games = () => prepareLocalSchedule({ ...f, kind: 'games' });
    expect((await games()).assignments).toHaveLength(0);
    expect((await games()).findings[0].code).toBe('field-age-reservation-needed');
    Object.assign(f.facilities.gameSlots[0], { division_id: divId });
    const result = await games();
    expect(result.assignments.map((g) => g.divisionId)).toEqual([divId]);
    expect(result.unplaced.map((g) => g.divisionId)).toEqual([older]);
  });
  it('an approved portable-lighting window clears only its covered after-sunset dates', async () => {
    const f = fixture();
    f.snapshot.teams.splice(1);
    f.facilities.locations[0].lighting_available = false;
    f.facilities.practiceSlots[0].start_time = '21:00';
    f.facilities.practiceSlots[0].end_time = '22:00';
    const run = (status) =>
      prepareLocalSchedule({
        ...f,
        kind: 'practices',
        schedule: {
          ...f.schedule,
          lightingOverrides: [
            {
              id: uid(72),
              slotId: practiceSlot,
              firstDate: '2026-09-01',
              lastDate: '2026-11-30',
              status,
            },
          ],
        },
      });
    expect((await run('requested')).findings.some((x) => x.code === 'past-sunset')).toBe(true);
    expect((await run('approved')).findings.some((x) => x.code === 'past-sunset')).toBe(false);
    expect((await run('withdrawn')).findings.some((x) => x.code === 'past-sunset')).toBe(true);
  });
  it('keeps an assistant’s accepted must as TIME TBD with its rule, and a pending must soft', async () => {
    const f = fixture(),
      coach = uid(81),
      rule = uid(82);
    const team = { ...f.snapshot.teams[0], assistantCoachIds: [coach] };
    const input = {
      ...f,
      kind: /** @type {const} */ ('practices'),
      snapshot: { ...f.snapshot, teams: [team] },
      schedule: {
        ...f.schedule,
        preferenceRules: [
          {
            id: rule,
            teamId: team.id,
            coachId: coach,
            level: 'must',
            weekdays: ['TUE'],
            status: 'in_force',
            requestedLevel: 'must',
            mustDecision: 'accepted',
          },
        ],
      },
    };
    const forced = await prepareLocalSchedule(input);
    expect(forced.assignments).toHaveLength(0);
    expect(forced.unplaced).toMatchObject([
      { teamId: team.id, reason: 'coach-preference', dimensions: ['weekday'], rules: [rule] },
    ]);
    input.schedule.preferenceRules[0].level = 'prefer';
    input.schedule.preferenceRules[0].mustDecision = 'pending';
    expect((await prepareLocalSchedule(input)).assignments).toMatchObject([
      { teamId: team.id, slotId: practiceSlot },
    ]);
    input.schedule.preferenceRules[0].level = 'must';
    input.schedule.preferenceRules[0].status = 'removed';
    expect((await prepareLocalSchedule(input)).assignments).toHaveLength(1);
  });
  it('carries an imported visiting game and dated shortage without enrolling a visitor or replacing either fixture', async () => {
    const data = fixture(),
      visitor = uid(90),
      child = uid(91),
      dated = uid(92);
    data.schedule.games.push({
      id: child,
      divisionId: divId,
      homeTeamId: teamA,
      awayTeamId: visitor,
      slotId: gameslot,
      weekIndex: 1,
      start: '2026-09-12T17:00:00Z',
      end: '2026-09-12T18:00:00Z',
      published: false,
      scored: false,
      score: null,
      imported: true,
    });
    data.schedule.unplaced.games.push({
      id: dated,
      divisionId: divId,
      homeTeamId: teamA,
      awayTeamId: teamB,
      weekIndex: 3,
      reason: 'imported-without-time',
      date: '2026-09-27',
      externalRef: 'week-three',
    });
    const review = await prepareLocalSchedule({ ...data, kind: 'games' });
    expect(review.assignments.map((g) => [g.id, g.awayTeamId, g.slotId])).toEqual([
      [child, visitor, gameslot],
    ]);
    expect(review.unplaced).toEqual(data.schedule.unplaced.games);
    expect(review.byes).toEqual([]);
  });

  it('uses overlapping halves independently and keeps the whole field free of simultaneous fixtures', async () => {
    const input = fixture();
    input.snapshot.teams.push(
      ...[21, 22].map((i) => ({ id: uid(i), name: 'Team ' + i, divisionId: divId }))
    );
    const a = uid(23),
      b = uid(24),
      full = uid(25);
    const first = input.facilities.gameSlots[0];
    const unitSlot = (id, unit, start, end) => ({
      ...first,
      id,
      field_subunit_id: unit,
      start_time: start,
      end_time: end,
      start: '2026-09-12T' + start + ':00-07:00',
      end: '2026-09-12T' + end + ':00-07:00',
    });
    const slots = [
      unitSlot(gameslot, a, '10:00', '11:00'),
      unitSlot(uid(26), full, '10:30', '11:30'),
    ];
    const facilities = {
      ...input.facilities,
      gameSlots: slots,
      fieldSubunits: [
        { id: a, label: 'Half A' },
        { id: b, label: 'Half B' },
        { id: full, label: 'Full' },
      ],
    };
    const plan = () => prepareLocalSchedule({ ...input, facilities, kind: 'games' });
    const partial = await plan();
    expect(partial.assignments).toHaveLength(1);
    expect(partial.unplaced.filter((g) => g.weekIndex === 1)).toHaveLength(1);
    expect(partial.assignments.length + partial.unplaced.length).toBe(6);
    const pinned = { ...partial.assignments[0], published: true };
    input.schedule.games = [pinned];
    const reopened = await plan();
    expect(reopened.assignments).toEqual([pinned]);
    input.schedule.games = [];
    slots[0] = { ...slots[0], capacity: 2 };
    expect((await plan()).assignments).toHaveLength(2);
    slots[0] = { ...slots[0], capacity: 1 };
    slots[1] = unitSlot(uid(26), b, '10:30', '11:30');
    expect((await plan()).assignments).toHaveLength(2);
    slots[1] = unitSlot(uid(26), full, '11:00', '12:00');
    expect((await plan()).assignments).toHaveLength(2);
  });
  it('carries a practice on a retired field without allocating its spare capacity', async () => {
    const input = fixture();
    const original = await prepareLocalSchedule({ ...input, kind: 'practices' });
    input.schedule.practices = [original.assignments[0]];
    input.facilities.fields[0].active = false;
    input.facilities.practiceSlots[0].capacity = 2;
    const result = await prepareLocalSchedule({ ...input, kind: 'practices' });
    expect(result.assignments).toEqual(input.schedule.practices);
    expect(result.unplaced.map((p) => p.teamId)).toEqual(original.unplaced.map((p) => p.teamId));
  });
  it('stages a real two-team matchup, reports a blocked slot as TIME TBD and preserves a subsequently held game', async () => {
    const inputs = fixture();
    const review = await prepareLocalSchedule({ ...inputs, kind: 'games' });
    expect(review.assignments).toHaveLength(1);
    const saved = {
      ...review.assignments[0],
      published: false,
      scored: true,
      score: { homeScore: 0, awayScore: 2 },
    };
    expect(new Set([saved.homeTeamId, saved.awayTeamId])).toEqual(new Set([teamA, teamB]));
    expect(saved.start).toBe('2026-09-12T17:00:00Z');
    inputs.facilities.closures.push({
      id: uid(10),
      scope: 'location',
      scopeId: location,
      blackoutFrom: '2026-09-12',
      blackoutUntil: '2026-09-12',
      allDay: true,
    });
    const short = await prepareLocalSchedule({ ...inputs, kind: 'games' });
    expect(short.assignments).toEqual([]);
    expect(short.unplaced[0]).toMatchObject({ reason: 'no-slot-available', weekIndex: 1 });
    expect(short.findings).toEqual([
      { code: 'blackout-conflict', slotId: gameslot, recordId: uid(10) },
    ]);
    inputs.schedule.games = [saved];
    const rerun = await prepareLocalSchedule({ ...inputs, kind: 'games' });
    expect(rerun.assignments[0]).toMatchObject({
      id: saved.id,
      scored: true,
      slotId: gameslot,
      homeTeamId: saved.homeTeamId,
    });
    expect(rerun.unplaced).toEqual([]);
    inputs.schedule.games = [];
    inputs.snapshot.divisions[0].practice_only = true;
    expect((await prepareLocalSchedule({ ...inputs, kind: 'games' })).assignments).toEqual([]);
  });
  it('verifies a dated practice, reports the second team as TIME TBD, and reopens a locked series without assigning it to another team', async () => {
    const inputs = fixture();
    const review = await prepareLocalSchedule({ ...inputs, kind: 'practices' });
    expect(review.assignments).toHaveLength(1);
    expect(review.unplaced).toHaveLength(1);
    const held = { ...review.assignments[0], locked: true };
    expect(held).toMatchObject({
      slotId: practiceSlot,
      firstDate: '2026-09-07',
      lastDate: '2026-11-30',
    });
    expect(new Set([held.teamId, review.unplaced[0].teamId])).toEqual(new Set([teamA, teamB]));
    inputs.schedule.practices = [held];
    const next = await prepareLocalSchedule({ ...inputs, kind: 'practices', asOf: '2026-09-12' });
    expect(next.assignments).toEqual([held]);
    expect(next.unplaced[0].teamId).toBe(review.unplaced[0].teamId);
  });
  it('refuses to guess missing season configuration or mix saved data from another season', async () => {
    const inputs = fixture();
    inputs.facilities.seasonId = divId;
    await expect(prepareLocalSchedule({ ...inputs, kind: 'games' })).rejects.toThrow(
      /league, season or revision changed/
    );
    inputs.facilities.seasonId = seasonId;
    inputs.snapshot.league.startDate = null;
    await expect(prepareLocalSchedule({ ...inputs, kind: 'practices' })).rejects.toThrow(
      /season dates and time zone/
    );
  });
  it('keeps an ended previously applied practice on an ordinary rerun and uses the now-free ground for the other team', async () => {
    const inputs = fixture();
    const saved = {
      id: uid(15),
      divisionId: divId,
      teamId: teamA,
      slotId: practiceSlot,
      firstDate: '2026-09-07',
      lastDate: '2026-09-21',
      locked: false,
    };
    inputs.schedule.practices = [saved];
    const review = await prepareLocalSchedule({ ...inputs, kind: 'practices', asOf: '2026-10-01' });
    expect(review.assignments).toContainEqual(saved);
    expect(review.assignments.filter((p) => p.teamId === teamA)).toHaveLength(1);
    expect(review.assignments.find((p) => p.teamId === teamB)).toMatchObject({
      slotId: practiceSlot,
    });
    expect(review.unplaced).toEqual([]);
  });
});

it('uses shared capacity across seasons and counts only simultaneous weekly reservations', async () => {
  const inputs = fixture();
  inputs.facilities.otherSeasonBookings = [
    { slotId: gameslot, seasonId: uid(77), firstDate: '2026-09-12', lastDate: '2026-09-12' },
  ];
  const full = await prepareLocalSchedule({ ...inputs, kind: 'games' });
  expect(full.assignments).toHaveLength(0);
  expect(full.unplaced[0].reason).toBe('no-slot-available');
  expect(full.findings).toContainEqual({ code: 'other-season-booking', slotId: gameslot });
  inputs.facilities.practiceSlots[0].capacity = 2;
  inputs.facilities.otherSeasonBookings = [
    { slotId: practiceSlot, seasonId: uid(77), firstDate: '2026-09-01', lastDate: '2026-09-30' },
    { slotId: practiceSlot, seasonId: uid(78), firstDate: '2026-10-01', lastDate: '2026-10-31' },
  ];
  const split = await prepareLocalSchedule({ ...inputs, kind: 'practices' });
  expect(split.assignments).toHaveLength(1);
  expect(split.unplaced).toHaveLength(1);
  inputs.facilities.otherSeasonBookings[1].firstDate = '2026-09-14';
  const overlap = await prepareLocalSchedule({ ...inputs, kind: 'practices' });
  expect(overlap.assignments).toHaveLength(0);
  expect(overlap.unplaced).toHaveLength(2);
});
