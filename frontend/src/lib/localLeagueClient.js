import { invokeDesktop } from './desktopNative.js';
import { parseLocalLeagueResponse } from './localLeagueSchemas.js';

/** One unlocked native session. The native vault determines the acting profile. */
export function createLocalLeagueClient(session, invoke = invokeDesktop, boundSeason = undefined) {
  const action = async (input) => {
    const request =
      boundSeason && !['listLeagues', 'createLeague'].includes(input.type)
        ? { seasonId: boundSeason, ...input }
        : input;
    return parseLocalLeagueResponse(
      request,
      await invoke('local_league_action', { session, request })
    );
  };
  return {
    forSeason: (seasonId) => createLocalLeagueClient(session, invoke, seasonId),
    listLeagues: () => action({ type: 'listLeagues' }),
    createLeague: ({ name, seasonName, seasonYear, operationId = crypto.randomUUID() }) =>
      action({ type: 'createLeague', operationId, name, seasonName, seasonYear }),
    readLeague: (leagueId, seasonId = undefined) =>
      action({ type: 'readLeague', leagueId, ...(seasonId ? { seasonId } : {}) }),
    setPlayerAgeException: (
      leagueId,
      seasonId,
      expectedRevision,
      playerId,
      divisionId,
      enabled,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'setPlayerAgeException',
        leagueId,
        seasonId,
        expectedRevision,
        playerId,
        divisionId,
        enabled,
        operationId,
      }),
    setPlayerDivision: (
      leagueId,
      seasonId,
      expectedRevision,
      playerId,
      divisionId,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'setPlayerDivision',
        leagueId,
        seasonId,
        expectedRevision,
        playerId,
        divisionId,
        operationId,
      }),
    setPlayerStatus: (
      leagueId,
      seasonId,
      expectedRevision,
      { playerId, status },
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'setPlayerStatus',
        leagueId,
        seasonId,
        expectedRevision,
        playerId,
        status,
        operationId,
      }),
    setTeamRosterLocked: (
      leagueId,
      seasonId,
      expectedRevision,
      { teamId, locked },
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'changeTeam',
        leagueId,
        seasonId,
        expectedRevision,
        teamId,
        operationId,
        edit: { type: 'lock', locked },
      }),
    renameTeam: (
      leagueId,
      seasonId,
      expectedRevision,
      { teamId, name },
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'changeTeam',
        leagueId,
        seasonId,
        expectedRevision,
        teamId,
        operationId,
        edit: { type: 'rename', name },
      }),
    saveDivisionRosterLimits: (
      leagueId,
      expectedRevision,
      divisionId,
      rosterLimits,
      operationId = crypto.randomUUID(),
      clearPlayFormat = false,
      formatOnly = false
    ) =>
      action({
        type: 'saveDivisionRosterLimits',
        leagueId,
        expectedRevision,
        divisionId,
        rosterLimits,
        ...(clearPlayFormat && { clearPlayFormat: true }),
        ...(formatOnly && { formatOnly: true }),
        operationId,
      }),
    previewRegistrations: (leagueId, expectedRevision, rows) =>
      action({ type: 'previewRegistrations', leagueId, expectedRevision, rows }),
    applyRegistrations: (
      leagueId,
      expectedRevision,
      rows,
      operationId,
      previewToken,
      sourceLabel = undefined
    ) =>
      action({
        type: 'applyRegistrations',
        ...(sourceLabel === undefined ? {} : { sourceLabel }),
        leagueId,
        expectedRevision,
        rows,
        operationId,
        previewToken,
      }),
    saveRoster: (
      leagueId,
      expectedRevision,
      { divisionId, teams, diagnostics = { unplaced: [], playUp: [] }, waitlistPromotions = [] },
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'saveRoster',
        ...(waitlistPromotions.length ? { waitlistPromotions } : {}),
        leagueId,
        expectedRevision,
        divisionId,
        teams,
        diagnostics,
        operationId,
      }),
  };
}
