import { describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import DesktopLeagueSync from '../frontend/src/components/desktop/DesktopLeagueSync.jsx';
import DesktopSyncStatus from '../frontend/src/components/desktop/DesktopSyncStatus.jsx';
import { createDesktopSyncClient } from '../frontend/src/lib/desktopSyncClient.js';
const [connectionId, organizationId, leagueId, previewId, teamId] = Array.from({ length: 5 }, () =>
  crypto.randomUUID()
);
const dest = {
  connectionId,
  organizationId,
  organizationName: 'Shared Valley',
  apiOrigin: 'https://valley.example',
  role: 'Admin',
  connected: true,
};
const profile = { id: crypto.randomUUID(), name: 'Local admin' },
  league = { id: leagueId, name: 'Winter copy' };
const rows = { connections: [dest] };
const revision = {
  bound: true,
  organizationId,
  revision: '11',
  lastSyncedAt: '2026-11-01T00:00:00Z',
  pendingCount: 1,
  pending: null,
};
const change = {
  id: teamId,
  kind: 'team',
  label: 'West',
  action: 'update',
  conflict: true,
  fields: [{ field: 'name', before: 'West', incoming: 'South', conflict: true }],
  previousActor: 'Shared editor',
  previousAt: '2026-11-01T00:00:00Z',
};
const intent = {
  organizationId,
  baseRevision: '12',
  previewId,
  expiresAt: '2026-11-30T00:00:00Z',
  changes: [change],
};
function mount(client, onSaved = vi.fn()) {
  render(
    <DesktopLeagueSync
      client={client}
      connections={{ list: vi.fn().mockResolvedValue(rows) }}
      league={league}
      profile={profile}
      onClose={vi.fn()}
      onConnect={vi.fn()}
      onSaved={onSaved}
    />
  );
  return onSaved;
}
describe('organization sync review', () => {
  it('shows offline pending changes in the open league and reopens its exact organization', async () => {
    const offline = { ...dest, connected: false };
    const unrelated = {
      ...dest,
      connectionId: crypto.randomUUID(),
      organizationId: crypto.randomUUID(),
      organizationName: 'Other league',
    };
    const client = {
      status: vi
        .fn()
        .mockResolvedValueOnce({ ...revision, pending: { stage: 'confirming' } })
        .mockResolvedValueOnce({ bound: false, pending: null }),
    };
    const onSync = vi.fn();
    render(
      <DesktopSyncStatus
        league={league}
        connections={{ list: async () => ({ connections: [offline, unrelated] }) }}
        client={client}
        onSync={onSync}
      />
    );
    expect(await screen.findByText(/Working offline/)).toHaveTextContent(dest.apiOrigin);
    expect(screen.getByText(/Last confirmed sync/)).toHaveTextContent(
      '1 local change · Unfinished transfer'
    );
    expect(screen.queryByText(/Other league/)).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Review sync with Shared Valley' }));
    expect(onSync).toHaveBeenCalledWith(league, offline);
  });
  it('defaults to keeping other work and names the destination in the second confirmation', async () => {
    const client = {
      status: vi.fn().mockResolvedValue(revision),
      previewPush: vi.fn().mockResolvedValue(intent),
      confirmPush: vi
        .fn()
        .mockResolvedValue({ organizationId, revision: '13', applied: 1, kept: 0 }),
    };
    const saved = mount(client);
    fireEvent.click(await screen.findByRole('button', { name: 'Review changes to send' }));
    const choice = await screen.findByRole('checkbox', {
      name: 'Use incoming changes for team West',
    });
    expect(choice).not.toBeChecked();
    fireEvent.click(screen.getByText('Update team · West (conflict)'));
    expect(screen.getByText(/Current editor · Shared editor/)).toBeVisible();
    fireEvent.click(choice);
    fireEvent.click(screen.getByRole('button', { name: 'Continue to confirmation' }));
    expect(screen.getByRole('heading', { name: 'Confirm changes to Shared Valley' })).toBeVisible();
    expect(client.confirmPush).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    await waitFor(() =>
      expect(saved).toHaveBeenCalledWith(
        leagueId,
        expect.stringContaining('Organization sync confirmed')
      )
    );
    expect(client.confirmPush).toHaveBeenCalledWith(dest, leagueId, expect.any(String), [teamId]);
  });
  it('resumes the already confirmed outbox selection without substituting a fresh ID', async () => {
    const op = crypto.randomUUID();
    const client = {
      status: vi.fn().mockResolvedValue({
        ...revision,
        pending: { stage: 'confirming', operationId: op, overrides: [teamId], preview: intent },
      }),
      confirmPush: vi
        .fn()
        .mockResolvedValue({ organizationId, revision: '13', applied: 1, kept: 0 }),
    };
    mount(client);
    fireEvent.click(await screen.findByRole('button', { name: 'Resume confirmed transfer' }));
    await waitFor(() =>
      expect(client.confirmPush).toHaveBeenCalledWith(dest, leagueId, op, [teamId])
    );
  });
  it('retries a reviewed download in the same existing local league and operation', async () => {
    const opReceipt = { leagueId, seasonId: crypto.randomUUID(), revision: 3, applied: 0, kept: 1 };
    const wire = vi
      .fn()
      .mockRejectedValueOnce(new Error('The confirmation was interrupted.'))
      .mockResolvedValueOnce(opReceipt);
    const bridge = createDesktopSyncClient('local-session', wire);
    const client = {
      status: vi.fn().mockResolvedValue(revision),
      previewPull: vi
        .fn()
        .mockResolvedValue({ ...intent, sourceLeague: 'Cloud copy', remoteRevision: '12' }),
      confirmPull: bridge.confirmPull,
    };
    const saved = mount(client);
    fireEvent.click(
      await screen.findByRole('button', { name: 'Review changes from organization' })
    );
    fireEvent.click(
      await screen.findByRole('checkbox', { name: 'Use incoming changes for team West' })
    );
    fireEvent.click(screen.getByRole('button', { name: 'Continue to confirmation' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('The confirmation was interrupted.');
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    await waitFor(() =>
      expect(saved).toHaveBeenCalledWith(leagueId, expect.stringContaining('Available offline'))
    );
    const first = wire.mock.calls[0][1].request;
    expect(first).toMatchObject({
      type: 'confirmPull',
      leagueId,
      connectionId,
      previewId,
      overrides: [teamId],
    });
    expect(wire.mock.calls[1][1].request).toEqual(first);
    const copy = vi.fn().mockResolvedValue(opReceipt);
    await createDesktopSyncClient('local-session', copy).confirmPull(
      dest,
      previewId,
      crypto.randomUUID(),
      [],
      'Another copy'
    );
    expect(copy.mock.calls[0][1].request).not.toHaveProperty('leagueId');
  });

  it('rejects a preview naming a different destination and refuses duplicate change IDs', async () => {
    const send = vi
      .fn()
      .mockResolvedValueOnce({ ...intent, organizationId: crypto.randomUUID() })
      .mockResolvedValueOnce({ ...intent, changes: [change, change] });
    const client = createDesktopSyncClient('profile', send);
    await expect(client.previewPush(dest, leagueId, crypto.randomUUID())).rejects.toThrow(
      /another organization/
    );
    await expect(client.previewPush(dest, leagueId, crypto.randomUUID())).rejects.toThrow(
      /verify the sync/
    );
  });
});
