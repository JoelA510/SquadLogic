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
