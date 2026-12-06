import { seatsFromPlacedPlayers, summarizeSeats } from '@squadlogic/core/playUpSeats.js';
import { normalizeDivisionAgeBounds } from '@squadlogic/core/ageGroups.js';
import { generateTeams } from '@squadlogic/core/teamGeneration.js';
import { prepareTeamingInput } from '@squadlogic/core/teamingPipeline.js';
import { DEFAULT_ROSTER_LIMITS } from '@squadlogic/core/rosterSizing.js';
import { isCoachingLeadAnswer } from '@squadlogic/core/coachingLeads.js';
import { FEATURE_DEFAULTS } from '../constants/featureFlags.js';
import { createUuid } from '../utils/teamReviewPersistence.js';

function localEnrollment(snapshot) {
  const heldSeats = new Map(
    snapshot.teams.flatMap((team) => team.playerIds.map((id) => [id, team.divisionId]))
  );
  const paused = new Set(
    snapshot.players.filter((p) => ['pending', 'inactive'].includes(p.status)).map((p) => p.id)
  );
  const players = snapshot.players
    .filter((row) => row.division_id && (heldSeats.has(row.id) || !paused.has(row.id)))
    .map((row) => ({
      ...row,
      division: row.division_id,
      firstName: row.first_name,
      lastName: row.last_name,
      name: `${row.first_name} ${row.last_name}`,
      naturalAge: row.natural_age,
      isCoachingLead: isCoachingLeadAnswer(row.willing_to_coach),
    }));
  const { players: prepared, diagnostics } = prepareTeamingInput({
    players,
    roster: snapshot.players,
    coaches: (snapshot.coaches ?? [])
      .filter((c) => c.status !== 'inactive')
      .map((c) => ({
        id: c.id,
        children: c.childPlayerIds
          .filter((id) => !paused.has(id))
          .map((player_id) => ({ player_id })),
        can_coach_multiple_teams: c.canCoachMultipleTeams,
      })),
    divisions: snapshot.divisions,
    seasonYear: snapshot.league.seasonYear,
    cutoffMode: snapshot.league.ageCutoffMode,
    cutoffMonth: snapshot.league.ageCutoffMonth,
    cutoffDay: snapshot.league.ageCutoffDay,
    heldSeats,
  });
  return { prepared, diagnostics, heldSeats };
}

/** Count the players the local generator considers, using the same season and held-seat rules. */
export function localDivisionEnrollment(snapshot) {
  const { prepared } = localEnrollment(snapshot);
  const seats = seatsFromPlacedPlayers(prepared);
  const counts = summarizeSeats({ seats, divisions: snapshot.divisions }).byDivision;
  const registered = new Map();
  const coaches = new Map();
  for (const player of snapshot.players) {
    registered.set(player.division_id, (registered.get(player.division_id) ?? 0) + 1);
  }
  for (const [index, seat] of seats.entries()) {
    const coachId = prepared[index].coachId;
    if (!seat.seatedDivision || seat.waitlisted || !coachId) continue;
    if (!coaches.has(seat.seatedDivision)) coaches.set(seat.seatedDivision, new Set());
    coaches.get(seat.seatedDivision).add(coachId);
  }
  return new Map(
    snapshot.divisions.map(({ id }) => [
      id,
      {
        registered: registered.get(id) ?? 0,
        eligible: counts.get(id).seated,
        coaches: coaches.get(id)?.size ?? 0,
      },
    ])
  );
}

