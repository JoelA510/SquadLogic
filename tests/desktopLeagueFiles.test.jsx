import { describe, it, expect, vi } from 'vitest';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import DesktopLeagueFiles from '../frontend/src/components/desktop/DesktopLeagueFiles.jsx';
import { createLocalArchiveClient } from '../frontend/src/lib/localArchiveClient.js';

const profile = { id: crypto.randomUUID(), name: 'Robin' };
const league = { id: crypto.randomUUID(), name: 'River League', revision: 3 };
const rowId = crypto.randomUUID();
const preview = {
  status: 'ready',
  previewId: crypto.randomUUID(),
  fileName: 'river.squadlogic',
  sha256: 'ab'.repeat(32),
  attribution: 'archiveReported',
  baseRevision: 3,
  source: {
    leagueName: 'River League',
    revision: 2,
    exportedAt: '2026-09-04T12:00:00Z',
    applicationVersion: '1.2.0',
  },
  counts: { league: 1, player: 1 },
  changes: [
    {
      id: rowId,
      label: 'River Test',
      kind: 'player',
      action: 'update',
      conflict: true,
      fields: [{ field: 'preferred_name', before: 'Sky', incoming: 'River', conflict: true }],
      actor: 'Guest',
      at: null,
      previousActor: profile.id,
      previousAt: '2026-09-01T12:00:00Z',
    },
  ],
  conflicts: [rowId],
};
const success = {
  leagueId: league.id,
  seasonId: crypto.randomUUID(),
  revision: 4,
  applied: 1,
  kept: 0,
};
async function start(button) {
  fireEvent.click(screen.getByRole('button', { name: button }));
  fireEvent.change(screen.getByLabelText('Archive passphrase'), {
    target: { value: 'temporary synthetic passphrase' },
  });
  fireEvent.click(screen.getByRole('button', { name: 'Choose file to preview' }));
}
describe('portable league files', () => {
  it('shows what another editor saved and requires a separate deliberate overwrite, retrying a lost response with the same operation', async () => {
    const archive = vi
      .fn()
      .mockResolvedValueOnce(preview)
      .mockRejectedValueOnce(new Error('Acknowledgment interrupted.'))
      .mockResolvedValueOnce(success);
    const imported = vi.fn();
    render(
      <DesktopLeagueFiles
        archive={archive}
        league={league}
        profile={profile}
        onImported={imported}
      />
    );
    await start('Merge a file into this league');
    expect(await screen.findByText('Update player · River Test (conflict)')).toBeVisible();
    fireEvent.click(screen.getByText('Update player · River Test (conflict)'));
    expect(screen.getByText(/Current editor · Robin/)).toBeVisible();
    expect(screen.getByText(/Current Sky → Incoming River/)).toBeVisible();
    const choice = screen.getByLabelText('Use incoming changes for player River Test');
    expect(choice).not.toBeChecked();
    fireEvent.click(choice);
    fireEvent.click(screen.getByRole('button', { name: 'Continue to confirmation' }));
    expect(archive).toHaveBeenCalledTimes(1);
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('Acknowledgment interrupted.');
    fireEvent.click(screen.getByRole('button', { name: 'Confirm reviewed overwrites' }));
    await waitFor(() =>
      expect(imported).toHaveBeenCalledWith(league.id, '1 change imported · 0 kept')
    );
    expect(archive.mock.calls[1][0]).toEqual(archive.mock.calls[2][0]);
    expect(archive.mock.calls[1][0]).toMatchObject({
      type: 'confirm',
      previewId: preview.previewId,
      overrides: [rowId],
    });
  });
  it('rejects a preview of a changed destination without applying the file', async () => {
    const archive = vi
      .fn()
      .mockResolvedValueOnce({ ...preview, baseRevision: 5 })
      .mockResolvedValueOnce({ status: 'canceled' });
    render(
      <DesktopLeagueFiles
        archive={archive}
        league={league}
        profile={profile}
        onImported={vi.fn()}
      />
    );
    await start('Merge a file into this league');
    expect(await screen.findByRole('alert')).toHaveTextContent('This league changed');
    expect(archive.mock.calls[1][0]).toEqual({ type: 'cancel', previewId: preview.previewId });
    expect(screen.queryByRole('button', { name: 'Confirm import' })).toBeNull();
  });
  it('imports an independently identified league from the initial picker and honors Windows file cancellation', async () => {
    const archive = vi
      .fn()
      .mockResolvedValueOnce({ status: 'canceled' })
      .mockResolvedValueOnce({ ...preview, baseRevision: null, changes: [], conflicts: [] })
      .mockResolvedValueOnce(success);
    const imported = vi.fn();
    render(
      <DesktopLeagueFiles archive={archive} league={null} profile={profile} onImported={imported} />
    );
    await start('Open league file as a copy');
    await waitFor(() =>
      expect(screen.getByRole('button', { name: 'Choose file to preview' })).toBeEnabled()
    );
    fireEvent.click(screen.getByRole('button', { name: 'Choose file to preview' }));
    fireEvent.change(await screen.findByLabelText(/Name for this local copy/), {
      target: { value: 'Practice sandbox' },
    });
    fireEvent.click(await screen.findByRole('button', { name: 'Create independent copy' }));
    await waitFor(() => expect(imported).toHaveBeenCalledOnce());
    expect(archive.mock.calls[1][0]).not.toHaveProperty('leagueId');
    expect(archive.mock.calls[2][0].overrides).toEqual([]);
    expect(archive.mock.calls[2][0].copyName).toBe('Practice sandbox');
  });
  it('verifies a matching export passphrase and shows the actual native file receipt', async () => {
    const archive = vi.fn().mockResolvedValue({
      status: 'saved',
      fileName: 'second.squadlogic',
      byteLength: 542,
      sha256: 'ab'.repeat(32),
    });
    render(
      <DesktopLeagueFiles
        archive={archive}
        league={league}
        profile={profile}
        onImported={vi.fn()}
      />
    );
    fireEvent.click(screen.getByRole('button', { name: 'Export league file' }));
    fireEvent.change(screen.getByLabelText('Archive passphrase'), {
      target: { value: 'temporary file passphrase' },
    });
    fireEvent.change(screen.getByLabelText('Confirm archive passphrase'), {
      target: { value: 'temporary many passphrases' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Choose where to save' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('must match');
    expect(archive).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText('Confirm archive passphrase'), {
      target: { value: 'temporary file passphrase' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Choose where to save' }));
    expect(await screen.findByRole('status')).toHaveTextContent(
      'Saved second.squadlogic · 542 bytes'
    );
    expect(screen.queryByLabelText('Archive passphrase')).toBeNull();
  });
  it('refuses a native preview whose listed conflicts disagree with the records', async () => {
    const native = vi.fn().mockResolvedValue({ ...preview, conflicts: [] });
    const archive = createLocalArchiveClient('session', native);
    await expect(
      archive({
        type: 'preview',
        mode: 'update',
        leagueId: league.id,
        passphrase: 'temporary archive passphrase',
      })
    ).rejects.toThrow(/verify the archive response/);
    expect(native).toHaveBeenCalledWith(
      'local_league_archive',
      expect.objectContaining({ session: 'session' })
    );
  });
});
