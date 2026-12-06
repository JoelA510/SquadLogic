import React from 'react';
import { describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent, waitFor, within } from '@testing-library/react';
import DesktopScheduleFileImport from '../frontend/src/components/desktop/DesktopScheduleFileImport.jsx';
import {
  resolveLocalScheduleFile,
  selectedScheduleFilePlan,
} from '../frontend/src/lib/localScheduleImportMapping.js';
import {
  flatScheduleRows,
  proposeScheduleColumns,
} from '../frontend/src/lib/localScheduleWorkbook.js';
import { createLocalScheduleImportClient } from '../frontend/src/lib/localScheduleImportClient.js';
const id = () => crypto.randomUUID();
const league = {
  id: id(),
  seasonId: id(),
  revision: 7,
  seasonName: 'Autumn',
  timeZone: 'America/Los_Angeles',
  startDate: '2026-09-01',
  endDate: '2026-11-30',
};
const division = { id: id(), name: 'U10', practice_minutes: 60, practices_per_week: 1 };
const teams = ['North', 'South'].map((name) => ({ id: id(), divisionId: division.id, name }));
const snapshot = { league, divisions: [division], teams };
const venue = { id: id(), name: 'Park' },
  field = { id: id(), name: 'West', location_id: venue.id };
const facilities = {
  leagueId: league.id,
  seasonId: league.seasonId,
  revision: 7,
  locations: [venue],
  fields: [field],
  fieldSubunits: [],
  gameSlots: [],
  practiceSlots: [],
};
const header = [
  'Date',
  'Kickoff',
  'Game Length',
  'Campus',
  'Field',
  'Division',
  'Home',
  'Away',
  'Game ID',
];
const row = ['9/12/2026', '10:00 AM', '60', 'Park', 'West', 'U10', 'North', 'South', 'match-A'];
const clock = 'a'.repeat(64),
  jobId = id();
