import { reviewWeeklyFieldRow, weeklyFieldColumns } from '@squadlogic/core/fieldAdmin/index.js';
import { canonicalImportKey } from './importAllowlist.js';
const templateAliases = new Map([
  ['use', 'type'],
  ['venue has lights', 'lighting_available'],
  ['field size', 'size'],
  ['can be split into halves', 'supports_halves'],
]);

/** Rows are taken directly from the chosen worksheet, before any value is inferred. */
export function readWeeklyFieldRows(headers, rows) {
  if (!headers.length || headers.length > 100 || !rows.length || rows.length > 10000)
    throw new Error('Choose a sheet with headers and between 1 and 10,000 field windows.');
  const keys = headers.map(
    (h) => templateAliases.get(String(h).trim().toLowerCase()) ?? canonicalImportKey(h)
  );
  const required = weeklyFieldColumns.filter(([key]) => key !== 'division_name');
  const missing = required.filter(([key]) => !keys.includes(key)).map(([, name]) => name);
  if (missing.length) throw new Error('Missing field columns: ' + missing.join(', ') + '.');
  const known = new Set(weeklyFieldColumns.map(([key]) => key));
  if (keys.some((key, i) => known.has(key) && keys.indexOf(key) !== i))
    throw new Error(
      'Two columns identify the same field setting. Keep one header for each setting.'
    );
  return rows.map((raw, i) => {
    const fields = Object.fromEntries(headers.map((header, j) => [keys[j], raw[header]]));
    const result = reviewWeeklyFieldRow(fields, i + 2);
    const extra = headers.filter(
      (header, j) => !known.has(keys[j]) && String(raw[header] ?? '').trim()
    );
    if (extra.length)
      return {
        ...result,
        value: null,
        errors: [...result.errors, 'Unrecognized columns with data: ' + extra.join(', ') + '.'],
      };
    return result;
  });
}
