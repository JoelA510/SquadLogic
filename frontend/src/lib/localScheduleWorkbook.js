import Papa from 'papaparse';
import {
  SCHEDULE_IMPORT_COLUMNS,
  parseScheduleTime,
} from '@squadlogic/core/scheduleImport/parseRows.js';
import { PRACTICE_IMPORT_COLUMNS } from '@squadlogic/core/practiceImport/parseRows.js';
import { importFileSizeProblem } from '../utils/importFileLimits.js';

const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const word = (value) => String(value ?? '').trim();
const normal = (value) =>
  word(value)
    .toLowerCase()
    .replace(/[\s_-]+/g, ' ');
const gameAliases = {
  'Game ID': ['match id', 'game number'],
  'Start Time': ['kickoff', 'start', 'kick off'],
  'End Time': ['end'],
  Length: ['game length w/half', 'game length', 'length (minutes)', 'duration'],
  Venue: ['campus', 'location'],
  'Home Team': ['home'],
  'Away Team': ['away', 'visitor', 'visiting team'],
};
const practiceAliases = {
  Start: ['start time'],
  End: ['end time'],
  Day: ['weekday', 'day of week'],
  Location: ['venue', 'campus'],
  Subunit: ['half', 'side'],
};

/** A clock is a civil cell: Excel may expose a time as a fractional day or a Date anchored to 1899. */
function civilTime(value) {
  if (value instanceof Date) return value.toISOString().slice(11, 16);
  const t = word(value);
  if (/^(?:0(?:\.\d+)?)$/.test(t)) {
    const m = Math.round(Number(t) * 1440);
    if (m < 1440)
      return [Math.floor(m / 60), m % 60].map((v) => String(v).padStart(2, '0')).join(':');
  }
  return t;
}
function clockMinutes(value) {
  const t = civilTime(value),
    parsed = parseScheduleTime(t);
  if (parsed === null) return null;
  return parsed;
}
function civilCell(value, column) {
  if (['Start', 'End', 'Start Time', 'End Time'].includes(column)) return civilTime(value);
  if (value instanceof Date) return value.toISOString().slice(0, 10);
  const t = word(value);
  if (column === 'Length') {
    const full =
      t.match(/\((\d+)\s*(?:min|minutes)\)\s*$/i) ??
      t.match(/^(\d+)\s*min(?:ute)?s?(?:\s+session)?$/i);
    if (full) return full[1];
  }
  return t;
}
export async function openLocalScheduleFile(file) {
  const problem = importFileSizeProblem(file);
  if (problem) throw Error(problem);
  if (/\.xlsx$/i.test(file.name)) {
    const { readRegistrationWorkbook } = await import('./registrationWorkbook.js');
    return readRegistrationWorkbook(file);
  }
  if (!/\.csv$/i.test(file.name)) throw Error('Choose a CSV file or an Excel .xlsx workbook.');
  const parsed = Papa.parse(await file.text(), { skipEmptyLines: false });
  if (parsed.errors.some((e) => e.code !== 'UndetectableDelimiter'))
    throw Error('The CSV could not be read. Check its quoting and delimiter.');
  const cells = parsed.data;
  if (cells.length > 10001 || cells.some((r) => r.length > 1200))
    throw Error('This file exceeds the supported row or column count.');
  return {
    sheets: [{ name: file.name, rows: Math.max(0, cells.length - 1) }],
    selectCells: () => cells,
    selectedMerges: () => [],
  };
}
export function scheduleColumnNames(kind) {
  return Object.values(kind === 'games' ? SCHEDULE_IMPORT_COLUMNS : PRACTICE_IMPORT_COLUMNS);
}
export function proposeScheduleColumns(kind, heading) {
  const aliases = kind === 'games' ? gameAliases : practiceAliases;
  return Object.fromEntries(
    scheduleColumnNames(kind).map((c) => {
      const matches = heading
        .map((value, i) =>
          [c, ...(aliases[c] ?? [])].some((n) => normal(n) === normal(value)) ? i : -1
        )
        .filter((i) => i >= 0);
      return [c, matches.length === 1 ? matches[0] : -1];
    })
  );
}
export function flatScheduleRows(kind, cells, headerIndex, mapping) {
  if (!Number.isSafeInteger(headerIndex) || headerIndex < 0 || headerIndex >= cells.length)
    throw Error('Choose a header row in this worksheet.');
  const headings = cells[headerIndex],
    columns = scheduleColumnNames(kind).filter(
      (c) => Number.isInteger(mapping[c]) && mapping[c] >= 0
    );
  if (
    columns.some((c) => mapping[c] >= headings.length) ||
    new Set(columns.map((c) => mapping[c])).size !== columns.length
  )
    throw Error('Choose a different source column for each mapped field.');
  const rows = [],
    positions = [];
  for (const [offset, source] of cells.slice(headerIndex + 1).entries()) {
    const row = Object.fromEntries(columns.map((c) => [c, civilCell(source[mapping[c]], c)]));
    if (Object.values(row).some(Boolean)) {
      rows.push(row);
      positions.push({ key: headerIndex + offset + 2, label: 'Row ' + (headerIndex + offset + 2) });
    }
  }
  return { headers: columns, rows, positions };
}
function gridCell(address) {
  const match = /^([A-Z]+)(\d+)$/.exec(address);
  if (!match) return null;
  let col = 0;
  for (const ch of match[1]) col = col * 26 + ch.charCodeAt(0) - 64;
  return [Number(match[2]) - 1, col - 1];
}
function weekdayOf(value) {
  return weekdays.find((day) => normal(day) === normal(value)) ?? null;
}
/** A grid block explicitly declares weekdays on one row and its available starts on the next.
 * Empty clock cells carry no supply. A merged assignment spanning adjacent surfaces is one entire-field placement. */
