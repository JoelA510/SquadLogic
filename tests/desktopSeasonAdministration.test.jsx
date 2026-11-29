import { fireEvent, render, screen, within } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import DesktopLeagueSeason from '../frontend/src/components/desktop/DesktopLeagueSeason.jsx';
import DesktopFacilities from '../frontend/src/components/desktop/DesktopFacilities.jsx';
import DesktopSeasonSettings from '../frontend/src/components/desktop/DesktopSeasonSettings.jsx';

const league = {
  id: 'league',
  name: 'River League',
  seasonId: 'fall',
  seasonName: 'Fall',
  seasonYear: 2026,
  revision: 4,
};
const facilities = {
  leagueId: 'league',
  seasonId: 'fall',
  revision: 4,
  locations: [
    {
      id: 'park',
      kind: 'location',
      name: 'Park',
      latitude: null,
      longitude: null,
      lighting_available: null,
    },
  ],
  fields: [{ id: 'north', kind: 'field', location_id: 'park', name: 'North', active: true }],
  fieldSubunits: [],
  practiceSlots: [],
  gameSlots: [
    {
      id: 'slot',
      kind: 'gameSlot',
      field_id: 'north',
      field_subunit_id: null,
      division_id: null,
      slot_date: '2026-09-01',
      week_index: 1,
      start_time: '08:00',
      end_time: '09:00',
      capacity: 1,
      start: '2026-09-01T15:00:00Z',
      end: '2026-09-01T16:00:00Z',
    },
  ],
  closures: [
    {
      id: 'closure',
      kind: 'blackout',
      scope: 'field',
      scopeId: 'north',
      blackoutFrom: '2026-09-02',
      blackoutUntil: '2026-09-03',
      allDay: true,
      reason: 'maintenance',
    },
  ],
};
const seasons = {
  leagueId: 'league',
  activeSeasonId: 'fall',
  seasons: [
    { id: 'fall', name: 'Fall', seasonYear: 2026 },
    { id: 'spring', name: 'Spring', seasonYear: 2027 },
  ],
  revision: 4,
};

describe('local season administration', () => {
  it('opens availability from the saved league and saves the edited civil time after a recoverable failure', async () => {
    const snapshot = { league, players: [], teams: [], runs: [], divisions: [] };
    const client = {
      readLeague: vi.fn().mockResolvedValue(snapshot),
      forSeason: vi.fn().mockReturnValue({}),
    };
    const facilitiesClient = {
      readFacilities: vi.fn().mockResolvedValue(facilities),
      saveFacility: vi
        .fn()
        .mockRejectedValueOnce(new Error('Storage temporarily unavailable.'))
        .mockResolvedValue({ revision: 5, id: 'slot' }),
    };
    render(
      <DesktopLeagueSeason
        client={client}
        facilityClient={facilitiesClient}
        leagueId={league.id}
        profile={{ name: 'Robin' }}
        onClose={vi.fn()}
      />
    );
    fireEvent.click(await screen.findByRole('button', { name: 'Fields and availability' }));
    expect(await screen.findByText('Lighting unknown')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: /Edit game slot North/ }));
    const dlg = screen.getByRole('dialog');
    fireEvent.change(within(dlg).getByLabelText('Start time'), { target: { value: '08:15' } });
    fireEvent.click(within(dlg).getByRole('button', { name: 'Save game slot' }));
    expect(await within(dlg).findByRole('alert')).toHaveTextContent(
      'Storage temporarily unavailable.'
    );
    fireEvent.click(within(dlg).getByRole('button', { name: 'Save game slot' }));
    expect(await screen.findByText('Game slot saved.')).toBeVisible();
    expect(facilitiesClient.saveFacility.mock.calls[0]).toEqual(
      facilitiesClient.saveFacility.mock.calls[1]
    );
    const [leagueId, seasonId, revision, record] = facilitiesClient.saveFacility.mock.calls[0];
    expect([leagueId, seasonId, revision]).toEqual(['league', 'fall', 4]);
    expect(record).toMatchObject({
      id: 'slot',
      start_time: '08:15',
      end_time: '09:00',
      slot_date: '2026-09-01',
    });
    expect(record).not.toHaveProperty('start');
    expect(record).not.toHaveProperty('end');
    expect(client.forSeason).toHaveBeenCalledWith('fall');
    expect(await screen.findByRole('heading', { name: 'Dated game slots' })).toBeVisible();
  });
  it('requires confirmation to remove exactly the selected blackout', async () => {
    const client = {
      readFacilities: vi.fn().mockResolvedValue(facilities),
      removeBlackout: vi.fn().mockResolvedValue({ id: 'closure', revision: 5 }),
    };
    const saved = vi.fn();
    render(<DesktopFacilities client={client} league={league} divisions={[]} onSaved={saved} />);
    const remove = await screen.findByRole('button', { name: /Remove blackout North/ });
    fireEvent.click(remove);
    fireEvent.click(screen.getByRole('button', { name: 'Keep blackout' }));
    expect(client.removeBlackout).not.toHaveBeenCalled();
    fireEvent.click(remove);
    fireEvent.click(screen.getByRole('button', { name: 'Confirm removal' }));
    await screen.findByRole('button', { name: 'Confirm removal' });
    expect(client.removeBlackout).toHaveBeenCalledWith(
      'league',
      'fall',
      4,
      'closure',
      expect.any(String)
    );
  });
  it('rejects a changed revision before showing another season’s availability', async () => {
    const client = { readFacilities: vi.fn().mockResolvedValue({ ...facilities, revision: 5 }) };
    const saved = vi.fn();
    render(<DesktopFacilities client={client} league={league} divisions={[]} onSaved={saved} />);
    expect(await screen.findByRole('alert')).toHaveTextContent('league changed');
    expect(screen.queryByText('North')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Reload league' }));
    expect(saved).toHaveBeenCalledOnce();
  });
  it('creates a named season without opening it and switches only on explicit selection', async () => {
    const client = {
      listSeasons: vi.fn().mockResolvedValue(seasons),
      createSeason: vi.fn().mockResolvedValue({ seasonId: 'new', revision: 5 }),
      setActiveSeason: vi.fn().mockResolvedValue({ seasonId: 'spring', revision: 5 }),
    };
    const saved = vi.fn();
    render(
      <DesktopSeasonSettings league={league} divisions={[]} client={client} onSaved={saved} />
    );
    expect(await screen.findByLabelText('Season to open')).toHaveValue('fall');
    fireEvent.change(screen.getByLabelText('New season name'), { target: { value: 'Summer' } });
    fireEvent.change(screen.getByLabelText('New season year'), { target: { value: '2027' } });
    fireEvent.click(screen.getByRole('button', { name: 'Create season' }));
    expect(client.createSeason).toHaveBeenCalledWith(
      'league',
      4,
      { seasonName: 'Summer', seasonYear: 2027 },
      expect.any(String)
    );
    expect(client.setActiveSeason).not.toHaveBeenCalled();
    await screen.findByRole('button', { name: 'Open selected season' });
    fireEvent.change(screen.getByLabelText('Season to open'), { target: { value: 'spring' } });
    fireEvent.click(screen.getByRole('button', { name: 'Open selected season' }));
    expect(client.setActiveSeason).toHaveBeenCalledWith('league', 'spring', 4, expect.any(String));
  });
});
