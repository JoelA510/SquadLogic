import { generateTeams } from '@squadlogic/core/teamGeneration.js';
import { prepareTeamingInput } from '@squadlogic/core/teamingPipeline.js';
import { DEFAULT_ROSTER_LIMITS } from '@squadlogic/core/rosterSizing.js';
import { isCoachingLeadAnswer } from '@squadlogic/core/coachingLeads.js';
import { FEATURE_DEFAULTS } from '../constants/featureFlags.js';
import { createUuid } from '../utils/teamReviewPersistence.js';

/** Generate from the current durable players and preserve all earlier reviewed rosters. */
export function prepareLocalTeams(snapshot, { divisionId, teamCount, seed = undefined }) {
  const division = snapshot.divisions.find((row) => row.id === divisionId);
  if (!division) throw new Error('Choose a division in this league.');
  if (!Number.isSafeInteger(teamCount) || teamCount < 1 || teamCount > 1000) {
    throw new Error('Choose a team count between 1 and 1,000.');
  }
  const prior = snapshot.teams.filter((team) => team.divisionId === divisionId);
  const heldSeats = new Map(
    snapshot.teams.flatMap((team) => team.playerIds.map((id) => [id, team.divisionId]))
  );
  const players = snapshot.players
    .filter((row) => row.division_id)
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
    coaches: [],
    divisions: snapshot.divisions,
    seasonYear: snapshot.league.seasonYear,
    cutoffMode: snapshot.league.ageCutoffMode,
    heldSeats,
  });
  const existingSnapshot = prior.length
    ? {
        status: 'review',
        teamsByDivision: {
          [divisionId]: prior.map((team) => ({
            ...team,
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
  const known = new Map(prior.map((team) => [team.id, team]));
  const teams = (result.teamsByDivision[divisionId] || []).map((team) => ({
    id: known.has(team.id) ? team.id : createUuid(),
    name: team.name,
    locked: known.get(team.id)?.locked ?? false,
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
    unplaced,
    placementReview: playUpListing,
    reviewResults: {
      ...result,
      playUpByDivision: { [divisionId]: playUpListing },
      waitlistExceptionsByDivision: { [divisionId]: waitlistExceptions },
    },
    diagnostics: {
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
        }) => ({
          playerId,
          kind,
          requested,
          naturalAge,
          registeredDivision,
          playedDivision,
          heldSeat: Boolean(heldSeat),
        })
      ),
    },
  };
}

export function restoreLocalRosterReview(snapshot, run) {
  if (!run.diagnostics) return null;
  const players = new Map(snapshot.players.map((player) => [player.id, player]));
  return {
    teamsByDivision: {
      [run.divisionId]: run.teams.map((team) => ({
        ...team,
        players: team.playerIds.map((id) => {
          const source = players.get(id);
          return {
            id,
            name: source ? `${source.first_name} ${source.last_name}` : 'Unknown player',
          };
        }),
      })),
    },
    overflowByDivision: { [run.divisionId]: run.diagnostics.unplaced },
    playUpByDivision: { [run.divisionId]: run.diagnostics.playUp },
  };
}
