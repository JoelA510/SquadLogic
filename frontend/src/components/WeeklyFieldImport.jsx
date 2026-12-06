import { useState } from 'react';
import Papa from 'papaparse';
import { planWeeklyFieldImport, weeklyFieldColumns } from '@squadlogic/core/fieldAdmin/index.js';
import Button from './ui/Button.jsx';
import FileDropArea from './ui/FileDropArea.jsx';
import { useDesktopAction } from './desktop/useDesktopAction.js';
import { readWeeklyFieldRows } from '../utils/weeklyFieldFile.js';
import { importFileSizeProblem } from '../utils/importFileLimits.js';

function countLabel(count, word) {
  return count + ' ' + word + (count === 1 ? '' : 's');
}

function windowRows(matrix) {
  const [headers, ...cells] = matrix;
  if (!headers || headers.some((header) => typeof header !== 'string' || !header.trim()))
    throw new Error('Give every column on the first row a header.');
  if (
    cells.some(
      (row) =>
        row.length > headers.length && row.slice(headers.length).some((x) => String(x ?? '').trim())
    )
  )
    throw new Error('A field row has more values than headers.');
  return readWeeklyFieldRows(
    headers,
    cells.map((values) => Object.fromEntries(headers.map((header, i) => [header, values[i]])))
  );
}

