import { describe, expect, it } from 'vitest';
import { createLocalFacilityClient } from '../frontend/src/lib/localFacilityClient.js';
import {
  checkLocalFacilityRequest,
  checkLocalFacilityResponse,
} from '../frontend/src/lib/localFacilitySchemas.js';
import { prepareLocalRegistrationRows } from '../frontend/src/lib/localLeagueRegistrations.js';
import { prepareLocalTeams } from '../frontend/src/lib/localLeagueTeaming.js';
const leagueId = '32aabbb3-2c04-4cc4-a6a2-f49f9a7acad8';
const seasonId = '871f88df-39e7-4eb8-ab2d-a43eb817cb60';
const fieldId = '03dc4251-ea53-47ca-887b-236128324f9d';
const scope = { leagueId, seasonId, expectedRevision: 2, operationId: fieldId };
describe('season-scoped local facility operations', () => {
  it('validates the civil dates, IANA zone, coordinates and privacy-safe closure note before persisting', () => {
    const settings = {
      type: 'saveSeasonSettings',
      ...scope,
      settings: { timeZone: 'America/Los_Angeles', startDate: '2026-09-01', endDate: '2026-11-15' },
    };
    expect(checkLocalFacilityRequest(settings)).toEqual(settings);
    expect(() =>
      checkLocalFacilityRequest({
        ...settings,
        settings: { ...settings.settings, timeZone: 'Unknown/Local' },
      })
    ).toThrow();
    expect(() =>
      checkLocalFacilityRequest({
        ...settings,
        settings: { ...settings.settings, startDate: '2026-02-30' },
      })
    ).toThrow();
    const venue = {
      kind: 'location',
      name: 'Park',
      lighting_available: null,
      latitude: 37,
      longitude: null,
    };
    const save = (record) => checkLocalFacilityRequest({ type: 'saveFacility', ...scope, record });
    expect(() => save(venue)).toThrow(/both coordinates/);
    expect(save({ ...venue, latitude: null }).record.lighting_available).toBeNull();
    const blackout = {
      kind: 'blackout',
      scope: 'field',
      scopeId: fieldId,
      allDay: true,
      reason: 'weather',
      blackoutFrom: '2026-09-12',
      blackoutUntil: '2026-09-13',
      note: 'After 6 p.m.',
    };
    expect(save(blackout).record.note).toBe('After 6 p.m.');
    expect(() => save({ ...blackout, note: 'Send updates to keeper@example.test' })).toThrow();
    expect(() =>
      save({ ...blackout, allDay: false, startMinutes: 1080, endMinutes: 1080 })
    ).toThrow();
    expect(() => save({ ...blackout, reason: 'unlisted' })).toThrow();
    const editedGame = {
      kind: 'gameSlot',
      id: fieldId,
      field_id: fieldId,
      slot_date: '2026-09-10',
      start_time: '12:00',
      end_time: '13:00',
      week_index: 1,
      capacity: 1,
      start: '2026-09-10T19:00:00Z',
      end: '2026-09-10T20:00:00Z',
    };
    expect(save(editedGame).record).not.toHaveProperty('start');
    expect(() => save({ ...editedGame, week_index: 0 })).toThrow();
  });
  it('rejects a receipt for another active season, id, or revision', () => {
    const request = { type: 'readFacilities', leagueId, seasonId };
    const empty = {
      leagueId,
      seasonId,
      revision: 2,
      locations: [],
      fields: [],
      fieldSubunits: [],
      practiceSlots: [],
      gameSlots: [],
      closures: [],
    };
    expect(checkLocalFacilityResponse(request, empty)).toEqual({
      ...empty,
      sharedAvailability: [],
      fieldAgeLimits: [],
      unavailableShared: [],
      otherSeasonBookings: [],
    });
    expect(() => checkLocalFacilityResponse(request, { ...empty, seasonId: fieldId })).toThrow(
      /unreadable/i
    );
    const remove = { type: 'removeBlackout', ...scope, blackoutId: fieldId };
    expect(() => checkLocalFacilityResponse(remove, { revision: 3, id: leagueId })).toThrow(
      /unreadable/i
    );
    expect(() => checkLocalFacilityResponse(remove, { revision: 2, id: fieldId })).toThrow(
      /unreadable/i
    );
    const list = { type: 'listSeasons', leagueId };
    expect(() =>
      checkLocalFacilityResponse(list, {
        leagueId,
        revision: 1,
        activeSeasonId: fieldId,
        seasons: [{ id: seasonId, name: 'Fall', seasonYear: 2026 }],
      })
    ).toThrow(/unreadable/i);
  });
  it('shares configured competition age windows with registration and the core play-up and held-seat decisions', () => {
    const younger = {
      id: leagueId,
      name: 'Juniors',
      min_age: 8,
      max_age: 9,
      gender_policy: 'girls',
      birthdate_start: '2017-01-01',
      birthdate_end: '2018-12-31',
    };
    const older = {
      id: seasonId,
      name: 'Seniors',
      min_age: 10,
      max_age: 11,
      gender_policy: 'girls',
    };
    const base = {
      league: { seasonYear: 2026, ageCutoffMode: 'birth_year' },
      divisions: [younger, older],
      teams: [],
      runs: [],
    };
    const { rows } = prepareLocalRegistrationRows(
      'Registration ID,First Name,Last Name,Date of Birth,Division\n1,River,Example,2017-09-01,Seniors',
      base
    );
    const player = { ...rows[0], id: fieldId, division_id: older.id };
    const snapshot = { ...base, players: [player] };
    const review = prepareLocalTeams(snapshot, {
      divisionId: younger.id,
      teamCount: 1,
      seed: 'age-policy',
    });
    expect(review.teams.flatMap((t) => t.playerIds)).toContain(fieldId);
    const held = prepareLocalTeams(
      {
        ...snapshot,
        teams: [
          {
            id: leagueId,
            name: 'Chosen name',
            divisionId: older.id,
            playerIds: [fieldId],
            locked: true,
          },
        ],
      },
      { divisionId: older.id, teamCount: 1, seed: 'age-policy' }
    );
    expect(held.teams[0]).toMatchObject({
      id: leagueId,
      name: 'Chosen name',
      playerIds: [fieldId],
      locked: true,
    });
  });
});

