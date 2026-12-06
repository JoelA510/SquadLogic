import { expect, it } from 'vitest';
import { planWeeklyFieldImport, reviewWeeklyFieldRow } from '@squadlogic/core/fieldAdmin/index.js';
const league = { startDate: '2027-04-01', endDate: '2027-04-12' };
const facilities = { locations: [], fields: [], practiceSlots: [], gameSlots: [] };
const input = {
  location: 'Park',
  name: 'North',
  day: 'Saturday',
  start: '09:00',
  end: '10:00',
  type: 'both',
  lighting_available: 'yes',
  equipment: 'game equipment',
  surface_type: 'Grass',
  size: '9v9',
  supports_halves: 'yes',
  division_name: 'U10',
};
const rows = (...edits) =>
  edits.map((changes, i) => reviewWeeklyFieldRow({ ...input, ...changes }, i + 2));
function plan(data, grounds = facilities, season = league) {
  return planWeeklyFieldImport(data, season, [{ id: 'u10', name: 'U10' }], grounds, () =>
    crypto.randomUUID()
  );
}
it('previews venues, fields and civil-date windows and an identical reimport changes nothing', () => {
  const data = rows({}, { day: 'Monday', type: 'practice' });
  const first = plan(data);
  expect(first.rows.flatMap((r) => r.errors)).toEqual([]);
  const records = first.changes.map((x) => x.record);
  expect(records.map((r) => r.kind)).toEqual([
    'location',
    'field',
    'practiceSlot',
    'gameSlot',
    'gameSlot',
    'practiceSlot',
  ]);
  expect(records.filter((r) => r.kind === 'gameSlot').map((r) => r.slot_date)).toEqual([
    '2027-04-03',
    '2027-04-10',
  ]);
  const saved = {
    locations: records.filter((r) => r.kind === 'location'),
    fields: records.filter((r) => r.kind === 'field'),
    practiceSlots: records.filter((r) => r.kind === 'practiceSlot'),
    gameSlots: records
      .filter((r) => r.kind === 'gameSlot')
      .map((r) => ({ ...r, start: 'read-only instant', end: 'read-only instant' })),
  };
  const identical = plan(data, saved);
  expect(identical.changes).toEqual([]);
  const changed = plan(rows({ start: '10:30', end: '11:30' }), saved);
  expect(changed.changes.map((x) => [x.action, x.before.start_time, x.record.start_time])).toEqual(
    Array(3).fill(['change', '09:00', '10:30'])
  );
  expect(changed.changes.every((c) => c.before.id === c.record.id && !('start' in c.record))).toBe(
    true
  );
});
it('refuses unknown divisions and conflicting metadata with its source row, keeping independent rows', () => {
  const result = plan(
    rows(
      { division_name: 'Unknown' },
      {},
      { day: 'Sunday', lighting_available: 'no' },
      { location: 'Hill', equipment: 'Practice only' }
    )
  );
  expect(result.rows[0].errors.join()).toMatch(/existing division/);
  expect(result.rows[2].errors.join()).toMatch(/disagrees with row 3/);
  expect(result.rows[3].records.map((x) => x.record.kind)).toEqual([
    'location',
    'field',
    'practiceSlot',
  ]);
  expect(result.rows[3].warnings).toHaveLength(1);
  expect(result.changes.filter((x) => x.record.kind === 'location')).toHaveLength(2);
});
it('requires season dates for game availability and keeps weekly practices available without dates', () => {
  const result = plan(rows({}, { type: 'practice' }), facilities, {
    startDate: null,
    endDate: null,
  });
  expect(result.rows[0].errors.join()).toMatch(/both season dates/);
  expect(result.rows[1].records.map((x) => x.record.kind)).toEqual([
    'location',
    'field',
    'practiceSlot',
  ]);
});

it.each(['practice', 'game'])(
  'holds overlapping %s availability across divisions and field sections',
  (type) => {
    const data = rows({ type }, { type, division_name: 'U12' });
    const divisions = [
      { id: 'u10', name: 'U10' },
      { id: 'u12', name: 'U12' },
    ];
    const preview = (data, grounds) =>
      planWeeklyFieldImport(data, league, divisions, grounds, () => crypto.randomUUID());
    const first = preview(data, facilities);
    expect(first.rows[0].errors).toEqual([]);
    expect(first.rows[1].errors.join()).toMatch(/overlap/i);
    const records = first.rows[0].records.map((item) => item.record);
    const existing = {
      locations: records.filter((r) => r.kind === 'location'),
      fields: records.filter((r) => r.kind === 'field'),
      practiceSlots: records
        .filter((r) => r.kind === 'practiceSlot')
        .map((r) => ({ ...r, field_subunit_id: 'half-a' })),
      gameSlots: records
        .filter((r) => r.kind === 'gameSlot')
        .map((r) => ({ ...r, field_subunit_id: 'half-a' })),
    };
    expect(preview(rows({ type, division_name: 'U12' }), existing).rows[0].errors.join()).toMatch(
      /overlap/i
    );
    expect(
      preview(rows({ type, start: '10:00', end: '11:00', division_name: 'U12' }), existing).rows[0]
        .errors
    ).toEqual([]);
  }
);

it('retimes practices only against dates sharing the same weekday, including pending rows', () => {
  const data = rows({ day: 'Monday', type: 'practice' });
  const base = plan(data).changes.map((x) => x.record);
  const initial = base.find((x) => x.kind === 'practiceSlot');
  const early = { ...initial, valid_from: '2027-04-01', valid_until: '2027-04-10' };
  const late = {
    ...initial,
    id: 'late',
    division_id: 'u12',
    start_time: '12:00',
    end_time: '13:00',
    valid_from: '2027-04-09',
    valid_until: '2027-04-30',
  };
  const divisions = [
    { id: 'u10', name: 'U10' },
    { id: 'u12', name: 'U12' },
  ];
  const retime = (slots, hour, both = false) => {
    const edit = { day: 'Monday', type: 'practice', start: hour + ':00', end: hour + ':45' };
    return planWeeklyFieldImport(
      rows(edit, ...(both ? [{ ...edit, division_name: 'U12' }] : [])),
      league,
      divisions,
      { locations: [base[0]], fields: [base[1]], practiceSlots: slots, gameSlots: [] },
      () => crypto.randomUUID()
    );
  };
  // April 9–10 overlap on Friday and Saturday only.
  expect(retime([early, late], '12').rows[0].errors).toEqual([]);
  expect(retime([early, late], '11', true).rows.flatMap((row) => row.errors)).toEqual([]);
  const untilMonday = { ...early, valid_until: '2027-04-12' };
  expect(retime([untilMonday, late], '12').rows[0].errors.join()).toMatch(/overlap/);
  expect(retime([untilMonday, late], '11', true).rows[1].errors.join()).toMatch(/overlap/);
  expect(
    retime(
      [
        { ...early, valid_until: null },
        { ...late, valid_from: '2027-04-13' },
      ],
      '12'
    ).rows[0].errors
  ).toEqual([]);
  expect(
    retime(
      [
        { ...early, valid_until: null },
        { ...late, valid_from: null },
      ],
      '12'
    ).rows[0].errors.join()
  ).toMatch(/overlap/);
});
