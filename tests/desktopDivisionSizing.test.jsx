import { fireEvent, render, screen, within } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import { assessTeamCount } from '@squadlogic/core/rosterSizing.js';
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
