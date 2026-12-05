import FileDropArea from '../ui/FileDropArea.jsx';
import { useState } from 'react';
import Button from '../ui/Button.jsx';
import PreferenceImportPreview from '../preferences/PreferenceImportPreview.jsx';
import { prepareLocalPreferenceFile } from '../../lib/localPracticePreferenceClient.js';
import { importFileSizeProblem } from '../../utils/importFileLimits.js';
import { makeDedupeHeaderTransformer } from '../../utils/gotsportCanonicalizer.js';
import { useDesktopAction } from './useDesktopAction.js';

export default function DesktopPreferenceFile({
  snapshot,
  facilities,
  preferences,
  today,
  onPreview,
}) {
  const [book, setBook] = useState(null),
    [sheet, setSheet] = useState(''),
    [parsed, setParsed] = useState(null),
    [source, setSource] = useState('');
  const action = useDesktopAction();
  async function prepare(csv) {
    if (!today) throw Error('Choose a review date for the practice schedule.');
    const { default: Papa } = await import('papaparse');
    const result = Papa.parse(csv, {
      header: true,
      skipEmptyLines: 'greedy',
      transformHeader: makeDedupeHeaderTransformer(),
    });
    if (result.errors.length)
      throw Error('Could not read the preference file: ' + result.errors[0].message);
    setParsed(
      prepareLocalPreferenceFile({
        headers: result.meta.fields ?? [],
        rows: result.data,
        league: snapshot,
        facilities,
        preferences,
        today,
      })
    );
  }
  function select(file) {
    setParsed(null);
    setSheet('');
    setBook(null);
    setSource(file?.name ?? '');
    action.clearError();
    if (!file) return;
    void action.run(async () => {
      const problem = importFileSizeProblem(file);
      if (problem) throw Error(problem);
      if (/\.xlsx$/i.test(file.name)) {
        const { readRegistrationWorkbook } = await import('../../lib/registrationWorkbook.js');
        const workbook = await readRegistrationWorkbook(file);
        setBook(workbook);
        if (workbook.sheets.length === 1) setSheet(workbook.sheets[0].name);
      } else if (/\.csv$/i.test(file.name)) await prepare(await file.text());
      else throw Error('Choose a CSV file or Excel workbook.');
    });
  }
  return (
    <details>
      <summary>Import coach practice preferences</summary>
      <fieldset className="local-fields" disabled={action.busy}>
        <FileDropArea
          label="Preference file"
          help="Drop coach practice preferences as CSV or Excel, then review the matches before applying."
          accept=".csv,.xlsx"
          onFile={select}
          disabled={action.busy}
        />
        {book && (
          <>
            <label>
              Preference worksheet
              <select
                value={sheet}
                onChange={(e) => {
                  setSheet(e.target.value);
                  setParsed(null);
                }}
              >
                <option value="">Choose a worksheet</option>
                {book.sheets.map((s) => (
                  <option key={s.name}>{s.name}</option>
                ))}
              </select>
            </label>
            <Button
              disabled={!sheet}
              onClick={() => void action.run(() => prepare(book.select(sheet)))}
            >
              Read selected worksheet
            </Button>
          </>
        )}
        {parsed && (
          <>
            <p>
              {source}
              {sheet && ' · ' + sheet}
            </p>
            <PreferenceImportPreview
              preview={parsed.plan}
              ignoredColumns={parsed.file.ignoredColumns}
              serverRefused={parsed.file.refused}
              locationNames={new Map(facilities.locations.map((v) => [v.id, v.name]))}
            />
            {parsed.change && (
              <Button onClick={() => void action.run(() => onPreview(parsed.change))}>
                Review changes to saved rules
              </Button>
            )}
          </>
        )}
      </fieldset>
      {action.error && <p role="alert">{action.error}</p>}
    </details>
  );
}
