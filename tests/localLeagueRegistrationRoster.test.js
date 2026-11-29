import { describe, expect, it } from 'vitest';
import {
  prepareLocalRegistrationRows,
  prepareLocalRegistrations,
} from '../frontend/src/lib/localLeagueRegistrations.js';
import { prepareLocalTeams } from '../frontend/src/lib/localLeagueTeaming.js';
import { parseLocalLeagueResponse } from '../frontend/src/lib/localLeagueSchemas.js';

const division = { id: '35503d44-86c4-4448-8c72-e3990cf4e78f', name: 'U10' };
const league = { seasonYear: 2026, ageCutoffMode: 'school_year_aug_jul' };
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
