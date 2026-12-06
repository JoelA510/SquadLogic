import { fireEvent, render, screen, within } from '@testing-library/react';
import { MemoryRouter, useLocation } from 'react-router-dom';
import { describe, expect, it, vi } from 'vitest';
import DesktopHome from '../frontend/src/components/desktop/DesktopHome.jsx';

function CurrentRoute() {
  return <output aria-label="Current route">{useLocation().pathname}</output>;
}
function show(overrides = {}) {
  const props = {
    snapshot: {
      league: { id: 'league-a', seasonId: 'spring', revision: 7, seasonYear: 2027 },
      players: [
        { id: 'p1', status: 'active' },
        { id: 'p2', status: 'waitlist' },
      ],
      divisions: [],
      teams: [],
    },
    facilityClient: {
      readFacilities: vi
        .fn()
        .mockResolvedValue({ fields: [], practiceSlots: [{ id: 'p' }], gameSlots: [] }),
    },
    scheduleClient: {
      readSchedule: vi.fn().mockResolvedValue({ practices: [], games: [{ slotId: 'g' }] }),
    },
    terminalClient: {
      list: vi.fn().mockResolvedValue({
        receipts: [
          {
            id: 'r',
            operationKind: 'fieldAvailability',
            status: 'completed',
            createdAt: '2027-03-04T11:00:00Z',
          },
        ],
      }),
    },
    ...overrides,
  };
  render(
    <MemoryRouter>
      <DesktopHome {...props} />
      <CurrentRoute />
    </MemoryRouter>
  );
  return props;
}
describe('offline season home', () => {
  it('reads the selected league and season and links its remaining work to the right section', async () => {
    const p = show();
    await screen.findByText(/Field availability import · Completed/);
    expect(p.facilityClient.readFacilities).toHaveBeenCalledWith('league-a', 'spring');
    expect(p.scheduleClient.readSchedule).toHaveBeenCalledWith('league-a', 'spring');
    expect(p.terminalClient.list).toHaveBeenCalledWith('league-a', 'spring', 0);
    const totals = screen.getByRole('region', { name: 'Season totals' });
    expect(within(totals).getByRole('link', { name: 'Players 2' })).toHaveAttribute(
      'href',
      '/import'
    );
    expect(within(totals).getByRole('link', { name: 'Practice slots 1' })).toHaveAttribute(
      'href',
      '/fields'
    );
    expect(within(totals).getByRole('link', { name: 'Games scheduled 1' })).toHaveAttribute(
      'href',
      '/games'
    );
    expect(
      screen.getByRole('link', { name: '1 player needs a roster assignment' })
    ).toHaveAttribute('href', '/teams');
    fireEvent.click(
      within(screen.getByRole('region', { name: 'Season setup' })).getByRole('button', {
        name: 'Continue',
      })
    );
    expect(screen.getByLabelText('Current route')).toHaveTextContent('/teams');
  });
  it('distinguishes an unreadable schedule from zero games and retries through the local client', async () => {
    const readSchedule = vi
      .fn()
      .mockRejectedValueOnce(new Error('Unavailable'))
      .mockResolvedValue({ practices: [], games: [] });
    show({ scheduleClient: { readSchedule } });
    expect(await screen.findByRole('alert')).toHaveTextContent('schedule');
    expect(screen.getByRole('link', { name: 'Games scheduled Unavailable' })).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(await screen.findByRole('link', { name: 'Games scheduled 0' })).toBeVisible();
    expect(readSchedule).toHaveBeenCalledTimes(2);
  });
});
