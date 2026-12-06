import { describe, expect, it } from 'vitest';
import {
  prepareLocalRegistrationRows,
  prepareLocalRegistrations,
} from '../frontend/src/lib/localLeagueRegistrations.js';
import {
  prepareLocalTeams,
  restoreLocalRosterReview,
} from '../frontend/src/lib/localLeagueTeaming.js';
import { parseLocalLeagueResponse } from '../frontend/src/lib/localLeagueSchemas.js';
import { createLocalLeagueClient } from '../frontend/src/lib/localLeagueClient.js';

import { summarizePlacementReview } from '../frontend/src/utils/placementReview.js';
const division = { id: '35503d44-86c4-4448-8c72-e3990cf4e78f', name: 'U10' };
const league = { seasonYear: 2026, ageCutoffMode: 'school_year_aug_jul' };

it('derives natural ages on both sides of a custom cutoff and the calendar-year boundary without retaining dates', () => {
  const csv =
    'Registration ID,First Name,Last Name,Date of Birth,Division\nA,River,Example,2016-06-14,U10\nB,Sky,Example,2016-06-15,U10';
  const make = (rule) =>
    prepareLocalRegistrationRows(csv, {
      league: { seasonYear: 2026, ...rule },
      divisions: [division],
    }).rows;
  const custom = make({ ageCutoffMode: 'custom', ageCutoffMonth: 6, ageCutoffDay: 15 });
  expect(custom.map((p) => p.natural_age)).toEqual([10, 9]);
  expect(make({ ageCutoffMode: 'birth_year' }).map((p) => p.natural_age)).toEqual([10, 10]);
  expect(JSON.stringify(custom)).not.toContain('2016-');
});

it('sends explicit team edits to the selected season and detects the wrong target in an acknowledgment', async () => {
  const teamId = crypto.randomUUID(),
    leagueId = crypto.randomUUID(),
    seasonId = crypto.randomUUID();
  const requests = [];
  const client = createLocalLeagueClient('test', async (_command, { request }) => {
    requests.push(request);
    return {
      id: request.edit.type === 'lock' ? teamId : crypto.randomUUID(),
      revision: request.expectedRevision + 1,
    };
  });
  await expect(
    client.setTeamRosterLocked(leagueId, seasonId, 3, { teamId, locked: false })
  ).resolves.toEqual({ id: teamId, revision: 4 });
  await expect(client.renameTeam(leagueId, seasonId, 4, { teamId, name: 'North' })).rejects.toThrow(
    /unreadable/
  );
  expect(requests[0]).toMatchObject({
    leagueId,
    seasonId,
    teamId,
    expectedRevision: 3,
    edit: { type: 'lock', locked: false },
  });
  expect(requests[1].edit).toEqual({ type: 'rename', name: 'North' });
});
const initial = { league, divisions: [division], players: [], teams: [], runs: [] };
const header =
  'Registration ID,First Name,Last Name,Date of Birth,Division,Waitlist,Parent Email,Medical Info';

