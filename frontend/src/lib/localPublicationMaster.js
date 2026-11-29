import { generateScheduleExports } from '@squadlogic/core/outputGeneration.js';
import { localPracticeReportDates } from './localPracticeOccurrenceClient.js';
import { requireZonedInstant } from '@squadlogic/core/timing/seasonClock.js';

function directory(rows) {
  const entries = new Map(rows.map((row) => [row.id, row]));
  return (id) => {
    const found = entries.get(id);
    if (!found)
      throw Error('The published schedule references a missing record. Reload the season.');
    return found;
  };
}

export function localPublicationMaster(snapshot, facilities, schedule, people) {
  const { league } = snapshot;
  if (
    [facilities, schedule, people].some(
      (source) =>
        source.leagueId !== league.id ||
        source.seasonId !== league.seasonId ||
        source.revision !== league.revision
    )
  )
    throw Error(
      'The league changed. Reload the season before recording or comparing its publication.'
    );
  const division = directory(snapshot.divisions),
    coach = directory(people.coaches);
  const teams = [...snapshot.teams, ...(snapshot.externalTeams ?? [])].map((team) => ({
    id: team.id,
    name: team.name,
    division: division(team.divisionId).name,
    isExternal: team.isExternal,
    coaches: [team.leadCoachId, ...(team.assistantCoachIds ?? [])].filter(Boolean).map((id) => {
      const c = coach(id);
      return { id: c.id, displayName: c.fullName, email: c.email };
    }),
  }));
  const gameSlot = directory(facilities.gameSlots);
  const field = directory(facilities.fields);
  const gameAssignments = schedule.games.map((g) => ({
    ...g,
    fieldId: field(gameSlot(g.slotId).field_id).id,
  }));
  const practiceAssignments = [],
    practiceDateNotices = [];
  for (const { assignment: p, date, slot, kind, code } of localPracticeReportDates(
    schedule,
    facilities
  )) {
    if (kind === 'time_tbd') {
      practiceDateNotices.push({ teamId: p.teamId, date: date || null, code });
      continue;
    }
    const wall = (time) =>
      requireZonedInstant({ date, time, timeZone: league.timeZone, label: 'Practice time' });
    practiceAssignments.push({
      teamId: p.teamId,
      slotId: slot.id,
      fieldId: field(slot.field_id).id,
      start: wall(slot.start_time),
      end: wall(slot.end_time),
    });
  }
  const tbdItems = [
    ...schedule.unplaced.games.map((g) => ({
      kind: 'game',
      homeTeamId: g.homeTeamId,
      awayTeamId: g.awayTeamId,
      reason: g.reason,
      weekIndex: g.weekIndex,
      ...(g.date ? { gameDate: g.date } : {}),
    })),
    ...schedule.unplaced.practices.map((p) => ({
      kind: 'practice',
      teamId: p.teamId,
      reason: p.reason,
      missingCount: 1,
    })),
  ];
  const { master } = generateScheduleExports({
    teams,
    gameAssignments,
    practiceAssignments,
    practiceDateNotices,
    tbdItems,
  });
  return master;
}
