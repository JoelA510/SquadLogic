import { useState } from 'react';
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import DesktopRosterEditor from '../frontend/src/components/desktop/DesktopRosterEditor.jsx';

const division = {
  id: 'd',
  name: 'U10',
  min_age: 9,
  max_age: 10,
  rosterLimits: { minRosterSize: 1, targetTeamSize: 2, maxRosterSize: 2 },
};
const player = (id, age, divisionId = 'd') => ({
  id,
  first_name: 'Synthetic',
  last_name: id,
  natural_age: age,
  division_id: divisionId,
  status: 'active',
});
function open(
  players,
  { teams = [], divisions = [division], revisionAfterSave = 4, assign = false } = {}
) {
  let fresh = {
    league: { id: 'league', seasonId: 'season', seasonYear: 2026, revision: 3 },
    teams,
    divisions,
    players,
    runs: [],
  };
  function updateDivision(values) {
    fresh = {
      ...fresh,
      league: { ...fresh.league, revision: revisionAfterSave },
      divisions: fresh.divisions.map((d) => (d.id === division.id ? { ...d, ...values } : d)),
    };
    return { revision: 4 };
  }
  const saveRoster = vi.fn().mockResolvedValue({});
  const saveDivisionRosterLimits = vi.fn(async (_l, _r, _d, limits) =>
    updateDivision({ rosterLimits: limits })
  );
  const saveDivisionAgeBand = vi.fn(async (_l, _s, _r, _d, band) =>
    updateDivision({ min_age: band.minAge, max_age: band.maxAge })
  );
  const setPlayerDivision = vi.fn(async (_l, _s, _r, id, divisionId) => {
    fresh = {
      ...fresh,
      league: { ...fresh.league, revision: revisionAfterSave },
      players: fresh.players.map((row) =>
        row.id === id ? { ...row, division_id: divisionId } : row
      ),
    };
    return { id, divisionId, revision: 4 };
  });
  const setPlayerAgeException = vi.fn(async (_l, _s, _r, id, divisionId, enabled) => {
    fresh = {
      ...fresh,
      league: { ...fresh.league, revision: fresh.league.revision + 1 },
      players: fresh.players.map((p) =>
        p.id === id ? { ...p, ageExceptionDivisionId: enabled ? divisionId : undefined } : p
      ),
    };
    return { id, divisionId, enabled, revision: fresh.league.revision };
  });
  function Season() {
    const [snapshot, setSnapshot] = useState(fresh);
    return (
      <DesktopRosterEditor
        snapshot={snapshot}
        client={{
          saveRoster,
          setPlayerAgeException,
          saveDivisionRosterLimits,
          ...(assign ? { setPlayerDivision } : {}),
        }}
        facilityClient={{ saveDivisionAgeBand }}
        divisionChoice="d"
        onChooseDivision={vi.fn()}
        onChooseTeam={vi.fn()}
        selectedTeamId={null}
        onTeamSaved={vi.fn()}
        teamHeadingRef={undefined}
        onSaved={vi.fn()}
        onPlacementSaved={async () => {
          setSnapshot(fresh);
          return fresh;
        }}
      />
    );
  }
  render(<Season />);
  return {
    saveRoster,
    setPlayerAgeException,
    saveDivisionAgeBand,
    saveDivisionRosterLimits,
    setPlayerDivision,
  };
}
const button = (name) => screen.getByRole('button', { name });
async function generateOne() {
  fireEvent.change(screen.getByLabelText('Number of teams'), { target: { value: '1' } });
  fireEvent.click(button('Generate teams'));
  await screen.findByRole('heading', { name: 'Review roster' });
}

it('lists every registration without a division, including when no divisions exist', () => {
  open([player('First', 8, null), player('Second', 9, null)], { divisions: [] });
  const list = within(screen.getByRole('region', { name: 'Players without a division' }));
  expect(list.getByText('Synthetic First')).toBeVisible();
  expect(list.getByText('Synthetic Second')).toBeVisible();
});

