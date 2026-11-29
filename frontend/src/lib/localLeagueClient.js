import { invokeDesktop } from './desktopNative.js';
import { parseLocalLeagueResponse } from './localLeagueSchemas.js';

/** One unlocked native session. The native vault determines the acting profile. */
export function createLocalLeagueClient(session, invoke = invokeDesktop) {
  const action = async (request) =>
    parseLocalLeagueResponse(request, await invoke('local_league_action', { session, request }));
  return {
    listLeagues: () => action({ type: 'listLeagues' }),
    createLeague: ({ name, seasonName, seasonYear, operationId = crypto.randomUUID() }) =>
      action({ type: 'createLeague', operationId, name, seasonName, seasonYear }),
    readLeague: (leagueId) => action({ type: 'readLeague', leagueId }),
    saveDivisionRosterLimits: (
      leagueId,
      expectedRevision,
      divisionId,
      rosterLimits,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'saveDivisionRosterLimits',
        leagueId,
        expectedRevision,
        divisionId,
        rosterLimits,
        operationId,
      }),
    previewRegistrations: (leagueId, expectedRevision, rows) =>
      action({ type: 'previewRegistrations', leagueId, expectedRevision, rows }),
    applyRegistrations: (leagueId, expectedRevision, rows, operationId, previewToken) =>
      action({
        type: 'applyRegistrations',
        leagueId,
        expectedRevision,
        rows,
        operationId,
        previewToken,
      }),
    saveRoster: (
      leagueId,
      expectedRevision,
      { divisionId, teams, diagnostics = { unplaced: [], playUp: [] } },
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'saveRoster',
        leagueId,
        expectedRevision,
        divisionId,
        teams,
        diagnostics,
        operationId,
      }),
  };
}