export default function WeeklyFieldImport({ snapshot, client, onSaved }) {
  const { league, divisions } = snapshot;
  const action = useDesktopAction();
  const [downloadNotice, setDownloadNotice] = useState('');
  const [book, setBook] = useState(null);
  const [sheet, setSheet] = useState('');
  const [source, setSource] = useState('');
  const [review, setReview] = useState(null);
  const [confirmed, setConfirmed] = useState(false);
  const [excluded, setExcluded] = useState([]);
  const [rows, setRows] = useState(null);
  async function compare(input, omit = []) {
    setConfirmed(false);
    setReview(null);
    const facilities = await client.readFacilities(league.id, league.seasonId);
    if (facilities.revision !== league.revision)
      throw new Error('The league changed. Reopen the import to review the current fields.');
    const plan = planWeeklyFieldImport(
      input.filter((row) => !omit.includes(row.line)),
      league,
      divisions,
      facilities,
      () => crypto.randomUUID()
    );
    const edits = plan.changes.map(({ line, action: kind, record }) => ({
      line,
      newId: kind === 'add' ? record.id : null,
      record: { ...record, id: kind === 'add' ? null : record.id },
    }));
    const remote = edits.length
      ? await client.previewFieldTemplate(league.id, league.seasonId, league.revision, edits)
      : { blocked: [], previewToken: null };
    setReview({
      ...plan,
      ...remote,
      edits,
      operationId: crypto.randomUUID(),
      revision: league.revision,
    });
  }
  function choose(file) {
    setReview(null);
    setRows(null);
    setBook(null);
    setExcluded([]);
    setConfirmed(false);
    action.clearError();
    setSource(file?.name ?? '');
    if (!file) return;
    void action.run(async () => {
      const problem = importFileSizeProblem(file);
      if (problem) throw new Error(problem);
      if (/\.xlsx$/i.test(file.name)) {
        const { readRegistrationWorkbook } = await import('../lib/registrationWorkbook.js');
        const next = await readRegistrationWorkbook(file);
        setBook(next);
        setSheet(next.sheets[0].name);
        return;
      }
      if (!/\.csv$/i.test(file.name))
        throw new Error('Choose a CSV or Excel .xlsx field template.');
      const parsed = Papa.parse(await file.text(), { skipEmptyLines: 'greedy' });
      if (parsed.errors.length)
        throw new Error('The field CSV could not be read: ' + parsed.errors[0].message);
      const mapped = windowRows(parsed.data);
      setRows(mapped);
      await compare(mapped);
    });
  }
  function download(format) {
    void action.run(async () => {
      setDownloadNotice('');
      if (client.saveWeeklyTemplate) {
        const receipt = await client.saveWeeklyTemplate(format);
        if (receipt.status === 'saved') setDownloadNotice('Saved ' + receipt.fileName + '.');
        return;
      }
      const name = 'squadlogic-weekly-fields.' + format;
      const anchor = document.createElement('a');
      anchor.href = '/templates/' + name;
      anchor.download = name;
      document.body.appendChild(anchor);
      try {
        anchor.click();
      } finally {
        anchor.remove();
      }
    });
  }
  const refused = review
    ? [
        ...new Set([
          ...review.rows.filter((r) => r.errors.length).map((r) => r.line),
          ...review.blocked.map((r) => r.line),
        ]),
      ]
    : [];
  return (
    <section aria-labelledby="weekly-fields-title" className="card local-panel">
      <h2 id="weekly-fields-title">Weekly field availability</h2>
      <p>
        Enter one field window per weekday. Game windows repeat on matching dates within this
        season. Review the venues, fields and slots before saving.
      </p>
      <div className="local-actions">
        <Button variant="secondary" disabled={action.busy} onClick={() => download('csv')}>
          Download CSV template
        </Button>
        <Button variant="secondary" disabled={action.busy} onClick={() => download('xlsx')}>
          Download Excel template
        </Button>
      </div>
      {downloadNotice && <p role="status">{downloadNotice}</p>}
      <details>
        <summary>Template column guide</summary>
        <dl>
          {weeklyFieldColumns.map(([id, label, help]) => (
            <div key={id}>
              <dt>{label}</dt>
              <dd>{help}</dd>
            </div>
          ))}
        </dl>
      </details>
      <FileDropArea
        label="Weekly field file"
        help="Choose a CSV or Excel workbook."
        accept=".csv,.xlsx"
        onFile={choose}
        disabled={action.busy}
      />
      {book && (
        <div className="local-fields">
          <label>
            Field worksheet
            <select
              value={sheet}
              disabled={action.busy}
              onChange={(e) => {
                setSheet(e.target.value);
                setReview(null);
                setExcluded([]);
              }}
            >
              {book.sheets.map((s) => (
                <option key={s.name} value={s.name}>
                  {s.name}
                </option>
              ))}
            </select>
          </label>
          <Button
            disabled={action.busy}
            onClick={() =>
              void action.run(async () => {
                const mapped = windowRows(book.selectCells(sheet));
                setRows(mapped);
                setExcluded([]);
                await compare(mapped);
              })
            }
          >
            Preview worksheet
          </Button>
        </div>
      )}
      {review && (
        <section aria-label="Weekly field import review">
          <h3>Review {source}</h3>
          <p>
            {countLabel(review.changes.length, 'change')} to save.{' '}
            {countLabel(excluded.length, 'row')} excluded.
          </p>
          <ol>
            {review.rows.map((r) => (
              <li key={r.line}>
                <strong>Row {r.line}</strong>{' '}
                {r.value &&
                  r.value.venue +
                    ' · ' +
                    r.value.field +
                    ' · ' +
                    r.value.day +
                    ' ' +
                    r.value.start +
                    '–' +
                    r.value.end}
                {[
                  ...r.errors,
                  ...r.warnings,
                  ...review.blocked.filter((b) => b.line === r.line).map((b) => b.reason),
                ].map((msg, i) => (
                  <p key={i}>{msg}</p>
                ))}
                {r.records.length > 0 && (
                  <ul>
                    {r.records.map(({ record, before, action: disposition }) => (
                      <li key={record.id}>
                        {disposition} ·{' '}
                        {
                          {
                            location: 'Venue',
                            field: 'Field',
                            practiceSlot: 'Practice window',
                            gameSlot: 'Game window',
                          }[record.kind]
                        }{' '}
                        ·{' '}
                        {record.name ??
                          (record.slot_date ?? record.day_of_week) +
                            ' ' +
                            record.start_time +
                            '–' +
                            record.end_time}
                        {disposition === 'add' && (
                          <ul>
                            {record.kind === 'location' && (
                              <li>
                                Lighting ·{' '}
                                {record.lighting_available == null
                                  ? 'Unspecified'
                                  : record.lighting_available
                                    ? 'Yes'
                                    : 'No'}
                              </li>
                            )}
                            {record.kind === 'field' && (
                              <>
                                <li>Surface · {record.surface_type ?? 'Unspecified'}</li>
                                <li>Size · {record.size ?? 'Unspecified'}</li>
                                <li>
                                  Field equipment ·{' '}
                                  {record.equipment === 'practice_only'
                                    ? 'Practice only'
                                    : 'Game equipment'}
                                </li>
                                <li>Half fields · {record.supports_halves ? 'Yes' : 'No'}</li>
                              </>
                            )}
                            {(record.kind === 'practiceSlot' || record.kind === 'gameSlot') && (
                              <li>
                                Division ·{' '}
                                {divisions.find((division) => division.id === record.division_id)
                                  ?.name ?? 'All divisions'}
                              </li>
                            )}
                          </ul>
                        )}
                        {disposition === 'change' && (
                          <ul>
                            {Object.keys(record)
                              .filter((k) => (record[k] ?? null) !== (before[k] ?? null))
                              .map((k) => (
                                <li key={k}>
                                  {k.replaceAll('_', ' ')} · {String(before[k] ?? 'Unspecified')} →{' '}
                                  {String(record[k] ?? 'Unspecified')}
                                </li>
                              ))}
                          </ul>
                        )}
                      </li>
                    ))}
                  </ul>
                )}
              </li>
            ))}
          </ol>
          {refused.length > 0 && (
            <Button
              variant="secondary"
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  const omit = [...excluded, ...refused];
                  setExcluded(omit);
                  await compare(rows, omit);
                })
              }
            >
              Exclude refused rows and review again
            </Button>
          )}
          {!!review.edits.length && !refused.length && (
            <>
              <label>
                <input
                  type="checkbox"
                  checked={confirmed}
                  onChange={(e) => setConfirmed(e.target.checked)}
                />{' '}
                I reviewed the affected fields, existing values and availability changes.
              </label>
              <Button
                disabled={!confirmed || action.busy || !review.previewToken}
                onClick={() =>
                  void action.run(async () => {
                    const receipt = await client.applyFieldTemplate(
                      league.id,
                      league.seasonId,
                      review.revision,
                      review.edits,
                      review.previewToken,
                      review.operationId
                    );
                    setReview(null);
                    setBook(null);
                    setRows(null);
                    onSaved('Field import saved ' + countLabel(receipt.applied, 'change') + '.');
                  })
                }
              >
                Apply field import
              </Button>
            </>
          )}
          <Button
            variant="secondary"
            disabled={action.busy}
            onClick={() => {
              setReview(null);
              setBook(null);
              setRows(null);
              setExcluded([]);
            }}
          >
            Cancel import
          </Button>
        </section>
      )}
      {action.error && <p role="alert">{action.error}</p>}
    </section>
  );
}
