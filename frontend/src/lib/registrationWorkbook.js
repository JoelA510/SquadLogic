import Papa from 'papaparse';
import { unzipSync } from 'fflate';
import readExcelFile from 'read-excel-file/browser';
import { importFileSizeProblem } from '../utils/importFileLimits.js';

const DEFAULT_MAX_INFLATED = 64 * 1024 * 1024;
const MAX_ENTRIES = 2000;
const MAX_WORKSHEETS = 128;

function inspectArchive(bytes, limit) {
  let entries = 0;
  let total = 0;
  let workbook = false;
  // fflate's directory filter runs before inflation. Refusing every member
  // lets us measure the workbook without decompressing it a second time.
  unzipSync(bytes, {
    filter: (entry) => {
      entries += 1;
      total += entry.originalSize;
      if (entries > MAX_ENTRIES || total > limit) {
        throw new RangeError(
          'This workbook exceeds the supported expanded size or file count. Export the registration worksheet as CSV.'
        );
      }
      if (entry.name === 'xl/workbook.xml') workbook = true;
      return false;
    },
  });
  if (!workbook) throw new Error('The selected file does not contain an Excel workbook.');
}

/** Read transient worksheet data from a user-selected .xlsx. Nothing here writes source cells to disk. */
export async function readRegistrationWorkbook(
  file,
  { maxInflatedBytes = DEFAULT_MAX_INFLATED } = {}
) {
  const problem = importFileSizeProblem(file);
  if (problem) throw new Error(problem);
  if (!file || !/\.xlsx$/i.test(file.name)) throw new Error('Choose an Excel .xlsx workbook.');
  const bytes = new Uint8Array(await file.arrayBuffer());
  let sheets;
  try {
    inspectArchive(bytes, maxInflatedBytes);
    // A registration ID can exceed the integer precision of a JavaScript number.
    // Date-formatted cells still become dates; retain the stored digits for other numbers.
    sheets = await readExcelFile(bytes, {
      trim: false,
      parseNumber: (raw) => {
        const value = Number(raw);
        return Number.isSafeInteger(value) && !/^0\d/.test(raw) ? String(value) : raw;
      },
    });
  } catch (error) {
    if (error instanceof RangeError) throw error;
    throw new Error(
      'Could not read the Excel workbook. Open it in your spreadsheet app and save it as .xlsx or export the registration worksheet as CSV.',
      { cause: error }
    );
  }
  if (!sheets.length || sheets.length > MAX_WORKSHEETS)
    throw new Error('Choose a workbook with between 1 and 128 worksheets.');
  const names = new Set(sheets.map(({ sheet }) => sheet));
  if (names.size !== sheets.length)
    throw new Error('Worksheets must have distinct names before import.');

  return {
    sheets: sheets.map(({ sheet, data }) => ({ name: sheet, rows: Math.max(0, data.length - 1) })),
    select(name) {
      const selected = sheets.find(({ sheet }) => sheet === name);
      if (!selected) throw new Error('Select a worksheet in this workbook.');
      const { data } = selected;
      if (!data.length || data.length > 10001 || data.some((row) => row.length > 1200))
        throw new Error(
          'The registration worksheet must contain a header, at most 10,000 records and at most 1,200 columns.'
        );
      // Excel dates represent civil dates. Keep the UTC date (including leap days)
      // and quoted cell boundaries when handing the selection to the CSV importer.
      const values = data.map((row) =>
        row.map((value) => (value instanceof Date ? value.toISOString().slice(0, 10) : value))
      );
      return Papa.unparse(values);
    },
  };
}
