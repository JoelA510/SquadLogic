import Papa from 'papaparse';
import { strFromU8, unzipSync } from 'fflate';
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
          'This workbook exceeds the supported expanded size or file count. Export the selected worksheet as CSV.'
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
      'Could not read the Excel workbook. Open it in your spreadsheet app and save it as .xlsx or export the selected worksheet as CSV.',
      { cause: error }
    );
  }
  if (!sheets.length || sheets.length > MAX_WORKSHEETS)
    throw new Error('Choose a workbook with between 1 and 128 worksheets.');
  const names = new Set(sheets.map(({ sheet }) => sheet));
  if (names.size !== sheets.length)
    throw new Error('Worksheets must have distinct names before import.');

  function selectCells(name) {
    const selected = sheets.find(({ sheet }) => sheet === name);
    if (!selected) throw new Error('Select a worksheet in this workbook.');
    const { data } = selected;
    if (!data.length || data.length > 10001 || data.some((row) => row.length > 1200))
      throw new Error(
        'The selected worksheet must contain a header, at most 10,000 records and at most 1,200 columns.'
      );
    return data.map((row) =>
      row.map((value) => (value instanceof Date ? new Date(value.getTime()) : value))
    );
  }
  // A vertical merge can assign one team to a whole field rather than two half fields.
  // Read only worksheet merge addresses and workbook relationships. Cell text stays in selectCells.
  function selectedMerges(name) {
    if (!names.has(name)) throw new Error('Select a worksheet in this workbook.');
    const getXml = (path) => {
      const part = unzipSync(bytes, { filter: (e) => e.name === path })[path];
      if (!part) return null;
      const xml = new DOMParser().parseFromString(strFromU8(part), 'application/xml');
      if (xml.getElementsByTagName('parsererror').length)
        throw new Error('The selected worksheet metadata is unreadable.');
      return xml;
    };
    const info = getXml('xl/workbook.xml');
    const sheet = Array.from(info?.getElementsByTagNameNS('*', 'sheet') ?? []).find(
      (el) => el.getAttribute('name') === name
    );
    const relation =
      sheet?.getAttributeNS(
        'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
        'id'
      ) ?? sheet?.getAttribute('r:id');
    const rels = getXml('xl/_rels/workbook.xml.rels');
    const rel = Array.from(rels?.getElementsByTagNameNS('*', 'Relationship') ?? []).find(
      (el) => el.getAttribute('Id') === relation
    );
    const target = rel?.getAttribute('Target') ?? '';
    const path = target.startsWith('/xl/') ? target.slice(1) : 'xl/' + target;
    if (
      rel?.getAttribute('TargetMode') === 'External' ||
      !/^xl\/worksheets\/[\w. -]+\.xml$/.test(path)
    )
      throw new Error('The selected worksheet has an unreadable local file reference.');
    const xml = getXml(path);
    if (!xml) throw new Error('The selected worksheet is missing.');
    return Array.from(xml.getElementsByTagNameNS('*', 'mergeCell'), (el) =>
      el.getAttribute('ref')
    ).filter(Boolean);
  }
  return {
    sheets: sheets.map(({ sheet, data }) => ({ name: sheet, rows: Math.max(0, data.length - 1) })),
    selectCells,
    selectedMerges,
    select(name) {
      // Keep the existing registration CSV civil-date conversion.
      return Papa.unparse(
        selectCells(name).map((row) =>
          row.map((value) => (value instanceof Date ? value.toISOString().slice(0, 10) : value))
        )
      );
    },
  };
}