describe('offline league registrations and rosters', () => {
  it('uses the ordinary registration columns and transmits natural age without a birth date or contact data', async () => {
    const csv = [
      header,
      '00042,River,Example,2016-02-01,U10,No,parent@example.test,Private text',
      '00042,Duplicate,Example,2016-02-01,U10,No,,',
      '00043,Sky,Example,2016-10-01,U10,Yes,,',
    ].join('\n');
    const imported = await prepareLocalRegistrations(
      { name: 'registrations.csv', size: csv.length, text: async () => csv },
      initial
    );
    expect(imported.rows).toHaveLength(2);
    expect(imported.rows[0]).toMatchObject({
      first_name: 'River',
      external_registration_id: '00042',
      natural_age: 10,
      division_name: 'U10',
      status: 'active',
    });
    expect(imported.rows[1]).toMatchObject({ natural_age: 9, status: 'waitlist' });
    expect(JSON.stringify(imported)).not.toMatch(
      /2016-|parent@|Private text|medical|date_of_birth/i
    );
    expect(imported.warnings).toEqual([expect.stringContaining('first row')]);
    expect(() =>
      prepareLocalRegistrationRows('First Name,Last Name\nAlpha,Example', initial)
    ).toThrow(/date_of_birth/);
  });

  it('refuses a foreign explicit division and identifies rows that came without a division', () => {
    const file =
      'Registration ID,First Name,Last Name,Date of Birth,Division ID\n001,River,Example,2016-02-01,';
    expect(prepareLocalRegistrationRows(file, initial).warnings).toEqual([
      expect.stringContaining('no division'),
    ]);
    expect(() => prepareLocalRegistrationRows(file + 'outside', initial)).toThrow(
      /outside this season/
    );
  });

  it('uses an explicit Role before reading registration fields and counts skipped roles without identifying people', () => {
    const withRole = 'Registration ID,First Name,Last Name,Date of Birth,Division,Role';
    const otherRoles = [
      'R1,Skipped,Coach,1970-02-01,U10,Head Coach',
      'R2,Skipped,Volunteer,not-a-date,U10,Unknown',
      'R3,Skipped,Missing,1980-02-01,U10,',
    ];
    const csv = [withRole, ...otherRoles, 'R1,Eligible,Example,2016-02-01,U10, pLaYeR '].join('\n');
    const { rows, warnings } = prepareLocalRegistrationRows(csv, initial);
    expect(rows.map((row) => row.first_name)).toEqual(['Eligible']);
    expect(warnings).toEqual(['Skipped 3 rows whose Role was missing or was not Player.']);
    expect(() =>
      prepareLocalRegistrationRows([withRole, ...otherRoles].join('\n'), initial)
    ).toThrow(/no player rows.*skipped 3 rows/i);
    expect(() =>
      prepareLocalRegistrationRows(withRole + ',Role\nR1,A,B,2016-02-01,U10,Player,Coach', initial)
    ).toThrow(/multiple Role columns/i);
  });

  it('warns before inserting a source without registration IDs and keeps repeated exported columns distinct', () => {
    const text = [
      'First Name,Last Name,Date of Birth,Division,Waitlist,Waitlist,Years Played,Play Up',
      'River,Example,2016-02-01,U10,,Yes,,',
      'Bad,Example,not-a-date,U10,No,No,8,Yes',
    ].join('\n');
    const { rows, warnings } = prepareLocalRegistrationRows(text, initial);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      external_registration_id: null,
      years_played: null,
      play_up_requested: false,
      status: 'active',
    });
    expect(warnings).toEqual([
      expect.stringContaining('Row 3 will be skipped'),
      expect.stringContaining('creates new players'),
    ]);
  });

  it('refuses malformed and misplaced native records or incomplete preview counts before the screen uses them', () => {
    const fail = /unreadable response/;
    expect(() => parseLocalLeagueResponse({ type: 'listLeagues' }, [null])).toThrow(fail);
    const info = {
      id: division.id,
      name: 'League',
      seasonId: division.id,
      seasonName: 'Fall',
      seasonYear: 2026,
      revision: 0,
      ageCutoffMode: 'school_year_aug_jul',
    };
    const snapshot = { league: info, divisions: [], players: [], teams: [], runs: [] };
    expect(
      parseLocalLeagueResponse({ type: 'readLeague', leagueId: division.id }, snapshot)
    ).toEqual(snapshot);
    expect(() =>
      parseLocalLeagueResponse({ type: 'readLeague', leagueId: 'other' }, snapshot)
    ).toThrow(fail);
    expect(() =>
      parseLocalLeagueResponse(
        { type: 'readLeague', leagueId: division.id },
        { ...snapshot, teams: null }
      )
    ).toThrow(fail);
    const request = { type: 'previewRegistrations', expectedRevision: 0, rows: [{}, {}] };
    const receipt = {
      revision: 0,
      created: 1,
      updated: 0,
      unchanged: 1,
      changes: [],
      previewToken: '0'.repeat(64),
    };
    expect(parseLocalLeagueResponse(request, receipt)).toEqual(receipt);
    expect(() => parseLocalLeagueResponse(request, { ...receipt, unchanged: 0 })).toThrow(fail);
    expect(() =>
      parseLocalLeagueResponse(request, { ...receipt, updated: 1, unchanged: 0 })
    ).toThrow(fail);
    expect(() =>
      parseLocalLeagueResponse(
        { type: 'saveRoster', expectedRevision: 0 },
        { revision: 0, runId: division.id }
      )
    ).toThrow(fail);
  });

  it('generates two actual rosters, excludes the held player and preserves previous team and member identities on rerun', () => {
    const csv = [
      header,
      ...Array.from(
        { length: 24 },
        (_, i) => `R-${i},Player${i},Example,2016-02-01,U10,${i === 23 ? 'Yes' : 'No'},,`
      ),
    ].join('\n');
    const { rows } = prepareLocalRegistrationRows(csv, initial);
    const players = rows.map((p, i) => ({
      ...p,
      id: `7118f627-1962-4c73-9769-${String(i + 1).padStart(12, '0')}`,
      division_id: division.id,
    }));
    const snapshot = { ...initial, players };
    const fresh = prepareLocalTeams(snapshot, {
      divisionId: division.id,
      teamCount: 2,
      seed: 'same',
    });
    expect(fresh.teams.map((t) => t.name)).toEqual(['U10 Team 01', 'U10 Team 02']);
    expect(new Set(fresh.teams.flatMap((t) => t.playerIds))).toEqual(
      new Set(players.slice(0, 23).map((p) => p.id))
    );
    expect(fresh.unplaced).toHaveLength(1);
    const prior = fresh.teams
      .sort((left, right) => right.playerIds.length - left.playerIds.length)
      .map((team, i) => ({
        ...team,
        divisionId: division.id,
        locked: i === 0,
        name: i === 0 ? 'Chosen Team' : team.name,
      }));
    const former = new Map(
      prior.flatMap((team) => team.playerIds.map((player) => [player, team.id]))
    );
    const late = {
      ...players[0],
      id: 'ecfb0e10-fc77-40e1-a15c-2e45af289838',
      external_registration_id: 'new',
    };
    const next = prepareLocalTeams(
      { ...snapshot, players: [...players, late], teams: prior },
      { divisionId: division.id, teamCount: 2, seed: 'different' }
    );
    expect(next.teams.map((t) => t.id).sort()).toEqual(prior.map((t) => t.id).sort());
    const locked = next.teams.find((t) => t.id === prior[0].id);
    expect(locked).toMatchObject({ name: 'Chosen Team', locked: true });
    expect(new Set(locked.playerIds)).toEqual(new Set(prior[0].playerIds));
    for (const team of next.teams)
      for (const p of team.playerIds) {
        if (former.has(p)) expect(team.id).toBe(former.get(p));
      }
    expect(next.teams.flatMap((t) => t.playerIds)).toContain(late.id);
  });
});

