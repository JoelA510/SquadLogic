import Papa from 'papaparse';
import { ZodError } from 'zod';
import {
  canonicalImportKey,
  importPayloadText,
  isAllowedImportKey,
  keepAllowedColumns,
} from '../utils/importAllowlist.js';
import { findMissingRequiredHeaders } from '../utils/importHeaders.js';
import { composeFullName, normalizeImportRow, sanitizeImportText } from '../utils/importRows.js';
import { evaluationRegistrationId, validateEvaluationRow } from '../utils/importEvaluations.js';
import { makeDedupeHeaderTransformer } from '../utils/gotsportCanonicalizer.js';
import { localCoachImportRow, localEvaluationImportRow } from './localPeopleClient.js';

const split = (value) =>
  (value ?? '')
    .split(/[,;]/)
    .map((v) => v.trim())
    .filter(Boolean);
class InputRowError extends Error {}
function parseCoach(source, hasChild) {
  const take = (...keys) => importPayloadText(source, keys);
  const multi = take('can_coach_multiple_teams', 'multiple_teams', 'multi_team');
  if (multi && !/^(true|false|t|f|1|0|yes|no|y|n)$/i.test(multi))
    throw new InputRowError('Use yes or no for multiple teams.');
  const name = composeFullName(source).full_name;
  const cert = take('certifications', 'certification');
  return localCoachImportRow.parse({
    fullName: name,
    email: take('email')?.toLowerCase(),
    status: take('status', 'coach_status')?.toLowerCase() ?? null,
    canCoachMultipleTeams: multi ? /^(true|t|1|yes|y)$/i.test(multi) : null,
    certifications: cert ? split(cert) : null,
    childRegistrationIds: hasChild ? split(take('child_registration_id')) : null,
  });
}
function parseEvaluation(source) {
  const errors = validateEvaluationRow(source);
  if (errors.length) throw new InputRowError(errors[0].message);
  const take = (...keys) => importPayloadText(source, keys);
  const years = take('years_played'),
    rating = take('rating');
  return localEvaluationImportRow.parse({
    registrationId: evaluationRegistrationId(source),
    yearsPlayed: years === null ? null : Number(years),
    rating: rating === null ? null : Number(rating),
    skillTier: take('skill_tier', 'skill_level')?.toLowerCase() ?? null,
  });
}
/** @overload
 * @param {'coaches'} kind
 * @param {string} text
 * @returns {{rows:ReturnType<typeof parseCoach>[],warnings:string[]}}
 */
/** @overload
 * @param {'evaluations'} kind
 * @param {string} text
 * @returns {{rows:ReturnType<typeof parseEvaluation>[],warnings:string[]}}
 */
/** @overload
 * @param {'coaches'|'evaluations'} kind
 * @param {string} text
 * @returns {{rows:Array<ReturnType<typeof parseCoach>|ReturnType<typeof parseEvaluation>>,warnings:string[]}}
 */
/** Parse export cells locally, returning only the typed fields consumed by the native operation. */
export function prepareLocalPeopleRows(kind, text) {
  if (!['coaches', 'evaluations'].includes(kind)) throw Error('Choose coaches or evaluations.');
  const { data, errors, meta } = Papa.parse(text, {
    header: true,
    skipEmptyLines: 'greedy',
    transformHeader: makeDedupeHeaderTransformer(),
  });
  if (errors.length) throw Error('The CSV could not be read. Check the header and row delimiters.');
  const fields = meta.fields ?? [];
  if (fields.length > 1200 || data.length > 10000)
    throw Error('The file exceeds the import limits.');
  const key = (h) => {
    const k = canonicalImportKey(h);
    const s = k.replaceAll(' ', '_');
    return !isAllowedImportKey(kind, k) && isAllowedImportKey(kind, s) ? s : k;
  };
  const mappings = Object.fromEntries(fields.map((f) => [f, key(f)]));
  const missing = findMissingRequiredHeaders(fields, kind, mappings);
  if (missing.length) throw Error(`Missing ${kind} columns: ${missing.join(', ')}.`);
  const role = fields.find((f) => f.trim().toLowerCase() === 'role'),
    hasChild = Object.values(mappings).includes('child_registration_id');
  const rows = [],
    warnings = [],
    seen = new Set();
  let skippedRoles = 0;
  for (const [index, raw] of data.entries()) {
    if (
      kind === 'coaches' &&
      role &&
      !/^(coach|head coach|assistant coach)$/i.test(String(raw[role] ?? '').trim())
    ) {
      skippedRoles++;
      continue;
    }
    const source = normalizeImportRow(keepAllowedColumns(kind, raw, key), key, sanitizeImportText);
    let row;
    try {
      row = kind === 'coaches' ? parseCoach(source, hasChild) : parseEvaluation(source);
    } catch (e) {
      if (!(e instanceof InputRowError) && !(e instanceof ZodError)) throw e;
      warnings.push(
        `Row ${index + 2} has invalid ${kind === 'coaches' ? 'coach details' : 'evaluation values'} and was skipped.`
      );
      continue;
    }
    const identity = 'email' in row ? row.email : row.registrationId;
    if (seen.has(identity)) {
      warnings.push(`Row ${index + 2} repeats a previous row and was skipped.`);
      continue;
    }
    seen.add(identity);
    rows.push(row);
  }
  if (skippedRoles)
    warnings.push(
      `Skipped ${skippedRoles} ${skippedRoles === 1 ? 'row' : 'rows'} with a missing or non-coach Role.`
    );
  if (!rows.length) throw Error(`No valid ${kind} in this file. ${warnings[0] ?? ''}`.trim());
  return { rows, warnings };
}
