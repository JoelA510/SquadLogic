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
  it.each([
    ['Review changes to send', null],
    ['Resume transfer review', { stage: 'prepared', operationId: crypto.randomUUID() }],
  ])('discloses the destination before %s', async (name, pending) => {
    const client = {
      status: vi.fn().mockResolvedValue({ ...revision, pending }),
      previewPush: vi.fn(),
    };
    mount(client);
    const button = await screen.findByRole('button', { name });
    expect(button).toHaveAccessibleDescription(/sends proposed records to Shared Valley/i);
    expect(button).toHaveAccessibleDescription(/https:\/\/valley\.example/);
    expect(button).toHaveAccessibleDescription(/canceling cannot recall/i);
    expect(client.previewPush).not.toHaveBeenCalled();
  });

  it('identifies a previously sent review without suggesting another upload', async () => {
    const pending = { stage: 'review', operationId: crypto.randomUUID(), preview: intent };
    const client = { status: vi.fn().mockResolvedValue({ ...revision, pending }) };
    mount(client);
    const button = await screen.findByRole('button', { name: 'Resume transfer review' });
    expect(button).toHaveAccessibleDescription(/already sent to Shared Valley/i);
    expect(button).not.toHaveAccessibleDescription(/sends proposed records/i);
  });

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
    expect(client.confirmPush).toHaveBeenCalledWith(
      dest,
      leagueId,
      expect.any(String),
      [teamId],
      []
    );
  });
  it('names the earlier facility documents that stay on this PC and confirms them by digest', async () => {
    const riverside = crypto.randomUUID();
    const documents = [
      {
        permitLineage: riverside,
        issuer: 'City of Riverside',
        permitNumber: 'RIV-2026-14',
        sha256: 'a'.repeat(64),
        name: 'Permit.pdf',
        mime: 'application/pdf',
        byteLength: 2048,
      },
      {
        permitLineage: crypto.randomUUID(),
        issuer: 'Oak Park District',
        permitNumber: null,
        sha256: 'b'.repeat(64),
        name: 'Permit.pdf',
        mime: 'application/pdf',
        byteLength: 4096,
      },
      {
        permitLineage: riverside,
        issuer: 'City of Riverside',
        permitNumber: 'RIV-2026-14',
        sha256: 'c'.repeat(64),
        name: 'Riverside 2025.pdf',
        mime: 'application/pdf',
        byteLength: 1024,
      },
    ];
    const client = {
      status: vi.fn().mockResolvedValue(revision),
      previewPush: vi.fn().mockResolvedValue({ ...intent, offlineDocuments: documents }),
      confirmPush: vi
        .fn()
        .mockResolvedValue({ organizationId, revision: '13', applied: 1, kept: 0 }),
    };
    mount(client);
    fireEvent.click(await screen.findByRole('button', { name: 'Review changes to send' }));
    fireEvent.click(
      await screen.findByRole('checkbox', { name: 'Use incoming changes for team West' })
    );
    fireEvent.click(screen.getByRole('button', { name: 'Continue to confirmation' }));
    // Three documents, two permits, and the two files called Permit.pdf are
    // told apart by their issuer and a short digest.
    expect(screen.getByText(/3 earlier documents from 2 permits/)).toBeVisible();
    expect(
      screen.getByText('Permit.pdf · 2 KB · City of Riverside #RIV-2026-14 · aaaaaaaa')
    ).toBeVisible();
    expect(screen.getByText('Permit.pdf · 4 KB · Oak Park District · bbbbbbbb')).toBeVisible();
    // A name nothing else shares needs no digest.
    expect(
      screen.getByText('Riverside 2025.pdf · 1 KB · City of Riverside #RIV-2026-14')
    ).toBeVisible();
    // The upload waits until the administrator has reviewed that list.
    const confirm = screen.getByRole('button', { name: 'Confirm reviewed overwrites' });
    expect(confirm).toBeDisabled();
    fireEvent.click(confirm);
    expect(client.confirmPush).not.toHaveBeenCalled();
    fireEvent.click(
      screen.getByRole('checkbox', { name: 'I have reviewed the documents that stay on this PC' })
    );
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    await waitFor(() =>
      expect(client.confirmPush).toHaveBeenCalledWith(
        dest,
        leagueId,
        expect.any(String),
        [teamId],
        ['a'.repeat(64), 'b'.repeat(64), 'c'.repeat(64)]
      )
    );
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
    const resume = await screen.findByRole('button', { name: 'Resume confirmed transfer' });
    expect(screen.queryByText(/sends proposed records/i)).toBeNull();
    fireEvent.click(resume);
    await waitFor(() =>
      expect(client.confirmPush).toHaveBeenCalledWith(dest, leagueId, op, [teamId], [])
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

  it('closes a stale confirmation and reviews the current changes as a new operation', async () => {
    // The deployment refused the apply because the organization moved on. It wrote nothing, so
    // the administrator must be able to leave the dialog with every local edit intact.
    const stale = Error(
      'SYNC_STALE: The league changed. Read the latest version and review again.'
    );
    const second = { ...intent, previewId: crypto.randomUUID() };
    const client = {
      status: vi.fn().mockResolvedValue(revision),
      previewPush: vi.fn().mockResolvedValueOnce(intent).mockResolvedValueOnce(second),
      confirmPush: vi.fn().mockRejectedValue(stale),
      cancel: vi.fn().mockResolvedValue({ status: 'canceled' }),
    };
    mount(client);
    fireEvent.click(await screen.findByRole('button', { name: 'Review changes to send' }));
    fireEvent.click(
      await screen.findByRole('checkbox', { name: 'Use incoming changes for team West' })
    );
    fireEvent.click(screen.getByRole('button', { name: 'Continue to confirmation' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('SYNC_STALE');
    const first = client.previewPush.mock.calls[0][2];
    const refresh = screen.getByRole('button', { name: 'Review the current changes' });
    expect(refresh).toHaveAccessibleDescription(/sends proposed records to Shared Valley/i);
    fireEvent.click(refresh);
    await waitFor(() => expect(client.previewPush).toHaveBeenCalledTimes(2));
    // The refused operation is closed, naming its own ID and reviewed preview.
    expect(client.cancel).toHaveBeenCalledWith(dest, 'push', leagueId, first, previewId);
    expect(client.previewPush.mock.calls[1][2]).not.toBe(first);
    expect(client.previewPush.mock.calls[1][1]).toBe(leagueId);
    // A usable review is open again, with nothing preselected and no stale offer left.
    expect(
      await screen.findByRole('checkbox', { name: 'Use incoming changes for team West' })
    ).not.toBeChecked();
    expect(screen.queryByRole('button', { name: 'Review the current changes' })).toBeNull();
    expect(screen.getByRole('button', { name: 'Cancel sync' })).toBeEnabled();
  });

  it('refuses the refresh for an ambiguous confirmation and keeps the saved operation', async () => {
    // An interrupted reply is not a stale refusal: the confirmation may have been applied, so
    // the only safe move is resuming the same operation.
    const client = {
      status: vi.fn().mockResolvedValue(revision),
      previewPush: vi.fn().mockResolvedValue(intent),
      confirmPush: vi
        .fn()
        .mockRejectedValue(
          Error(
            'SYNC_UNCONFIRMED: The deployment did not confirm this operation. Check its saved status before trying again.'
          )
        ),
      cancel: vi.fn(),
    };
    mount(client);
    fireEvent.click(await screen.findByRole('button', { name: 'Review changes to send' }));
    fireEvent.click(
      await screen.findByRole('checkbox', { name: 'Use incoming changes for team West' })
    );
    fireEvent.click(screen.getByRole('button', { name: 'Continue to confirmation' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('SYNC_UNCONFIRMED');
    expect(screen.queryByRole('button', { name: 'Review the current changes' })).toBeNull();
    expect(client.cancel).not.toHaveBeenCalled();
    // The same operation stays available to confirm again.
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    await waitFor(() => expect(client.confirmPush).toHaveBeenCalledTimes(2));
    expect(client.confirmPush.mock.calls[1]).toEqual(client.confirmPush.mock.calls[0]);
  });

  it('names the organization editor the deployment recorded for each downloaded row', async () => {
    const [gameId, fieldId, venueId] = Array.from({ length: 3 }, () => crypto.randomUUID());
    const received = {
      organizationId,
      previewId,
      snapshotId: crypto.randomUUID(),
      familyId: crypto.randomUUID(),
      remoteRevision: '12',
      baseRevision: 4,
      sourceLeague: 'Shared Valley',
      changes: [
        {
          ...change,
          conflict: false,
          fields: [],
          actor: 'Dana Reyes',
          at: '2026-11-20T09:00:00Z',
          actorOrigin: 'server',
          previousActor: 'Local admin',
          previousAt: '2026-11-25T08:00:00Z',
        },
        {
          id: gameId,
          kind: 'game',
          label: 'Round 3 West v East',
          action: 'update',
          conflict: false,
          fields: [],
          // A second row the organization attributes to a different administrator. A later
          // unrelated change must not move one row's editor onto another.
          actor: 'Priya Shah',
          at: '2026-11-24T18:30:00Z',
          actorOrigin: 'server',
        },
        {
          id: fieldId,
          kind: 'facility',
          label: 'River Park',
          action: 'update',
          conflict: false,
          fields: [],
          // Only the sending copy recorded this one; the deployment has no version for it.
          actor: 'Visiting coordinator',
          at: '2026-01-02T00:00:00Z',
          actorOrigin: 'archive',
        },
        {
          id: venueId,
          kind: 'venue',
          label: 'Hill Field',
          action: 'update',
          conflict: false,
          fields: [],
        },
      ],
    };
    const wire = vi.fn().mockResolvedValue(received);
    const bridge = createDesktopSyncClient('local-session', wire);
    const client = { status: vi.fn().mockResolvedValue(revision), previewPull: bridge.previewPull };
    mount(client);
    fireEvent.click(
      await screen.findByRole('button', { name: 'Review changes from organization' })
    );
    // Both verified rows keep their own editor and time, labelled as the organization's record.
    expect(await screen.findByText(/Organization editor . Dana Reyes/)).toHaveTextContent(
      '2026-11-20T09:00:00Z'
    );
    expect(screen.getByText(/Organization editor . Priya Shah/)).toHaveTextContent(
      '2026-11-24T18:30:00Z'
    );
    // The local record's own editor is preserved beside it, not replaced.
    expect(screen.getByText(/Current editor . Local admin/)).toHaveTextContent(
      '2026-11-25T08:00:00Z'
    );
    // An unverified label is shown as the sending copy's, not as the organization's.
    expect(screen.getByText(/Source editor . Visiting coordinator/)).toHaveTextContent(
      'recorded by the sending copy'
    );
    expect(screen.queryByText(/Organization editor . Visiting coordinator/)).toBeNull();
    // Nothing recorded anywhere stays unrecorded rather than borrowing another row's editor.
    const unattributed = screen.getByText(/Update venue/).closest('details');
    expect(unattributed.textContent).not.toMatch(/Source editor|Organization editor/);
    expect(unattributed.textContent).toMatch(/Current editor . Unrecorded/);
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
