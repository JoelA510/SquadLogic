import { render, screen, fireEvent, within } from '@testing-library/react';
import { describe, it, expect, vi } from 'vitest';
import DesktopPermits from '../frontend/src/components/desktop/DesktopPermits.jsx';
import { createLocalPermitClient } from '../frontend/src/lib/localPermitClient.js';
const league = { id: crypto.randomUUID(), revision: 7 },
  venue = { id: crypto.randomUUID(), name: 'River park' };
const file = {
  name: 'permit.pdf',
  mime: 'application/pdf',
  byteLength: 24,
  sha256: '1'.repeat(64),
};
const permit = {
  id: crypto.randomUUID(),
  issuer: 'Parks office',
  validFrom: '2026-08-01',
  validTo: '2026-11-30',
  notes: null,
  file,
  locationIds: [venue.id],
  fieldIds: [],
};
const info = { revision: league.revision, permits: [permit] };
function view(client) {
  const saved = vi.fn();
  render(
    <DesktopPermits
      client={{ list: async () => info, ...client }}
      league={league}
      facilities={{ locations: [venue], fields: [] }}
      onSaved={saved}
    />
  );
  return saved;
}
describe('offline facility permits', () => {
  it('stages before replacing a document and retries the exact operation after an uncertain acknowledgement', async () => {
    const stage = {
      status: 'ready',
      previewId: crypto.randomUUID(),
      file: { ...file, name: 'new.pdf', sha256: '2'.repeat(64) },
      previousFile: file,
    };
    const client = {
      choose: vi.fn().mockResolvedValue(stage),
      confirm: vi
        .fn()
        .mockRejectedValueOnce(new Error('Save unconfirmed.'))
        .mockResolvedValue({ id: permit.id }),
    };
    const saved = view(client);
    fireEvent.click(await screen.findByRole('button', { name: 'Replace attachment' }));
    const dialog = within(await screen.findByRole('dialog'));
    expect(dialog.getByText(/Current attachment/)).toHaveTextContent('permit.pdf');
    expect(dialog.getByText(/Selected file/)).toHaveTextContent('new.pdf');
    expect(client.confirm).not.toHaveBeenCalled();
    fireEvent.click(dialog.getByRole('button', { name: 'Confirm attachment' }));
    expect(await dialog.findByRole('alert')).toHaveTextContent('Save unconfirmed');
    fireEvent.click(dialog.getByRole('button', { name: 'Confirm attachment' }));
    await vi.waitFor(() =>
      expect(saved).toHaveBeenCalledWith('Attachment saved for Parks office.')
    );
    expect(client.confirm.mock.calls[0]).toEqual(client.confirm.mock.calls[1]);
  });
  it('rejects an export that returned a digest for a different permit and an invalid PDF page result', async () => {
    const native = vi
      .fn()
      .mockResolvedValueOnce({
        status: 'saved',
        fileName: 'custom.pdf',
        sha256: '3'.repeat(64),
        byteLength: file.byteLength,
      })
      .mockResolvedValueOnce(new ArrayBuffer(28));
    const client = createLocalPermitClient('test-session', native);
    await expect(client.exportFile(league.id, permit)).rejects.toThrow('differs from the selected');
    await expect(client.previewPdf(league.id, permit, 0)).rejects.toThrow('could not be displayed');
    expect(native.mock.calls[1]).toEqual([
      'local_facility_permit_pdf_page',
      {
        session: 'test-session',
        leagueId: league.id,
        permitId: permit.id,
        sha256: file.sha256,
        pageIndex: 0,
      },
    ]);
  });
  it('requires at least one facility and keeps every chosen link in the saved request', async () => {
    const id = crypto.randomUUID();
    const invoke = vi.fn().mockResolvedValue({ id, revision: 8 });
    const client = createLocalPermitClient('profile', invoke);
    const { file: _ignored, ...metadata } = permit;
    await expect(
      client.save(
        league.id,
        7,
        { ...metadata, permitNumber: null, locationIds: [] },
        crypto.randomUUID()
      )
    ).rejects.toThrow('Choose at least one facility');
    expect(invoke).not.toHaveBeenCalled();
    await expect(
      client.save(league.id, 7, { ...metadata, id, permitNumber: null }, crypto.randomUUID())
    ).resolves.toEqual({ id, revision: 8 });
    expect(invoke.mock.calls[0][1].request.permit.locationIds).toEqual([venue.id]);
  });
});
