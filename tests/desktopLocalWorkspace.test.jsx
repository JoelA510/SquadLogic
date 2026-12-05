import { fireEvent, render, screen, within } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { MemoryRouter } from 'react-router-dom';
import DesktopLeaguePicker from '../frontend/src/components/desktop/DesktopLeaguePicker.jsx';
import DesktopLeagueSeason from '../frontend/src/components/desktop/DesktopLeagueSeason.jsx';

const league = {
  id: 'd7a9c2ea-af81-44b4-be8c-b3a50f38a882',
  name: 'River League',
  seasonName: 'Fall',
  seasonYear: 2026,
  revision: 4,
};
const profile = { id: '600beae6-234d-45bd-a288-2e96c80719de', name: 'Robin' };
const division = { id: 'e692acbe-aa8d-4143-8b1f-b7859d87fa20', name: 'U10' };
const lake = {
  id: '3ba2fd53-cbb2-452c-999c-af845ac9bc92',
  name: 'Lake',
  divisionId: division.id,
  locked: false,
  playerIds: ['1'],
};
const brook = {
  id: '4cecf103-ff73-4e07-8937-afc4f72e9ae5',
  name: 'Brook',
  divisionId: division.id,
  locked: false,
  playerIds: ['2'],
};
const snapshot = {
  league,
  divisions: [division],
  players: [
    { id: '1', first_name: 'River', last_name: 'One', division_id: division.id },
    { id: '2', first_name: 'Sky', last_name: 'Two', division_id: division.id },
  ],
  teams: [lake, brook],
  runs: [],
};

function season(client) {
  return render(
    <MemoryRouter initialEntries={['/teams']}>
      <DesktopLeagueSeason
        leagueId={league.id}
        profile={profile}
        client={client}
        facilityClient={{}}
      />
    </MemoryRouter>
  );
}

