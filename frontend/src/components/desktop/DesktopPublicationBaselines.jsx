import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';
import {
  prepareLocalPublication,
  compareLocalPublication,
} from '../../lib/localPublicationClient.js';
import { localPublicationMaster } from '../../lib/localPublicationMaster.js';

function wallClock() {
  const now = new Date();
  const pad = (v) => String(v).padStart(2, '0');
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}T${pad(now.getHours())}:${pad(now.getMinutes())}`;
}

export default function DesktopPublicationBaselines({
  snapshot,
  profile,
  client,
  facilityClient,
  scheduleClient,
  peopleClient,
  onReload,
}) {
  const { league } = snapshot;
  const [loaded, setLoaded] = useState(null);
  const [offset, setOffset] = useState(0);
  const [attempt, setAttempt] = useState(0);
  const pageKey = [league.id, league.seasonId, league.revision, offset, attempt].join('/');
  const list = loaded?.key === pageKey ? loaded.list : null;
  const listError = loaded?.key === pageKey ? loaded.error : '';
  const [draft, setDraft] = useState(null);
  const [prepared, setPrepared] = useState(null);
  const [comparison, setComparison] = useState(null);
  const action = useDesktopAction();
  useEffect(() => {
    let active = true;
    client
      .list(league.id, league.seasonId, offset)
      .then((result) => {
        if (active) setLoaded({ key: pageKey, list: result, error: '' });
      })
      .catch((error) => {
        if (active)
          setLoaded({
            key: pageKey,
            list: null,
            error: error.message || 'The publications could not be read.',
          });
      });
    return () => {
      active = false;
    };
  }, [client, league.id, league.seasonId, offset, pageKey]);

  async function master() {
    const scope = [league.id, league.seasonId];
    const [facilities, schedule, people] = await Promise.all([
      facilityClient.readFacilities(...scope),
      scheduleClient.readSchedule(...scope),
      peopleClient.readCoaches(...scope),
    ]);
    return localPublicationMaster(snapshot, facilities, schedule, people);
  }
  function prepare(event) {
    event.preventDefault();
    void action.run(async () => {
      const output = await master();
      if (!output.rows.length)
        throw Error('Add a game, practice or TIME TBD item before recording a publication.');
      const { label, channel, when } = draft;
      const document = prepareLocalPublication(output, {
        snapshotId: crypto.randomUUID(),
        label: label.trim(),
        channel: channel.trim(),
        publishedAt: when.length === 16 ? when + ':00' : when,
        publishedBy: profile.id,
        notes: null,
      });
      setPrepared({ document, revision: league.revision, operationId: crypto.randomUUID() });
    });
  }
  function record() {
    void action.run(async () => {
      const result = await client.record(
        league.id,
        league.seasonId,
        prepared.revision,
        prepared.operationId,
        prepared.document
      );
      setDraft(null);
      setPrepared(null);
      onReload(
        'Recorded publication v' + result.version + ' · ' + result.rowCount + ' schedule rows.'
      );
    });
  }
  function compare(row) {
    setComparison(null);
    void action.run(async () => {
      const [item, working] = await Promise.all([
        client.read(league.id, league.seasonId, row.id),
        master(),
      ]);
      if (
        item.revision !== league.revision ||
        item.version !== row.version ||
        item.document.digest !== row.digest
      )
        throw Error('The league changed. Reload before comparing publications.');
      setComparison({
        revision: league.revision,
        label: row.label,
        ...compareLocalPublication(item, working),
      });
    });
  }
  const readonly = league.status === 'completed';
  return (
    <section className="card local-panel" aria-labelledby="local-publications">
      <h2 id="local-publications">Published schedules</h2>
      <p>Record the master schedule you shared, then compare later changes with that copy.</p>
      {!draft && !readonly && (
        <Button
          variant="secondary"
          disabled={action.busy}
          onClick={() => {
            action.clearError();
            setDraft({ label: '', channel: '', when: wallClock() });
          }}
        >
          Record a publication
        </Button>
      )}
      {draft && (
        <form onSubmit={prepare} className="local-fields">
          <fieldset disabled={action.busy || Boolean(prepared)} className="local-fields">
            <label>
              Publication name
              <input
                required
                maxLength={300}
                value={draft.label}
                onChange={(e) => setDraft({ ...draft, label: e.target.value })}
              />
            </label>
            <label>
              Where it was shared
              <input
                required
                maxLength={160}
                value={draft.channel}
                onChange={(e) => setDraft({ ...draft, channel: e.target.value })}
              />
            </label>
            <label>
              Publication date and time
              <input
                type="datetime-local"
                required
                value={draft.when}
                onChange={(e) => setDraft({ ...draft, when: e.target.value })}
              />
            </label>
            {!prepared && <Button type="submit">Review publication</Button>}
          </fieldset>
          {prepared && (
            <>
              <p role="status">
                {prepared.document.rows.length} master schedule rows · {prepared.document.label} ·{' '}
                {prepared.document.channel}. This copy includes the coach names and email addresses
                present in the master export.
              </p>
              <Button disabled={action.busy} onClick={record}>
                Confirm publication
              </Button>
            </>
          )}
          <Button
            variant="secondary"
            disabled={action.busy}
            onClick={() => {
              setPrepared(null);
              setDraft(null);
              action.clearError();
            }}
          >
            Cancel
          </Button>
        </form>
      )}
      {listError ? (
        <>
          <p role="alert">{listError}</p>
          <Button onClick={() => setAttempt((n) => n + 1)}>Retry publications</Button>
        </>
      ) : !list ? (
        <p role="status">Reading publications…</p>
      ) : (
        <>
          {!list.baselines.length ? (
            <p>No recorded publications on this page.</p>
          ) : (
            <ul className="local-list">
              {list.baselines.map((item) => (
                <li key={item.id}>
                  <strong>
                    v{item.version} · {item.label}
                  </strong>
                  <span>
                    {' '}
                    · {item.channel} · {item.publishedAt.replace('T', ' ')} · {item.rowCount} rows ·{' '}
                    {item.source === 'archive' ? 'Imported' : 'Local'}
                    {item.seasonId === null ? ' · League-wide' : ''}
                  </span>
                  <Button variant="secondary" disabled={action.busy} onClick={() => compare(item)}>
                    Compare v{item.version} with this season
                  </Button>
                </li>
              ))}
            </ul>
          )}
          {(offset > 0 || list.hasMore) && (
            <nav className="local-actions" aria-label="Publication pages">
              <Button
                disabled={offset === 0 || action.busy}
                onClick={() => setOffset((n) => Math.max(0, n - 25))}
              >
                Previous page
              </Button>
              <Button
                disabled={!list.hasMore || action.busy}
                onClick={() => setOffset((n) => n + 25)}
              >
                Next page
              </Button>
            </nav>
          )}
        </>
      )}
      {comparison && comparison.revision === league.revision && (
        <section aria-labelledby="publication-comparison">
          <h3 id="publication-comparison">{comparison.label} compared with this season</h3>
          {comparison.gamesOnly && (
            <p>
              Game comparison only. This publication did not record whether it included every
              practice date. Its original practice rows remain in the recorded publication.
            </p>
          )}
          <p role="status">
            {!comparison.soundness.sound
              ? 'Some rows could not be compared reliably.'
              : comparison.summary.differing +
                    comparison.summary.removed +
                    comparison.summary.added ===
                  0
                ? 'The compared schedule fields match.'
                : 'The working schedule has changed.'}
          </p>
          <p>
            {comparison.summary.matched} matched · {comparison.summary.differing} changed ·{' '}
            {comparison.summary.removed} removed · {comparison.summary.added} added
          </p>
          {comparison.rows.length > 0 && (
            <ul>
              {comparison.rows.slice(0, 50).map((item) => (
                <li key={item.currentRow.rowId}>
                  {item.label} · {item.changedFields.join(', ')}
                </li>
              ))}
            </ul>
          )}
          {comparison.rows.length > 50 && <p>Showing the first 50 changed rows.</p>}
          {(comparison.findings.length > 0 || !comparison.soundness.sound) && (
            <details>
              <summary>Comparison details</summary>
              <ul>
                {[
                  ...new Set([
                    ...comparison.soundness.reasons,
                    ...comparison.findings.map((f) => f.message),
                  ]),
                ].map((reason) => (
                  <li key={reason}>{reason}</li>
                ))}
              </ul>
            </details>
          )}
        </section>
      )}
      {action.error && (
        <>
          <p role="alert">{action.error}</p>
          <Button variant="secondary" onClick={() => onReload('League reloaded.')}>
            Reload season
          </Button>
        </>
      )}
    </section>
  );
}