it('increases two reviewed teams to exactly three, preserves incumbents including a newly waitlisted player, and refuses a reduction', () => {
  const all = Array.from({ length: 30 }, (_, i) => ({
    id: crypto.randomUUID(),
    first_name: 'Player' + i,
    last_name: 'Example',
    division_id: division.id,
    status: 'active',
    natural_age: 10,
  }));
  const options = { divisionId: division.id, teamCount: 2, seed: 4 };
  const current = prepareLocalTeams({ ...initial, players: all.slice(0, 24) }, options);
  const held = current.teams[0].playerIds[0];
  const saved = current.teams.map((t, i) => ({
    ...t,
    divisionId: division.id,
    locked: i === 0,
    name: i === 0 ? 'U10 Team 03' : t.name,
  }));
  const snapshot = {
    ...initial,
    players: all.map((p) => ({ ...p, status: p.id === held ? 'waitlist' : 'active' })),
    teams: saved,
  };
  const next = prepareLocalTeams(snapshot, { ...options, teamCount: 3 });
  expect(next.teams).toHaveLength(3);
  for (const t of saved)
    expect(next.teams.find((r) => r.id === t.id)).toMatchObject({
      name: t.name,
      locked: t.locked,
      playerIds: expect.arrayContaining(t.playerIds),
    });
  expect(new Set(next.teams.map((t) => t.name)).size).toBe(3);
  expect(new Set(next.teams.flatMap((t) => t.playerIds))).toEqual(new Set(all.map((p) => p.id)));
  expect(next.unplaced).toEqual([]);
  expect(() => prepareLocalTeams(snapshot, { ...options, teamCount: 1 })).toThrow(
    /already has 2 saved teams/i
  );
  expect(
    prepareLocalTeams(
      { ...snapshot, players: snapshot.players.slice(0, 24) },
      { ...options, teamCount: 4 }
    ).teams
  ).toHaveLength(4);
});

it('sends the same buddy and played division shown in a genuine mutually requested play-up proposal', () => {
  const id = crypto.randomUUID();
  const band = { ...division, id, min_age: 10, max_age: 11 };
  const rows = ['North', 'South'].map((n) => ({
    id: crypto.randomUUID(),
    first_name: n,
    last_name: 'Example',
    division_id: id,
    natural_age: 9,
    play_up_requested: true,
    mutual_buddy_code: 'shared',
    status: 'active',
  }));
  const draft = prepareLocalTeams(
    { ...initial, divisions: [band], players: rows },
    { divisionId: id, teamCount: 1, seed: 8 }
  );
  expect(draft.placementReview).toHaveLength(2);
  for (const review of draft.placementReview) {
    expect(review.buddyId).toBe(rows.find((p) => p.id !== review.playerId).id);
    expect(draft.diagnostics.playUp.find((p) => p.playerId === review.playerId)).toMatchObject({
      buddyFacts: { playerId: review.buddyId, divisionId: review.buddyDivision },
    });
  }
});