/** Project a wider band through the same placement rules across every division in the season. */
export function previewLocalAgeBand(snapshot, division, age) {
  const bounds = normalizeDivisionAgeBounds(division);
  if (
    !Number.isInteger(age) ||
    age < 1 ||
    age > 25 ||
    bounds.minAge == null ||
    bounds.maxAge == null
  )
    return null;
  const minAge = Math.min(age, bounds.minAge);
  const maxAge = Math.max(age, bounds.maxAge);
  if (minAge === bounds.minAge && maxAge === bounds.maxAge) return null;
  const divisions = snapshot.divisions.map((row) =>
    row.id === division.id ? { ...row, min_age: minAge, max_age: maxAge } : row
  );
  const project = (source) => {
    const { prepared } = localEnrollment(source);
    return seatsFromPlacedPlayers(prepared).map((seat, i) => ({
      id: seat.playerId,
      division: seat.seatedDivision,
      placement: prepared[i].placement,
    }));
  };
  const before = new Map(project(snapshot).map((seat) => [seat.id, seat]));
  const changes = [];
  for (const seat of project({ ...snapshot, divisions })) {
    const previous = before.get(seat.id);
    if (previous.division !== seat.division || previous.placement !== seat.placement)
      changes.push({
        playerId: seat.id,
        from: previous.division,
        to: seat.division,
        previousPlacement: previous.placement,
        placement: seat.placement,
      });
  }
  return { minAge, maxAge, changes };
}

/** Generate from the current durable players and preserve all earlier reviewed rosters. */
export function prepareLocalTeams(snapshot, { divisionId, teamCount, seed = undefined }) {
  const division = snapshot.divisions.find((row) => row.id === divisionId);
  if (!division) throw new Error('Choose a division in this league.');
  if (!Number.isSafeInteger(teamCount) || teamCount < 1 || teamCount > 1000) {
    throw new Error('Choose a team count between 1 and 1,000.');
  }
  const prior = snapshot.teams.filter((team) => team.divisionId === divisionId);
  if (prior.length && teamCount < prior.length) {
    throw new Error(
      `This division already has ${prior.length} saved teams. Keep that many or add teams to preserve the reviewed rosters.`
    );
  }
  // The core preserves reviewed teams. Add the explicitly requested empty teams
  // before placing late players so the count is honored even when no one new has registered.
  const shells = [...prior];
  const names = new Set(prior.map((t) => t.name.trim().toLowerCase()));
  for (let number = prior.length + 1; prior.length && shells.length < teamCount; number++) {
    const name = `${division.name} Team ${String(number).padStart(2, '0')}`;
    if (names.has(name.toLowerCase())) continue;
    names.add(name.toLowerCase());
    shells.push({ id: createUuid(), name, divisionId, locked: false, playerIds: [] });
  }
  const { prepared, diagnostics, heldSeats } = localEnrollment(snapshot);
  const existingSnapshot = prior.length
    ? {
        status: 'review',
        teamsByDivision: {
          [divisionId]: shells.map((team) => ({
            ...team,
            coachId: team.leadCoachId ?? null,
            division: divisionId,
            players: team.playerIds.map((id) => ({ id })),
          })),
        },
      }
    : null;
  const result = generateTeams({
    players: prepared.filter((row) => row.division === divisionId),
    divisionConfigs: {
      [divisionId]: {
        ...(division.rosterLimits ?? DEFAULT_ROSTER_LIMITS),
        id: divisionId,
        teamsCount: teamCount,
        slotsPerWeek: 0,
        teamNamePrefix: `${division.name} Team`,
        teamCountOverride: teamCount,
      },
    },
    existingSnapshot,
    featureFlags: FEATURE_DEFAULTS,
    generationMode: existingSnapshot ? 'review' : 'draft',
    seed,
  });
  const known = new Map(shells.map((team) => [team.id, team]));
  const teams = (result.teamsByDivision[divisionId] || []).map((team) => ({
    id: known.has(team.id) ? team.id : createUuid(),
    name: known.get(team.id)?.name ?? team.name,
    locked: known.get(team.id)?.locked ?? false,
    ...((known.has(team.id) ? known.get(team.id).leadCoachId : team.coachId)
      ? { leadCoachId: known.get(team.id)?.leadCoachId ?? team.coachId }
      : {}),
    ...(known.get(team.id)?.assistantCoachIds?.length
      ? { assistantCoachIds: known.get(team.id).assistantCoachIds }
      : {}),
    playerIds: team.players.map((p) => p.id),
  }));
  const playUpListing = diagnostics.playUp.listing.filter((entry) =>
    [entry.registeredDivision, entry.playedDivision].includes(divisionId)
  );
  const waitlistExceptions = diagnostics.waitlistExceptions.filter(
    (entry) => entry.division === divisionId
  );
  const unplaced = result.overflowByDivision[divisionId] || [];
  return {
    teams,
    divisionId,
    waitlistPromotions: waitlistExceptions
      .filter((e) =>
        teams.some((t) => t.playerIds.includes(e.playerId) && t.playerIds.includes(e.childId))
      )
      .map(({ playerId, childId, coachId }) => ({ playerId, childId, coachId })),
    unplaced,
    placementReview: playUpListing,
    enrollmentReview: snapshot.players
      .filter(
        (p) =>
          ['pending', 'inactive'].includes(p.status) &&
          (p.division_id === divisionId || heldSeats.get(p.id) === divisionId)
      )
      .map((p) => ({
        playerId: p.id,
        name: [p.first_name, p.last_name].filter(Boolean).join(' '),
        status: p.status,
        teamId: prior.find((t) => t.playerIds.includes(p.id))?.id ?? null,
      })),
    reviewResults: {
      ...result,
      playUpByDivision: { [divisionId]: playUpListing },
      waitlistExceptionsByDivision: { [divisionId]: waitlistExceptions },
    },
    diagnostics: {
      playerFacts: [
        ...(result.teamsByDivision[divisionId] ?? []).flatMap((t) => t.players),
        ...unplaced.flatMap((e) => e.players),
      ].map(
        /** @param {{id:string,placement?:string,status?:string,naturalAge?:number}} p */ (p) => ({
          playerId: p.id,
          placement: p.placement ?? 'unknown',
          waitlisted: p.status === 'waitlist',
          naturalAge: Number.isFinite(p.naturalAge) ? p.naturalAge : null,
        })
      ),
      unplaced: unplaced.map((entry) => ({
        playerIds: entry.players.map((p) => p.id),
        reason: entry.reason,
      })),
      playUp: playUpListing.map(
        ({
          playerId,
          kind,
          requested,
          naturalAge,
          registeredDivision,
          playedDivision,
          heldSeat,
          ageExceptionApplied,
          buddyId,
          buddyDivision,
          ruleDivision,
        }) => ({
          playerId,
          kind,
          requested,
          naturalAge,
          registeredDivision,
          playedDivision,
          heldSeat: Boolean(heldSeat),
          ...(ageExceptionApplied ? { ageExceptionApplied: true } : {}),
          buddyFacts: { playerId: buddyId ?? null, divisionId: buddyDivision ?? null },
          ruleDivision: ruleDivision ?? null,
        })
      ),
    },
  };
}

