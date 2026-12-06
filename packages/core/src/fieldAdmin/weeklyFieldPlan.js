import { practiceWindowsOverlap } from '../practiceImport/slotKey.js';
import { fromDayNumber, isoDayOfWeek, isoDayOfWeekName, toDayNumber } from './consequences.js';

const folded = (value) => value.trim().toLowerCase();
const identity = (...parts) => JSON.stringify(parts);

class FieldWindowError extends Error {}

function calendarDates(league, day) {
  if (!league.startDate || !league.endDate)
    throw new FieldWindowError('Set both season dates before importing weekly game availability.');
  const firstDay = toDayNumber(league.startDate);
  const lastDay = toDayNumber(league.endDate);
  const offset = (isoDayOfWeekName(day) - isoDayOfWeek(league.startDate) + 7) % 7;
  const dates = [];
  for (let n = firstDay + offset; n <= lastDay; n += 7) dates.push(fromDayNumber(n));
  if (!dates.length)
    throw new FieldWindowError('No such weekday falls within the selected season.');
  return dates;
}

function practiceWindow(slot, season) {
  return {
    day: slot.day_of_week,
    startTime: slot.start_time,
    endTime: slot.end_time,
    validFrom: [slot.valid_from, season.startDate].filter(Boolean).sort().at(-1) ?? null,
    validUntil: [slot.valid_until, season.endDate].filter(Boolean).sort()[0] ?? null,
  };
}

function exactlyOne(rows, description) {
  if (rows.length > 1)
    throw new FieldWindowError(
      'Multiple ' + description + ' match. Resolve their identities before importing this row.'
    );
  return rows[0];
}

