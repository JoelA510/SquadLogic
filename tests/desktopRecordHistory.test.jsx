import { describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import DesktopRecordHistory from '../frontend/src/components/desktop/DesktopRecordHistory.jsx';
import { createLocalHistoryClient } from '../frontend/src/lib/localHistoryClient.js';
const [leagueId, seasonId, entityId, versionId, previewId, team] = Array.from({ length: 6 }, () =>
  crypto.randomUUID()
);
const scope = { leagueId, seasonId, kind: 'playerAssignment', entityId };
const entry = {
  versionId,
  revision: 1,
  actor: 'Lake admin',
  at: '2026-09-15T09:12:00Z',
  source: 'Archive-reported activity',
  action: 'saveRoster',
  before: { teamId: null },
  after: { teamId: team },
};
const page = {
  revision: 5,
  entries: [entry],
  hasMore: false,
  labels: { [team]: 'West' },
  recordedVersionCount: 1,
  earliestRetainedAt: entry.at,
};
const review = {
  previewId,
  baseRevision: 5,
  blockedReason: null,
  labels: page.labels,
  changes: [
    {
      kind: 'team',
      id: team,
      label: 'West',
      before: { players: [entityId] },
      after: { players: [] },
    },
  ],
};
function setup(client, onSaved = vi.fn()) {
  render(
    <DesktopRecordHistory
      client={client}
      league={{ id: leagueId, seasonId, name: 'Lake league' }}
      entityId={entityId}
      kind="playerAssignment"
      name="Sample Player"
      onSaved={onSaved}
    />
  );
  fireEvent.click(screen.getByRole('button', { name: 'Version history for Sample Player' }));
  return onSaved;
}
describe('local record history', () => {
  it('labels a registration division change and keeps roster restore actions off that event', async () => {
    setup({
      list: vi.fn().mockResolvedValue({
        ...page,
        entries: [
          { ...entry, action: 'setPlayerDivision', before: null, after: { divisionId: team } },
        ],
      }),
    });
    fireEvent.click(await screen.findByText(/Lake admin · Division assigned/));
    expect(screen.getByText('West')).toBeVisible();
    expect(screen.getByText('Registration division assignment')).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Review before values' })).toBeNull();
  });
  it('identifies the archive actor and requires a separate confirmation before restoring an affected roster', async () => {
    const client = {
      list: vi.fn().mockResolvedValue(page),
      preview: vi.fn().mockResolvedValue(review),
      confirm: vi.fn().mockResolvedValue({ changed: 1, revision: 6 }),
    };
    const saved = setup(client);
    fireEvent.click(await screen.findByText(/Lake admin · Save Roster/i));
    expect(screen.getByText('West')).toBeVisible();
    expect(screen.getByText(/Archive-reported activity/)).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Review before values' }));
    const confirm = await screen.findByRole('button', { name: 'Confirm version restore' });
    expect(client.preview).toHaveBeenCalledWith(scope, versionId, 'before');
    expect(confirm).toBeDisabled();
    fireEvent.click(screen.getByRole('checkbox'));
    fireEvent.click(confirm);
    await waitFor(() => expect(saved).toHaveBeenCalledWith('Restored 1 record in revision 6.'));
    expect(client.confirm).toHaveBeenCalledWith(previewId, expect.any(String));
  });
  it('shows a protected record reason and returns to history without confirming', async () => {
    const client = {
      list: vi.fn().mockResolvedValue(page),
      preview: vi.fn().mockResolvedValue({
        ...review,
        previewId: null,
        blockedReason: 'Unlock West before moving players.',
      }),
      confirm: vi.fn(),
      cancel: vi.fn(),
    };
    setup(client);
    fireEvent.click(await screen.findByText(/Lake admin · Save Roster/i));
    fireEvent.click(screen.getByRole('button', { name: 'Review after values' }));
    expect(await screen.findByText('Unlock West before moving players.')).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Confirm version restore' })).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Back to history' }));
    await screen.findByText(/Lake admin · Save Roster/i);
    expect(client.confirm).not.toHaveBeenCalled();
  });
  it('rejects an incomplete history page, a malformed subject, and a receipt for a different operation', async () => {
    const send = vi
      .fn()
      .mockResolvedValueOnce({ ...page, hasMore: true })
      .mockResolvedValueOnce({ versionId: crypto.randomUUID(), changed: 1, revision: 6 });
    const client = createLocalHistoryClient('profile session', send);
    await expect(client.list(scope)).rejects.toThrow(/incomplete page/);
    await expect(client.list({ ...scope, entityId: 'invalid' })).rejects.toThrow();
    await expect(client.confirm(previewId, crypto.randomUUID())).rejects.toThrow(
      /different operation/
    );
    expect(send).toHaveBeenCalledTimes(2);
  });
});
