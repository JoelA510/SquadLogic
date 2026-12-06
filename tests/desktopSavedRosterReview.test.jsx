import { fireEvent, render, screen, within } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import DesktopRosterEditor from '../frontend/src/components/desktop/DesktopRosterEditor.jsx';

const division = { id: crypto.randomUUID(), name: 'U10' };
const snapshot = {
  league: { id: crypto.randomUUID(), seasonYear: 2026, revision: 2 },
  divisions: [division],
  players: [],
  teams: [{ id: crypto.randomUUID(), name: 'Saved team', divisionId: division.id, playerIds: [] }],
  runs: [],
};
function view(data, client = {}) {
  return render(
    <DesktopRosterEditor
      divisionChoice={division.id}
      snapshot={data}
      client={client}
      onSaved={vi.fn()}
      onChooseDivision={vi.fn()}
      selectedTeamId={null}
      onChooseTeam={vi.fn()}
      onTeamSaved={vi.fn()}
      teamHeadingRef={undefined}
    />
  );
}

it('shows unavailable buddy details for an older run without guessing that the player had none', async () => {
  const run = {
    id: 'old-run',
    divisionId: division.id,
    teams: [],
    diagnostics: {
      unplaced: [],
      playUp: [
        {
          playerId: '1',
          name: 'River One',
          kind: 'play-up',
          requested: true,
          naturalAge: 8,
          registeredDivision: division.id,
          registeredDivisionName: 'U10',
          playedDivision: division.id,
          playedDivisionName: 'U10',
          heldSeat: false,
        },
      ],
    },
  };
  view({ ...snapshot, runs: [run] });
  fireEvent.click(await screen.findByText('Saved placement review'));
  const row = screen.getByRole('row', { name: /River One/ });
  expect(within(row).getByText('Not recorded')).toBeVisible();
  expect(within(row).queryByText('None')).toBeNull();
  expect(screen.getByText('This run did not record eligibility for seated players.')).toBeVisible();
  expect(screen.queryByText(/each one's age was checked/i)).toBeNull();
});

it('defaults to the saved count and previews a requested expansion through the normal controls', async () => {
  const saved = [
    ...snapshot.teams,
    { id: crypto.randomUUID(), name: 'Second team', divisionId: division.id, playerIds: [] },
  ];
  const players = [
    {
      id: crypto.randomUUID(),
      first_name: 'River',
      last_name: 'Example',
      division_id: division.id,
      natural_age: 10,
      status: 'active',
    },
  ];
  view({ ...snapshot, teams: saved, players });
  const number = screen.getByRole('spinbutton', { name: 'Number of teams' });
  expect(number).toHaveValue(2);
  expect(number).toHaveAttribute('min', '2');
  fireEvent.change(number, { target: { value: '3' } });
  fireEvent.click(screen.getByRole('button', { name: 'Generate teams' }));
  const region = await screen.findByRole('region', { name: 'Review roster' });
  expect(within(region).getByText('U10 Team 03', { exact: true })).toBeVisible();
});

it.each([
  ['Falcons', ['U10']],
  ['u10', []],
])(
  'offers generated team renames for %s while retaining a custom name',
  async (name, importAliases) => {
    const updated = { ...division, name, importAliases };
    const [generated, custom] = ['U10 Team 01', 'U10 River'].map((name) => ({
      ...snapshot.teams[0],
      id: crypto.randomUUID(),
      name,
    }));
    const client = { renameTeam: vi.fn().mockResolvedValue({}) };
    view({ ...snapshot, divisions: [updated], teams: [generated, custom] }, client);
    fireEvent.click(screen.getByText('Review generated team names'));
    expect(client.renameTeam).not.toHaveBeenCalled();
    expect(screen.queryByRole('button', { name: /Rename U10 River to/ })).not.toBeInTheDocument();
    fireEvent.click(
      screen.getByRole('button', { name: 'Rename U10 Team 01 to ' + name + ' Team 01' })
    );
    expect(client.renameTeam).toHaveBeenCalledWith(
      snapshot.league.id,
      snapshot.league.seasonId,
      snapshot.league.revision,
      { teamId: generated.id, name: name + ' Team 01' },
      expect.any(String)
    );
  }
);
