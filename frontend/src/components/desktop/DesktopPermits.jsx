import { useEffect, useRef, useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import DesktopPermitEditor from './DesktopPermitEditor.jsx';
import { useDesktopAction } from './useDesktopAction.js';

function PermitFiles({ permit, client, league, onSaved }) {
  const [stage, setStage] = useState(null);
  const [receipt, setReceipt] = useState('');
  const [blob, setBlob] = useState(null);
  const image = useRef(null);
  const [page, setPage] = useState(null);
  const action = useDesktopAction();
  useEffect(() => {
    if (!blob) return;
    const href = URL.createObjectURL(blob);
    const node = image.current;
    node.src = href;
    return () => {
      node.removeAttribute('src');
      URL.revokeObjectURL(href);
    };
  }, [blob]);
  function choose() {
    void action.run(async () => {
      setReceipt('');
      const result = await client.choose(league.id, permit.id, league.revision);
      if (result.status === 'ready') setStage({ ...result, op: crypto.randomUUID() });
    });
  }
  function cancel() {
    void action.run(async () => {
      await client.cancel(stage.previewId);
      setStage(null);
    });
  }
  const file = permit.file;
  function openPdf(index) {
    void action.run(async () => {
      const result = await client.previewPdf(league.id, permit, index);
      setPage({ index, count: result.pageCount });
      setBlob(result.image);
    });
  }
  function closePreview() {
    if (action.busy) return;
    setPage(null);
    setBlob(null);
  }
  return (
    <div className="local-fields">
      {file && (
        <p>
          {file.name} · {file.byteLength.toLocaleString()} bytes
        </p>
      )}
      <div className="local-actions">
        <Button variant="secondary" size="sm" disabled={action.busy || !!stage} onClick={choose}>
          {file ? 'Replace attachment' : 'Attach facility document'}
        </Button>
        {file && (
          <>
            <Button
              variant="ghost"
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  const saved = await client.exportFile(league.id, permit);
                  if (saved.status === 'saved')
                    setReceipt('Saved ' + saved.fileName + ' · SHA-256 ' + saved.sha256);
                })
              }
            >
              Save a copy
            </Button>
            {file.mime === 'application/pdf' ? (
              <Button variant="ghost" disabled={action.busy} onClick={() => openPdf(0)}>
                Read PDF
              </Button>
            ) : (
              <Button
                variant="ghost"
                disabled={action.busy}
                onClick={() =>
                  void action.run(async () => {
                    setBlob(await client.previewImage(league.id, permit));
                  })
                }
              >
                View image
              </Button>
            )}
          </>
        )}
      </div>
      {receipt && <p role="status">{receipt}</p>}
      {action.error && <p role="alert">{action.error}</p>}
      {stage && (
        <Modal
          open
          title={
            stage.previousFile
              ? 'Replace this permit attachment?'
              : 'Attach this facility document?'
          }
          onClose={() => {
            if (!action.busy) cancel();
          }}
        >
          {stage.previousFile && (
            <p>
              Current attachment · {stage.previousFile.name} · {stage.previousFile.sha256}
            </p>
          )}
          <p>
            Selected file · {stage.file.name} · {stage.file.byteLength.toLocaleString()} bytes
          </p>
          <p>SHA-256 {stage.file.sha256}</p>
          {action.error && <p role="alert">{action.error}</p>}
          <div className="local-actions">
            <Button disabled={action.busy} variant="secondary" onClick={cancel}>
              Cancel attachment
            </Button>
            <Button
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  await client.confirm(league.id, permit.id, league.revision, stage, stage.op);
                  onSaved('Attachment saved for ' + permit.issuer + '.');
                })
              }
            >
              Confirm attachment
            </Button>
          </div>
        </Modal>
      )}
      {blob && (
        <Modal open title={file.name} onClose={closePreview}>
          {page && (
            <div className="local-actions">
              <Button
                variant="secondary"
                disabled={action.busy || !page.index}
                onClick={() => openPdf(page.index - 1)}
              >
                Previous page
              </Button>
              <p role="status">
                Page {page.index + 1} of {page.count}
              </p>
              <Button
                variant="secondary"
                disabled={action.busy || page.index + 1 >= page.count}
                onClick={() => openPdf(page.index + 1)}
              >
                Next page
              </Button>
            </div>
          )}
          <img
            className="max-w-full"
            ref={image}
            alt={
              'Facility permit from ' + permit.issuer + (page ? ' · page ' + (page.index + 1) : '')
            }
          />
          {action.error && <p role="alert">{action.error}</p>}
          <Button variant="ghost" disabled={action.busy} onClick={closePreview}>
            Close document
          </Button>
        </Modal>
      )}
    </div>
  );
}
export default function DesktopPermits({ client, league, facilities, onSaved }) {
  const [permits, setPermits] = useState(null),
    [error, setError] = useState(''),
    [attempt, setAttempt] = useState(0),
    [edit, setEdit] = useState(undefined);
  useEffect(() => {
    let live = true;
    client
      .list(league.id)
      .then((result) => {
        if (result.revision !== league.revision)
          throw Error('The league changed while its permits were opening. Reload the league.');
        if (live) setPermits(result.permits);
      })
      .catch((cause) => {
        if (live) setError(cause.message || 'Could not load facility permits.');
      });
    return () => {
      live = false;
    };
  }, [client, league.id, league.revision, attempt]);
  const byId = new Map([...facilities.locations, ...facilities.fields].map((r) => [r.id, r.name]));
  return (
    <section className="card local-panel">
      <div className="local-row">
        <h2>Facility permits</h2>
        <Button
          variant="secondary"
          disabled={!byId.size || permits === null}
          onClick={() => setEdit(null)}
        >
          Add permit
        </Button>
      </div>
      {!byId.size && <p>Add a venue or field to attach a permit.</p>}
      {error ? (
        <>
          <p role="alert">{error}</p>
          <Button
            variant="secondary"
            onClick={() => {
              setError('');
              setAttempt((n) => n + 1);
            }}
          >
            Retry permits
          </Button>
          <Button variant="ghost" onClick={() => onSaved('League reloaded.')}>
            Reload league
          </Button>
        </>
      ) : permits === null ? (
        <p role="status">Reading permits…</p>
      ) : permits.length ? (
        <ul className="local-list">
          {permits.map((p) => (
            <li key={p.id}>
              <h3>
                {p.issuer}
                {p.permitNumber ? ' · ' + p.permitNumber : ''}
              </h3>
              <p>
                {p.validFrom} – {p.validTo} ·{' '}
                {[...p.locationIds, ...p.fieldIds].map((id) => byId.get(id) ?? id).join(', ')}
              </p>
              {p.notes && <p>{p.notes}</p>}
              <Button variant="ghost" size="sm" onClick={() => setEdit(p)}>
                Edit permit
              </Button>
              <PermitFiles permit={p} client={client} league={league} onSaved={onSaved} />
            </li>
          ))}
        </ul>
      ) : (
        <p>No facility permits saved.</p>
      )}
      {edit !== undefined && (
        <DesktopPermitEditor
          permit={edit}
          facilities={facilities}
          league={league}
          client={client}
          onClose={() => setEdit(undefined)}
          onSaved={onSaved}
        />
      )}
    </section>
  );
}