it('restores point-in-time eligibility, including one truly unchecked player and one waitlisted incumbent', () => {
  const divisionWithBand = { ...division, min_age: 8, max_age: 10 };
  const players = Array.from({ length: 24 }, (_, i) => ({
    id: crypto.randomUUID(),
    first_name: 'River' + i,
    last_name: 'Example',
    division_id: division.id,
    status: 'active',
    natural_age: 10,
  }));
  const saved = prepareLocalTeams(
    { ...initial, divisions: [divisionWithBand], players },
    { divisionId: division.id, teamCount: 2, seed: 9 }
  );
  const now = players.map((p, i) => ({
    ...p,
    status: i === 0 ? 'waitlist' : 'active',
    natural_age: i === 1 ? null : 10,
  }));
  const draft = prepareLocalTeams(
    {
      ...initial,
      divisions: [divisionWithBand],
      players: now,
      teams: saved.teams.map((t) => ({ ...t, divisionId: division.id })),
    },
    { divisionId: division.id, teamCount: 2, seed: 10 }
  );
  const original = summarizePlacementReview(draft.reviewResults);
  expect(original.totals).toMatchObject({ unchecked: 1, needsReview: 1 });
  /** @type {Map<string,string>} */
  const names = new Map(now.map((p) => [p.id, p.first_name + ' ' + p.last_name]));
  const playerFacts = draft.diagnostics.playerFacts.map((f) => ({
    ...f,
    name: names.get(f.playerId),
  }));
  const stored = {
    divisionId: division.id,
    teams: draft.teams,
    diagnostics: { ...draft.diagnostics, playerFacts },
  };
  const refreshed = restoreLocalRosterReview({ ...initial, players: [] }, stored);
  const after = summarizePlacementReview(refreshed);
  expect(after.totals).toEqual(original.totals);
  expect(after.divisions[0].needsReview).toMatchObject([
    { playerId: players[0].id, waitlisted: true },
  ]);
  expect(after.divisions[0].unchecked).toMatchObject([{ playerId: players[1].id }]);
  const originalChecked = prepareLocalTeams(
    { ...initial, divisions: [divisionWithBand], players },
    { divisionId: division.id, teamCount: 2, seed: 9 }
  );
  const checked = restoreLocalRosterReview(initial, {
    divisionId: division.id,
    teams: originalChecked.teams,
    diagnostics: {
      ...originalChecked.diagnostics,
      playerFacts: originalChecked.diagnostics.playerFacts.map((f) => ({
        ...f,
        name: names.get(f.playerId),
      })),
    },
  });
  expect(summarizePlacementReview(checked).totals.unchecked).toBe(0);
});

it('keeps inactive and pending out of new seats, preserves a reviewed inactive seat, and exposes a coach-linked waitlist release', () => {
  const ids = Array.from({ length: 15 }, () => crypto.randomUUID());
  const players = ids.map((id, i) => ({
    id,
    external_registration_id: 'R' + i,
    first_name: 'Player' + i,
    last_name: 'Example',
    division_id: division.id,
    natural_age: 10,
    status: i === 0 ? 'inactive' : i === 1 ? 'pending' : i === 2 ? 'waitlist' : 'active',
    ...([2, 3].includes(i) ? { mutual_buddy_code: 'pair' } : {}),
  }));
  const coach = crypto.randomUUID();
  const snapshot = {
    league,
    divisions: [division],
    players,
    teams: [],
    coaches: [
      { id: coach, status: 'active', childPlayerIds: [ids[3]], canCoachMultipleTeams: false },
    ],
  };
  const opts = { divisionId: division.id, teamCount: 1, seed: 3 };
  const fresh = prepareLocalTeams(snapshot, opts);
  expect(fresh.teams.flatMap((t) => t.playerIds)).not.toContain(ids[0]);
  expect(fresh.teams.flatMap((t) => t.playerIds)).not.toContain(ids[1]);
  expect(fresh.waitlistPromotions).toEqual([{ playerId: ids[2], childId: ids[3], coachId: coach }]);
  const prior = fresh.teams.map((t) => ({ ...t, divisionId: division.id }));
  const held = prior[0].playerIds.find(
    (id) => players.find((x) => x.id === id).status === 'active' && id !== ids[3]
  );
  const next = prepareLocalTeams(
    {
      ...snapshot,
      teams: prior,
      players: players.map((p) => (p.id === held ? { ...p, status: 'inactive' } : p)),
    },
    opts
  );
  expect(next.teams[0].playerIds).toContain(held);
  expect(next.enrollmentReview).toEqual(
    expect.arrayContaining([
      expect.objectContaining({ playerId: held, status: 'inactive', teamId: prior[0].id }),
      expect.objectContaining({ playerId: ids[1], status: 'pending', teamId: null }),
    ])
  );
});

