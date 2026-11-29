import { useState } from 'react';
import { prepareLocalRegistrations } from '../../lib/localLeagueRegistrations.js';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

function displayValue(value) {
  return value === null || value === undefined || value === '' ? 'Empty' : String(value);
}

export default function DesktopRegistrationImport({ client, snapshot, profile, onSaved }) {
  const [review, setReview] = useState(null);
  const [confirmation, setConfirmation] = useState(false);
  const [pickerVersion, setPickerVersion] = useState(0);
  const action = useDesktopAction();
  const { league } = snapshot;

  function clear() {
    setReview(null);
    setConfirmation(false);
    setPickerVersion((n) => n + 1);
    action.clearError();
  }
  function choose(file) {
    setReview(null);
    setConfirmation(false);
    action.clearError();
    if (!file) return;
    void action.run(async () => {
      const { rows, warnings } = await prepareLocalRegistrations(file, snapshot);
      const result = await client.previewRegistrations(league.id, league.revision, rows);
      setReview({
        fileName: file.name,
        rows,
        warnings,
        ...result,
        operationId: crypto.randomUUID(),
      });
    });
  }
  function apply() {
    if (review.updated > 0 && !confirmation) {
      setConfirmation(true);
      return;
    }
    void action.run(async () => {
      const result = await client.applyRegistrations(
        league.id,
        league.revision,
        review.rows,
        review.operationId,
        review.previewToken
      );
      onSaved(
        'Registrations saved. Added ' + result.created + ' and updated ' + result.updated + '.'
      );
    });
  }
  return (
    <section className="card local-panel" aria-labelledby="registration-title">
      <h2 id="registration-title">Player registrations</h2>
      <label>
        Registration file
        <input
          key={pickerVersion}
          type="file"
          accept=".csv,text/csv"
          disabled={action.busy}
          aria-describedby="local-registration-help"
          onChange={(e) => choose(e.target.files?.[0])}
        />
      </label>
      <p id="local-registration-help" className="local-caption">
        Choose a GotSport player CSV to review changes for this season. Birth dates are used to
        calculate age and discarded.
      </p>
      {review && (
        <>
          <h3>Review {review.fileName}</h3>
          <p>
            {review.created} new · {review.updated} changed · {review.unchanged} unchanged
          </p>
          {review.warnings.length > 0 && (
            <details>
              <summary>{review.warnings.length} import warnings</summary>
              <ul>
                {review.warnings.map((warning) => (
                  <li key={warning}>{warning}</li>
                ))}
              </ul>
            </details>
          )}
          {review.changes.length > 0 && (
            <details open>
              <summary>Changes to existing players</summary>
              <ul>
                {review.changes.map((change) => (
                  <li key={change.playerId}>
                    <strong>{change.name}</strong>
                    {change.previousActor && (
                      <p>
                        Previous edit by{' '}
                        {change.previousActor === profile.id ? profile.name : change.previousActor}
                        {change.previousAt && (
                          <>
                            {' '}
                            ·{' '}
                            <time dateTime={change.previousAt}>
                              {new Date(change.previousAt).toLocaleString()}
                            </time>
                          </>
                        )}
                      </p>
                    )}
                    <ul>
                      {change.fields.map(({ field, before, after }) => (
                        <li key={field}>
                          {field.replaceAll('_', ' ')}: {displayValue(before)} →{' '}
                          {displayValue(after)}
                        </li>
                      ))}
                    </ul>
                  </li>
                ))}
              </ul>
            </details>
          )}
          {confirmation && (
            <p role="alert">
              Importing into {league.name}, {league.seasonName}, will change {review.updated}{' '}
              existing player records. Confirm to use the reviewed values.
            </p>
          )}
          <div className="local-actions">
            <Button disabled={action.busy || review.created + review.updated === 0} onClick={apply}>
              {confirmation ? 'Confirm player changes' : 'Import players'}
            </Button>
            <Button variant="secondary" disabled={action.busy} onClick={clear}>
              Cancel import
            </Button>
          </div>
        </>
      )}
      {action.busy && <p role="status">Processing registrations…</p>}
      {action.error && (
        <>
          <p role="alert">{action.error}</p>
          <Button
            variant="secondary"
            onClick={() =>
              onSaved('Choose the file again to review it against the current season.')
            }
          >
            Reload season
          </Button>
        </>
      )}
    </section>
  );
}
