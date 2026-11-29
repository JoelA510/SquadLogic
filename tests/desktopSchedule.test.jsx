import { describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, within, waitFor } from '@testing-library/react';
import DesktopSchedule from '../frontend/src/components/desktop/DesktopSchedule.jsx';
import DesktopFixtureDetails from '../frontend/src/components/desktop/DesktopFixtureDetails.jsx';

const [leagueId, seasonId, divisionId, home, away, park, fieldId, slotId, gameId, runId] =
  Array.from({ length: 10 }, () => crypto.randomUUID());
const league = {
  id: leagueId,
  seasonId,
  revision: 3,
  seasonName: 'Autumn',
  seasonYear: 2026,
  timeZone: 'America/Los_Angeles',
  startDate: '2026-09-01',
  endDate: '2026-11-01',
};
const snapshot = {
  league,
  teams: [
    { id: home, name: 'West', divisionId },
    { id: away, name: 'East', divisionId },
  ],
  divisions: [{ id: divisionId, name: 'U10', practices_per_week: 1, practice_only: false }],
};
const slot = {
  id: slotId,
  field_id: fieldId,
  slot_date: '2026-09-12',
  start_time: '10:00',
  end_time: '11:00',
  start: '2026-09-12T17:00:00Z',
  end: '2026-09-12T18:00:00Z',
  week_index: 1,
  capacity: 1,
};
const facilities = {
  leagueId,
  seasonId,
  revision: 3,
  locations: [{ id: park, name: 'Park', lighting_available: true }],
  fields: [{ id: fieldId, location_id: park, name: 'North', active: true, priority_rating: 1 }],
  gameSlots: [slot],
  practiceSlots: [],
  closures: [],
  fieldSubunits: [],
};
const game = {
  id: gameId,
  divisionId,
  homeTeamId: home,
  awayTeamId: away,
  slotId,
  weekIndex: 1,
  start: slot.start,
  end: slot.end,
  published: false,
  scored: false,
};
const empty = {
  leagueId,
  seasonId,
  revision: 3,
  games: [],
  practices: [],
  runs: [],
  unplaced: { games: [], practices: [] },
  byes: [],
  staged: { games: null, practices: null },
};
const teamName = (id) => (id === home ? 'West' : 'East');

