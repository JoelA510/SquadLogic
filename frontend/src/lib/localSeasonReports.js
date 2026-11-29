import { formatCsv } from '@squadlogic/core/outputGeneration.js';
import { PRACTICE_TBD_CAUSES } from '@squadlogic/core/utils/practiceOccurrences.js';
import { localPracticeReportDates } from './localPracticeOccurrenceClient.js';
import { resolveZonedInstant, seasonCalendarDate } from '@squadlogic/core/timing/seasonClock.js';
import {
  foldIcsLine,
  formatIcsDate,
  sanitizeIcsValue,
} from '../../../supabase/functions/_shared/calendar/icsFeed.ts';

const scheduleColumns = [
  'Event',
  'Date',
  'Start',
  'End',
  'Time zone',
  'Venue',
  'Field',
  'Division',
  'Home or team',
  'Away',
  'Status',
  'Score',
  'Reason',
  'Week',
];
const dutyColumns = [
  'Date',
  'Venue',
  'Field',
  'Duty',
  'Kickoff',
  'Game ends',
  'Responsible team',
  'Responsible coaches',
  'Assisting team',
  'Assisting coaches',
];
const rosterColumns = ['Division', 'Team', 'Given name', 'Family name', 'Roster status'];
const lookup = (rows) => new Map(rows.map((row) => [row.id, row]));
function need(map, id, label) {
  const row = map.get(id);
  if (!row)
    throw Error(
      'The report references an unavailable ' +
        label +
        '. Reload the season and check its saved records.'
    );
  return row;
}
function calendar(events, name, now) {
  const lines = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//SquadLogic//Season calendar//EN',
    'CALSCALE:GREGORIAN',
    'X-WR-CALNAME:' + sanitizeIcsValue(name),
  ];
  const stamp = formatIcsDate(now);
  for (const e of events) {
    // An undated fixture or bye is still a calendar item. A VTODO can carry it
    // without inventing a kickoff or an all-day booking.
    const type = e.start ? 'VEVENT' : 'VTODO';
    lines.push(
      'BEGIN:' + type,
      'UID:' + sanitizeIcsValue(e.id) + '@squadlogic.app',
      'DTSTAMP:' + stamp
    );
    if (e.start)
      lines.push(
        'DTSTART:' + formatIcsDate(new Date(e.start)),
        'DTEND:' + formatIcsDate(new Date(e.end))
      );
    else if (e.date) lines.push('DUE;VALUE=DATE:' + e.date.replaceAll('-', ''));
    lines.push(
      'SUMMARY:' + sanitizeIcsValue(e.title + (e.status === 'TIME TBD' ? ' · TIME TBD' : ''))
    );
    if (e.field)
      lines.push('LOCATION:' + sanitizeIcsValue([e.venue, e.field].filter(Boolean).join(' · ')));
    const description = [e.status, e.score, e.reason].filter(Boolean).join(' · ');
    if (description) lines.push('DESCRIPTION:' + sanitizeIcsValue(description));
    lines.push('END:' + type);
  }
  lines.push('END:VCALENDAR');
  return lines.map(foldIcsLine).join('\r\n') + '\r\n';
}
function seasonEvents(snapshot, facilities, schedule) {
  const zone = snapshot.league.timeZone;
  const teams = lookup([...snapshot.teams, ...(snapshot.externalTeams ?? [])]);
  const divisions = lookup(snapshot.divisions),
    fields = lookup(facilities.fields),
    locations = lookup(facilities.locations);
  const gameSlots = lookup(facilities.gameSlots);
  const events = [];
  function add(e) {
    const home = e.homeId ? need(teams, e.homeId, 'team').name : '';
    const away = e.awayId ? need(teams, e.awayId, 'opponent').name : '';
    const division = need(divisions, e.divisionId, 'division').name;
    const field = e.fieldId ? need(fields, e.fieldId, 'field') : null;
    const venue = field ? need(locations, field.location_id, 'venue').name : '';
    if (events.length >= 100000)
      throw Error(
        'This season exceeds 100,000 report entries. Shorten the practice date range before exporting.'
      );
    events.push({
      ...e,
      home,
      away,
      division,
      field: field?.name ?? '',
      venue,
      title: e.kind === 'Game' ? home + ' vs ' + away : e.kind + ' · ' + home,
    });
  }
  for (const g of schedule.games) {
    const slot = need(gameSlots, g.slotId, 'game slot');
    if (!zone || !seasonCalendarDate(Date.parse(g.start), zone))
      throw Error('Set the season time zone before exporting game times.');
    add({
      id: g.id,
      kind: 'Game',
      homeId: g.homeTeamId,
      awayId: g.awayTeamId,
      divisionId: g.divisionId,
      fieldId: slot.field_id,
      date: seasonCalendarDate(Date.parse(g.start), zone),
      start: g.start,
      end: g.end,
      week: g.weekIndex,
      status: g.published ? 'Published' : 'Scheduled',
      score: g.score ? g.score.homeScore + '–' + g.score.awayScore : '',
    });
  }
  for (const row of localPracticeReportDates(schedule, facilities)) {
    const { assignment: p, slot, date } = row;
    if (row.kind === 'time_tbd') {
      add({
        id: p.id + '-' + (date || row.exceptionId || 'undated'),
        kind: 'Practice',
        homeId: p.teamId,
        divisionId: p.divisionId,
        date,
        status: 'TIME TBD',
        reason: PRACTICE_TBD_CAUSES[row.code] ?? row.code,
      });
    } else {
      const start = resolveZonedInstant({ date, time: slot.start_time, timeZone: zone });
      const end = resolveZonedInstant({ date, time: slot.end_time, timeZone: zone });
      const placed = start.iso && end.iso;
      add({
        id: p.id + '-' + date,
        kind: 'Practice',
        homeId: p.teamId,
        divisionId: p.divisionId,
        fieldId: slot.field_id,
        date,
        start: placed ? start.iso : null,
        end: placed ? end.iso : null,
        status: placed
          ? row.kind === 'relocated'
            ? 'Relocated'
            : p.locked
              ? 'Locked'
              : 'Scheduled'
          : 'TIME TBD',
        reason: [...new Set([...start.findings, ...end.findings].map((f) => f.message))].join(
          ' · '
        ),
      });
    }
  }
  for (const [kind, rows] of Object.entries(schedule.unplaced)) {
    for (const u of rows)
      add({
        id: u.id,
        kind: kind === 'games' ? 'Game' : 'Practice',
        homeId: u.homeTeamId ?? u.teamId,
        awayId: u.awayTeamId,
        divisionId: u.divisionId,
        date: u.date ?? '',
        status: 'TIME TBD',
        reason: u.reason,
        week: u.weekIndex,
      });
  }
  for (const b of schedule.byes)
    add({
      id: b.teamId + '-bye-' + b.weekIndex,
      kind: 'Bye',
      homeId: b.teamId,
      divisionId: b.divisionId,
      date: '',
      status: 'Bye',
      week: b.weekIndex,
    });
  return events.sort(
    (a, b) =>
      (a.date || '9999').localeCompare(b.date || '9999') ||
      (a.start || '').localeCompare(b.start || '') ||
      a.id.localeCompare(b.id)
  );
}
export function buildLocalSeasonReport(
  kind,
  snapshot,
  facilities,
  schedule,
  teamId = '',
  now = new Date(),
  responsibleSide = 'home'
) {
  const { league } = snapshot;
  if (
    [facilities, schedule].some(
      (x) =>
        x.leagueId !== league.id || x.seasonId !== league.seasonId || x.revision !== league.revision
    )
  )
    throw Error('The league changed. Reload before generating a report.');
  const allTeams = lookup([...snapshot.teams, ...(snapshot.externalTeams ?? [])]);
  const team = teamId ? need(allTeams, teamId, 'selected team') : null;
  if (kind === 'roster') {
    const divisions = lookup(snapshot.divisions),
      players = lookup(snapshot.players);
    const assigned = new Set(),
      rows = [];
    for (const t of snapshot.teams) {
      for (const id of t.playerIds) {
        const p = need(players, id, 'roster player');
        assigned.add(id);
        if (!teamId || t.id === teamId)
          rows.push({
            Division: need(divisions, t.divisionId, 'division').name,
            Team: t.name,
            'Given name': p.first_name,
            'Family name': p.last_name,
            'Roster status': t.locked ? 'Locked' : 'Assigned',
          });
      }
    }
    if (!teamId)
      for (const p of snapshot.players.filter((p) => !assigned.has(p.id)))
        rows.push({
          Division: p.division_id ? need(divisions, p.division_id, 'division').name : '',
          Team: '',
          'Given name': p.first_name,
          'Family name': p.last_name,
          'Roster status': 'Unassigned',
        });
    return {
      format: 'csv',
      content: formatCsv(rosterColumns, rows),
      count: rows.length,
      undated: 0,
    };
  }
  const events = seasonEvents(snapshot, facilities, schedule);
  const chosen = events.filter((e) => !teamId || e.homeId === teamId || e.awayId === teamId);
  const undated = chosen.filter((e) => !e.date).length;
  if (kind === 'calendar')
    return {
      format: 'ics',
      count: chosen.length,
      undated,
      content: calendar(
        chosen,
        [league.name, league.seasonName, team?.name].filter(Boolean).join(' · '),
        now
      ),
    };
  const time = league.timeZone
    ? new Intl.DateTimeFormat('en-GB', {
        timeZone: league.timeZone,
        hour: '2-digit',
        minute: '2-digit',
        hourCycle: 'h23',
      })
    : null;
  const wall = (iso) => (iso && time ? time.format(new Date(iso)) : '');
  if (kind === 'schedule') {
    const rows = chosen.map((e) => ({
      Event: e.kind,
      Date: e.date,
      Start: wall(e.start),
      End: wall(e.end),
      'Time zone': league.timeZone ?? '',
      Venue: e.venue,
      Field: e.field,
      Division: e.division,
      'Home or team': e.home,
      Away: e.away,
      Status: e.status,
      Score: e.score ?? '',
      Reason: e.reason ?? '',
      Week: e.week ?? '',
    }));
    return {
      format: 'csv',
      content: formatCsv(scheduleColumns, rows),
      count: rows.length,
      undated,
    };
  }
  if (kind !== 'equipment') throw Error('Choose a season report.');
  const groups = new Map();
  for (const e of events.filter((e) => e.kind === 'Game' && e.start)) {
    const id = e.fieldId + '/' + e.date;
    if (!groups.has(id)) groups.set(id, []);
    groups.get(id).push(e);
  }
  const coaches = lookup(snapshot.coaches ?? []);
  function staff(id) {
    const t = need(allTeams, id, 'team');
    if (t.isExternal) return 'Outside team';
    return (
      [t.leadCoachId, ...(t.assistantCoachIds ?? [])]
        .filter(Boolean)
        .map((c) => need(coaches, c, 'coach').fullName)
        .join(', ') || 'Unassigned'
    );
  }
  const rows = [];
  for (const group of groups.values()) {
    // Simultaneous starts on two halves each retain their teams.
    for (const [duty, time] of [
      ['Set up', group[0].start],
      ['Tear down', group.at(-1).start],
    ]) {
      for (const e of group.filter(
        (e) => e.start === time && (!teamId || e.homeId === teamId || e.awayId === teamId)
      )) {
        const [lead, assist] =
          responsibleSide === 'home' ? [e.homeId, e.awayId] : [e.awayId, e.homeId];
        rows.push({
          Date: e.date,
          Venue: e.venue,
          Field: e.field,
          Duty: duty,
          Kickoff: wall(e.start),
          'Game ends': wall(e.end),
          'Responsible team': need(allTeams, lead, 'team').name,
          'Responsible coaches': staff(lead),
          'Assisting team': need(allTeams, assist, 'team').name,
          'Assisting coaches': staff(assist),
        });
      }
    }
  }
  return {
    format: 'csv',
    content: formatCsv(dutyColumns, rows),
    count: rows.length,
    undated: chosen.filter((e) => e.kind === 'Game' && !e.start).length,
  };
}