export function inspectPracticeGrid(cells, merges = []) {
  const vertical = new Map(),
    wide = [];
  for (const ref of merges) {
    const [a, b] = ref.split(':').map(gridCell);
    if (!a || !b) continue;
    if (b[0] > a[0] && b[1] > a[1]) {
      wide.push({ first: a, last: b });
      continue;
    }
    if (a[1] !== b[1] || b[0] !== a[0] + 1) continue;
    vertical.set(a.join(','), 'start');
    vertical.set(b.join(','), 'covered');
  }
  const blocks = [],
    grounds = new Set(),
    teamLabels = new Set(),
    warnings = [];
  for (let r = 0; r < cells.length - 1; r++) {
    const header = cells[r];
    if (header.filter((v) => weekdayOf(v)).length < 2) continue;
    const times = cells[r + 1];
    const columns = [];
    let day = null;
    for (let col = 1; col < Math.max(header.length, times.length); col++) {
      day = weekdayOf(header[col]) ?? day;
      const time = clockMinutes(times[col]);
      if (day && time !== null) columns.push({ col, day, time });
    }
    if (!columns.length) continue;
    const gaps = new Set();
    for (let j = 1; j < columns.length; j++)
      if (columns[j].day === columns[j - 1].day && columns[j].time > columns[j - 1].time)
        gaps.add(columns[j].time - columns[j - 1].time);
    let start = r + 2;
    while (start < cells.length && !word(cells[start]?.[0])) start++;
    const entries = [];
    let sourceCells = 0;
    for (let row = start; row < cells.length; row++) {
      if (cells[row].filter((v) => weekdayOf(v)).length >= 2) break;
      const ground = word(cells[row][0]);
      if (!ground || !/[\p{L}\p{N}]/u.test(ground)) continue;
      grounds.add(ground);
      for (const c of columns) {
        sourceCells++;
        const rectangle = wide.find(
          (range) =>
            row >= range.first[0] &&
            row <= range.last[0] &&
            c.col >= range.first[1] &&
            c.col <= range.last[1]
        )?.first;
        if (rectangle && (rectangle[0] !== row || rectangle[1] !== c.col)) continue;
        const merge = vertical.get([row, c.col].join(','));
        if (merge === 'covered') continue;
        const team = word(cells[row][c.col]);
        if (team) teamLabels.add(team);
        entries.push({
          ground,
          team,
          day: c.day,
          time: c.time,
          sourceRow: row + 1,
          sourceColumn: c.col + 1,
          wholeField: merge === 'start',
          mergedArea: !!rectangle,
        });
      }
    }
    if (entries.length) {
      const length = gaps.size === 1 ? [...gaps][0] : null;
      if (!length)
        warnings.push(`Choose a duration for the practice block beginning on row ${r + 1}.`);
      blocks.push({ headerRow: r + 1, length, sourceCells, entries });
    }
  }
  return { blocks, grounds: [...grounds], teamLabels: [...teamLabels], warnings };
}
export function practiceGridRows(grid, { grounds, holds = [], lengths = {}, teamDivisions = {} }) {
  const held = new Set(holds);
  const rows = [],
    positions = [];
  let omitted = 0;
  for (const block of grid.blocks) {
    const length = Number(lengths[block.headerRow] ?? block.length);
    if (!Number.isInteger(length) || length <= 0 || length > 240)
      throw Error(`Choose a valid practice length for the block on row ${block.headerRow}.`);
    for (const cell of block.entries) {
      const match = grounds[cell.ground];
      if (!match || match.skip) {
        omitted++;
        continue;
      }
      if (!word(match.location) || !word(match.field))
        throw Error('Map the ground to a venue and field, or explicitly skip it.');
      const hold = held.has(cell.team);
      if (cell.mergedArea && !hold) {
        omitted++;
        continue;
      }
      const row = {
        Team: hold ? '' : cell.team,
        Division: hold ? '' : word(teamDivisions[cell.team]),
        Day: cell.day,
        Start: [Math.floor(cell.time / 60), cell.time % 60]
          .map((v) => String(v).padStart(2, '0'))
          .join(':'),
        Length: String(length),
        Location: match.location,
        Field: match.field,
        Subunit: cell.wholeField ? '' : word(match.subunit),
        Use: hold ? 'hold' : '',
      };
      rows.push(row);
      positions.push({
        key: rows.length,
        label: `Row ${cell.sourceRow}, column ${cell.sourceColumn}`,
      });
    }
  }
  return {
    headers: ['Team', 'Division', 'Day', 'Start', 'Length', 'Location', 'Field', 'Subunit', 'Use'],
    rows,
    omitted,
    positions,
  };
}
