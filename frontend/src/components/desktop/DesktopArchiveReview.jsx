import { useState } from 'react';
import Button from '../ui/Button.jsx';

function display(value) {
  if (value == null) return 'Empty';
  if (typeof value === 'object' && Array.isArray(value.sample) && Number.isInteger(value.count))
    return (
      value.count +
      ' entries' +
      (value.sample.length ? ' · ' + value.sample.map(display).join(', ') : '')
    );
  if (typeof value === 'object' && Array.isArray(value.fields)) return value.fields.join(', ');
  return typeof value === 'object' ? JSON.stringify(value) : String(value);
}
const PAGE_SIZE = 20;

export default function DesktopArchiveReview({
  preview,
  mode,
  destination,
  chosen,
  setChosen,
  step,
  setStep,
  busy,
  onApply,
  onCancel,
  profile,
  copyName,
  changeCopyName,
  connectionLabel = '',
  // Earlier facility documents this transfer leaves in the local league. The
  // administrator confirms them before an upload runs.
  documents = [],
  acknowledged = false,
  // The no-op takes the value so this prop keeps the setter's own shape: a caller with no
  // withheld documents never renders the checkbox, but the types must still agree.
  setAcknowledged = (_confirmed) => {},
}) {
  const [page, setPage] = useState(0);
  const [conflictsOnly, setConflictsOnly] = useState(preview.conflicts.length > 0);
  const records = conflictsOnly ? preview.changes.filter((item) => item.conflict) : preview.changes;
  const changeChoice = (id) =>
    setChosen(chosen.includes(id) ? chosen.filter((value) => value !== id) : [...chosen, id]);
  const actor = (value) => (value === profile.id ? profile.name : value || 'Unrecorded');
  // One permit can leave several documents behind, and several permits can
  // leave documents of the same name.
  const permitsAffected = new Set(documents.map((file) => file.permitLineage)).size;
  const sharedNames = new Set(
    documents.map((file) => file.name).filter((name, index, all) => all.indexOf(name) !== index)
  );
  const overwrite =
    mode === 'update' &&
    preview.changes.some(
      (row) =>
        !row.blockedReason &&
        !['add', 'unchanged'].includes(row.action) &&
        (!row.conflict || chosen.includes(row.id))
    );
  return (
    <div className="local-fields">
      <h3>
        {preview.source.leagueName} · revision {preview.source.revision}
      </h3>
      {connectionLabel ? (
        <p>{connectionLabel}</p>
      ) : (
        <>
          <p>
            {preview.fileName} · exported {preview.source.exportedAt} by SquadLogic{' '}
            {preview.source.applicationVersion}
          </p>
          <details>
            <summary>File digest</summary>
            <code>{preview.sha256}</code>
          </details>
        </>
      )}
      {mode === 'copy' && (
        <label>
          Name for this local copy
          <input
            maxLength={120}
            disabled={busy}
            value={copyName}
            placeholder={preview.source.leagueName + ' (copy)'}
            onChange={(e) => changeCopyName(e.target.value)}
          />
          <span className="local-caption">
            Leave blank to assign the next available copy name on this profile.
          </span>
        </label>
      )}
      <p>
        {Object.entries(preview.counts)
          .map(([kind, count]) => kind + ' ' + count)
          .join(' · ')}
      </p>
      {step === 'confirm' ? (
        <>
          <h3>Confirm changes to {destination}</h3>
          <p>
            This applies the reviewed changes, including any listed removals. {chosen.length}{' '}
            conflicting {chosen.length === 1 ? 'record will' : 'records will'} use incoming changes.{' '}
            {preview.conflicts.length - chosen.length} will keep their current values.
          </p>
          {chosen.length > 0 && (
            <ul>
              {preview.changes
                .filter((item) => chosen.includes(item.id))
                .map((item) => (
                  <li key={item.id}>
                    {item.kind} · {item.label}
                  </li>
                ))}
            </ul>
          )}
          {documents.length > 0 && (
            <section>
              <h4>Earlier facility documents stay on this PC</h4>
              <p>
                {destination} receives only the document each permit has attached now. These{' '}
                {documents.length} earlier {documents.length === 1 ? 'document' : 'documents'} from{' '}
                {permitsAffected} {permitsAffected === 1 ? 'permit' : 'permits'} remain in this
                profile&apos;s encrypted league and in its league files, and are not sent:
              </p>
              <ul>
                {documents.map((file) => (
                  <li key={file.permitLineage + file.sha256}>
                    {file.name} · {Math.ceil(file.byteLength / 1024)} KB · {file.issuer}
                    {file.permitNumber ? ' #' + file.permitNumber : ''}
                    {/* Two documents can share a name; the digest tells them apart. */}
                    {sharedNames.has(file.name) ? ' · ' + file.sha256.slice(0, 8) : ''}
                  </li>
                ))}
              </ul>
              <label>
                <input
                  type="checkbox"
                  checked={acknowledged}
                  disabled={busy}
                  onChange={(event) => setAcknowledged(event.target.checked)}
                />{' '}
                I have reviewed the {documents.length === 1 ? 'document' : 'documents'} that stay on
                this PC
              </label>
            </section>
          )}
          <div className="local-actions">
            <Button disabled={busy} variant="secondary" onClick={() => setStep('review')}>
              Back to changes
            </Button>
            <Button
              disabled={busy || (documents.length > 0 && !acknowledged)}
              variant={overwrite ? 'danger' : 'primary'}
              onClick={onApply}
            >
              {overwrite
                ? 'Confirm reviewed overwrites'
                : connectionLabel
                  ? 'Confirm sync'
                  : 'Confirm import'}
            </Button>
          </div>
        </>
      ) : (
        <>
          <h3>
            {mode === 'copy' ? 'Review independent copy' : 'Review changes to ' + destination}
          </h3>
          <p>
            {preview.changes.length} changed records · {preview.conflicts.length} conflicts
          </p>
          {preview.conflicts.length > 0 && (
            <>
              <p>
                Conflicting records keep their current values unless you select the incoming
                changes.
              </p>
              <label className="local-check">
                <input
                  type="checkbox"
                  checked={conflictsOnly}
                  onChange={(e) => {
                    setConflictsOnly(e.target.checked);
                    setPage(0);
                  }}
                />
                Show conflicts only
              </label>
            </>
          )}
          {records.slice(page * PAGE_SIZE, (page + 1) * PAGE_SIZE).map((row) => (
            <div key={row.id} className="local-fields">
              <details>
                <summary>
                  {
                    {
                      add: 'Add',
                      update: 'Update',
                      remove: 'Remove',
                      delete: 'Remove',
                      unchanged: 'Already current',
                      restore: 'Restore',
                    }[row.action]
                  }{' '}
                  {row.kind} · {row.label}
                  {row.conflict ? ' (conflict)' : ''}
                </summary>
                {row.fields.length > 0 && (
                  <ul>
                    {row.fields.map((entry) => (
                      <li key={entry.field}>
                        <strong>{entry.field}</strong> · Current {display(entry.before)} → Incoming{' '}
                        {display(entry.incoming)}
                        {entry.conflict ? ' (conflict)' : ''}
                      </li>
                    ))}
                  </ul>
                )}
                {row.action !== 'add' && (
                  <p>
                    Current editor · {actor(row.previousActor)}
                    {row.previousAt ? ' · ' + row.previousAt : ''}
                  </p>
                )}
                {(row.actor || row.at) && (
                  <p>
                    {row.actorOrigin === 'server' ? 'Organization editor' : 'Source editor'} ·{' '}
                    {actor(row.actor)}
                    {row.at ? ' · ' + row.at : ''}
                    {row.actorOrigin === 'archive' ? ' · recorded by the sending copy' : ''}
                  </p>
                )}
              </details>
              {row.blockedReason && <p>{row.blockedReason}</p>}
              {row.conflict && !row.blockedReason && (
                <label className="local-check">
                  <input
                    type="checkbox"
                    checked={chosen.includes(row.id)}
                    onChange={() => changeChoice(row.id)}
                  />
                  Use incoming changes for {row.kind} {row.label}
                </label>
              )}
            </div>
          ))}
          {records.length > PAGE_SIZE && (
            <nav className="local-actions" aria-label="Archive change pages">
              <Button variant="secondary" disabled={page === 0} onClick={() => setPage(page - 1)}>
                Previous
              </Button>
              <span>
                Page {page + 1} of {Math.ceil(records.length / PAGE_SIZE)}
              </span>
              <Button
                variant="secondary"
                disabled={(page + 1) * PAGE_SIZE >= records.length}
                onClick={() => setPage(page + 1)}
              >
                Next
              </Button>
            </nav>
          )}
          <div className="local-actions">
            <Button
              disabled={busy}
              onClick={() => {
                if (mode === 'update') setStep('confirm');
                else onApply();
              }}
            >
              {mode === 'copy' ? 'Create independent copy' : 'Continue to confirmation'}
            </Button>
          </div>
        </>
      )}
      <Button variant="ghost" disabled={busy} onClick={onCancel}>
        {connectionLabel ? 'Cancel sync' : 'Cancel import'}
      </Button>
    </div>
  );
}