describe('local league workspace', () => {
  it('distinguishes identically named local leagues even when their short identifiers collide', async () => {
    const duplicate = { ...league, id: '01234567-0123-4567-8123-00000f38a882' };
    const distinct = {
      ...league,
      name: 'Valley League',
      id: '01234567-0123-4567-8123-000000000001',
    };
    const client = { listLeagues: vi.fn().mockResolvedValue([league, duplicate, distinct]) };
    const onOpen = vi.fn();
    render(<DesktopLeaguePicker client={client} onOpen={onOpen} />);
    fireEvent.click(await screen.findByRole('button', { name: `River League · ${duplicate.id}` }));
    fireEvent.click(screen.getByRole('button', { name: `River League · ${league.id}` }));
    expect(onOpen.mock.calls).toEqual([[duplicate.id], [league.id]]);
    expect(screen.getByRole('button', { name: 'Valley League' })).toBeVisible();
  });

  it('saves a pending registration for the selected player and shows the current team seat', async () => {
    const setPlayerStatus = vi.fn().mockResolvedValue({ revision: 5 });
    const opened = { ...snapshot, league: { ...league, seasonId: 'fall' } };
    const client = {
      readLeague: vi.fn().mockResolvedValue(opened),
      forSeason: () => ({ setPlayerStatus }),
    };
    render(
      <MemoryRouter initialEntries={['/teams']}>
        <DesktopLeagueSeason
          facilityClient={{}}
          leagueId={league.id}
          profile={profile}
          client={client}
        />
      </MemoryRouter>
    );
    fireEvent.change(await screen.findByLabelText('Player'), { target: { value: '2' } });
    expect(screen.getByText(/current seat on Brook/)).toBeVisible();
    fireEvent.change(screen.getByLabelText('Registration status'), {
      target: { value: 'pending' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Save registration status' }));
    expect(await screen.findByText('Registration status saved for Sky Two.')).toBeVisible();
    expect(setPlayerStatus).toHaveBeenCalledWith(
      league.id,
      'fall',
      4,
      { playerId: '2', status: 'pending' },
      expect.any(String)
    );
  });
  it('distinguishes legacy same-name leagues and a copy alias by their accessible buttons', async () => {
    const duplicate = { ...league, id: crypto.randomUUID() },
      copy = { ...league, id: crypto.randomUUID(), displayName: 'River League (copy)' };
    const onOpen = vi.fn();
    render(
      <DesktopLeaguePicker
        client={{ listLeagues: async () => [league, duplicate, copy] }}
        onOpen={onOpen}
      />
    );
    fireEvent.click(
      await screen.findByRole('button', { name: league.name + ' · ' + duplicate.id.slice(-6) })
    );
    fireEvent.click(screen.getByRole('button', { name: 'River League (copy)' }));
    expect(onOpen.mock.calls).toEqual([[duplicate.id], [copy.id]]);
  });
  it('requires an explicit unlock and keeps the exact team selected through a rename retry', async () => {
    const locked = { ...brook, locked: true };
    const named = { ...brook, name: 'Waterfall' };
    const client = {
      readLeague: vi
        .fn()
        .mockResolvedValueOnce({ ...snapshot, teams: [lake, locked] })
        .mockResolvedValueOnce({ ...snapshot, league: { ...league, revision: 5 } })
        .mockResolvedValue({
          ...snapshot,
          league: { ...league, revision: 6 },
          teams: [lake, named],
        }),
      setTeamRosterLocked: vi.fn().mockResolvedValue({ id: brook.id, revision: 5 }),
      renameTeam: vi
        .fn()
        .mockRejectedValueOnce(new Error('Rename unconfirmed.'))
        .mockResolvedValue({ id: brook.id, revision: 6 }),
    };
    season(client);
    fireEvent.click(await screen.findByRole('button', { name: 'Brook' }));
    expect(screen.getByRole('button', { name: 'Rename team' })).toBeDisabled();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock roster' }));
    expect(screen.getByRole('button', { name: 'Cancel' })).toHaveFocus();
    expect(client.setTeamRosterLocked).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Confirm unlock' }));
    await screen.findByText('Brook unlocked.');
    expect(await screen.findByRole('heading', { name: 'Brook' })).toHaveFocus();
    fireEvent.click(await screen.findByRole('button', { name: 'Rename team' }));
    expect(screen.getByLabelText('New team name')).toHaveFocus();
    fireEvent.change(screen.getByLabelText('New team name'), { target: { value: 'Waterfall' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save team name' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('Rename unconfirmed');
    fireEvent.click(screen.getByRole('button', { name: 'Save team name' }));
    const reopened = await screen.findByRole('region', { name: 'Waterfall' });
    expect(within(reopened).getByText('Sky Two')).toHaveAttribute('data-player-id', '2');
    expect(client.renameTeam.mock.calls[0]).toEqual(client.renameTeam.mock.calls[1]);
    expect(client.renameTeam.mock.calls[0][3]).toEqual({ teamId: brook.id, name: 'Waterfall' });
  });
  it('edits the selected division and keeps it selected after its saved limits reload', async () => {
    const limits = { minRosterSize: 10, targetTeamSize: 12, maxRosterSize: 14 };
    const other = { id: 'u12', name: 'U12', rosterLimits: limits };
    const opened = { ...snapshot, divisions: [{ ...division, rosterLimits: limits }, other] };
    const changed = {
      ...opened,
      league: { ...league, revision: 5 },
      divisions: [
        opened.divisions[0],
        { ...other, rosterLimits: { ...limits, maxRosterSize: 12 } },
      ],
    };
    const client = {
      readLeague: vi.fn().mockResolvedValueOnce(opened).mockResolvedValue(changed),
      saveDivisionRosterLimits: vi.fn().mockResolvedValue({ revision: 5 }),
    };
    season(client);
    fireEvent.change(await screen.findByLabelText('Division'), { target: { value: 'u12' } });
    fireEvent.click(screen.getByText('Roster limits for U12'));
    fireEvent.change(screen.getByLabelText('Maximum players per team'), { target: { value: '8' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save roster limits' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('between the minimum and maximum');
    expect(client.saveDivisionRosterLimits).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText('Maximum players per team'), {
      target: { value: '12' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Save roster limits' }));
    expect(await screen.findByText('Roster limits saved for U12.')).toBeVisible();
    expect(await screen.findByLabelText('Division')).toHaveValue('u12');
    expect(screen.getByLabelText('Maximum players per team')).toHaveValue(12);
    expect(client.saveDivisionRosterLimits).toHaveBeenCalledWith(
      league.id,
      4,
      'u12',
      { ...limits, maxRosterSize: 12 },
      expect.any(String)
    );
  });
  it('retries a league creation with the same operation identifier and opens the returned league', async () => {
    const client = {
      listLeagues: vi.fn().mockResolvedValue([]),
      createLeague: vi
        .fn()
        .mockRejectedValueOnce(new Error('No response from the league store.'))
        .mockResolvedValue(league),
    };
    const open = vi.fn();
    render(<DesktopLeaguePicker client={client} onOpen={open} />);
    fireEvent.click(await screen.findByRole('button', { name: 'Create league' }));
    fireEvent.change(screen.getByLabelText('League name'), { target: { value: league.name } });
    fireEvent.change(screen.getByLabelText('Season name'), { target: { value: 'Fall' } });
    fireEvent.change(screen.getByLabelText('Season year'), { target: { value: '2026' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save league' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('No response');
    expect(open).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Save league' }));
    await vi.waitFor(() => expect(open).toHaveBeenCalledWith(league.id));
    const [first, retry] = client.createLeague.mock.calls;
    expect(first[0].operationId).toMatch(/^[a-f0-9-]{36}$/i);
    expect(retry).toEqual(first);
  });

  it('opens the selected saved team with exactly its persisted player identifiers', async () => {
    const client = { readLeague: vi.fn().mockResolvedValue(snapshot) };
    season(client);
    const button = await screen.findByRole('button', { name: 'Brook' });
    expect(button).toHaveAttribute('data-team-id', brook.id);
    fireEvent.click(button);
    const team = screen.getByRole('region', { name: 'Brook' });
    expect(within(team).getByText('Sky Two')).toHaveAttribute('data-player-id', '2');
    expect(within(team).queryByText('River One')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Lake' }));
    expect(screen.queryByRole('region', { name: 'Brook' })).toBeNull();
    expect(
      within(screen.getByRole('region', { name: 'Lake' })).getByText('River One')
    ).toHaveAttribute('data-player-id', '1');
  });

  it('refuses a different league returned by a failed read and retries the originally selected league', async () => {
    const client = {
      readLeague: vi
        .fn()
        .mockResolvedValueOnce({
          ...snapshot,
          league: { ...league, id: 'different-league', name: 'Unselected' },
        })
        .mockResolvedValue(snapshot),
    };
    season(client);
    expect(await screen.findByRole('alert')).toHaveTextContent('did not match');
    expect(screen.queryByText('Unselected')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(await screen.findByText('River League')).toHaveAttribute('data-league-id', league.id);
    expect(screen.getByRole('heading', { level: 1, name: 'Teams' })).toBeVisible();
    expect(client.readLeague.mock.calls).toEqual([[league.id], [league.id]]);
  });

  it('names the previous editor, shows the changed value and requires a second decision before overwriting', async () => {
    const review = {
      created: 0,
      updated: 1,
      unchanged: 0,
      previewToken: 'checked-preview',
      changes: [
        {
          playerId: '1',
          name: 'River One',
          previousActor: profile.id,
          previousAt: '2026-10-01T10:00:00Z',
          fields: [{ field: 'grade', before: '3', after: '4' }],
        },
      ],
    };
    const client = {
      readLeague: vi.fn().mockResolvedValue(snapshot),
      previewRegistrations: vi.fn().mockResolvedValue(review),
      applyRegistrations: vi
        .fn()
        .mockRejectedValueOnce(new Error('Acknowledgment lost.'))
        .mockResolvedValue({ created: 0, updated: 1, revision: 5 }),
    };
    season(client);
    const text =
      'first_name,last_name,date_of_birth,division_name,grade\nRiver,One,2016-01-01,U10,4';
    const file = { name: 'synthetic.csv', size: text.length, text: async () => text };
    fireEvent.click(await screen.findByRole('link', { name: 'Import player registrations' }));
    fireEvent.change(await screen.findByLabelText('Registration file'), {
      target: { files: [file] },
    });
    const apply = await screen.findByRole('button', { name: 'Import players' });
    expect(screen.getByText(/Previous edit by Robin/)).toBeVisible();
    expect(screen.getByText('grade: 3 → 4')).toBeVisible();
    expect(client.applyRegistrations).not.toHaveBeenCalled();
    fireEvent.click(apply);
    expect(await screen.findByRole('alert')).toHaveTextContent('River League, Fall');
    expect(client.applyRegistrations).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Cancel import' }));
    expect(screen.queryByRole('button', { name: 'Confirm player changes' })).toBeNull();
    expect(client.applyRegistrations).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText('Registration file'), { target: { files: [file] } });
    fireEvent.click(await screen.findByRole('button', { name: 'Import players' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm player changes' }));
    expect(await screen.findByText('Acknowledgment lost.')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Confirm player changes' }));
    expect(await screen.findByText('Registrations saved. Added 0 and updated 1.')).toBeVisible();
    const [first, retry] = client.applyRegistrations.mock.calls;
    expect(first).toEqual([
      league.id,
      4,
      expect.any(Array),
      expect.any(String),
      'checked-preview',
      'synthetic.csv',
    ]);
    expect(retry).toEqual(first);
    expect(first[2][0]).not.toHaveProperty('date_of_birth');
  });
});