it('previews every affected player and widens the saved band only after confirmation', async () => {
  const { saveRoster, saveDivisionAgeBand } = open([
    player('Early', 7),
    player('Middle', 8),
    player('Ready', 10),
    player('Outside', 6),
  ]);
  await generateOne();
  const control = button('Widen U10 to include age 7 (2 players)');
  fireEvent.click(control);
  const review = within(
    screen.getByRole('region', { name: 'Review placement change for Synthetic Early' })
  );
  expect(review.getAllByRole('listitem').map((item) => item.textContent)).toEqual([
    'Synthetic Early · No eligible division → U10',
    'Synthetic Middle · No eligible division → U10',
  ]);
  fireEvent.click(review.getByRole('button', { name: 'Cancel change' }));
  expect(saveDivisionAgeBand).not.toHaveBeenCalled();
  fireEvent.click(control);
  fireEvent.click(button('Save setting and regenerate'));
  await screen.findByRole('button', { name: 'Widen U10 to include age 6 (1 player)' });
  expect(saveDivisionAgeBand).toHaveBeenCalledWith(
    'league',
    'season',
    3,
    'd',
    { minAge: 7, maxAge: 10, genderPolicy: null, birthdateStart: null, birthdateEnd: null },
    expect.any(String)
  );
  expect(screen.queryByRole('button', { name: /include age 7/ })).toBeNull();
  expect(saveRoster).not.toHaveBeenCalled();
});

it('names a player whose placement changes from play-up to in-band on the same team', async () => {
  open([player('Early', 7), { ...player('Held', 8), play_up_requested: true }], {
    teams: [{ id: 'kept', name: 'Reviewed', divisionId: 'd', locked: true, playerIds: ['Held'] }],
  });
  await generateOne();
  fireEvent.click(button('Widen U10 to include age 7 (2 players)'));
  const review = within(
    screen.getByRole('region', { name: 'Review placement change for Synthetic Early' })
  );
  expect(review.getByText('Synthetic Held · U10 (play up → in band)')).toBeVisible();
});

const capacityPlayers = () => [player('One', 10), player('Two', 10), player('Late', 10)];
const savedTeams = () => [
  { id: 'saved', name: 'U10 Team 01', divisionId: 'd', locked: false, playerIds: ['One', 'Two'] },
];

it('adds a team to the preview and keeps the reviewed roster intact', async () => {
  const { saveRoster, saveDivisionRosterLimits } = open(capacityPlayers(), { teams: savedTeams() });
  await generateOne();
  fireEvent.click(button('Add a team'));
  fireEvent.click(button('Preview added team'));
  await screen.findByText('U10 Team 02');
  expect(screen.getByLabelText('Number of teams')).toHaveValue(2);
  expect(saveRoster).not.toHaveBeenCalled();
  expect(saveDivisionRosterLimits).not.toHaveBeenCalled();
  fireEvent.click(button('Save roster'));
  const { teams } = saveRoster.mock.calls[0][2];
  expect(teams.find((item) => item.id === 'saved').playerIds).toEqual(['One', 'Two']);
  expect(teams.find((item) => item.id !== 'saved').playerIds).toEqual(['Late']);
});

it.each([4, 5])(
  'raises the saved maximum and checks the current revision (%i) before showing a new draft',
  async (revisionAfterSave) => {
    const { saveRoster, saveDivisionRosterLimits } = open(capacityPlayers(), {
      teams: savedTeams(),
      revisionAfterSave,
    });
    await generateOne();
    fireEvent.click(button('Raise the maximum to 3'));
    expect(saveDivisionRosterLimits).not.toHaveBeenCalled();
    fireEvent.click(button('Save setting and regenerate'));
    if (revisionAfterSave === 5) {
      expect(await screen.findByRole('alert')).toHaveTextContent('season changed again');
      expect(screen.queryByRole('button', { name: 'Save roster' })).toBeNull();
    } else {
      await waitFor(() =>
        expect(screen.queryByRole('button', { name: /Raise the maximum/ })).toBeNull()
      );
      fireEvent.click(button('Save roster'));
      const [leagueId, revision, draft] = saveRoster.mock.calls[0];
      expect([leagueId, revision]).toEqual(['league', 4]);
      expect(draft.teams).toHaveLength(1);
      expect(draft.teams[0].id).toBe('saved');
      expect(draft.teams[0].playerIds).toEqual(expect.arrayContaining(['One', 'Two', 'Late']));
    }
    expect(saveDivisionRosterLimits).toHaveBeenCalledWith(
      'league',
      3,
      'd',
      { minRosterSize: 1, targetTeamSize: 2, maxRosterSize: 3 },
      expect.any(String)
    );
    expect(saveRoster).toHaveBeenCalledTimes(revisionAfterSave === 5 ? 0 : 1);
  }
);

