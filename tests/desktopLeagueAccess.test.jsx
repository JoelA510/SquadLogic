import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { it, expect, vi } from 'vitest';
import DesktopLeagueAccess from '../frontend/src/components/desktop/DesktopLeagueAccess.jsx';

it('reviews a named grant and reuses its operation after a lost acknowledgment', async () => {
  const [owner, target, leagueId] = Array.from({ length: 3 }, () => crypto.randomUUID());
  const league = { id: leagueId, name: 'River', revision: 2 };
  const client = {
    readLocalAccess: vi.fn().mockResolvedValue({
      leagueId,
      revision: 2,
      ownerId: owner,
      role: 'owner',
      profiles: [
        { id: owner, name: 'Sam', granted: true, enrolled: true },
        { id: target, name: 'Sam', granted: false, enrolled: true },
      ],
    }),
    previewLocalAccess: vi.fn().mockResolvedValue({
      leagueId,
      revision: 2,
      profileId: target,
      profileName: 'Sam',
      change: 'grant',
      previewToken: 'review',
    }),
    applyLocalAccess: vi
      .fn()
      .mockRejectedValueOnce(Error('Connection interrupted'))
      .mockResolvedValue({ revision: 3 }),
  };
  const saved = vi.fn();
  render(<DesktopLeagueAccess league={league} client={client} onSaved={saved} onClose={vi.fn()} />);
  fireEvent.change(await screen.findByLabelText('Local profile'), { target: { value: target } });
  fireEvent.click(screen.getByRole('button', { name: 'Review access grant' }));
  expect(await screen.findByText(/to open and edit/)).toHaveTextContent(target);
  fireEvent.click(screen.getByRole('button', { name: 'Back' }));
  expect(client.applyLocalAccess).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { name: 'Review access grant' }));
  fireEvent.click(await screen.findByRole('button', { name: 'Confirm grant' }));
  expect(await screen.findByRole('alert')).toHaveTextContent('interrupted');
  fireEvent.click(screen.getByRole('button', { name: 'Confirm grant' }));
  await waitFor(() => expect(saved).toHaveBeenCalledWith('Local league access granted.'));
  expect(client.applyLocalAccess.mock.calls[1]).toEqual(client.applyLocalAccess.mock.calls[0]);
  expect(client.applyLocalAccess).toHaveBeenCalledWith(
    league.id,
    2,
    target,
    'grant',
    'review',
    expect.any(String)
  );
});
it('identifies the owner to a member and reserves grant and revoke controls for the owner', async () => {
  const client = {
    readLocalAccess: vi.fn().mockResolvedValue({
      leagueId: 'l',
      revision: 4,
      ownerId: 'a',
      role: 'member',
      profiles: [
        { id: 'a', name: 'North', granted: true, enrolled: true },
        { id: 'b', name: 'East', granted: true, enrolled: true },
      ],
    }),
  };
  render(
    <DesktopLeagueAccess
      league={{ id: 'l', name: 'River', revision: 4 }}
      client={client}
      onClose={vi.fn()}
      onSaved={vi.fn()}
    />
  );
  expect(await screen.findByText('North · Owner')).toBeVisible();
  expect(screen.getByText('East · Can edit')).toBeVisible();
  expect(screen.queryByRole('combobox')).toBeNull();
});
