import Papa from 'papaparse';
import {
  importNaturalAge,
  parseAgeNumbersFromName,
  parseGenderFromName,
} from '@squadlogic/core/ageGroups.js';
import {
  canonicalImportKey,
  importPayloadText,
  isAllowedImportKey,
  keepAllowedColumns,
} from '../utils/importAllowlist.js';
import { importFileSizeProblem } from '../utils/importFileLimits.js';
import { findMissingRequiredHeaders } from '../utils/importHeaders.js';
import { normalizeImportRow, sanitizeImportText } from '../utils/importRows.js';
import { makeDedupeHeaderTransformer } from '../utils/gotsportCanonicalizer.js';

const affirmative = (value) => /^(true|t|yes|y|1)$/i.test(value || '');

function registrationKey(header) {
  const key = canonicalImportKey(header);
  const spaced = key.replaceAll(' ', '_');
  return !isAllowedImportKey('players', key) && isAllowedImportKey('players', spaced)
    ? spaced
    : key;
}

function matchDivision(divisions, label, ageGroup, gender) {
  const policy = /^(m|male|men|b|boy|boys)$/i.test(gender ?? '')
    ? 'boys'
    : /^(f|female|women|g|girl|girls)$/i.test(gender ?? '')
      ? 'girls'
      : null;
  const age = /^\d{1,2}$/.test(ageGroup ?? '') ? Number(ageGroup) + 1 : null;
  const source = label || (age ? 'U' + age : null);
  if (!source) return { name: null };
  const candidatePolicy = (row) => row.gender_policy || parseGenderFromName(row.name);
  const matchesGender = (row) =>
    !candidatePolicy(row) || candidatePolicy(row) === 'coed' || candidatePolicy(row) === policy;
  function resolveLabel(value) {
    const key = value.toLowerCase();
    const named = divisions.filter((row) => row.name.toLowerCase() === key);
    const exact = named.length
      ? named
      : divisions.filter((row) => row.importAliases?.some((alias) => alias.toLowerCase() === key));
    if (!exact.length) return null;
    const matching = exact.filter(matchesGender);
    return matching.length === 1 && (exact.length === 1 || policy)
      ? { name: matching[0].name }
      : { name: null, question: value };
  }
  if (label) {
    const match = resolveLabel(source);
    if (match) return match;
  }
  const namedPolicy = parseGenderFromName(source);
  if (namedPolicy && namedPolicy !== 'coed' && namedPolicy !== policy) {
    return { name: null, question: source };
  }
  if (!label && age) {
    const derived = source + (policy === 'boys' ? 'B' : policy === 'girls' ? 'G' : '');
    const labels = new Set([source.toLowerCase(), derived.toLowerCase()]);
    const candidates = divisions.filter((row) => {
      if ([row.name, ...(row.importAliases ?? [])].some((name) => labels.has(name.toLowerCase())))
        return true;
      const parsed = parseAgeNumbersFromName(row.name);
      const min = row.min_age ?? parsed?.minAge;
      const max = row.max_age ?? parsed?.maxAge;
      return min != null && max != null && min <= age && age <= max;
    });
    const fitting = candidates.filter(matchesGender);
    if (fitting.length === 1) return { name: fitting[0].name };
    if (candidates.length || (gender && !policy)) return { name: null, question: source };
    return { name: derived };
  }
  return { name: source };
}