it('adds capacity to the generated team count when buddy pairs overflow an adjusted proposal', async () => {
  const players = Array.from({ length: 12 }, (_, i) => ({
    ...player(String(i), 10),
    mutual_buddy_code: 'pair-' + Math.floor(i / 2),
  }));
  open(players, {
    divisions: [
      { ...division, rosterLimits: { minRosterSize: 1, targetTeamSize: 3, maxRosterSize: 3 } },
    ],
  });
  await generateOne();
  const unplaced = () =>
    within(screen.getByRole('region', { name: 'Not placed' })).getAllByRole('listitem');
  expect(unplaced()).toHaveLength(4);
  fireEvent.click(within(unplaced()[0]).getByRole('button', { name: 'Add a team' }));
  expect(screen.getByText('Preview 5 teams for U10. The current proposal has 4.')).toBeVisible();
  fireEvent.click(button('Preview added team'));
  await waitFor(() => expect(unplaced()).toHaveLength(2));
  expect(screen.getByLabelText('Number of teams')).toHaveValue(5);
});

it('retains the raised maximum when another limit is edited before saving the roster', async () => {
  const { saveDivisionRosterLimits } = open(capacityPlayers(), { teams: savedTeams() });
  await generateOne();
  fireEvent.click(button('Raise the maximum to 3'));
  fireEvent.click(button('Save setting and regenerate'));
  await waitFor(() =>
    expect(screen.queryByRole('button', { name: 'Raise the maximum to 3' })).toBeNull()
  );
  fireEvent.click(screen.getByText('Roster limits for U10', { exact: true }));
  expect(screen.getByLabelText('Maximum players per team')).toHaveValue(3);
  fireEvent.change(screen.getByLabelText('Target players per team'), { target: { value: '1' } });
  fireEvent.click(button('Save roster limits'));
  expect(saveDivisionRosterLimits).toHaveBeenLastCalledWith(
    'league',
    4,
    'd',
    { minRosterSize: 1, targetTeamSize: 1, maxRosterSize: 3 },
    expect.any(String)
  );
});

it('keeps the current preview and explains when the minimum prevents an extra team', async () => {
  const players = Array.from({ length: 12 }, (_, i) => ({
    ...player(String(i), 10),
    mutual_buddy_code: 'group-' + Math.floor(i / 2),
  }));
  const { saveRoster } = open(players, {
    divisions: [
      { ...division, rosterLimits: { minRosterSize: 3, targetTeamSize: 3, maxRosterSize: 3 } },
    ],
  });
  await generateOne();
  const list = screen.getByRole('region', { name: 'Not placed' });
  fireEvent.click(within(list).getAllByRole('button', { name: 'Add a team' })[0]);
  fireEvent.click(button('Preview added team'));
  expect(await screen.findByRole('alert')).toHaveTextContent(
    'The roster limits keep this proposal at 4 teams.'
  );
  expect(within(list).getAllByRole('listitem')).toHaveLength(4);
  expect(saveRoster).not.toHaveBeenCalled();
});

it('assigns only the selected unkeyed namesake and offers an unsaved team proposal', async () => {
  const named = (id) => ({ ...player(id, 10, null), last_name: 'Same' });
  const { setPlayerDivision, saveRoster } = open([named('first'), named('second')], {
    assign: true,
  });
  const row = () => within(screen.getByText('Local player ID second').closest('li'));
  fireEvent.click(row().getByRole('button', { name: 'Assign a division' }));
  fireEvent.change(row().getByRole('combobox'), { target: { value: 'd' } });
  fireEvent.click(row().getByRole('button', { name: 'Cancel' }));
  expect(setPlayerDivision).not.toHaveBeenCalled();
  fireEvent.click(row().getByRole('button', { name: 'Assign a division' }));
  expect(row().getByRole('button', { name: 'Save division assignment' })).toBeDisabled();
  fireEvent.change(row().getByRole('combobox'), { target: { value: 'd' } });
  fireEvent.click(row().getByRole('button', { name: 'Save division assignment' }));
  expect(await screen.findByRole('heading', { name: 'Review roster' })).toBeVisible();
  expect(setPlayerDivision).toHaveBeenCalledWith(
    'league',
    'season',
    3,
    'second',
    'd',
    expect.any(String)
  );
  expect(screen.getByText('Local player ID first')).toBeVisible();
  expect(screen.queryByText('Local player ID second')).toBeNull();
  expect(saveRoster).not.toHaveBeenCalled();
});

