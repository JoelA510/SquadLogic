import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import { assessTeamCount } from '@squadlogic/core/rosterSizing.js';
import DesktopRosterLimits from '../frontend/src/components/desktop/DesktopRosterLimits.jsx';
import DesktopRosterEditor from '../frontend/src/components/desktop/DesktopRosterEditor.jsx';
import DesktopRosterBalance from '../frontend/src/components/desktop/DesktopRosterBalance.jsx';

it('sizes from eligible players and previews team count and unsaved roster limits', () => {
  const limits = { minRosterSize: 6, targetTeamSize: 8, maxRosterSize: 10 };
  const division = { id: 'd10', name: 'U10', rosterLimits: limits };
  const players = Array.from({ length: 26 }, (_, i) => ({
    id: 'p' + i,
    first_name: 'Player',
    last_name: String(i),
    natural_age: 10,
    division_id: division.id,
    status: i === 24 ? 'inactive' : i === 25 ? 'waitlist' : 'active',
  }));
  const saveRoster = vi.fn(),
    saveDivisionRosterLimits = vi.fn();
  render(
    <DesktopRosterEditor
      snapshot={{
        league: { id: 'league', seasonYear: 2026, revision: 1 },
        divisions: [division],
        players,
        teams: [],
        runs: [],
      }}
      divisionChoice={division.id}
      client={{ saveRoster, saveDivisionRosterLimits }}
      onSaved={vi.fn()}
      onChooseTeam={vi.fn()}
      onChooseDivision={vi.fn()}
      selectedTeamId={null}
      onTeamSaved={vi.fn()}
      teamHeadingRef={{ current: null }}
    />
  );
  const expected = assessTeamCount({ ...limits, playerCount: 24 });
  expect(expected.recommendedTeamCount).toBe(3);
  const count = screen.getByLabelText('Number of teams');
  expect(count).toHaveValue(3);
  expect(screen.getByText('26 registered · 24 eligible for this division')).toBeVisible();
  fireEvent.change(count, { target: { value: '4' } });
  expect(screen.getByText(/Estimated roster sizes: 6–6/)).toBeVisible();
  fireEvent.click(screen.getByRole('button', { name: 'Use 3 teams' }));
  expect(count).toHaveValue(3);
  fireEvent.click(screen.getByText('Roster limits for U10'));
  expect(screen.getByText(/7v7 based on age.*12 players/i)).toBeVisible();
  fireEvent.change(screen.getByLabelText('Target players per team'), { target: { value: '6' } });
  expect(screen.getByRole('button', { name: 'Use 4 teams' })).toBeVisible();
  expect(screen.getByRole('button', { name: 'Generate teams' })).toBeDisabled();
  expect(saveRoster).not.toHaveBeenCalled();
  expect(saveDivisionRosterLimits).not.toHaveBeenCalled();
});

it('shows size, limit and recorded balance differences without offering moves on a proposed roster', () => {
  const players = new Map(
    Array.from({ length: 5 }, (_, i) => [
      'p' + i,
      {
        id: 'p' + i,
        first_name: 'Player',
        last_name: String(i),
        rating: i === 0 ? 2 : 4,
        years_played: i === 0 ? 0 : 2,
      },
    ])
  );
  const { container } = render(
    <DesktopRosterBalance
      players={players}
      teams={[
        { id: 'one', name: 'One', playerIds: ['p0'] },
        { id: 'two', name: 'Two', playerIds: ['p1', 'p2', 'p3', 'p4'] },
      ]}
      limits={{ minRosterSize: 2, maxRosterSize: 3 }}
    />
  );
  const panel = within(screen.getByRole('region', { name: 'Roster balance' }));
  expect(panel.getByText('Team sizes range from 1 to 4 players.')).toBeVisible();
  expect(panel.getByText(/One has 1 player, below the minimum of 2/)).toBeVisible();
  expect(panel.getByText(/Two has 4 players, above the maximum of 3/)).toBeVisible();
  expect(panel.getByText(/Average rating ranges from 2.0 to 4.0/)).toBeVisible();
  expect(panel.getByText(/Average years played ranges from 0.0 to 2.0/)).toBeVisible();
  expect(panel.queryByRole('button', { name: /move/i })).toBeNull();
  expect(container.querySelector('[draggable="true"]')).toBeNull();
});