export function restoreLocalRosterReview(_snapshot, run) {
  if (!run.diagnostics) return null;
  const facts = new Map((run.diagnostics.playerFacts ?? []).map((p) => [p.playerId, p]));
  const playerFact = (p) => ({
    id: p.playerId,
    name: p.name,
    placement: p.placement,
    status: p.waitlisted ? 'waitlist' : 'active',
    naturalAge: p.naturalAge,
    reviewReason:
      p.placement === 'no_division' && Number.isFinite(p.naturalAge)
        ? `no suitable division holds natural age ${p.naturalAge}`
        : null,
  });
  return {
    recordedSeatFacts: Boolean(run.diagnostics.playerFacts),
    teamsByDivision: {
      [run.divisionId]: run.teams.map((team) => ({
        ...team,
        players: team.playerIds
          .filter((id) => facts.has(id))
          .map((id) => playerFact(facts.get(id))),
      })),
    },
    overflowByDivision: {
      [run.divisionId]: run.diagnostics.unplaced.map((e) => ({
        ...e,
        players: e.players.map((p) => (facts.has(p.id) ? playerFact(facts.get(p.id)) : p)),
      })),
    },
    playUpByDivision: {
      [run.divisionId]: run.diagnostics.playUp.map((e) => ({
        ...e,
        buddyFactsRecorded: Object.hasOwn(e, 'buddyId'),
      })),
    },
    waitlistExceptionsByDivision: { [run.divisionId]: run.diagnostics.waitlistExceptions ?? [] },
  };
}