it('binds activation and rollover previews to their named source and current read revision', async () => {
  const league = crypto.randomUUID(),
    season = crypto.randomUUID(),
    other = crypto.randomUUID(),
    previewToken = 'a'.repeat(64),
    requests = [];
  const invoke = async (_command, { request }) => {
    requests.push(request);
    return {
      target: { id: season, name: 'Next' },
      previous: { id: other, name: 'Past' },
      revision: 7,
      previewToken,
    };
  };
  const client = createLocalFacilityClient('session', invoke);
  expect((await client.previewActivation(league, season, 7)).previous.name).toBe('Past');
  expect(requests[0].type).toBe('previewActivation');
  await expect(client.previewActivation(league, other, 7)).rejects.toThrow(/response/);
  await expect(client.previewActivation(league, season, 8)).rejects.toThrow(/response/);
  await expect(
    client.saveSeasonCutoff(league, season, 7, { mode: 'custom', month: 2, day: 30 })
  ).rejects.toThrow();
  expect(requests).toHaveLength(3);
});

it('requires specific seasonal scope and binds the sharing receipt to its reviewed record', async () => {
  const client = createLocalFacilityClient('test-session', async (_command, { request }) => ({
    id: request.change.recordId,
    revision: 3,
  }));
  const change = {
    kind: 'practiceSlot',
    mode: 'selected',
    seasonIds: [seasonId],
    recordId: fieldId,
  };
  expect(
    await client.applyAvailabilitySharing(leagueId, seasonId, 2, change, 'a'.repeat(64), leagueId)
  ).toEqual({ id: fieldId, revision: 3 });
  for (const invalid of [
    { ...change, seasonIds: [] },
    { ...change, seasonIds: [seasonId, seasonId] },
    { ...change, mode: 'organization' },
  ]) {
    expect(() =>
      checkLocalFacilityRequest({
        type: 'previewAvailabilitySharing',
        leagueId,
        seasonId,
        expectedRevision: 2,
        change: invalid,
      })
    ).toThrow();
  }
  expect(() =>
    checkLocalFacilityResponse(
      { type: 'applyAvailabilitySharing', leagueId, seasonId, expectedRevision: 2, change },
      { id: seasonId, revision: 3 }
    )
  ).toThrow(/unreadable/i);
});