it('handles a one-player size difference and missing measurements', () => {
  const players = new Map([
    ['a', { id: 'a', first_name: 'One', rating: 4 }],
    ['b', { id: 'b', first_name: 'Two', rating: null }],
    ['c', { id: 'c', first_name: 'Three' }],
  ]);
  render(
    <DesktopRosterBalance
      players={players}
      teams={[
        { id: 'a', name: 'First', playerIds: ['a'] },
        { id: 'b', name: 'Second', playerIds: ['b', 'c'] },
      ]}
      limits={{ minRosterSize: 1, maxRosterSize: 2 }}
    />
  );
  expect(screen.getByText('Second')).toBeVisible();
  expect(
    screen.queryByText(/team sizes range|average rating ranges|average years played ranges/i)
  ).toBeNull();
  expect(screen.queryByText(/all placed/i)).toBeNull();
});

it.each([
  { savedSize: 10, late: 0, requested: 3, expected: '0–10', unplaced: 0 },
  { savedSize: 12, late: 16, requested: 2, expected: '14–14', unplaced: 12 },
])(
  'estimates the saved division with $requested teams while protecting existing players',
  async ({ savedSize, late, requested, expected, unplaced }) => {
    const division = {
      id: 'd',
      name: 'U10',
      rosterLimits: { minRosterSize: 10, targetTeamSize: 10, maxRosterSize: 14 },
    };
    const players = Array.from({ length: savedSize * 2 + late }, (_, i) => ({
      id: 'p' + i,
      first_name: 'Player',
      last_name: String(i),
      division_id: 'd',
      natural_age: 10,
      status: 'active',
    }));
    const teams = [0, 1].map((n) => ({
      id: 'team' + n,
      name: 'Reviewed ' + n,
      divisionId: 'd',
      locked: false,
      playerIds: players.slice(n * savedSize, (n + 1) * savedSize).map((p) => p.id),
    }));
    const saveRoster = vi.fn().mockResolvedValue({});
    render(
      <DesktopRosterEditor
        snapshot={{
          league: { id: 'l', seasonYear: 2026, revision: 1 },
          divisions: [division],
          players,
          teams,
          runs: [],
        }}
        divisionChoice="d"
        client={{ saveRoster }}
        onSaved={vi.fn()}
        onChooseTeam={vi.fn()}
        onChooseDivision={vi.fn()}
        selectedTeamId={null}
        onTeamSaved={vi.fn()}
        teamHeadingRef={undefined}
      />
    );
    fireEvent.change(screen.getByLabelText('Number of teams'), {
      target: { value: String(requested) },
    });
    expect(screen.getByText(new RegExp('Estimated roster sizes: ' + expected))).toBeVisible();
    expect(screen.queryByText(/Generation will make/)).toBeNull();
    if (unplaced)
      expect(screen.getAllByText(/12 players would remain unplaced/).length).toBeGreaterThan(0);
    fireEvent.click(screen.getByRole('button', { name: 'Generate teams' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Save roster' }));
    await waitFor(() => expect(saveRoster).toHaveBeenCalledOnce());
    const roster = saveRoster.mock.calls[0][2];
    const sizes = roster.teams.map((t) => t.playerIds.length);
    expect(roster.teams).toHaveLength(requested);
    expect(Math.min(...sizes) + '–' + Math.max(...sizes)).toBe(expected);
    expect(roster.unplaced.flatMap((group) => group.players)).toHaveLength(unplaced);
    for (const saved of teams)
      expect(roster.teams.find((t) => t.id === saved.id).playerIds).toEqual(
        expect.arrayContaining(saved.playerIds)
      );
  }
);

it('counts imported gender labels and leaves unknown values out of both totals', () => {
  const players = new Map(
    ['Male', 'Female', 'Unknown'].map((gender, i) => [
      String(i),
      { id: String(i), first_name: 'Sample', gender },
    ])
  );
  render(
    <DesktopRosterBalance
      teams={[{ id: 't', name: 'Reviewed', playerIds: [...players.keys()] }]}
      players={players}
      limits={{ minRosterSize: 1, maxRosterSize: 4 }}
    />
  );
  expect(screen.getByText('1B·1G')).toBeVisible();
});

it('previews the age guideline and saves an explicit format without enforcing its roster maximum', async () => {
  const saveDivisionRosterLimits = vi.fn().mockResolvedValue({});
  const division = {
    id: 'age-nine',
    name: 'Juniors',
    max_age: 10,
    rosterLimits: { minRosterSize: 5, targetTeamSize: 8, maxRosterSize: 14 },
  };
  render(
    <DesktopRosterEditor
      snapshot={{
        league: { id: 'league', revision: 3 },
        players: Array.from({ length: 13 }, (_, index) => ({
          id: 'p' + index,
          first_name: 'Player',
          last_name: String(index),
          natural_age: 9,
          division_id: division.id,
          status: 'active',
        })),
        teams: [
          {
            id: 'returning',
            divisionId: division.id,
            name: 'Returning squad',
            playerIds: Array.from({ length: 13 }, (_, index) => 'p' + index),
          },
        ],
        divisions: [division],
        runs: [],
      }}
      divisionChoice={division.id}
      client={{ saveDivisionRosterLimits }}
      onSaved={vi.fn()}
      onChooseDivision={vi.fn()}
      selectedTeamId={null}
      onChooseTeam={vi.fn()}
      onTeamSaved={vi.fn()}
      teamHeadingRef={{ current: null }}
    />
  );
  expect(
    screen.getByText(/Returning squad has 13 players, above the 7v7 guideline of 12/)
  ).toBeVisible();
  fireEvent.click(screen.getByText('Roster limits for Juniors'));
  expect(screen.getByText(/7v7 based on age.*12 players/i)).toBeVisible();
  expect(screen.getByText(/maximum of 14 exceeds/i)).toBeVisible();
  fireEvent.change(screen.getByRole('combobox', { name: 'Play format' }), {
    target: { value: '9v9' },
  });
  expect(screen.getByText(/9v9.*16 players/i)).toBeVisible();
  expect(screen.queryByText(/maximum of 14 exceeds/i)).not.toBeInTheDocument();
  expect(saveDivisionRosterLimits).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { name: 'Save roster limits' }));
  await waitFor(() =>
    expect(saveDivisionRosterLimits).toHaveBeenCalledWith(
      'league',
      3,
      division.id,
      { ...division.rosterLimits, playFormat: '9v9' },
      expect.any(String),
      false,
      true
    )
  );
});

it.each([
  ['7v6', '7v6 · roster guideline of 12', true],
  ['0v0', '0v0 · use the division’s own roster limits', false],
  [null, '9v9 based on age · roster guideline of 16', false],
])(
  'uses the shared count and age for a practice-only division with format %s',
  (format, text, warn) => {
    render(
      <DesktopRosterLimits
        division={{
          id: 'junior',
          name: 'U12',
          practice_only: true,
          rosterLimits: {
            minRosterSize: 10,
            targetTeamSize: 12,
            maxRosterSize: 14,
            ...(format && { playFormat: format }),
          },
        }}
        league={{ id: 'league', revision: 1 }}
        teams={[
          {
            id: 'river',
            name: 'River',
            playerIds: Array.from({ length: 13 }, (_, i) => String(i)),
          },
        ]}
        client={{}}
        onSaved={vi.fn()}
        onPreview={vi.fn()}
      />
    );
    fireEvent.click(screen.getByText('Roster limits for U12'));
    expect(screen.getByText(text, { exact: false })).toBeVisible();
    if (warn) {
      expect(screen.getByText(/River has 13 players, above the 7v6 guideline of 12/)).toBeVisible();
      expect(screen.getByText(/maximum of 14 exceeds the 7v6 guideline of 12/)).toBeVisible();
    }
  }
);
