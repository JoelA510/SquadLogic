import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import PropTypes from 'prop-types';
import { useAuth } from '../contexts/AuthContext.jsx';
import { formatDateTime } from '../utils/formatters.js';
import { getPersistenceEndpoint, triggerTeamPersistence } from '../utils/teamPersistenceClient.js';
import { applyOverridesToSnapshot } from '../features/teaming/applyOverridesToSnapshot.js';
import PersistencePanel from './PersistencePanel.jsx';
import PersistenceOverridesList from './PersistenceOverridesList.jsx';
import PersistenceHistoryList from './PersistenceHistoryList.jsx';

const SUPABASE_SYNC_TIMEOUT_MS = 10000;

/**
 * What the panel says when it stops waiting. The request has reached the server, which may
 * have saved the teams after the panel gave up, so the outcome is not known: "Please retry"
 * invited a second sync of the same teams without a look at what the first one did. Worded as
 * `persistenceRequest.js`'s timeout is for games and practices (plan M2.5).
 */
const SYNC_TIMEOUT_MESSAGE =
  'Supabase sync timed out, so it is not known whether the teams were saved. Reload the page ' +
  'to see the saved teams before syncing again.';

export default function TeamPersistencePanel({
  teamPersistenceSnapshot,
  canSync = false,
  onPersistSuccess = undefined,
}) {
  const { session } = useAuth();

  const [persistenceActionState, setPersistenceActionState] = useState('idle');
  const [persistenceActionMessage, setPersistenceActionMessage] = useState('');
  const [completedSync, setCompletedSync] = useState(null);
  const [persistenceOverrides, setPersistenceOverrides] = useState(
    teamPersistenceSnapshot?.manualOverrides ?? []
  );
  const persistenceTimeoutRef = useRef(null);
  // AbortController of the in-flight sync; a timed-out or superseded request must not write state.
  const activeSyncRef = useRef(null);

  useEffect(() => {
    setPersistenceOverrides(teamPersistenceSnapshot?.manualOverrides ?? []);
  }, [teamPersistenceSnapshot?.manualOverrides]);

  const sortedPersistenceHistory = useMemo(() => {
    return [...(teamPersistenceSnapshot?.runHistory ?? [])].sort(
      (a, b) => new Date(b.startedAt).getTime() - new Date(a.startedAt).getTime()
    );
  }, [teamPersistenceSnapshot?.runHistory]);

  const latestHistory = sortedPersistenceHistory.slice(0, 3);
  const persistenceCounts = useMemo(() => {
    const byStatus = persistenceOverrides.reduce(
      (acc, { status }) => {
        if (!status) return acc;
        acc[status] = (acc[status] ?? 0) + 1;
        return acc;
      },
      { pending: 0, applied: 0 }
    );

    return {
      total: persistenceOverrides.length,
      pending: byStatus.pending ?? 0,
      applied: byStatus.applied ?? 0,
    };
  }, [persistenceOverrides]);

  const hasBlockingOverrides = persistenceCounts.pending > 0;

  useEffect(() => {
    return () => {
      if (persistenceTimeoutRef.current) {
        clearTimeout(persistenceTimeoutRef.current);
      }
      activeSyncRef.current?.abort();
    };
  }, []);

  const setBlockedState = useCallback(() => {
    setPersistenceActionState('blocked');
    setPersistenceActionMessage(
      `${persistenceCounts.pending} manual override${
        persistenceCounts.pending === 1 ? ' is' : 's are'
      } still pending review.`
    );
  }, [persistenceCounts.pending]);

  // Only a block raised by local pending overrides is cleared when they are reviewed; a 'blocked'
  // result from the endpoint keeps its own message.
  const wasLocallyBlockedRef = useRef(false);
  useEffect(() => {
    if (hasBlockingOverrides) {
      wasLocallyBlockedRef.current = true;
      if (persistenceActionState !== 'submitting') {
        setBlockedState();
      }
      return;
    }

    const wasLocallyBlocked = wasLocallyBlockedRef.current;
    wasLocallyBlockedRef.current = false;
    if (wasLocallyBlocked && persistenceActionState === 'blocked') {
      setPersistenceActionState('idle');
      setPersistenceActionMessage('All manual overrides have been reviewed.');
    }
  }, [hasBlockingOverrides, persistenceActionState, setBlockedState]);

  const persistenceEndpoint = getPersistenceEndpoint();
  const snapshotForPersistence = useMemo(() => {
    if (!teamPersistenceSnapshot) return null;
    return applyOverridesToSnapshot(teamPersistenceSnapshot, persistenceOverrides);
  }, [teamPersistenceSnapshot, persistenceOverrides]);

  if (!teamPersistenceSnapshot) {
    return null;
  }

  const handlePersist = async () => {
    // After a timeout the first sync may have saved: no second one until a reload shows what
    // the first did (the message says so, and the button is off).
    if (
      !canSync ||
      persistenceActionState === 'submitting' ||
      persistenceActionState === 'unknown'
    ) {
      return;
    }

    if (hasBlockingOverrides) {
      setBlockedState();
      return;
    }
    setPersistenceActionState('submitting');
    setPersistenceActionMessage(
      persistenceEndpoint
        ? 'Validating overrides and pushing Supabase payload...'
        : 'Validating overrides and preparing Supabase payload...'
    );
    const controller = new AbortController();
    activeSyncRef.current = controller;
    persistenceTimeoutRef.current = setTimeout(() => {
      // A timeout is an unknown outcome, not a failed sync and not a blocked precondition. Abort
      // so a late response cannot overwrite this state or a later sync's.
      controller.abort();
      setPersistenceActionState('unknown');
      setPersistenceActionMessage(SYNC_TIMEOUT_MESSAGE);
    }, SUPABASE_SYNC_TIMEOUT_MS);

    try {
      const result = await triggerTeamPersistence({
        snapshot: snapshotForPersistence,
        overrides: persistenceOverrides,
        endpoint: persistenceEndpoint,
        accessToken: session?.access_token,
        signal: controller.signal,
      });
      if (controller.signal.aborted) return;

      if (result.status === 'blocked') {
        setPersistenceActionState('blocked');
        setPersistenceActionMessage(result.message);
        return;
      }

      // Only an explicit success is a success; any other status is surfaced as a failure.
      if (result.status !== 'success') {
        setPersistenceActionMessage(
          result.message || 'Snapshot unavailable. Refresh and try again.'
        );
        setPersistenceActionState('error');
        return;
      }

      setCompletedSync({ runId: teamPersistenceSnapshot.lastRunId, syncedAt: result.syncedAt });
      setPersistenceActionState('ready');
      setPersistenceActionMessage(
        `Supabase upsert completed for ${result.updatedTeams} teams and ${result.updatedPlayers} players at ${formatDateTime(result.syncedAt)}.`
      );
      onPersistSuccess?.(result);
    } catch {
      if (controller.signal.aborted) return;
      setPersistenceActionState('error');
      setPersistenceActionMessage('Supabase sync failed. Please retry.');
    } finally {
      if (activeSyncRef.current === controller) {
        activeSyncRef.current = null;
        clearTimeout(persistenceTimeoutRef.current);
        persistenceTimeoutRef.current = null;
      }
    }
  };

  const handleOverrideStatusUpdate = (overrideId) => {
    setPersistenceOverrides((current) =>
      current.map((entry) =>
        entry.id === overrideId
          ? { ...entry, status: 'applied', updatedAt: new Date().toISOString() }
          : entry
      )
    );
    setPersistenceActionMessage(
      'Override marked as applied. Supabase sync will include the update.'
    );
  };

  let panelStatus = 'idle';
  if (persistenceActionState === 'submitting') panelStatus = 'syncing';
  if (persistenceActionState === 'ready') panelStatus = 'success';
  if (persistenceActionState === 'blocked') panelStatus = 'blocked';
  if (persistenceActionState === 'error') panelStatus = 'error';
  if (persistenceActionState === 'unknown') panelStatus = 'unknown';
  const lastSyncedAt =
    completedSync && completedSync.runId === teamPersistenceSnapshot.lastRunId
      ? completedSync.syncedAt
      : teamPersistenceSnapshot.lastSyncedAt;

  return (
    <PersistencePanel
      title="Team Persistence"
      stats={[
        { label: 'Last Run', value: teamPersistenceSnapshot.lastRunId || '-' },
        { label: 'Synced', value: lastSyncedAt ? formatDateTime(lastSyncedAt) : 'Never' },
        { label: 'Prepared', value: `${teamPersistenceSnapshot.preparedTeamRows || 0} teams` },
      ]}
      onSync={canSync ? handlePersist : undefined}
      status={/** @type {'idle'|'syncing'|'success'|'blocked'|'error'|'unknown'} */ (panelStatus)}
      message={
        persistenceActionMessage ||
        (!canSync && teamPersistenceSnapshot.lastRunId ? 'Saved team run' : undefined)
      }
    >
      <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
        <PersistenceOverridesList
          overrides={persistenceOverrides}
          totalCount={persistenceCounts.total}
          pendingCount={persistenceCounts.pending}
          onMarkReviewed={handleOverrideStatusUpdate}
        />

        <PersistenceHistoryList history={latestHistory} />
      </div>
    </PersistencePanel>
  );
}

TeamPersistencePanel.propTypes = {
  teamPersistenceSnapshot: PropTypes.shape({
    lastRunId: PropTypes.string,
    lastSyncedAt: PropTypes.string,
    preparedTeamRows: PropTypes.number,
    preparedPlayerRows: PropTypes.number,
    pendingManualOverrideGoal: PropTypes.string,
    manualOverrides: PropTypes.arrayOf(
      PropTypes.shape({
        id: PropTypes.oneOfType([PropTypes.string, PropTypes.number]),
        teamName: PropTypes.string,
        field: PropTypes.string,
        status: PropTypes.string,
        updatedAt: PropTypes.string,
        reason: PropTypes.string,
        value: PropTypes.oneOfType([PropTypes.string, PropTypes.number]),
      })
    ),
    runHistory: PropTypes.arrayOf(
      PropTypes.shape({
        runId: PropTypes.string,
        status: PropTypes.string,
        triggeredBy: PropTypes.string,
        startedAt: PropTypes.string,
        updatedTeams: PropTypes.number,
        updatedPlayers: PropTypes.number,
        notes: PropTypes.string,
      })
    ),
  }).isRequired,
  onPersistSuccess: PropTypes.func,
  canSync: PropTypes.bool,
};
