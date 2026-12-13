import { useEffect, useId, useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import DesktopArchiveReview from './DesktopArchiveReview.jsx';
import { useDesktopAction } from './useDesktopAction.js';

/** The digests of the earlier facility documents a review said stay on this PC. */
function withheldDigests(review) {
  return (review?.offlineDocuments || []).map((file) => file.sha256);
}
function reviewModel(data, source) {
  const counts = {};
  for (const row of data.changes) counts[row.action] = (counts[row.action] || 0) + 1;
  return {
    ...data,
    counts,
    source: {
      leagueName: data.sourceLeague || source,
      revision: data.remoteRevision || data.baseRevision,
    },
    conflicts: data.changes.filter((r) => r.conflict).map((r) => r.id),
  };
}
export default function DesktopLeagueSync({
  client,
  connections,
  profile,
  league,
  initialConnection = null,
  onClose,
  onConnect,
  onSaved,
}) {
  const [rows, setRows] = useState(null);
  const [selected, setSelected] = useState(initialConnection?.connectionId || '');
  const [loadedStatus, setStatus] = useState(null),
    [readError, setReadError] = useState('');
  const [attempt, setAttempt] = useState(0),
    [notice, setNotice] = useState('');
  const [flow, setFlow] = useState(null),
    [review, setReview] = useState(null),
    [chosen, setChosen] = useState([]);
  const [step, setStep] = useState('review'),
    [copyName, setCopyName] = useState('');
  // Set only when the administrator has reviewed the earlier facility
  // documents an upload leaves in this profile's encrypted league.
  const [acknowledged, setAcknowledged] = useState(false);
  const [operation, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  const dest = rows?.find((r) => r.connectionId === selected);
  const statusKey = [selected, league?.id, attempt].join('/');
  const status = loadedStatus?.key === statusKey ? loadedStatus.value : null;
  useEffect(() => {
    let live = true;
    connections
      .list()
      .then((v) => {
        if (live) {
          setRows(v.connections);
          setSelected((current) =>
            v.connections.some((r) => r.connectionId === current)
              ? current
              : v.connections.length === 1
                ? v.connections[0].connectionId
                : ''
          );
        }
      })
      .catch((e) => {
        if (live) setReadError(e.message);
      });
    return () => {
      live = false;
    };
  }, [connections, attempt]);
  useEffect(() => {
    let live = true;
    if (dest && league)
      client
        .status(dest, league.id)
        .then((value) => {
          if (live) setStatus({ key: statusKey, value });
        })
        .catch((e) => {
          if (live) setReadError(e.message);
        });
    return () => {
      live = false;
    };
  }, [dest, league, client, statusKey]);
  const localName = league?.displayName || league?.name;
  function reset() {
    setReview(null);
    setChosen([]);
    setStep('review');
    setAcknowledged(false);
    setCopyName('');
    setFlow(null);
    setOperation(crypto.randomUUID());
    setAttempt((v) => v + 1);
  }
  async function beginReview(kind, op) {
    setNotice('');
    setReadError('');
    const data =
      kind === 'push'
        ? await client.previewPush(dest, league.id, op)
        : await client.previewPull(dest, kind === 'pull' ? league.id : null);
    if (data.status === 'unchanged') {
      setNotice('There are no local changes to send to ' + dest.organizationName + '.');
      reset();
      return;
    }
    setFlow(kind);
    setOperation(op);
    setReview(reviewModel(data, kind === 'push' ? localName : dest.organizationName));
    setChosen([]);
    // A new review's withheld-document list may differ, so the earlier acknowledgement of it
    // never carries over.
    setAcknowledged(false);
    setStep('review');
  }
  function start(kind, pending = null) {
    void action.run(() => beginReview(kind, pending?.operationId || operation));
  }
  /**
   * The deployment refused this confirmation because the organization or the review moved on.
   * It wrote nothing, so the reviewed operation can be closed and the current changes reviewed
   * again. Every local edit stays: only the operation is replaced.
   */
  function refreshStale() {
    void action.run(async () => {
      await client.cancel(dest, 'push', league.id, operation, review?.previewId);
      setReview(null);
      setAttempt((value) => value + 1);
      await beginReview('push', crypto.randomUUID());
    });
  }
  async function finish(kind, op, overrides, documents = []) {
    const result =
      kind === 'push'
        ? await client.confirmPush(dest, league.id, op, overrides, documents)
        : await client.confirmPull(
            dest,
            review.previewId,
            op,
            overrides,
            copyName,
            kind === 'pull' ? league.id : null
          );
    const name =
      kind === 'push'
        ? dest.organizationName
        : result.leagueName || localName || review.source.leagueName;
    onSaved(
      kind === 'push' ? league.id : result.leagueId,
      name +
        ' · ' +
        result.applied +
        ' accepted, ' +
        result.kept +
        ' kept. ' +
        (kind === 'push' ? 'Organization sync confirmed.' : 'Available offline on this profile.')
    );
  }
  function cancel() {
    void action.run(async () => {
      await client.cancel(dest, flow, league?.id, operation, review.previewId);
      reset();
      setNotice('Sync review canceled.');
    });
  }
  const pending = status?.pending;
  // Only an outbound confirmation the deployment refused as stale is refreshable here: the
  // native layer accepts a cancellation for it, and the next review is a new operation.
  const stale = flow === 'push' && action.error.startsWith('SYNC_STALE:');
  const disclosureId = useId();
  const disclosure = dest && (
    <p id={disclosureId} className="break-words">
      {!stale && pending?.stage === 'review'
        ? 'The proposed records were already sent to '
        : 'If there are changes, requesting a review sends proposed records to '}
      {dest.organizationName} ({dest.apiOrigin}) for comparison. Canceling cannot recall those
      records. Confirming applies the changes.
    </p>
  );
  return (
    <Modal
      open
      wide
      title="Organization sync"
      onClose={() => {
        if (!action.busy && !review) onClose();
      }}
    >
      <div className="local-fields">
        <p>
          {profile.name} · {localName || 'Local leagues'}
        </p>
        {notice && <p role="status">{notice}</p>}
        {readError && (
          <>
            <p role="alert">{readError}</p>
            <Button
              variant="secondary"
              onClick={() => {
                setReadError('');
                setAttempt((v) => v + 1);
              }}
            >
              Retry connection status
            </Button>
          </>
        )}
        {action.error && <p role="alert">{action.error}</p>}
        {stale && (
          <>
            {disclosure}
            <Button
              variant="secondary"
              aria-describedby={disclosureId}
              disabled={action.busy}
              onClick={refreshStale}
            >
              Review the current changes
            </Button>
          </>
        )}
        {rows === null && !readError && <p role="status">Reading this profile’s connections…</p>}
        {review ? (
          <DesktopArchiveReview
            preview={review}
            mode={flow === 'copy' ? 'copy' : 'update'}
            destination={flow === 'push' ? dest.organizationName : localName}
            connectionLabel={
              (flow === 'push' ? 'Sending to ' : 'Receiving from ') +
              dest.organizationName +
              ' · ' +
              dest.apiOrigin
            }
            chosen={chosen}
            setChosen={setChosen}
            step={step}
            setStep={setStep}
            busy={action.busy}
            onApply={() =>
              void action.run(() => finish(flow, operation, chosen, withheldDigests(review)))
            }
            onCancel={cancel}
            profile={profile}
            copyName={copyName}
            changeCopyName={setCopyName}
            documents={flow === 'push' ? review.offlineDocuments || [] : []}
            acknowledged={acknowledged}
            setAcknowledged={setAcknowledged}
          />
        ) : (
          <>
            {rows?.length > 0 && (
              <label>
                Organization connection
                <select
                  value={selected}
                  disabled={action.busy}
                  onChange={(e) => {
                    setSelected(e.target.value);
                    setStatus(null);
                    setReadError('');
                    setNotice('');
                    setOperation(crypto.randomUUID());
                  }}
                >
                  <option value="">Choose an organization</option>
                  {rows.map((r) => (
                    <option key={r.connectionId} value={r.connectionId}>
                      {r.organizationName} · {r.apiOrigin}
                    </option>
                  ))}
                </select>
              </label>
            )}
            {!rows?.length && rows && (
              <p>
                This profile is working locally. Sign in to an organization to review a transfer.
              </p>
            )}
            {dest && (
              <>
                <p>
                  {dest.connected ? 'Connected' : 'Offline'} · {dest.organizationName} · {dest.role}
                </p>
                {status && (
                  <p>
                    {status.bound
                      ? 'Last confirmed sync · ' +
                        (status.lastSyncedAt
                          ? new Date(status.lastSyncedAt).toLocaleString()
                          : 'Time unrecorded') +
                        ' · ' +
                        status.pendingCount +
                        ' local changes'
                      : 'This league has not been synchronized with this organization.'}
                  </p>
                )}
                {dest.connected &&
                  (!league || status) &&
                  (pending ? (
                    <section className="local-fields">
                      <h3>Unfinished organization transfer</h3>
                      {['confirming', 'acknowledged'].includes(pending.stage) ? (
                        <Button
                          disabled={action.busy}
                          onClick={() =>
                            void action.run(() => {
                              // Record which operation this confirmation belongs to, so a stale
                              // refusal can close that operation rather than a fresh ID.
                              setFlow('push');
                              setOperation(pending.operationId);
                              return finish(
                                'push',
                                pending.operationId,
                                pending.overrides || [],
                                withheldDigests(pending.preview)
                              );
                            })
                          }
                        >
                          Resume confirmed transfer
                        </Button>
                      ) : (
                        <div className="local-actions">
                          {!stale && disclosure}
                          <Button
                            aria-describedby={disclosureId}
                            disabled={action.busy}
                            onClick={() => start('push', pending)}
                          >
                            Resume transfer review
                          </Button>
                          <Button
                            disabled={action.busy}
                            variant="secondary"
                            onClick={() =>
                              void action.run(async () => {
                                await client.cancel(
                                  dest,
                                  'push',
                                  league.id,
                                  pending.operationId,
                                  pending.preview?.previewId
                                );
                                reset();
                              })
                            }
                          >
                            Discard pending review
                          </Button>
                        </div>
                      )}
                    </section>
                  ) : (
                    <div className="local-actions">
                      {league && (
                        <>
                          {!stale && disclosure}
                          <Button
                            aria-describedby={disclosureId}
                            disabled={action.busy}
                            onClick={() => start('push')}
                          >
                            Review changes to send
                          </Button>
                          <Button
                            variant="secondary"
                            disabled={action.busy}
                            onClick={() => start('pull')}
                          >
                            Review changes from organization
                          </Button>
                        </>
                      )}
                      <Button
                        variant="secondary"
                        disabled={action.busy}
                        onClick={() => start('copy')}
                      >
                        Download a separate offline league
                      </Button>
                    </div>
                  ))}
              </>
            )}
            <div className="local-actions">
              <Button variant="secondary" disabled={action.busy} onClick={onConnect}>
                Manage organization connections
              </Button>
              <Button variant="ghost" disabled={action.busy} onClick={onClose}>
                Close sync
              </Button>
            </div>
          </>
        )}
      </div>
    </Modal>
  );
}