it('holds conflicting registration placement and does not interpret Mixed as male', () => {
  const available = {
    ...initial,
    divisions: [
      { id: 'boys', name: 'U10 Boys', gender_policy: 'boys' },
      { id: 'girls', name: 'U10 Girls', gender_policy: 'girls' },
    ],
  };
  const csv = [
    'Registration ID,First Name,Last Name,Age Group,Gender,Division,Date of Birth',
    'R1,First,Example,9,F,U10 Boys,2016-04-01',
    'R2,Second,Example,9,Mixed,,2016-04-01',
    'R3,Third,Example,9,M,U10 Boys,2016-04-01',
  ].join('\n');
  const prepared = prepareLocalRegistrationRows(csv, available);
  expect(prepared.rows.map((row) => row.division_name)).toEqual([null, null, 'U10 Boys']);
  expect(prepared.divisionQuestions.map((question) => question.rowIndex)).toEqual([0, 1]);
});

it('resolves a renamed division through its source label and season gender policy', () => {
  const snapshot = {
    ...initial,
    divisions: [
      { id: 'girls', name: 'Falcons', gender_policy: 'girls', importAliases: ['U10'] },
      { id: 'boys', name: 'Owls', gender_policy: 'boys', importAliases: ['U10'] },
    ],
  };
  const csv =
    'Registration ID,First Name,Last Name,Gender,Division,Date of Birth\nR1,First,Example,F,U10,2016-04-01';
  const prepared = prepareLocalRegistrationRows(csv, snapshot);
  expect(prepared.rows[0].division_name).toBe('Falcons');
  expect(prepared.divisionQuestions).toEqual([]);
});

it('reviews a gender conflict on a derived import alias before native assignment', () => {
  const divisions = [
    { id: 'girls', name: 'Falcons', gender_policy: 'girls', importAliases: ['U10B'] },
  ];
  const csv =
    'Registration ID,First Name,Last Name,Age Group,Gender,Date of Birth\nR1,First,Example,9,M,2016-04-01';
  const prepared = prepareLocalRegistrationRows(csv, { ...initial, divisions });
  expect(prepared.rows[0].division_name).toBeNull();
  expect(prepared.divisionQuestions.map((q) => q.rowIndex)).toEqual([0]);
});

it.each([
  { id: 'open', name: 'U10', gender_policy: 'coed' },
  { id: 'open', name: 'Juniors', gender_policy: 'coed', importAliases: ['U10'] },
])('reviews competing age-derived destinations while preserving an explicit choice', (open) => {
  const boys = { id: 'boys', name: 'U10B', gender_policy: 'boys' };
  const csv = [
    'Registration ID,First Name,Last Name,Age Group,Gender,Division,Date of Birth',
    'R1,First,Example,9,M,,2016-04-01',
    'R2,Second,Example,9,M,U10,2016-04-01',
  ].join('\n');
  const result = prepareLocalRegistrationRows(csv, { ...initial, divisions: [open, boys] });
  expect(result.rows.map((row) => row.division_name)).toEqual([null, open.name]);
  expect(result.divisionQuestions.map((question) => question.rowIndex)).toEqual([0]);
  const single = prepareLocalRegistrationRows(csv, { ...initial, divisions: [boys] });
  expect(single.rows[0].division_name).toBe(boys.name);
});

it('keeps a sole unlabelled-gender division for an age-only registration', () => {
  const csv =
    'Registration ID,First Name,Last Name,Age Group,Date of Birth\nR1,First,Example,9,2016-04-01';
  const prepared = prepareLocalRegistrationRows(csv, { ...initial, divisions: [{ name: 'U10' }] });
  expect(prepared.rows[0].division_name).toBe('U10');
  expect(prepared.divisionQuestions).toEqual([]);
});
