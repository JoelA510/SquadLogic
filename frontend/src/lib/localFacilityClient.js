import { z } from 'zod';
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
    async saveWeeklyTemplate(format) {
      const receipt = await invoke('local_save_weekly_template', {
        session,
        format: z.enum(['csv', 'xlsx']).parse(format),
      });
      return z
        .discriminatedUnion('status', [
          z.object({ status: z.literal('canceled') }),
          z.object({
            status: z.literal('saved'),
            fileName: z.string().min(1),
            byteLength: z.number().int().positive(),
            sha256: z.string().regex(/^[a-f0-9]{64}$/),
          }),
        ])
        .parse(receipt);
    },
    previewFieldTemplate: (leagueId, seasonId, expectedRevision, edits) =>
      action({
        type: 'previewFieldTemplate',
        leagueId,
        seasonId,
        expectedRevision,
        edits,
      }),
    applyFieldTemplate: (leagueId, seasonId, expectedRevision, edits, previewToken, operationId) =>
      action({
        type: 'applyFieldTemplate',
        leagueId,
        seasonId,
        expectedRevision,
        edits,
        previewToken,
        operationId,
      }),
    previewAvailabilitySharing: (leagueId, seasonId, expectedRevision, change) =>
      action({ type: 'previewAvailabilitySharing', leagueId, seasonId, expectedRevision, change }),
    applyAvailabilitySharing: (
      leagueId,
      seasonId,
      expectedRevision,
      change,
      previewToken,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'applyAvailabilitySharing',
        leagueId,
        seasonId,
        expectedRevision,
        change,
        previewToken,
        operationId,
      }),
    previewRollover: (leagueId, sourceSeasonId, expectedRevision, settings) =>
      action({ type: 'previewRollover', leagueId, sourceSeasonId, expectedRevision, settings }),
    createSeasonFrom: (
      leagueId,
      sourceSeasonId,
      expectedRevision,
      settings,
      previewToken,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'createSeasonFrom',
        leagueId,
        sourceSeasonId,
        expectedRevision,
        settings,
        previewToken,
        operationId,
      }),
    previewActivation: (leagueId, seasonId, expectedRevision) =>
      action({ type: 'previewActivation', leagueId, seasonId, expectedRevision }),
    activateSeason: (
      leagueId,
      seasonId,
      expectedRevision,
      previewToken,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'activateSeason',
        leagueId,
        seasonId,
        expectedRevision,
        previewToken,
        operationId,
      }),
    saveSeasonCutoff: (
      leagueId,
      seasonId,
      expectedRevision,
      cutoff,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'saveSeasonCutoff',
        leagueId,
        seasonId,
        expectedRevision,
        cutoff,
        operationId,
      }),
    renameDivision: (
      leagueId,
      seasonId,
      expectedRevision,
      divisionId,
      name,
      genderPolicy,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'renameDivision',
        leagueId,
        seasonId,
        expectedRevision,
        divisionId,
        name,
        genderPolicy,
        operationId,
      }),
    createDivision: (
      leagueId,
      seasonId,
      expectedRevision,
      name,
      operationId = crypto.randomUUID()
    ) =>
      action({ type: 'createDivision', leagueId, seasonId, expectedRevision, name, operationId }),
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
    setSubfieldEnd: (
      leagueId,
      seasonId,
      expectedRevision,
      subfieldId,
      effectiveTo,
      operationId = crypto.randomUUID()
    ) =>
      action({
        type: 'setSubfieldEnd',
        leagueId,
        seasonId,
        expectedRevision,
        subfieldId,
        effectiveTo,
        operationId,
      }),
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
