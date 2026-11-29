import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { describe, it, expect, vi } from 'vitest';
import LeagueRestoreReview from '../frontend/src/components/scheduling/LeagueRestoreReview.jsx';
const organizationId = crypto.randomUUID(),
  recordId = crypto.randomUUID();
const row = { kind: 'score', recordId, relatedId: null, revision: '8', actorName: 'Robin' };
const data = {
  kind: 'score',
  recordId,
  relatedId: null,
  sourceRevision: '8',
  baseRevision: '13',
  before: { score_home: 2 },
  proposed: { score_home: 0 },
  changed: true,
  blockedReason: null,
};
function show(rpc) {
  const restored = vi.fn();
  render(
    <LeagueRestoreReview
      row={row}
      side="before"
      organizationId={organizationId}
      client={{ rpc }}
      onClose={vi.fn()}
      onRestored={restored}
    />
  );
  return restored;
}
describe('reviewed organization restore', () => {
  it('shows the displaced current score and submits the identical reviewed operation on lost acknowledgement', async () => {
    let calls = 0;
    const rpc = vi.fn(async (name, args) => {
      if (name.startsWith('preview')) return { data };
      if (++calls === 1) throw Error('Connection closed.');
      return {
        data: { sourceRevision: '8', revision: '14', recordId, operationId: args.p_operation_id },
      };
    });
    const restored = show(rpc);
    expect(await screen.findByText('score home · 2 → 0')).toBeVisible();
    expect(screen.getByRole('button', { name: 'Confirm restore' })).toBeDisabled();
    fireEvent.click(screen.getByRole('checkbox'));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm restore' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('Connection closed');
    fireEvent.click(screen.getByRole('button', { name: 'Confirm restore' }));
    await waitFor(() => expect(restored).toHaveBeenCalledOnce());
    expect(rpc.mock.calls[2]).toEqual(rpc.mock.calls[1]);
  });
  it('requires a new review after another administrator changed the record', async () => {
    const rpc = vi
      .fn()
      .mockResolvedValueOnce({ data })
      .mockResolvedValueOnce({ error: { code: '40001', message: 'Another edit was saved.' } })
      .mockResolvedValueOnce({ data: { ...data, baseRevision: '15', before: { score_home: 3 } } });
    show(rpc);
    await screen.findByRole('checkbox');
    fireEvent.click(screen.getByRole('checkbox'));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm restore' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('Another edit');
    expect(screen.queryByRole('button', { name: 'Confirm restore' })).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Refresh restore preview' }));
    expect(await screen.findByText('score home · 3 → 0')).toBeVisible();
    expect(screen.getByRole('checkbox')).not.toBeChecked();
  });
});
