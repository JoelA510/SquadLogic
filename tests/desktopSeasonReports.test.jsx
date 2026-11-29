import { render, screen, fireEvent } from '@testing-library/react';
import Papa from 'papaparse';
import { describe, it, expect, vi } from 'vitest';
import DesktopReports from '../frontend/src/components/desktop/DesktopReports.jsx';
import { buildLocalSeasonReport } from '../frontend/src/lib/localSeasonReports.js';
import { createDesktopReportClient } from '../frontend/src/lib/desktopReportClient.js';
const scope = { leagueId: 'river', seasonId: 'autumn', revision: 8 };
const atlas = crypto.randomUUID();
const snapshot = {
  league: {
    id: 'river',
    seasonId: 'autumn',
    revision: 8,
    name: 'River',
    seasonName: 'Fall',
    timeZone: 'America/Los_Angeles',
  },
  divisions: [{ id: 'd', name: 'U10' }],
  teams: [
    { id: atlas, name: 'Atlas', divisionId: 'd', leadCoachId: 'coach', playerIds: ['p'] },
    { id: 'b', name: 'Brook', divisionId: 'd', playerIds: [] },
  ],
  players: [
    { id: 'p', first_name: '=Alice', last_name: 'Fixture', division_id: 'd' },
    { id: 'q', first_name: 'New', last_name: 'Player', division_id: 'd' },
  ],
  coaches: [{ id: 'coach', fullName: 'Coach River' }],
};
const facilities = {
  ...scope,
  locations: [{ id: 'v', name: 'Venue' }],
  fields: [{ id: 'f', name: 'East', location_id: 'v' }],
  gameSlots: [{ id: 's', field_id: 'f' }],
  practiceSlots: [
    { id: 'p', field_id: 'f', day_of_week: 'mon', start_time: '16:00', end_time: '17:00' },
  ],
};
const games = ['2026-10-25T16:00:00Z', '2026-10-25T18:00:00Z', '2026-10-25T20:00:00Z'].map(
  (start, i) => ({
    id: 'g' + i,
    slotId: 's',
    divisionId: 'd',
    homeTeamId: atlas,
    awayTeamId: 'b',
    weekIndex: i + 1,
    start,
    end: start.replace(':00:00Z', ':45:00Z'),
    published: true,
    score: i === 0 ? { homeScore: 0, awayScore: 2 } : null,
  })
);
const schedule = {
  ...scope,
  games,
  practices: [
    {
      id: 'practice',
      teamId: atlas,
      divisionId: 'd',
      slotId: 'p',
      firstDate: '2026-10-25',
      lastDate: '2026-11-03',
      locked: true,
    },
  ],
  unplaced: {
    games: [
      {
        id: 'tbd',
        divisionId: 'd',
        homeTeamId: atlas,
        awayTeamId: 'b',
        weekIndex: 4,
        reason: 'no-field',
      },
    ],
    practices: [],
  },
  byes: [{ teamId: 'b', divisionId: 'd', weekIndex: 4 }],
};
const csv = (r) => Papa.parse(r.content, { header: true, skipEmptyLines: true }).data;
describe('offline reports', () => {
  it('exports the relocated practice and a dated calendar task without retaining the old Monday', () => {
    const team = crypto.randomUUID(),
      practice = crypto.randomUUID(),
      next = crypto.randomUUID();
    const s = {
      ...schedule,
      games: [],
      byes: [],
      unplaced: { games: [], practices: [] },
      practices: [{ ...schedule.practices[0], id: practice, teamId: team }],
      practiceExceptions: [
        {
          id: crypto.randomUUID(),
          practiceId: practice,
          teamId: team,
          kind: 'relocated',
          slotId: next,
          firstDate: '2026-10-26',
          lastDate: '2026-10-27',
          withdrawnAt: null,
        },
        {
          id: crypto.randomUUID(),
          practiceId: practice,
          teamId: team,
          kind: 'time_tbd',
          reason: 'past-sunset',
          firstDate: '2026-11-02',
          lastDate: '2026-11-02',
          withdrawnAt: null,
        },
      ],
    };
    const f = {
      ...facilities,
      practiceSlots: [
        ...facilities.practiceSlots,
        {
          ...facilities.practiceSlots[0],
          id: next,
          day_of_week: 'tue',
          start_time: '18:00',
          end_time: '19:00',
        },
      ],
    };
    const league = { ...snapshot, teams: [{ ...snapshot.teams[0], id: team }] };
    const rows = csv(buildLocalSeasonReport('schedule', league, f, s));
    expect(rows.map((r) => [r.Date, r.Start, r.Status])).toEqual([
      ['2026-10-27', '18:00', 'Relocated'],
      ['2026-11-02', '', 'TIME TBD'],
    ]);
    expect(rows[1].Reason).toMatch(/sunset/);
    const cal = buildLocalSeasonReport('calendar', league, f, s).content;
    expect(cal.match(/BEGIN:VEVENT/g)).toHaveLength(1);
    expect(cal).toContain('DUE;VALUE=DATE:20261102');
    expect(cal).toContain('DTSTART:20261028T010000Z');
    expect(cal).not.toContain('DTSTART:20261026');
  });
  it('exports every occurrence, zero score, bye and unplaced game across a clock change', () => {
    const report = buildLocalSeasonReport('schedule', snapshot, facilities, schedule);
    const rows = csv(report);
    expect(rows).toHaveLength(7);
    expect(rows[0]).toMatchObject({
      Event: 'Game',
      Start: '09:00',
      Score: '0–2',
      Venue: 'Venue',
      Field: 'East',
    });
    expect(rows.filter((r) => r.Event === 'Practice').map((r) => [r.Date, r.Start])).toEqual([
      ['2026-10-26', '16:00'],
      ['2026-11-02', '16:00'],
    ]);
    expect(rows.some((r) => r.Status === 'TIME TBD' && r.Reason === 'no-field')).toBe(true);
    expect(rows.some((r) => r.Status === 'Bye' && r.Week === '4')).toBe(true);
    const calendar = buildLocalSeasonReport(
      'calendar',
      snapshot,
      facilities,
      schedule,
      atlas,
      new Date('2026-10-01T10:00:00Z')
    );
    expect(calendar.content.match(/BEGIN:VEVENT/g)).toHaveLength(5);
    expect(calendar.content.match(/BEGIN:VTODO/g)).toHaveLength(1);
    expect(calendar.content).toContain('DTSTART:20261026T230000Z');
    expect(calendar.content).toContain('DTSTART:20261103T000000Z');
    expect(calendar.content).not.toContain('BEGIN:VALARM');
    expect(calendar.content).toContain('UID:tbd@squadlogic.app');
  });
  it('determines field duties from the whole field day before filtering, and retains simultaneously starting teams', () => {
    const extra = { ...games[0], id: 'other', awayTeamId: 'c', homeTeamId: 'b' };
    const league = {
      ...snapshot,
      teams: [...snapshot.teams, { id: 'c', name: 'Cedar', divisionId: 'd', playerIds: [] }],
    };
    const r = buildLocalSeasonReport(
      'equipment',
      league,
      facilities,
      { ...schedule, games: [...games, extra] },
      'c'
    );
    expect(csv(r)).toEqual([
      expect.objectContaining({
        Duty: 'Set up',
        Kickoff: '09:00',
        'Responsible team': 'Brook',
        'Assisting team': 'Cedar',
      }),
    ]);
    const rows = csv(
      buildLocalSeasonReport('equipment', snapshot, facilities, schedule, '', undefined, 'away')
    );
    expect(rows.map((r) => [r.Duty, r.Kickoff, r['Assisting coaches']])).toEqual([
      ['Set up', '09:00', 'Coach River'],
      ['Tear down', '13:00', 'Coach River'],
    ]);
  });
  it('includes unassigned players in the league roster and neutralizes spreadsheet formulas', () => {
    const r = buildLocalSeasonReport('roster', snapshot, facilities, schedule);
    expect(csv(r)).toHaveLength(2);
    expect(csv(r)[0]['Given name']).toBe("'=Alice");
    expect(csv(r)[1]['Roster status']).toBe('Unassigned');
    expect(() =>
      buildLocalSeasonReport('roster', snapshot, { ...facilities, revision: 9 }, schedule)
    ).toThrow('changed');
  });
  it('shows the selected report and native receipt and preserves a canceled save', async () => {
    const client = {
      save: vi.fn().mockResolvedValueOnce({ status: 'canceled' }).mockResolvedValue({
        status: 'saved',
        fileName: 'renamed.csv',
        byteLength: 180,
        sha256: 'aa',
      }),
    };
    render(
      <DesktopReports
        snapshot={snapshot}
        facilityClient={{ readFacilities: async () => facilities }}
        scheduleClient={{ readSchedule: async () => schedule }}
        peopleClient={{ readCoaches: async () => ({ ...scope, coaches: snapshot.coaches }) }}
        reportClient={client}
        onReload={vi.fn()}
      />
    );
    fireEvent.change(screen.getByLabelText('Report'), { target: { value: 'equipment' } });
    fireEvent.click(screen.getByRole('button', { name: 'Prepare report' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Save CSV file' }));
    expect(await screen.findByText('Save canceled.')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Save CSV file' }));
    expect(await screen.findByText(/Saved renamed.csv/)).toBeVisible();
    expect(client.save.mock.calls[0][0].count).toBe(2);
    expect(client.save.mock.calls[0][2]).toMatchObject({
      leagueId: snapshot.league.id,
      seasonId: snapshot.league.seasonId,
      expectedRevision: snapshot.league.revision,
      reportKind: 'equipment',
      operationId: expect.any(String),
    });
    expect(client.save.mock.calls[1][2]).toEqual(client.save.mock.calls[0][2]);
  });
  it('rejects a mismatched receipt instead of claiming successful export', async () => {
    const native = vi.fn().mockResolvedValue({
      status: 'saved',
      fileName: 'one.csv',
      byteLength: 7,
      sha256: '0'.repeat(64),
    });
    await expect(
      createDesktopReportClient('session', native).save(
        { format: 'csv', content: 'one,two' },
        'Season'
      )
    ).rejects.toThrow('could not be verified');
  });
  it('keeps a verified file receipt when its export history is delayed or unconfirmed', async () => {
    const report = { format: 'csv', content: 'one,two' };
    const sha256 = Array.from(
      new Uint8Array(
        await crypto.subtle.digest('SHA-256', new TextEncoder().encode(report.content))
      ),
      (b) => b.toString(16).padStart(2, '0')
    ).join('');
    const context = {
      leagueId: crypto.randomUUID(),
      seasonId: crypto.randomUUID(),
      expectedRevision: 8,
      operationId: crypto.randomUUID(),
      reportKind: 'equipment',
    };
    const file = { status: 'saved', fileName: 'field duty.csv', byteLength: 7, sha256 };
    const recorded = { ...file, historyId: crypto.randomUUID(), revision: 9 };
    const partial = { ...file, historyWarning: 'File saved. Open history and retry recording.' };
    const native = vi
      .fn()
      .mockResolvedValueOnce(recorded)
      .mockResolvedValueOnce(file)
      .mockResolvedValueOnce({ ...recorded, revision: 8 })
      .mockResolvedValueOnce(partial);
    const client = createDesktopReportClient('session', native);
    await expect(client.save(report, 'Duty', context)).resolves.toEqual(recorded);
    for (let index = 0; index < 2; index++) {
      await expect(client.save(report, 'Duty', context)).resolves.toMatchObject({
        ...file,
        historyWarning: expect.stringContaining('could not be confirmed'),
      });
    }
    await expect(client.save(report, 'Duty', context)).resolves.toEqual(partial);
    expect(
      native.mock.calls.every(([, payload]) => payload.context.operationId === context.operationId)
    ).toBe(true);
    await expect(
      client.save(report, 'Duty', { ...context, leagueId: 'unknown' })
    ).rejects.toThrow();
    expect(native).toHaveBeenCalledTimes(4);
  });
});
