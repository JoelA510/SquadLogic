import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';

export default function DesktopSyncStatus({ league, connections, client, onSync }) {
  const [result, setResult] = useState(null);
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    let live = true;
    async function read() {
      const { connections: destinations } = await connections.list();
      // Both commands read the unlocked profile. Opening a local league never initiates a transfer.
      const linked = [];
      for (const dest of destinations) {
        const state = await client.status(dest, league.id);
        if (state.bound || state.pending) linked.push({ dest, state });
      }
      return linked;
    }
    read()
      .then((linked) => {
        if (live) setResult({ linked });
      })
      .catch((error) => {
        if (live) setResult({ error: error.message || 'Connection status is unavailable.' });
      });
    return () => {
      live = false;
    };
  }, [league.id, league.revision, connections, client, attempt]);
  if (!result) return <p role="status">Reading local sync status…</p>;
  if (result.error)
    return (
      <div className="local-actions">
        <p role="alert">{result.error}</p>
        <Button variant="ghost" onClick={() => setAttempt((n) => n + 1)}>
          Retry sync status
        </Button>
      </div>
    );
  if (!result.linked.length) return <p>Local league · Saved on this PC</p>;
  return (
    <section aria-label="Organization sync status" className="local-fields">
      {result.linked.map(({ dest, state }) => (
        <div key={dest.connectionId}>
          <p>
            {dest.organizationName} · {dest.apiOrigin} ·{' '}
            {dest.connected ? 'Signed in' : 'Working offline'}
          </p>
          <p>
            Last confirmed sync ·{' '}
            {state.lastSyncedAt
              ? new Date(state.lastSyncedAt).toLocaleString()
              : 'No confirmed sync yet'}
            {state.pendingCount !== null &&
              ' · ' +
                state.pendingCount +
                (state.pendingCount === 1 ? ' local change' : ' local changes')}
            {state.pending && ' · Unfinished transfer'}
          </p>
          <Button variant="secondary" onClick={() => onSync(league, dest)}>
            Review sync with {dest.organizationName}
          </Button>
        </div>
      ))}
    </section>
  );
}