/** Preview an additive weekly template against the current, independently read venue and field registry. */
export function planWeeklyFieldImport(rows, league, divisions, facilities, createId) {
  const proposals = new Map();
  const pendingByDay = new Map();
  const review = [];
  const all = {
    location: facilities.locations,
    field: facilities.fields,
    practiceSlot: facilities.practiceSlots,
    gameSlot: facilities.gameSlots,
  };
  function propose(key, existing, values, defaults, line) {
    // Several spreadsheet rows can share a venue or field. They must agree on its properties.
    if (proposals.size >= 10000 && !proposals.has(key))
      throw new FieldWindowError(
        'Split this template into smaller imports of up to 10,000 records.'
      );
    const earlier = proposals.get(key);
    if (earlier) {
      if (Object.keys(values).some((k) => earlier.record[k] !== values[k]))
        throw new FieldWindowError(
          'This row disagrees with row ' + earlier.line + ' about ' + values.name + '.'
        );
      return earlier;
    }
    const changed =
      existing && Object.keys(values).some((k) => (existing[k] ?? null) !== (values[k] ?? null));
    const record = { ...defaults, ...existing, ...values, id: existing?.id ?? createId() };
    // These are read projections of a dated window. The native writer derives them.
    if (record.kind === 'gameSlot') {
      delete record.start;
      delete record.end;
    }
    const entry = {
      line,
      before: existing ?? null,
      action: existing ? (changed ? 'change' : 'unchanged') : 'add',
      record,
    };
    proposals.set(key, entry);
    return entry;
  }

  const bucket = (v, kind) =>
    identity(folded(v.venue), folded(v.field), v.day, folded(v.division ?? ''), kind);
  const demand = new Map();
  for (const { value } of rows) {
    if (!value) continue;
    for (const kind of ['practice', 'game']) {
      if (value.use !== kind && value.use !== 'both') continue;
      const id = bucket(value, kind);
      if (!demand.has(id)) demand.set(id, new Set());
      demand.get(id).add(identity(value.start, value.end));
    }
  }
  for (const row of rows) {
    if (!row.value) {
      review.push({ ...row, records: [] });
      continue;
    }
    const {
      venue,
      field,
      day,
      start,
      end,
      use,
      lighting,
      halves,
      equipment,
      size,
      surface,
      division,
    } = row.value;
    const records = [];
    const checkpoint = proposals.size;
    const rollbackWindows = [];
    try {
      const destination = division
        ? exactlyOne(
            divisions.filter((d) =>
              [d.name, ...(d.importAliases ?? [])].some((name) => folded(name) === folded(division))
            ),
            'divisions'
          )
        : null;
      if (division && !destination)
        throw new FieldWindowError('Choose an existing division in this season: ' + division + '.');
      const dates = use === 'practice' ? [] : calendarDates(league, day);
      const park = exactlyOne(
        all.location.filter((x) => folded(x.name) === folded(venue)),
        'venues'
      );
      const location = propose(
        identity('location', folded(venue)),
        park,
        { kind: 'location', name: park?.name ?? venue, lighting_available: lighting },
        {},
        row.line
      );
      records.push(location);
      const ground = exactlyOne(
        all.field.filter(
          (x) => x.location_id === location.record.id && folded(x.name) === folded(field)
        ),
        'fields'
      );
      if (ground && ground.active !== true)
        throw new FieldWindowError(
          'The selected field is inactive. Review it in Fields before importing.'
        );
      const pitch = propose(
        identity('field', location.record.id, folded(field)),
        ground,
        {
          kind: 'field',
          name: ground?.name ?? field,
          location_id: location.record.id,
          surface_type: surface,
          size,
          supports_halves: halves,
          equipment,
        },
        { priority_rating: 1, active: true },
        row.line
      );
      records.push(pitch);
      const slotBase = {
        field_id: pitch.record.id,
        division_id: destination?.id ?? null,
        field_subunit_id: null,
        start_time: start,
        end_time: end,
      };
      function window(kind, calendarKey, calendarValue) {
        const onGround = all[kind].filter(
          (x) => x.field_id === slotBase.field_id && x[calendarKey] === calendarValue
        );
        const matches = onGround.filter(
          (x) => !x.field_subunit_id && (x.division_id ?? null) === slotBase.division_id
        );
        const exact = exactlyOne(
          matches.filter((x) => x.start_time === start && x.end_time === end),
          'availability windows'
        );
        const slotKind = kind === 'gameSlot' ? 'game' : 'practice';
        const unique = demand.get(bucket(row.value, slotKind)).size === 1 && matches.length === 1;
        const candidate = exact ?? (unique ? matches[0] : null);
        const proposedPractice =
          kind === 'practiceSlot'
            ? practiceWindow({ ...candidate, ...slotBase, day_of_week: day }, league)
            : null;
        const overlaps = (slot) =>
          proposedPractice
            ? practiceWindowsOverlap(proposedPractice, practiceWindow(slot, league))
            : slot.start_time < end && start < slot.end_time;
        if (onGround.some((slot) => slot.id !== candidate?.id && overlaps(slot)))
          throw new FieldWindowError(
            'An existing window overlaps these times. Review it in Fields before importing.'
          );
        const key = identity(
          kind,
          slotBase.field_id,
          slotBase.division_id,
          calendarValue,
          start,
          end
        );
        const windows =
          pendingByDay.get(identity(kind, slotBase.field_id, calendarValue)) ?? new Map();
        if ([...windows.entries()].some(([other, slot]) => other !== key && overlaps(slot)))
          throw new FieldWindowError('Two rows propose overlapping windows on the same field.');
        const result = propose(
          key,
          candidate,
          { kind, ...slotBase, [calendarKey]: calendarValue },
          { capacity: 1 },
          row.line
        );
        if (!windows.has(key)) {
          windows.set(key, result.record);
          rollbackWindows.push([windows, key]);
        }
        pendingByDay.set(identity(kind, slotBase.field_id, calendarValue), windows);
        return result;
      }
      if (use !== 'game') records.push(window('practiceSlot', 'day_of_week', day));
      for (const date of dates) records.push(window('gameSlot', 'slot_date', date));
      review.push({ ...row, records });
    } catch (error) {
      if (!(error instanceof FieldWindowError)) throw error;
      for (const [windows, key] of rollbackWindows) windows.delete(key);
      // Discard only provisional entries first mentioned in this refused row.
      for (const key of [...proposals.keys()].slice(checkpoint)) proposals.delete(key);
      review.push({ ...row, errors: [...row.errors, error.message], records: [] });
    }
  }
  return { rows: review, changes: [...proposals.values()].filter((x) => x.action !== 'unchanged') };
}