it('keeps a later edit visible and withholds the outdated team proposal', async () => {
  const { saveRoster } = open([player('Unassigned', 10, null)], {
    assign: true,
    revisionAfterSave: 5,
  });
  fireEvent.click(button('Assign a division'));
  fireEvent.change(screen.getByLabelText('Division for Synthetic Unassigned'), {
    target: { value: 'd' },
  });
  fireEvent.click(button('Save division assignment'));
  expect(await screen.findByRole('alert')).toHaveTextContent('The season changed again');
  expect(screen.queryByRole('heading', { name: 'Review roster' })).toBeNull();
  expect(saveRoster).not.toHaveBeenCalled();
});

it('keeps an unsaved roster-limit edit when assigning a registration in the same division', async () => {
  const { saveRoster, setPlayerDivision } = open([player('Unassigned', 10, null)], {
    assign: true,
  });
  fireEvent.click(screen.getByText('Roster limits for U10', { exact: true }));
  fireEvent.change(screen.getByLabelText('Maximum players per team'), { target: { value: '3' } });
  expect(button('Generate teams')).toBeDisabled();
  fireEvent.click(button('Assign a division'));
  fireEvent.change(screen.getByLabelText('Division for Synthetic Unassigned'), {
    target: { value: 'd' },
  });
  fireEvent.click(button('Save division assignment'));
  await waitFor(() =>
    expect(screen.queryByRole('region', { name: 'Players without a division' })).toBeNull()
  );
  expect(setPlayerDivision).toHaveBeenCalledOnce();
  expect(screen.getByLabelText('Maximum players per team')).toHaveValue(3);
  expect(button('Generate teams')).toBeDisabled();
  expect(screen.queryByRole('heading', { name: 'Review roster' })).toBeNull();
  expect(screen.queryByRole('button', { name: 'Save roster' })).toBeNull();
  expect(saveRoster).not.toHaveBeenCalled();
});

it('includes just the reviewed player and leaves the other out-of-band registration unchanged', async () => {
  const { setPlayerAgeException, saveDivisionAgeBand, saveRoster } = open([
    player('Early', 7),
    player('Middle', 7),
    player('On-time', 9),
  ]);
  fireEvent.click(button('Generate teams'));
  await screen.findAllByRole('button', { name: 'Include in U10' });
  fireEvent.click(screen.getAllByRole('button', { name: 'Include in U10' })[0]);
  const review = screen.getByRole('region', { name: /Review placement change for Synthetic/ });
  const who = review.getAttribute('aria-label').endsWith('Early') ? 'Early' : 'Middle';
  fireEvent.click(within(review).getByRole('button', { name: 'Save setting and regenerate' }));
  await screen.findByRole('button', { name: 'Remove exception for Synthetic ' + who });
  expect(setPlayerAgeException).toHaveBeenCalledWith(
    'league',
    'season',
    3,
    who,
    'd',
    true,
    expect.any(String)
  );
  expect(screen.getAllByRole('button', { name: 'Include in U10' })).toHaveLength(1);
  expect(saveDivisionAgeBand).not.toHaveBeenCalled();
  expect(saveRoster).not.toHaveBeenCalled();
});

it('can grant the registered division when another division already holds the player’s age', async () => {
  const { setPlayerAgeException, saveRoster } = open([player('Early', 7), player('Regular', 10)], {
    divisions: [division, { ...division, id: 'young', name: 'U8', min_age: 7, max_age: 8 }],
  });
  await generateOne();
  fireEvent.click(button('Include in U10'));
  fireEvent.click(button('Save setting and regenerate'));
  await screen.findByRole('button', { name: 'Remove exception for Synthetic Early' });
  expect(setPlayerAgeException).toHaveBeenCalledWith(
    'league',
    'season',
    3,
    'Early',
    'd',
    true,
    expect.any(String)
  );
  expect(screen.getByText(/plays in U10 under a season age exception/i)).toBeVisible();
  expect(saveRoster).not.toHaveBeenCalled();
});