describe('disconnected season scheduling', () => {
  it('saves a date-only change on an existing unlocked practice', async () => {
    const record = {
      id: gameId,
      divisionId,
      teamId: home,
      slotId,
      firstDate: '2026-09-01',
      lastDate: '2026-10-31',
      locked: false,
    };
    const client = { editPractice: vi.fn().mockResolvedValue({ revision: 4 }) };
    render(
      <DesktopFixtureDetails
        kind="practices"
        record={record}
        facilities={{ ...facilities, practiceSlots: [slot] }}
        league={league}
        teamName={teamName}
        client={client}
        onSaved={vi.fn()}
        onClose={vi.fn()}
      />
    );
    const save = screen.getByRole('button', { name: 'Save fixture change' });
    expect(save).toBeDisabled();
    fireEvent.change(screen.getByLabelText('Last practice date'), {
      target: { value: '2026-10-20' },
    });
    fireEvent.click(save);
    await waitFor(() =>
      expect(client.editPractice).toHaveBeenCalledWith(
        leagueId,
        seasonId,
        3,
        {
          practiceId: gameId,
          slotId,
          locked: false,
          firstDate: '2026-09-01',
          lastDate: '2026-10-20',
        },
        expect.any(String)
      )
    );
  });
  it('generates using the real teams and slots, stages the review, and applies that exact run only after reopening and confirming', async () => {
    const saved = vi.fn();
    const facilityClient = { readFacilities: vi.fn().mockResolvedValue(facilities) };
    const client = {
      readSchedule: vi.fn().mockResolvedValue(empty),
      stageSchedule: vi.fn().mockResolvedValue({ revision: 4, runId }),
      applySchedule: vi.fn().mockResolvedValue({ revision: 5, runId }),
    };
    const draw = (value) =>
      render(
        <DesktopSchedule
          kind="games"
          snapshot={value}
          facilityClient={facilityClient}
          client={client}
          onSaved={saved}
        />
      );
    const view = draw(snapshot);
    fireEvent.click(await screen.findByRole('button', { name: 'Generate preview' }));
    expect(
      await screen.findByRole('heading', { name: 'Generated preview · 1 placed' })
    ).toBeVisible();
    expect(client.stageSchedule).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Save preview' }));
    await waitFor(() => expect(saved).toHaveBeenCalledWith('Schedule preview saved.'));
    const submitted = client.stageSchedule.mock.calls[0][3];
    expect(
      new Set([submitted.assignments[0].homeTeamId, submitted.assignments[0].awayTeamId])
    ).toEqual(new Set([home, away]));
    expect(submitted.assignments[0].slotId).toBe(slotId);
    view.unmount();
    facilityClient.readFacilities.mockResolvedValue({ ...facilities, revision: 4 });
    client.readSchedule.mockResolvedValue({
      ...empty,
      revision: 4,
      staged: { games: { id: runId, stageRevision: 4, review: submitted }, practices: null },
    });
    draw({ ...snapshot, league: { ...league, revision: 4 } });
    fireEvent.click(await screen.findByRole('button', { name: 'Apply saved preview' }));
    expect(client.applySchedule).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Keep current schedule' }));
    fireEvent.click(screen.getByRole('button', { name: 'Apply saved preview' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm schedule' }));
    await waitFor(() =>
      expect(client.applySchedule).toHaveBeenCalledWith(
        leagueId,
        seasonId,
        4,
        runId,
        expect.any(String)
      )
    );
  });
  it('blocks a stale saved preview and directs the administrator to regenerate', async () => {
    const stale = {
      ...empty,
      staged: {
        games: {
          id: runId,
          stageRevision: 2,
          review: { kind: 'games', assignments: [game], unplaced: [], byes: [], findings: [] },
        },
        practices: null,
      },
    };
    render(
      <DesktopSchedule
        kind="games"
        snapshot={snapshot}
        facilityClient={{ readFacilities: async () => facilities }}
        client={{ readSchedule: async () => stale }}
        onSaved={vi.fn()}
      />
    );
    expect(await screen.findByText(/league changed after this preview/i)).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Apply saved preview' })).toBeNull();
  });
  it('shows an official zero, protects the fixture and clears score only after confirmation', async () => {
    const client = { recordScore: vi.fn().mockResolvedValue({ id: gameId, revision: 4 }) };
    render(
      <DesktopFixtureDetails
        kind="games"
        record={{ ...game, published: true, scored: true, score: { homeScore: 0, awayScore: 2 } }}
        facilities={facilities}
        league={league}
        teamName={teamName}
        client={client}
        onSaved={vi.fn()}
        onClose={vi.fn()}
      />
    );
    const modal = screen.getByRole('dialog');
    expect(within(modal).getByLabelText('West score')).toHaveValue(0);
    expect(within(modal).getByLabelText('Scheduled slot')).toBeDisabled();
    fireEvent.click(within(modal).getByRole('button', { name: 'Clear score' }));
    fireEvent.click(within(modal).getByRole('button', { name: 'Keep score' }));
    expect(client.recordScore).not.toHaveBeenCalled();
    fireEvent.click(within(modal).getByRole('button', { name: 'Clear score' }));
    fireEvent.click(within(modal).getByRole('button', { name: 'Confirm clear score' }));
    await waitFor(() =>
      expect(client.recordScore).toHaveBeenCalledWith(
        leagueId,
        seasonId,
        3,
        { gameId, homeScore: null, awayScore: null },
        expect.any(String)
      )
    );
  });
  it('promotes the saved time-TBD occurrence with its existing identity', async () => {
    const record = {
      id: gameId,
      divisionId,
      homeTeamId: home,
      awayTeamId: away,
      weekIndex: 1,
      reason: 'no-slot-available',
    };
    const client = {
      editGame: vi.fn().mockResolvedValue({ id: gameId, revision: 4 }),
      readSchedule: vi
        .fn()
        .mockResolvedValue({ ...empty, unplaced: { games: [record], practices: [] } }),
    };
    render(
      <DesktopSchedule
        kind="games"
        snapshot={snapshot}
        facilityClient={{ readFacilities: async () => facilities }}
        client={client}
        onSaved={vi.fn()}
      />
    );
    fireEvent.click(await screen.findByRole('button', { name: 'Assign a slot' }));
    fireEvent.change(screen.getByLabelText('Scheduled slot'), { target: { value: slotId } });
    fireEvent.click(screen.getByRole('button', { name: 'Save fixture change' }));
    await waitFor(() =>
      expect(client.editGame).toHaveBeenCalledWith(
        leagueId,
        seasonId,
        3,
        { gameId, slotId },
        expect.any(String)
      )
    );
  });
});
