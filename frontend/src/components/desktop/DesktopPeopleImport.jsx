import FileDropArea from '../ui/FileDropArea.jsx';
import { useState } from 'react';
import { prepareLocalPeopleRows } from '../../lib/localPeopleImports.js';
import { importFileSizeProblem } from '../../utils/importFileLimits.js';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const labels = { coaches: 'Coach registrations', evaluations: 'Player evaluations' };
function cell(value) {
  if (value === null || value === undefined || value === '') return 'Empty';
  return Array.isArray(value) ? value.join(', ') || 'Empty' : String(value);
}
export default function DesktopPeopleImport({ kind, client, league, profile, onSaved }) {
  const [source, setSource] = useState(null);
  const [worksheet, setWorksheet] = useState('');
  const [review, setReview] = useState(null);
  const [confirmed, setConfirmed] = useState(false);
  const [picker, setPicker] = useState(0);
  const action = useDesktopAction();
  const isCoach = kind === 'coaches';
  function clear() {
    action.clearError();
    setSource(null);
    setWorksheet('');
    setReview(null);
    setConfirmed(false);
    setPicker((n) => n + 1);
  }
  async function preview(name, text, sourceLabel = name) {
    const { rows, warnings } = prepareLocalPeopleRows(kind, text);
    const method = isCoach ? 'previewCoaches' : 'previewEvaluations';
    const result = await client[method](league.id, league.seasonId, league.revision, rows);
    setReview({
      name,
      rows,
      sourceLabel,
      readWarnings: warnings,
      result,
      operationId: crypto.randomUUID(),
    });
  }
  function select(file) {
    clear();
    if (!file) return;
    void action.run(async () => {
      const problem = importFileSizeProblem(file);
      if (problem) throw new Error(problem);
      if (/\.xlsx$/i.test(file.name)) {
        const { readRegistrationWorkbook } = await import('../../lib/registrationWorkbook.js');
        const book = await readRegistrationWorkbook(file);
        setSource({ name: file.name, book });
        setWorksheet(book.sheets.length === 1 ? book.sheets[0].name : '');
      } else {
        if (!/\.csv$/i.test(file.name)) throw new Error('Choose a CSV or Excel workbook.');
        await preview(file.name, await file.text());
      }
    });
  }
  function apply() {
    if (review.result.updated > 0 && !confirmed) {
      setConfirmed(true);
      return;
    }
    void action.run(async () => {
      const method = isCoach ? 'applyCoaches' : 'applyEvaluations';
      const result = await client[method](
        league.id,
        league.seasonId,
        league.revision,
        review.rows,
        review.operationId,
        review.result.previewToken,
        review.sourceLabel
      );
      onSaved(
        labels[kind] +
          ' saved. Added ' +
          result.created +
          ', updated ' +
          result.updated +
          ' and left ' +
          result.unmatched +
          ' unmatched.'
      );
    });
  }
  return (
    <section className="card local-panel">
      <h2>{labels[kind]}</h2>
      <FileDropArea
        label={isCoach ? 'Coach file' : 'Evaluation file'}
        help={
          isCoach
            ? 'Drop a coach registration CSV or Excel workbook here. Review coach names and email matches before saving.'
            : 'Drop a player evaluation CSV or Excel workbook here. Review player matches and ratings before saving.'
        }
        accept=".csv,.xlsx"
        onFile={select}
        key={picker}
        disabled={action.busy}
      />
      {source && (
        <>
          <label>
            {isCoach ? 'Coach worksheet' : 'Evaluation worksheet'}
            <select
              disabled={action.busy}
              value={worksheet}
              onChange={(e) => {
                setWorksheet(e.target.value);
                setReview(null);
                setConfirmed(false);
                action.clearError();
              }}
            >
              <option value="">Choose a worksheet</option>
              {source.book.sheets.map((s) => (
                <option key={s.name} value={s.name}>
                  {s.name} · {s.rows} data rows
                </option>
              ))}
            </select>
          </label>
          {!review && (
            <Button
              variant="secondary"
              disabled={action.busy || !worksheet}
              onClick={() =>
                void action.run(() =>
                  preview(
                    source.name + ' · ' + worksheet,
                    source.book.select(worksheet),
                    source.name
                  )
                )
              }
            >
              Preview worksheet
            </Button>
          )}
        </>
      )}
      {review && (
        <>
          <h3>Review {review.name}</h3>
          <p>
            {review.result.created} new · {review.result.updated} changed ·{' '}
            {review.result.unchanged} unchanged · {review.result.unmatched} unmatched
          </p>
          {(review.readWarnings.length > 0 || review.result.warnings.length > 0) && (
            <details open>
              <summary>Import warnings</summary>
              <ul>
                {review.readWarnings.map((w) => (
                  <li key={w}>{w}</li>
                ))}
                {review.result.warnings.map((w, i) => (
                  <li key={i}>
                    Import row {w.row} ·{' '}
                    {w.code === 'unmatched-child'
                      ? 'Child registration was not matched.'
                      : 'Player registration was not matched.'}
                  </li>
                ))}
              </ul>
            </details>
          )}
          {review.result.changes.length > 0 && (
            <details open>
              <summary>Changes to saved records</summary>
              <ul>
                {review.result.changes.map((change) => (
                  <li key={change.id}>
                    <strong>{change.name}</strong>
                    {change.previousActor && (
                      <p>
                        Previous edit by{' '}
                        {change.previousActor === profile.id ? profile.name : change.previousActor}
                        {change.previousAt && ' · ' + new Date(change.previousAt).toLocaleString()}
                      </p>
                    )}
                    <ul>
                      {change.fields.map((f) => (
                        <li key={f.field}>
                          {f.field} · {cell(f.before)} → {cell(f.after)}
                        </li>
                      ))}
                    </ul>
                  </li>
                ))}
              </ul>
            </details>
          )}
          {confirmed && (
            <p role="alert">
              Applying these values will replace the reviewed fields on {review.result.updated}{' '}
              saved records in {league.name}, {league.seasonName}.
            </p>
          )}
          <div className="local-actions">
            <Button
              disabled={action.busy || review.result.updated + review.result.created === 0}
              onClick={apply}
            >
              {confirmed ? 'Confirm changes' : 'Import ' + kind}
            </Button>
            <Button variant="secondary" disabled={action.busy} onClick={clear}>
              Cancel import
            </Button>
          </div>
        </>
      )}
      {action.busy && <p role="status">Reading {kind}…</p>}
      {action.error && (
        <>
          <p role="alert">{action.error}</p>
          <Button
            variant="secondary"
            onClick={() => onSaved('Reopen the file to review the current season.')}
          >
            Reload season
          </Button>
        </>
      )}
    </section>
  );
}
