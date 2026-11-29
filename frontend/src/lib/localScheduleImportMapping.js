import {
  parseScheduleRows,
  proposeScheduleMapping,
  resolveScheduleRows,
} from '@squadlogic/core/scheduleImport/index.js';
import {
  parsePracticeRows,
  proposePracticeMapping,
  resolvePracticeRows,
} from '@squadlogic/core/practiceImport/index.js';
import * as gameMapping from '../utils/gameImportMapping.js';
import * as practiceMapping from '../utils/practiceImportMapping.js';
import { sanitizeImportText } from '../utils/importRows.js';

export function localFileLeague(snapshot, facilities) {
  const divisions = snapshot.divisions.map((d) => ({
    ...d,
    practicesPerWeek: d.practices_per_week,
    practiceMinutes: d.practice_minutes,
  }));
  const teams = [...snapshot.teams, ...(snapshot.externalTeams ?? [])];
  return {
    divisions,
    teams,
    locations: facilities.locations,
    venues: facilities.locations,
    fields: facilities.fields.map((f) => ({
      ...f,
      locationId: f.location_id,
      venueId: f.location_id,
    })),
    subunits: facilities.fieldSubunits.map((u) => ({
      id: u.id,
      fieldId: u.field_id,
      name: u.label,
    })),
  };
}
export function resolveLocalScheduleFile(kind, table, snapshot, facilities, choices = {}) {
  const league = localFileLeague(snapshot, facilities),
    season = snapshot.league;
  if (!season.startDate || !season.endDate || !season.timeZone)
    throw Error('Save the season dates and time zone before importing its schedule.');
  const file = {
    headers: table.headers,
    rows: table.rows.map((r) =>
      Object.fromEntries(Object.entries(r).map(([key, value]) => [key, sanitizeImportText(value)]))
    ),
    season,
  };
  const parsed =
    kind === 'games' ? parseScheduleRows(file) : parsePracticeRows({ ...file, dates: {} });
  if (!parsed.ok) throw Error(parsed.refusal.message);
  const params = { rows: parsed.rows, league };
  const build = (groups, mapping, proposal) =>
    groups.map((g) => ({
      ...g,
      entries: proposal[g.group].map((entry) => {
        const records = mapping.recordsInScope(entry, league, proposal, choices);
        return {
          ...entry,
          value: mapping.shownChoice(entry, choices?.[g.group]?.[entry.key]),
          options: mapping.choiceOptions(entry, records),
        };
      }),
    }));
  let sections, result;
  if (kind === 'games') {
    const args = { ...params, decisions: gameMapping.decisionsFromChoices(choices) };
    sections = build(gameMapping.MAPPING_GROUPS, gameMapping, proposeScheduleMapping(args));
    result = resolveScheduleRows(args);
  } else {
    const args = {
      ...params,
      decisions: practiceMapping.decisionsFromChoices(choices, proposePracticeMapping(params)),
    };
    sections = build(
      practiceMapping.PRACTICE_MAPPING_GROUPS,
      practiceMapping,
      proposePracticeMapping(args)
    );
    result = resolvePracticeRows(args);
  }
  const c = result.creations,
    entities = [];
  const add = (records, kind) => {
    for (const r of records ?? [])
      entities.push({
        kind,
        key: r.id,
        name: r.name,
        parent: r.divisionId ?? r.locationId ?? r.venueId ?? r.fieldId ?? null,
      });
  };
  add(c.divisions, 'division');
  add('venues' in c ? c.venues : c.locations, 'venue');
  add(c.fields, 'field');
  if ('subunits' in c) add(c.subunits, 'subunit');
  add(c.teamShells, 'team');
  if ('outsideTeams' in c) add(c.outsideTeams, 'outside');
  const position = (r) =>
    table.positions?.[r.rowNumber - 1] ?? { key: r.rowNumber, label: 'Row ' + r.rowNumber };
  const sourceLabels = Object.fromEntries(
    result.rows.map((r) => [position(r).key, position(r).label])
  );
  const accepted = result.rows.filter((r) => ['ok', 'tbd', 'placement', 'open'].includes(r.status));
  const games =
    kind === 'games'
      ? accepted.map((r) => ({
          row: position(r).key,
          division: r.ids.division,
          home: r.ids.home,
          away: r.ids.away,
          field: r.ids.field,
          externalRef: r.gameId ?? null,
          date: r.date,
          week: r.weekIndex,
          startTime: r.status === 'tbd' ? null : r.startTime,
          endTime: r.status === 'tbd' ? null : r.endTime,
        }))
      : [];
  const practices =
    kind === 'practices'
      ? accepted.map((r) => ({
          row: position(r).key,
          team: r.ids.team,
          division: r.ids.division,
          field: r.ids.field,
          subunit: r.ids.subunit,
          day: r.day,
          startTime: r.startTime,
          endTime: r.endTime,
          capacity: r.capacity,
          firstDate: r.validFrom,
          lastDate: r.validUntil,
        }))
      : [];
  const issues = result.rows
    .filter((r) => !['ok', 'placement', 'open'].includes(r.status) || r.flags?.length)
    .map((r) => ({
      row: position(r).key,
      status: r.status,
      reason: r.message ?? r.reason ?? r.tbdReason ?? '',
      flags: r.flags ?? [],
    }));
  return {
    sections,
    issues,
    sourceLabels,
    accepted: accepted.length,
    total: result.rows.length,
    plan: { kind, entities, games, practices },
  };
}

/** Exclude only named worksheet rows; create an entity only if a remaining row or its parent needs it. */
export function selectedScheduleFilePlan(plan, excluded) {
  const games = plan.games.filter((g) => !excluded.has(g.row)),
    practices = plan.practices.filter((p) => !excluded.has(p.row));
  const used = new Set([
    ...games.flatMap((g) => [g.division, g.home, g.away, g.field]),
    ...practices.flatMap((p) => [p.division, p.team, p.field, p.subunit]),
  ]);
  const entities = [];
  for (const item of [...plan.entities].reverse()) {
    if (used.has(item.key)) {
      entities.push(item);
      if (item.parent) used.add(item.parent);
    }
  }
  return { ...plan, games, practices, entities: entities.reverse() };
}
