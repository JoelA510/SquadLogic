import { fireEvent, render, screen } from '@testing-library/react';
import { describe, it, expect, vi } from 'vitest';
import LeagueVersionHistory from '../frontend/src/components/scheduling/LeagueVersionHistory.jsx';
const record = crypto.randomUUID(),
  org = crypto.randomUUID();
const v = (revision, before, after) => ({
  revision,
  kind: 'score',
  recordId: record,
  relatedId: null,
  actorId: crypto.randomUUID(),
  actorName: 'Robin Admin',
  changedAt: '2026-10-20T14:00:00Z',
  before,
  after,
});
function show(rpc) {
  return render(
    <LeagueVersionHistory
      organizationId={org}
      subject="game"
      recordId={record}
      label="game history"
      client={{ rpc }}
    />
  );
}
describe('league record versions', () => {
  it('opens directly on the selected practice and reads the names recorded at the change', async () => {
    const rpc = vi.fn().mockResolvedValue({
      data: {
        versions: [
          {
            ...v('3', { field_id: crypto.randomUUID() }, { field_id: crypto.randomUUID() }),
            kind: 'practice',
            beforeLabels: { field_id: 'Meadow' },
            afterLabels: { field_id: 'River' },
          },
        ],
        nextBeforeRevision: null,
      },
    });
    render(
      <LeagueVersionHistory
        organizationId={org}
        subject="practice"
        recordId={record}
        label="practice versions"
        initiallyOpen
        client={{ rpc }}
      />
    );
    expect(await screen.findByText('field · Meadow → River')).toBeVisible();
    expect(rpc.mock.calls[0][1]).toMatchObject({ p_record_id: record, p_subject: 'practice' });
  });
  it('loads on request and preserves zero scores, multiplicity and signed actor across pages', async () => {
    const rpc = vi
      .fn()
      .mockResolvedValueOnce({
        data: {
          versions: [v('9007199254740994', { score_home: 0 }, { score_home: 1 })],
          nextBeforeRevision: '9007199254740994',
        },
      })
      .mockResolvedValueOnce({
        data: {
          versions: [v('9007199254740993', null, { score_home: 0 })],
          nextBeforeRevision: null,
        },
      });
    show(rpc);
    expect(rpc).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'View game history' }));
    expect(await screen.findByText('score home · 0 → 1')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Show earlier versions' }));
    expect(await screen.findByText('score home · Empty → 0')).toBeVisible();
    expect(screen.getAllByText(/Robin Admin/)).toHaveLength(2);
    expect(rpc.mock.calls[1][1].p_before_revision).toBe('9007199254740994');
  });
  it('shows missing deployment state and rejects a repeated cursor with a retry at the same record', async () => {
    const rpc = vi
      .fn()
      .mockResolvedValueOnce({ data: null, error: { code: 'PGRST202' } })
      .mockResolvedValueOnce({
        data: { versions: [v('2', {}, { score_home: 0 })], nextBeforeRevision: '2' },
      })
      .mockResolvedValueOnce({
        data: { versions: [v('2', {}, { score_home: 0 })], nextBeforeRevision: null },
      })
      .mockResolvedValueOnce({ data: { versions: [], nextBeforeRevision: null } });
    show(rpc);
    fireEvent.click(screen.getByRole('button', { name: 'View game history' }));
    expect(await screen.findByText(/awaiting the record history/)).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Hide game history' }));
    fireEvent.click(screen.getByRole('button', { name: 'View game history' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Show earlier versions' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('did not follow');
    fireEvent.click(screen.getByRole('button', { name: 'Retry history' }));
    await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull());
    expect(rpc.mock.calls[3][1]).toEqual(rpc.mock.calls[2][1]);
  });
  it('clears the previous record on a route change before its pending read can complete', async () => {
    const pending = Promise.withResolvers();
    const rpc = vi.fn().mockReturnValue(pending.promise);
    const page = show(rpc);
    fireEvent.click(screen.getByRole('button', { name: 'View game history' }));
    page.rerender(
      <LeagueVersionHistory
        organizationId={org}
        subject="practice"
        recordId={crypto.randomUUID()}
        label="practice history"
        client={{ rpc }}
      />
    );
    pending.resolve({
      data: { versions: [v('3', null, { score_home: 9 })], nextBeforeRevision: null },
    });
    expect(screen.getByRole('button', { name: 'View practice history' })).toBeVisible();
    expect(screen.queryByText(/Robin Admin/)).toBeNull();
  });
});
