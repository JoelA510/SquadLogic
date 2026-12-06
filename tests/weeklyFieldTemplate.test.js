import { readFile } from 'node:fs/promises';
import { describe, expect, it } from 'vitest';
import Papa from 'papaparse';
import { readWeeklyFieldRows } from '../frontend/src/utils/weeklyFieldFile.js';
import { readRegistrationWorkbook } from '../frontend/src/lib/registrationWorkbook.js';

const sample = {
  Venue: 'River Park',
  Field: 'North',
  Day: 'monday',
  'Start time': '9:15',
  'End time': '11:00',
  'Slot type': 'Both',
  Lights: 'Yes',
  Equipment: 'Game equipment',
  Surface: 'Grass',
  Size: '9v9',
  'Supports halves': 'Yes',
  Division: 'U10',
};
const inspect = (edits = {}) => {
  const row = { ...sample, ...edits };
  return readWeeklyFieldRows(Object.keys(row), [row])[0];
};
describe('weekly field template', () => {
  it('reads every column, with local clock values and an existing division label', () => {
    expect(inspect()).toEqual({
      line: 2,
      errors: [],
      warnings: [],
      value: {
        venue: 'River Park',
        field: 'North',
        day: 'mon',
        start: '09:15',
        end: '11:00',
        use: 'both',
        lighting: true,
        equipment: 'game',
        surface: 'Grass',
        size: '9v9',
        halves: true,
        division: 'U10',
      },
    });
  });
  it('keeps practice-only equipment from offering a game window', () => {
    const row = inspect({
      Equipment: 'Practice only',
      'Slot type': 'Game',
      Division: '',
      'Start time': 0.375,
    });
    expect(row.value).toMatchObject({
      equipment: 'practice_only',
      use: 'practice',
      division: null,
      start: '09:00',
    });
    expect(row.warnings).toHaveLength(1);
  });
  it.each([
    { Day: 'May' },
    { 'End time': '01:00' },
    { 'Start time': '23:00', 'End time': '02:00' },
    { 'End time': '24:00' },
    { Lights: 'maybe' },
    { Equipment: '' },
    { 'Slot type': 'league' },
    { 'Supports halves': 'sometimes' },
    { Venue: '' },
    { Field: '' },
    { Size: '' },
    { Surface: '' },
    { 'Unrecognized note': 'Keep this' },
  ])('identifies the row and refuses unsupported values %o', (edits) => {
    expect(inspect(edits)).toMatchObject({ line: 2, value: null });
    expect(inspect(edits).errors.length).toBeGreaterThan(0);
  });
  it('rejects missing and duplicate columns before preparing any writes', () => {
    expect(() => readWeeklyFieldRows(['Venue'], [sample])).toThrow('Missing field columns');
    expect(() => readWeeklyFieldRows([...Object.keys(sample), 'Location'], [sample])).toThrow(
      'same field setting'
    );
  });
  it('opens the actual Excel template with the production workbook reader', async () => {
    const file = new File(
      [new Uint8Array(await readFile('frontend/public/templates/squadlogic-weekly-fields.xlsx'))],
      'weekly-fields.xlsx'
    );
    const book = await readRegistrationWorkbook(file);
    const [headers, ...cells] = book.selectCells('Weekly fields');
    const rows = cells.map((values) =>
      Object.fromEntries(headers.map((name, i) => [name, values[i]]))
    );
    expect(readWeeklyFieldRows(headers, rows).map((r) => r.value?.venue)).toEqual([
      'River Park',
      'River Park',
      'Hill Park',
    ]);
  });
  it('reads the CSV the app actually supplies', async () => {
    const blob = new Blob([
      new Uint8Array(await readFile('frontend/public/templates/squadlogic-weekly-fields.csv')),
    ]);
    const parsed = Papa.parse(await blob.text(), { header: true, skipEmptyLines: true });
    expect(parsed.errors).toEqual([]);
    const review = readWeeklyFieldRows(parsed.meta.fields, parsed.data);
    expect(review.map((r) => r.value?.use)).toEqual(['practice', 'both', 'practice']);
    expect(review.flatMap((r) => r.errors)).toEqual([]);
  });
});
