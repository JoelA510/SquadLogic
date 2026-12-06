import { clockToMinutes, minutesToClock } from './consequences.js';

// Each row describes a weekly window on one field. Dates for game slots come
// from the selected season when the administrator reviews the import.
export const weeklyFieldColumns = [
  ['location', 'Venue', 'Venue name'],
  ['name', 'Field', 'Field name within this venue'],
  ['day', 'Day', 'Weekday, for example Monday or Mon'],
  ['start', 'Start time', 'Local time in 24-hour HH:MM format'],
  ['end', 'End time', 'Later on the same day, in 24-hour HH:MM format'],
  ['type', 'Slot type', 'Practice, game or both'],
  ['lighting_available', 'Lights', 'Yes or no for the whole venue'],
  ['equipment', 'Equipment', 'Game equipment or practice only'],
  ['surface_type', 'Surface', 'Playing surface, for example grass or turf'],
  ['size', 'Size', 'Field size, for example 7v7 or 11v11'],
  ['supports_halves', 'Supports halves', 'Yes or no'],
  ['division_name', 'Division', 'Optional existing division in the selected season'],
];

const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const truth = new Map([
  ['yes', true],
  ['true', true],
  ['no', false],
  ['false', false],
]);
const string = (cell) => String(cell ?? '').trim();
const key = (cell) => string(cell).toLowerCase();

function localClock(cell) {
  // Excel can store a time cell as a fraction of a day. Refuse seconds,
  // dates and midnight at the end of the day instead of rounding a booking.
  if (cell instanceof Date) {
    // read-excel-file presents time-formatted serials as UTC dates on Excel's time origin.
    if (
      !Number.isFinite(cell.getTime()) ||
      !['1899-12-30', '1899-12-31'].includes(cell.toISOString().slice(0, 10)) ||
      cell.getUTCSeconds() ||
      cell.getUTCMilliseconds()
    )
      return null;
    return minutesToClock(cell.getUTCHours() * 60 + cell.getUTCMinutes());
  }
  if (
    typeof cell === 'number' ||
    (typeof cell === 'string' && /^(?:0(?:\.\d+)?|\.\d+)$/.test(cell))
  ) {
    cell = Number(cell);
    const minutes = Math.round(cell * 1440);
    if (cell >= 0 && minutes < 1440 && Math.abs(cell * 1440 - minutes) < 1e-8)
      return minutesToClock(minutes);
    return null;
  }
  const clock = string(cell).replace(/^(\d):/, '0$1:');
  const minutes = clockToMinutes(clock);
  return minutes !== null && minutes < 1440 ? clock : null;
}

/** One mapped CSV/XLSX row, with its spreadsheet line number. */
export function reviewWeeklyFieldRow(row, line) {
  const errors = [];
  function label(field, max) {
    const value = string(row[field]);
    if ((!value && field !== 'division_name') || value.length > max)
      errors.push(
        'Check ' +
          weeklyFieldColumns.find(([id]) => id === field)[1] +
          ' (up to ' +
          max +
          ' characters).'
      );
    return value;
  }
  function flag(field, caption) {
    const value = truth.get(key(row[field]));
    if (value === undefined) errors.push(caption + ' must be yes or no.');
    return value;
  }
  const venue = label('location', 160);
  const field = label('name', 160);
  const surface = label('surface_type', 80);
  const size = label('size', 80);
  const division = label('division_name', 160);
  const day = weekdays.find((d) =>
    [d.toLowerCase(), d.slice(0, 3).toLowerCase()].includes(key(row.day))
  );
  if (!day) errors.push('Choose a weekday from Monday through Sunday.');
  const start = localClock(row.start);
  const end = localClock(row.end);
  if (!start || !end) errors.push('Enter local start and end times in HH:MM.');
  else if (end <= start) errors.push('End time must be later on the same day.');
  const lighting = flag('lighting_available', 'Lights');
  const halves = flag('supports_halves', 'Supports halves');
  const use = key(row.type);
  if (!['practice', 'game', 'both'].includes(use))
    errors.push('Slot type must be practice, game or both.');
  const equipment = key(row.equipment);
  if (!['game equipment', 'practice only'].includes(equipment))
    errors.push('Equipment must be game equipment or practice only.');
  if (errors.length) return { line, errors, warnings: [], value: null };
  const restricted = equipment === 'practice only' && use !== 'practice';
  return {
    line,
    errors,
    warnings: restricted ? ['Practice-only equipment limits this window to practices.'] : [],
    value: {
      venue,
      field,
      surface,
      size,
      division: division || null,
      day: day.slice(0, 3).toLowerCase(),
      start,
      end,
      lighting,
      halves,
      equipment: equipment === 'practice only' ? 'practice_only' : 'game',
      use: restricted ? 'practice' : use,
    },
  };
}
