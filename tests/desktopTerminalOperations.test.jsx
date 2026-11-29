import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { describe, it, expect, vi } from 'vitest';
import DesktopTerminalOperations from '../frontend/src/components/desktop/DesktopTerminalOperations.jsx';
import { createLocalTerminalClient } from '../frontend/src/lib/localTerminalClient.js';

function setup() {
  const uuid = () => crypto.randomUUID();
  const league = {
    id: uuid(),
    seasonId: uuid(),
    revision: 4,
    name: 'League A',
    seasonName: 'Autumn',
  };
  const i = uuid(),
    c = uuid(),
    held = uuid();
  const source = {
    id: i,
    seasonId: league.seasonId,
    operationKind: 'coaches',
    source: 'local',
    recordedHere: true,
    status: 'completed',
    sourceLabel: 'two-coaches.csv',
    actor: uuid(),
    createdAt: null,
    completedAt: '2026-09-01T12:00:00Z',
    totalRows: 2,
    processedRows: 2,
    counts: { created: 2 },
    undo: { available: true, kind: 'coaches' },
  };
  const results = [
    { id: c, result: 'deleted', reason: null },
    { id: held, result: 'blocked', reason: 'assignedCoach' },
  ];
  const action = vi.fn(
    /** @returns {Promise<any>} */ async (_cmd, { request: r }) => {
      switch (r.type) {
        case 'listTerminalOperations':
          return { revision: 4, receipts: [source], hasMore: false };
        case 'readTerminalOperation':
          return {
            id: i,
            revision: 4,
            seasonId: league.seasonId,
            recordedHere: true,
            receipt: { ...source, outcome: { kind: 'import' } },
            undo: source.undo,
          };
        case 'previewTerminalUndo':
          return {
            revision: 4,
            canApply: true,
            alreadyUndone: 0,
            previewToken: 'a'.repeat(64),
            results,
            labels: { [c]: 'Incoming coach', [held]: 'Assigned coach' },
          };
        case 'confirmTerminalUndo':
          return {
            revision: 5,
            id: uuid(),
            jobId: i,
            status: 'partiallyRolledBack',
            results,
            counts: { deleted: 1, restored: 0, blocked: 1 },
          };
        default:
          throw Error('Unexpected request');
      }
    }
  );
  return {
    league,
    i,
    source,
    action,
    client: createLocalTerminalClient('isolated-session', action),
  };
}
describe('offline terminal operations', () => {
  it('opens a hosted evaluation and retains a zero score and the original target', async () => {
    const { league, i, source, client, action } = setup();
    const row = {
      ...source,
      operationKind: 'evaluation',
      source: 'hosted',
      sourceLabel: null,
      recordedHere: false,
      undo: { available: false, reason: 'The source retains this report.' },
    };
    action.mockResolvedValueOnce({ revision: 4, receipts: [row], hasMore: false });
    action.mockResolvedValueOnce({
      revision: 4,
      id: i,
      seasonId: league.seasonId,
      recordedHere: false,
      undo: row.undo,
      receipt: {
        ...row,
        outcome: {
          kind: 'hostedEvaluation',
          scope: 'practice',
          executionMs: 0,
          severity: 'none',
          startedAt: '2026-09-01T12:00:00Z',
          metrics: [
            {
              id: crypto.randomUUID(),
              key: 'optimization_best_score',
              value: 0,
              thresholds: { min: 0, target: 0.95 },
            },
          ],
        },
      },
    });
    render(<DesktopTerminalOperations league={league} client={client} onSaved={vi.fn()} />);
    fireEvent.click(await screen.findByRole('button', { name: /Evaluation/ }));
    expect(await screen.findByRole('list', { name: 'Recorded measurements' })).toHaveTextContent(
      'Best schedule score · 0 · Minimum 0 · Target 0.95'
    );
    expect(screen.getByText('Run time 0 ms')).toBeVisible();
  });
  it('shows the confirmed registration and buddy results received with a hosted import', async () => {
    const { league, i, source, client, action } = setup();
    const row = {
      ...source,
      operationKind: 'registrations',
      source: 'hosted',
      recordedHere: false,
      undo: { available: false, reason: 'The source project retains the import journal.' },
    };
    action.mockResolvedValueOnce({ revision: 4, receipts: [row], hasMore: false });
    action.mockResolvedValueOnce({
      revision: 4,
      id: i,
      seasonId: league.seasonId,
      recordedHere: false,
      undo: row.undo,
      receipt: {
        ...row,
        outcome: {
          kind: 'import',
          registrationReview: {
            finalize: { status: 'completed', inserted_players: 24 },
            buddyPairs: { status: 'completed', requested_rows: 0 },
            ageRuleRevision: '0',
            usesSeasonAgeRule: true,
            progressPercent: 100,
          },
        },
      },
    });
    render(<DesktopTerminalOperations league={league} client={client} />);
    fireEvent.click(await screen.findByRole('button', { name: /Player registrations/ }));
    expect(await screen.findByLabelText('Registration import review')).toHaveTextContent(
      'Inserted players · 24'
    );
    expect(screen.getByText('Requested rows · 0')).toBeVisible();
    expect(screen.getByText('Season age rule revision 0')).toBeVisible();
  });
  it('reviews the actual file, distinguishes protected records, and writes only after explicit confirmation with a recoverable id', async () => {
    const { league, client, action } = setup();
    const onSaved = vi.fn();
    render(<DesktopTerminalOperations league={league} client={client} onSaved={onSaved} />);
    fireEvent.click(await screen.findByRole('button', { name: /Coach import · two-coaches/ }));
    expect(await screen.findByRole('heading', { name: 'two-coaches.csv' })).toHaveFocus();
    expect(screen.getByText('2 of 2 rows processed.')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Review rollback' }));
    expect(await screen.findByText(/Assigned coach · Keep/)).toBeVisible();
    expect(screen.getByText(/Incoming coach · Delete/)).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Cancel rollback' }));
    expect(action.mock.calls.some(([, v]) => v.request.type === 'confirmTerminalUndo')).toBe(false);
    fireEvent.click(screen.getByRole('button', { name: 'Review rollback' }));
    const confirm = await screen.findByRole('button', { name: 'Confirm rollback' });
    action.mockRejectedValueOnce(Error('Receipt unavailable.'));
    fireEvent.click(confirm);
    expect(await screen.findByRole('alert')).toHaveTextContent('Receipt unavailable');
    fireEvent.click(confirm);
    await waitFor(() =>
      expect(onSaved).toHaveBeenCalledWith(
        'Partially rolled back · 1 deleted, 0 restored, 1 protected.'
      )
    );
    const requests = action.mock.calls
      .map(([, c]) => c.request)
      .filter((r) => r.type === 'confirmTerminalUndo');
    expect(requests).toHaveLength(2);
    expect(requests[0]).toEqual(requests[1]);
    expect(requests[0].seasonId).toBe(league.seasonId);
  });
  it('identifies the source, method, measured result and omitted checks on a transferred run', async () => {
    const { league, i, source, client, action } = setup();
    const noUndo = {
      available: false,
      reason: 'This type of operation has no whole-job rollback.',
    };
    const row = {
      ...source,
      operationKind: 'scheduler',
      source: 'hosted',
      recordedHere: false,
      sourceLabel: null,
      undo: noUndo,
    };
    action.mockResolvedValueOnce({ revision: 4, receipts: [row], hasMore: false });
    action.mockResolvedValueOnce({
      revision: 4,
      id: i,
      seasonId: league.seasonId,
      recordedHere: false,
      undo: noUndo,
      receipt: {
        ...row,
        outcome: {
          kind: 'schedulerRun',
          scope: 'game',
          method: 'import',
          updatedAt: null,
          startedAt: null,
          metrics: { elapsedMs: 12 },
          terminationReason: null,
          summary: { source: 'import', totalAssignments: 4 },
          parameters: {
            source: 'import',
            importJobId: crypto.randomUUID(),
            arrivePublished: false,
            previousRunId: null,
          },
          notJudged: ['venue_capacity'],
          gameReview: {
            summary: { totalGames: 4, unscheduledMatchups: 1, teamsWithByes: 2 },
            metricTerminationReason: 'deterministic-round-robin',
            warnings: [
              {
                type: 'unscheduled-matchups',
                message: '1 matchup(s) could not be scheduled (no-slot-available: 1).',
              },
            ],
          },
          warnings: [],
        },
      },
    });
    render(<DesktopTerminalOperations league={league} client={client} />);
    fireEvent.click(await screen.findByRole('button', { name: /Scheduler run/ }));
    expect(await screen.findByLabelText('Recorded scheduler result')).toHaveTextContent(
      /Game scheduling.*import/
    );
    expect(screen.getByText('4 assignments recorded.')).toBeVisible();
    expect(screen.getByLabelText('Saved game warnings')).toHaveTextContent(
      '1 matchup(s) could not be scheduled'
    );
    expect(screen.getByText(/Games 4 · Unscheduled matchups 1 · Teams with byes 2/)).toBeVisible();
    expect(screen.getByText(/Checks omitted by this run/)).toHaveTextContent('venue_capacity');
    expect(screen.queryByRole('button', { name: 'Review rollback' })).toBeNull();
  });
  it('keeps a completed season readable and rejects mismatched native details or a different season', async () => {
    const { league, i, source, client, action } = setup();
    render(
      <DesktopTerminalOperations league={{ ...league, status: 'completed' }} client={client} />
    );
    fireEvent.click(await screen.findByRole('button', { name: /two-coaches/ }));
    expect(await screen.findByText('This completed season is read-only.')).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Review rollback' })).toBeNull();
    action.mockResolvedValueOnce({
      revision: 4,
      receipts: [{ ...source, seasonId: crypto.randomUUID() }],
      hasMore: false,
    });
    await expect(client.list(league.id, league.seasonId)).rejects.toThrow('selected season');
    action.mockResolvedValueOnce({
      revision: 4,
      id: crypto.randomUUID(),
      seasonId: league.seasonId,
      undo: source.undo,
      recordedHere: true,
      receipt: { ...source, outcome: { kind: 'import' } },
    });
    await expect(client.read(league.id, league.seasonId, i)).rejects.toThrow('selection');
  });
});