const counts = {
  revision: 7,
  created: 1,
  updated: 0,
  unchanged: 0,
  open: 0,
  refused: 0,
  unplaced: 0,
  slots: 1,
  entities: 0,
  changes: [],
  warnings: [],
};
const flat = (c) => flatScheduleRows('games', c, 0, proposeScheduleColumns('games', c[0]));
describe('local schedule file workflow', () => {
  it('resolves only accepted mapped rows, including explicit outside clubs and open/held practice cells', async () => {
    const game = resolveLocalScheduleFile('games', flat([header, row]), snapshot, facilities);
    expect(game.accepted).toBe(1);
    expect(game.plan.games[0]).toMatchObject({
      row: 2,
      division: division.id,
      home: teams[0].id,
      away: teams[1].id,
      field: field.id,
      externalRef: 'match-A',
      startTime: '10:00',
      endTime: '11:00',
    });
    const away = [...row];
    away[7] = 'Visitors';
    away[1] = '';
    const pending = resolveLocalScheduleFile('games', flat([header, away]), snapshot, facilities);
    const visitor = pending.sections
      .find((s) => s.group === 'teams')
      .entries.find((t) => t.label === 'Visitors');
    expect(pending.accepted).toBe(0);
    const outside = resolveLocalScheduleFile('games', flat([header, away]), snapshot, facilities, {
      teams: { [visitor.key]: 'outside' },
    });
    expect(outside.plan.entities).toEqual([
      expect.objectContaining({ kind: 'outside', name: 'Visitors', parent: division.id }),
    ]);
    expect(outside.plan.games[0]).toMatchObject({
      date: '2026-09-12',
      startTime: null,
      endTime: null,
    });
    expect(selectedScheduleFilePlan(outside.plan, new Set([2]))).toMatchObject({
      entities: [],
      games: [],
      practices: [],
    });
    const p = {
      Team: 'North',
      Division: 'U10',
      Day: 'Monday',
      Start: '16:00',
      Length: '60',
      Location: 'Park',
      Field: 'West',
      Use: '',
    };
    const practice = resolveLocalScheduleFile(
      'practices',
      {
        headers: Object.keys(p),
        rows: [
          p,
          { ...p, Team: '', Division: '', Day: 'Friday' },
          { ...p, Team: '', Day: 'Wednesday', Use: 'hold' },
        ],
      },
      snapshot,
      facilities
    );
    expect(practice.accepted).toBe(2);
    expect(practice.plan.practices[0]).toMatchObject({
      division: division.id,
      team: teams[0].id,
      day: 'mon',
      field: field.id,
      firstDate: league.startDate,
      lastDate: league.endDate,
    });
    expect(practice.plan.practices[1].team).toBeNull();
    const inv = vi.fn(async (..._args) => ({ ...counts, previewToken: clock }));
    const client = createLocalScheduleImportClient('s', inv);
    await client.preview(league.id, league.seasonId, 7, practice.plan);
    expect(inv.mock.calls[0][1].request.plan.practices).toHaveLength(2);
  });
  it('retains a dated TIME TBD game when its worksheet gives a time but no field', () => {
    const missingGround = [...row];
    missingGround[4] = '';
    const result = resolveLocalScheduleFile(
      'games',
      flat([header, missingGround]),
      snapshot,
      facilities
    );
    expect(result.issues).toEqual([expect.objectContaining({ row: 2, status: 'tbd' })]);
    expect(result.plan.games).toEqual([
      expect.objectContaining({
        field: null,
        date: '2026-09-12',
        startTime: null,
        endTime: null,
        home: teams[0].id,
        away: teams[1].id,
        externalRef: 'match-A',
      }),
    ]);
  });
  it('requires a second review for overwrite and follows the named history receipt through a recoverable undo', async () => {
    const item = {
      id: jobId,
      kind: 'games',
      status: 'applied',
      appliedRevision: 5,
      at: '2026-09-09T12:00:00Z',
      created: 1,
      updated: 0,
    };
    const history = vi.fn(async () => ({ revision: 7, jobs: [item] }));
    const changed = {
      row: 2,
      kind: 'game',
      id: id(),
      before: { homeTeamId: teams[0].id, awayTeamId: teams[1].id, start: '2026-09-12T17:00:00Z' },
      after: { homeTeamId: teams[0].id, awayTeamId: teams[1].id, start: '2026-09-13T17:00:00Z' },
    };
    const client = {
      readHistory: history,
      preview: vi.fn(async () => ({
        ...counts,
        updated: 1,
        created: 0,
        changes: [changed],
        previewToken: clock,
      })),
      apply: vi.fn(async (..._args) => ({ ...counts, revision: 8, jobId })),
      rollback: vi
        .fn()
        .mockRejectedValueOnce(Error('A later score prevents this undo.'))
        .mockResolvedValue({ revision: 8, jobId }),
    };
    const onSaved = vi.fn();
    render(
      <DesktopScheduleFileImport
        kind="games"
        snapshot={snapshot}
        facilityClient={{ readFacilities: async () => facilities }}
        client={client}
        onSaved={onSaved}
      />
    );
    const picker = screen.getByLabelText('Schedule CSV or Excel workbook');
    await waitFor(() => expect(picker).toBeEnabled());
    const file = new File([[header.join(','), row.join(',')].join('\n')], 'synthetic.csv', {
      type: 'text/csv',
    });
    fireEvent.change(picker, { target: { files: [file] } });
    const go = await screen.findByRole('button', { name: 'Preview saved changes' });
    fireEvent.click(screen.getByLabelText('Choose individual rows to leave out'));
    fireEvent.click(screen.getByLabelText('Leave out Row 2'));
    expect(go).toBeDisabled();
    fireEvent.click(screen.getByLabelText('Leave out Row 2'));
    expect(go).toBeEnabled();
    fireEvent.click(go);
    const view = await screen.findByRole('region', { name: 'Schedule file preview' });
    expect(within(view).getByText(/North vs South/)).toBeInTheDocument();
    const apply = within(view).getByRole('button', { name: 'Apply schedule file' });
    expect(apply).toBeDisabled();
    fireEvent.click(within(view).getByRole('checkbox'));
    fireEvent.click(apply);
    await waitFor(() => expect(onSaved).toHaveBeenCalledTimes(1));
    const call = client.apply.mock.calls[0];
    expect(call[7]).toBe(file.name);
    expect(call.slice(0, 3)).toEqual([league.id, league.seasonId, 7]);
    expect(call[3].games).toHaveLength(1);
    expect(call[4]).toBe(clock);
    expect(call[5]).toBe(true);
    fireEvent.click(screen.getByRole('button', { name: 'Undo import at revision 5' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm undo' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('later score');
    fireEvent.click(screen.getByRole('button', { name: 'Confirm undo' }));
    await waitFor(() => expect(onSaved).toHaveBeenCalledTimes(2));
    expect(client.rollback.mock.calls[0][3]).toBe(jobId);
    expect(client.rollback.mock.calls[0][4]).toBe(client.rollback.mock.calls[1][4]);
  });
});

it('matches the original division label in both schedule formats after a rename', () => {
  const renamed = {
    ...snapshot,
    divisions: [
      { ...division, name: 'Junior league', importAliases: [division.name, 'Junior  league'] },
    ],
  };
  const game = resolveLocalScheduleFile('games', flat([header, row]), renamed, facilities);
  expect(game.accepted).toBe(1);
  expect(game.plan.games[0].division).toBe(division.id);
  const practice = {
    Team: 'North',
    Division: division.name,
    Day: 'Monday',
    Start: '16:00',
    Length: '60',
    Location: 'Park',
    Field: 'West',
    Use: '',
  };
  const checked = resolveLocalScheduleFile(
    'practices',
    { headers: Object.keys(practice), rows: [practice] },
    renamed,
    facilities
  );
  expect(checked.accepted).toBe(1);
  expect(checked.plan.practices[0].division).toBe(division.id);
  const canonicalRow = [...row];
  canonicalRow[5] = 'Junior league';
  const canonical = resolveLocalScheduleFile(
    'games',
    flat([header, canonicalRow]),
    renamed,
    facilities
  );
  expect(canonical.plan.games[0].division).toBe(division.id);
});
