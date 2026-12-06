import { useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const names = {
  teamId: 'Team',
  divisionId: 'Division',
  setPlayerDivision: 'Division assigned',
  setPlayerAgeException: 'Age exception changed',
  playerIds: 'Players',
  players: 'Players',
  slotId: 'Field slot',
  homeTeamId: 'Home team',
  awayTeamId: 'Away team',
  firstDate: 'First practice',
  lastDate: 'Last practice',
  homeScore: 'Home score',
  awayScore: 'Away score',
  id: 'Record',
  leadCoachId: 'Head coach',
  assistantCoachIds: 'Assistant coaches',
};
const title = (key) =>
  names[key] || key.replace(/([a-z])([A-Z])/g, '$1 $2').replace(/^./, (c) => c.toUpperCase());
function Value({ value, labels }) {
  if (value == null) return <>None</>;
  if (Array.isArray(value))
    return value.length ? (
      <ul>
        {value.map((x, i) => (
          <li key={i}>
            <Value value={x} labels={labels} />
          </li>
        ))}
      </ul>
    ) : (
      <>None</>
    );
  if (typeof value === 'object')
    return (
      <dl>
        {Object.entries(value).map(([k, v]) => (
          <div key={k}>
            <dt>{title(k)}</dt>
            <dd>
              <Value value={v} labels={labels} />
            </dd>
          </div>
        ))}
      </dl>
    );
  return (
    <>{typeof value === 'boolean' ? (value ? 'Yes' : 'No') : labels[value] || String(value)}</>
  );
}
function Comparison({ before, after, labels, left, right }) {
  return (
    <div className="local-grid">
      <section>
        <h5>{left}</h5>
        <Value value={before} labels={labels} />
      </section>
      <section>
        <h5>{right}</h5>
        <Value value={after} labels={labels} />
      </section>
    </div>
  );
}
function when(at) {
  const d = new Date(at);
  return Number.isFinite(d.getTime()) ? d.toLocaleString() : at;
}
export default function DesktopRecordHistory({ client, league, kind, entityId, name, onSaved }) {
  const scope = { leagueId: league.id, seasonId: league.seasonId, kind, entityId };
  const [page, setPage] = useState(null);
  const [review, setReview] = useState(null);
  const [agreed, setAgreed] = useState(false);
  const action = useDesktopAction();
  const open = (more = false) =>
    void action.run(async () => {
      const result = await client.list(scope, more && page ? page.entries.length : 0);
      if (more && page && result.revision !== page.revision) {
        setPage(await client.list(scope, 0));
        throw new Error(
          'History changed while you were reading. The newest versions are shown first.'
        );
      }
      setPage(
        more && page
          ? {
              ...result,
              labels: { ...page.labels, ...result.labels },
              entries: [...page.entries, ...result.entries],
            }
          : result
      );
    });
  const preview = (entry, side) =>
    void action.run(async () => {
      setAgreed(false);
      setReview({
        ...(await client.preview(scope, entry.versionId, side)),
        operationId: crypto.randomUUID(),
        entry,
        side,
      });
    });
  const discard = (close) =>
    void action.run(async () => {
      if (review?.previewId) await client.cancel(review.previewId);
      setReview(null);
      setAgreed(false);
      if (close) setPage(null);
    });
  return (
    <section className="local-fields" aria-label={'Version history for ' + name}>
      {!page ? (
        <Button variant="secondary" disabled={action.busy} onClick={() => open()}>
          Version history for {name}
        </Button>
      ) : (
        <>
          <h3>Version history · {name}</h3>
          <p>
            {page.recordedVersionCount} recorded{' '}
            {page.recordedVersionCount === 1 ? 'version' : 'versions'}
            {page.earliestRetainedAt ? ' · Earliest retained ' + when(page.earliestRetainedAt) : ''}
          </p>
          {review ? (
            <>
              <h4>Review restore · {name}</h4>
              <p>
                Selected the {review.side} values from {when(review.entry.at)} by{' '}
                {review.entry.actor}.
              </p>
              {review.blockedReason ? (
                <p role="status">{review.blockedReason}</p>
              ) : (
                <>
                  <p>
                    {review.changes.length} affected{' '}
                    {review.changes.length === 1 ? 'record' : 'records'} in{' '}
                    {league.displayName || league.name}.
                  </p>
                  {review.changes.map((change) => (
                    <details key={change.id} open>
                      <summary>
                        {change.label} · {title(change.kind)}
                      </summary>
                      <Comparison
                        before={change.before}
                        after={change.after}
                        labels={review.labels}
                        left="Current"
                        right="After restore"
                      />
                    </details>
                  ))}
                  <label className="local-check">
                    <input
                      type="checkbox"
                      checked={agreed}
                      disabled={action.busy}
                      onChange={(e) => setAgreed(e.target.checked)}
                    />
                    I reviewed the affected records and want to restore these values as a new
                    version.
                  </label>
                  <Button
                    variant="danger"
                    disabled={action.busy || !agreed}
                    onClick={() =>
                      void action.run(async () => {
                        const receipt = await client.confirm(review.previewId, review.operationId);
                        onSaved(
                          'Restored ' +
                            receipt.changed +
                            ' ' +
                            (receipt.changed === 1 ? 'record' : 'records') +
                            ' in revision ' +
                            receipt.revision +
                            '.'
                        );
                      })
                    }
                  >
                    Confirm version restore
                  </Button>
                </>
              )}
              <Button variant="secondary" disabled={action.busy} onClick={() => discard(false)}>
                Back to history
              </Button>
            </>
          ) : (
            <>
              {page.entries.map((entry) => (
                <details key={entry.versionId}>
                  <summary>
                    {when(entry.at)} · {entry.actor} · {title(entry.action)}
                  </summary>
                  <p>
                    {entry.source} · Revision {entry.revision}
                  </p>
                  <Comparison
                    before={entry.before}
                    after={entry.after}
                    labels={page.labels}
                    left="Before"
                    right="After"
                  />
                  {entry.action === 'setPlayerAgeException' ? (
                    <p>
                      Age exception {entry.after?.ageException ? 'granted' : 'removed'}. Manage this
                      exception in Teams.
                    </p>
                  ) : entry.action === 'setPlayerDivision' ? (
                    <p>Registration division assignment</p>
                  ) : (
                    <div className="local-actions">
                      {['before', 'after'].map((side) => (
                        <Button
                          key={side}
                          variant="secondary"
                          disabled={action.busy}
                          onClick={() => preview(entry, side)}
                        >
                          Review {side} values
                        </Button>
                      ))}
                    </div>
                  )}
                </details>
              ))}
              {page.hasMore && (
                <Button variant="secondary" disabled={action.busy} onClick={() => open(true)}>
                  Older versions
                </Button>
              )}
            </>
          )}
          <Button variant="ghost" disabled={action.busy} onClick={() => discard(true)}>
            Close version history
          </Button>
        </>
      )}
      {action.error && <p role="alert">{action.error}</p>}
    </section>
  );
}
