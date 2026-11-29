import { canonicalJson } from '@squadlogic/core/scenario/inputs.js';
import { scopeSchedulerRunsToActiveSeason } from './schedulerRunFilters.js';
import { isUuid } from './teamReviewPersistence.js';

// The run keeps generator teams on a newly generated review and database-shaped teams after a manual
// movement. Recognize only the submitted fields we can verify against that saved run's own results.
function savedTeamMatches(row, saved, organizationId) {
  if (
    !saved ||
    row.organization_id !== organizationId ||
    !isUuid(row.division_id) ||
    typeof row.name !== 'string' ||
    !row.name.trim() ||
    !Object.hasOwn(row, 'coach_id')
  )
    return false;
  // Omitting an optional field can also change a roster. A generated team uses camelCase for its
  // assistants and a manually staged roster uses the same snake_case row that the save sends.
  if (
    (!Object.hasOwn(row, 'notes') && saved.notes) ||
    (!Object.hasOwn(row, 'assistant_coach_ids') &&
      (saved.assistant_coach_ids ?? saved.assistantCoachIds)?.length)
  )
    return false;
  return Object.entries(row).every(([key, value]) => {
    if (key === 'organization_id') return true;
    if (Object.hasOwn(saved, key)) return canonicalJson(value) === canonicalJson(saved[key]);
    if (key === 'coach_id') return value === (isUuid(saved.coachId) ? saved.coachId : null);
    if (
      key === 'assistant_coach_ids' &&
      (saved.assistantCoachIds == null || Array.isArray(saved.assistantCoachIds))
    ) {
      return (
        canonicalJson(value) ===
        canonicalJson([...new Set((saved.assistantCoachIds ?? []).filter(isUuid))])
      );
    }
    return false;
  });
}

/** A restored draft's UUID alone cannot prove which roster was accepted. */
export async function readTeamReviewReceipt(client, snapshot, organizationId, seasonSettingsId) {
  const metadata = snapshot?.runMetadata;
  const runId = snapshot?.lastRunId;
  if (
    !isUuid(runId) ||
    !organizationId ||
    !seasonSettingsId ||
    metadata?.runId !== runId ||
    metadata.organizationId !== organizationId ||
    (metadata.seasonSettingsId ?? metadata.seasonId) !== seasonSettingsId
  ) {
    throw new Error(
      'This draft does not identify a team run in the selected organization and season.'
    );
  }
  const query = client
    .from('scheduler_runs')
    .select(
      'id,organization_id,season_settings_id,season_id,run_type,status,parameters,metrics,results'
    )
    .eq('organization_id', organizationId)
    .eq('run_type', 'team')
    .eq('id', runId);
  const { data: saved, error } = await scopeSchedulerRunsToActiveSeason(
    query,
    seasonSettingsId
  ).maybeSingle();
  if (error) throw new Error(error.message || 'The saved team run could not be read.');
  if (!saved) return 'unsaved';
  if (
    saved.id !== runId ||
    saved.organization_id !== organizationId ||
    saved.run_type !== 'team' ||
    (saved.season_settings_id ?? saved.season_id) !== seasonSettingsId
  ) {
    throw new Error('The saved team run did not match this draft’s organization and season.');
  }
  const rows = snapshot.payload?.teamRows;
  const players = snapshot.payload?.teamPlayerRows;
  const teams = saved.results?.teams;
  if (
    saved.status !== 'completed' ||
    metadata.status !== saved.status ||
    metadata.runType !== saved.run_type ||
    !Array.isArray(snapshot.manualOverrides ?? []) ||
    snapshot.manualOverrides?.length ||
    !Array.isArray(rows) ||
    !rows.length ||
    !Array.isArray(teams) ||
    teams.length !== rows.length ||
    !Array.isArray(players) ||
    !Array.isArray(saved.results?.team_players) ||
    !['parameters', 'metrics', 'results'].every(
      (key) => metadata[key] && canonicalJson(metadata[key]) === canonicalJson(saved[key])
    ) ||
    canonicalJson(players) !== canonicalJson(saved.results.team_players)
  )
    return 'different';
  const byId = new Map(teams.map((team) => [team?.id, team]));
  const ids = new Set(rows.map((row) => row?.id));
  return ids.size === rows.length &&
    rows.every((row) => isUuid(row?.id) && savedTeamMatches(row, byId.get(row.id), organizationId))
    ? 'saved'
    : 'different';
}