/** The native command accepts only finalizer columns. An input birth date never reaches the vault. */
export function prepareLocalRegistrationRows(text, snapshot) {
  const { data, errors, meta } = Papa.parse(text, {
    header: true,
    skipEmptyLines: 'greedy',
    transformHeader: makeDedupeHeaderTransformer(),
  });
  if (errors.length) throw new Error(`CSV could not be read: ${errors[0].message}`);
  const fields = meta.fields ?? [];
  const mappings = Object.fromEntries(fields.map((field) => [field, registrationKey(field)]));
  const missing = findMissingRequiredHeaders(fields, 'players', mappings);
  if (missing.length) throw new Error(`Missing registration columns: ${missing.join(', ')}.`);
  if (fields.length > 1200 || data.length > 10000)
    throw new Error('Registration file exceeds the import limits.');
  if (!data.length) throw new Error('The registration file contains no players.');

  const roles = fields.filter((field) => /^role(?:__\d+)?$/i.test(field));
  if (roles.length > 1)
    throw new Error('The file has multiple Role columns. Choose one before importing.');
  const rows = [];
  const divisionQuestions = [];
  const warnings = [];
  const seen = new Set();
  let unkeyed = 0;
  let excludedRoles = 0;
  data.forEach((raw, index) => {
    if (
      roles.length &&
      String(raw[roles[0]] ?? '')
        .trim()
        .toLowerCase() !== 'player'
    ) {
      excludedRoles += 1;
      return;
    }
    const allowed = keepAllowedColumns('players', raw, registrationKey);
    const source = normalizeImportRow(allowed, registrationKey, (cell) => sanitizeImportText(cell));
    const take = (...keys) => importPayloadText(source, keys);
    const dob = take('date_of_birth', 'dob');
    if (!source.first_name || !source.last_name || !dob || !Number.isFinite(Date.parse(dob))) {
      warnings.push(
        `Row ${index + 2} will be skipped. It needs a first name, last name and valid date of birth.`
      );
      return;
    }
    const registration = take(
      'external_registration_id',
      'gotsport_id',
      'registration_id',
      'player_id'
    );
    if (registration && seen.has(registration)) {
      warnings.push(`Row ${index + 2} repeats a registration ID. The first row will be used.`);
      return;
    }
    if (registration) seen.add(registration);
    else unkeyed += 1;
    const ageGroup = take('age_group', 'age group', 'age');
    const gender = take('gender');
    const explicitId = take('division_id');
    const sourceDivision = take('division_name', 'division', 'group', 'program');
    let division;
    if (explicitId) {
      const existing = snapshot.divisions.find((item) => item.id === explicitId);
      if (!existing) throw new Error(`Row ${index + 2} names a division outside this season.`);
      division = existing.name;
    } else {
      const match = matchDivision(snapshot.divisions, sourceDivision, ageGroup, gender);
      division = match.name;
      if (match.question) {
        divisionQuestions.push({
          rowIndex: rows.length,
          rowNumber: index + 2,
          source: match.question,
          gender: gender ?? '',
        });
      } else if (!division) {
        warnings.push(`Row ${index + 2} has no division for teaming.`);
      }
    }
    const experience = take(
      'years_played',
      'years played',
      'how many years has your player played in an organized soccer program?'
    );
    const skill = take('skill_tier', 'skill_level')?.toLowerCase();
    const playUpKeys = [
      'play_up',
      'play up',
      'are you coaching so this player can play up a division?',
    ];
    const volunteer = take(
      'willing_to_coach',
      'coach_volunteer',
      "can you coach for this player's team?"
    );
    const row = {
      first_name: source.first_name,
      last_name: source.last_name,
      external_registration_id: registration,
      division_name: division,
      natural_age: importNaturalAge({
        ageGroup,
        dob,
        seasonYear: snapshot.league.seasonYear,
        cutoffMode: snapshot.league.ageCutoffMode,
        cutoffMonth: snapshot.league.ageCutoffMonth,
        cutoffDay: snapshot.league.ageCutoffDay,
        divisions: snapshot.divisions,
      }),
      status: affirmative(take('waitlist', 'waitlisted')) ? 'waitlist' : 'active',
      preferred_name: take('preferred_name', 'nickname'),
      gender,
      grade: take('grade'),
      skill_tier: ['novice', 'developing', 'advanced'].includes(skill) ? skill : null,
      years_played:
        /^\d{1,2}$/.test(experience || '') && Number(experience) <= 30 ? Number(experience) : null,
      play_up_requested: playUpKeys.some((key) => Object.hasOwn(source, key))
        ? /^(true|t|yes|y|1|x)$/i.test(take(...playUpKeys) || '')
        : null,
      willing_to_coach: volunteer
        ? /^(true|t|yes|y|1|maybe|coach|head coach|assistant coach|volunteer|willing)$/i.test(
            volunteer
          )
        : null,
      buddy_request: take(
        'buddy_request',
        'buddy_id',
        'buddy_external_registration_id',
        'buddy_registration_id',
        'friend_request'
      ),
      mutual_buddy_code: take('mutual_buddy_code', 'buddy_code', 'friend_code'),
      custom_attributes: Object.fromEntries(
        Object.entries({
          team_name: take('team name'),
          team_age: take('team age'),
          team_gender: take('team gender'),
          coaching_answer: volunteer?.toLowerCase(),
        }).filter(([, value]) => value)
      ),
    };
    rows.push(row);
  });
  if (excludedRoles) {
    const notice = `Skipped ${excludedRoles} ${excludedRoles === 1 ? 'row' : 'rows'} whose Role was missing or was not Player.`;
    if (excludedRoles === data.length) throw new Error(`No player rows in this file. ${notice}`);
    warnings.push(notice);
  }
  if (!rows.length) throw new Error(`No valid registrations. ${warnings[0] || ''}`.trim());
  if (unkeyed)
    warnings.push(
      `${unkeyed} ${unkeyed === 1 ? 'row has' : 'rows have'} no registration ID. Applying the same file again creates new players for those rows.`
    );
  return { rows, warnings, divisionQuestions };
}

export async function prepareLocalRegistrations(file, snapshot) {
  const problem = importFileSizeProblem(file);
  if (problem) throw new Error(problem);
  if (!file || !/\.csv$/i.test(file.name)) throw new Error('Choose a registration CSV file.');
  return prepareLocalRegistrationRows(await file.text(), snapshot);
}
