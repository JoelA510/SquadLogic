import { invokeDesktop } from './desktopNative.js';
import { checkLocalFacilityRequest, checkLocalFacilityResponse } from './localFacilitySchemas.js';

export function createLocalFacilityClient(session, invoke = invokeDesktop) {
  const action = async (input) => {
    const request = checkLocalFacilityRequest(input);
    return checkLocalFacilityResponse(
      request,
      await invoke('local_league_action', { session, request })
    );
  };
  return {
    listSeasons: (leagueId) => action({ type: 'listSeasons', leagueId }),
    readFacilities: (leagueId, seasonId) => action({ type: 'readFacilities', leagueId, seasonId }),
    createSeason: (
      leagueId,
      expectedRevision,
      { seasonName, seasonYear },
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'createSeason',
        leagueId,
        expectedRevision,
        seasonName,
        seasonYear,
        operationId,
      }),
    setActiveSeason: (leagueId, seasonId, expectedRevision, operationId = crypto.randomUUID()) =>
      action({ type: 'setActiveSeason', leagueId, seasonId, expectedRevision, operationId }),
    saveSeasonSettings: (
      leagueId,
      seasonId,
      expectedRevision,
      settings,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'saveSeasonSettings',
        leagueId,
        seasonId,
        expectedRevision,
        settings,
        operationId,
      }),
    saveDivisionAgeBand: (
      leagueId,
      seasonId,
      expectedRevision,
      divisionId,
      band,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'saveDivisionAgeBand',
        leagueId,
        seasonId,
        expectedRevision,
        divisionId,
        band,
        operationId,
      }),
    saveFacility: (
      leagueId,
      seasonId,
      expectedRevision,
      record,
      operationId = crypto.randomUUID()
    ) =>
      action({ type: 'saveFacility', leagueId, seasonId, expectedRevision, record, operationId }),
    removeBlackout: (
      leagueId,
      seasonId,
      expectedRevision,
      blackoutId,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'removeBlackout',
        leagueId,
        seasonId,
        expectedRevision,
        blackoutId,
        operationId,
      }),
  };
}
