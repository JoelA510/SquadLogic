import { resolveZonedInstant } from '@squadlogic/core/timing/seasonClock.js';
import { deriveCurrentGameRuns, mockUpdateSavedGameScore } from './mockGameScores.js';
import {
  captureMockLeagueVersions,
  readMockLeagueVersions,
  versionFailure,
  versionFields,
  versionLabels,
} from './mockLeagueVersions.js';

const placement = ['game_slot_id', 'slot_id', 'field_id', 'week_index', 'start', 'end'];
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const unchangedExcept = (v, keys) =>
  v.before &&
  v.after &&
  [...new Set([...Object.keys(v.before), ...Object.keys(v.after)])].every(
    (k) => keys.includes(k) || same(v.before[k], v.after[k])
  );
const find = (db, table, org, id, key = 'id') =>
  (db[table] ?? []).find((r) => r.organization_id === org && r[key] === id);

function slotInstant(slot, end, timeZone) {
  if (!slot) return NaN;
  const stored = end ? slot.end : slot.start;
  if (stored != null) return Date.parse(stored);
  const { iso } = resolveZonedInstant({
    date: slot.slot_date,
    time: end ? slot.end_time : slot.start_time,
    timeZone,
  });
  return iso ? Date.parse(iso) : NaN;
}

function preview(db, org, source, side) {
  const versions = db.__leagueVersions?.[org] ?? [];
  const v = versions.find((r) => r.revision === String(source));
  if (!['before', 'after'].includes(side))
    return versionFailure('22023', 'Select the before or after value');
  if (!v) return versionFailure('P0002', 'The selected version could not be found.');
  const desired = v[side];
  let before = null,
    proposed = null,
    blockedReason = null;
  const game = find(db, 'game_assignments', org, v.recordId);
  const currentRuns = new Set(
    deriveCurrentGameRuns(db)
      .filter((r) => r.organization_id === org)
      .map((r) => r.run_id)
  );
  switch (v.kind) {
    case 'team': {
      before = versionFields(find(db, 'teams', org, v.recordId), ['name']);
      proposed = { name: desired?.name ?? null };
      if (!before || !unchangedExcept(v, ['name']))
        blockedReason =
          'This entry includes a change beyond a team rename. Review the team in its season.';
      break;
    }
    case 'score': {
      const sides = ['home_team_id', 'away_team_id'];
      const score = find(db, 'game_scores', org, v.recordId, 'game_id');
      before = game
        ? {
            ...versionFields(game, sides),
            score_home: score?.score_home ?? null,
            score_away: score?.score_away ?? null,
          }
        : null;
      proposed = {
        ...versionFields(desired ?? v.after ?? v.before, sides),
        score_home: desired?.score_home ?? null,
        score_away: desired?.score_away ?? null,
      };
      if (!game || sides.some((k) => game[k] !== proposed[k]))
        blockedReason =
          'The original game and both sides must match before this score can be restored.';
      else if (
        desired &&
        !(db.organizations ?? []).find((o) => o.id === org)?.feature_flags?.score_entry
      )
        blockedReason = 'Enable score entry in organization settings before restoring a score.';
      else if (desired && !currentRuns.has(game.run_id))
        blockedReason =
          'Reopen the current season schedule to select a game that can receive a score.';
      break;
    }
    case 'game': {
      before = versionFields(game, placement);
      proposed = versionFields(desired, placement);
      const slot = find(db, 'game_slots', org, desired?.game_slot_id);
      const season = find(db, 'season_settings', org, game?.season_settings_id);
      const start = slotInstant(slot, false, season?.timezone);
      const end = slotInstant(slot, true, season?.timezone);
      const others = (db.game_assignments ?? []).filter(
        (g) => g.organization_id === org && g.id !== v.recordId && currentRuns.has(g.run_id)
      );
      if (!game || !v.before || !v.after)
        blockedReason = 'Select a reschedule of an existing game.';
      else if (
        !unchangedExcept(v, [...placement, 'assignment_source']) ||
        (v.before.assignment_source !== v.after.assignment_source &&
          !(v.before.assignment_source === 'auto' && v.after.assignment_source === 'manual')) ||
        ['home_team_id', 'away_team_id', 'season_settings_id'].some((k) => game[k] !== desired[k])
      )
        blockedReason = 'This version changes more than the placement or names different teams.';
      else if (game.published || find(db, 'game_scores', org, v.recordId, 'game_id'))
        blockedReason =
          'This game is published or has a score. Review its protection before moving it.';
      else if (!currentRuns.has(game.run_id) || !season || season.status === 'completed')
        blockedReason = 'Only a game on the current schedule of an editable season can move.';
      else if (
        !slot ||
        slot.field_id !== desired.field_id ||
        start !== Date.parse(desired.start) ||
        end !== Date.parse(desired.end)
      )
        blockedReason = 'The original slot no longer has the same field and kickoff.';
      else if (
        others.some(
          (g) =>
            Date.parse(g.start) < end &&
            Date.parse(g.end) > start &&
            [game.home_team_id, game.away_team_id].some(
              (t) => t === g.home_team_id || t === g.away_team_id
            )
        )
      )
        blockedReason = 'One of these teams now plays another game during the historical slot.';
      else if (others.some((g) => g.game_slot_id === slot.id || g.slot_id === slot.id))
        blockedReason =
          'Another game now occupies the historical slot. Choose an empty slot in the schedule.';
      break;
    }
    case 'membership': {
      const current = (db.team_players ?? []).filter(
        (r) => r.organization_id === org && r.player_id === v.relatedId
      );
      const changes = versions.filter(
        (r) =>
          r.kind === 'membership' &&
          r.command === v.command &&
          r.relatedId === v.relatedId &&
          r[side]
      );
      const target = changes.length === 1 ? changes[0][side].team_id : null;
      const player = find(db, 'players', org, v.relatedId);
      before = { team_id: current[0]?.team_id ?? null, player_id: v.relatedId };
      proposed = { team_id: target, player_id: v.relatedId };
      if (changes.length > 1 || current.length > 1)
        blockedReason =
          'This player has more than one affected roster. Review each roster in the team builder.';
      else if (!player) blockedReason = 'The player is no longer in this organization.';
      else if (target && find(db, 'teams', org, target)?.division_id !== player.division_id)
        blockedReason = 'The historical team is no longer in the player’s current division.';
      break;
    }
    default:
      blockedReason = 'This change requires a fixture review in its season.';
  }
  return {
    data: {
      kind: v.kind,
      recordId: v.recordId,
      relatedId: v.relatedId,
      sourceRevision: v.revision,
      baseRevision: versions.at(-1).revision,
      before,
      proposed,
      beforeLabels: versionLabels(db, org, before),
      proposedLabels: versionLabels(db, org, proposed),
      changed: !same(before, proposed),
      blockedReason,
    },
    error: null,
  };
}

export function handleMockLeagueHistory(db, name, p, ctx) {
  if (
    ![
      'list_league_record_versions',
      'preview_league_record_restore',
      'apply_league_record_restore',
    ].includes(name)
  )
    return null;
  const org = p.p_organization_id,
    actor = ctx.currentUserId;
  if (!actor || !ctx.isOrgAdmin(org))
    return versionFailure('42501', 'Organization administration access required');
  if (name === 'list_league_record_versions') return readMockLeagueVersions(db, p);
  const source = String(p.p_source_revision),
    side = p.p_side,
    expected = String(p.p_expected_revision);
  const receiptKey = JSON.stringify([org, actor, p.p_operation_id]);
  if (name === 'apply_league_record_restore') {
    if (!p.p_operation_id || p.p_expected_revision == null)
      return versionFailure('22023', 'Reopen the restore preview');
    const prior = db.__leagueRestoreReceipts?.[receiptKey];
    if (prior)
      return prior.source === source && prior.side === side && prior.expected === expected
        ? { data: prior.result, error: null }
        : versionFailure('22023', 'This operation already belongs to another restore');
  }
  const checked = preview(db, org, source, side);
  if (name === 'preview_league_record_restore' || checked.error) return checked;
  const review = checked.data;
  if (expected !== review.baseRevision)
    return versionFailure(
      '40001',
      'The organization changed after your preview. Review the current values and confirm again.'
    );
  if (review.blockedReason || !review.changed)
    return versionFailure(
      '22023',
      review.blockedReason || 'The current values already match this version'
    );
  const prior = structuredClone(db),
    id = review.recordId,
    target = review.proposed;
  if (review.kind === 'score') {
    const result = mockUpdateSavedGameScore(
      db,
      {
        p_organization_id: org,
        p_game_id: id,
        p_score_home: target.score_home,
        p_score_away: target.score_away,
        p_metadata: { restored_revision: source },
      },
      {
        ...ctx,
        isOrgMember: ctx.isOrgAdmin,
        seasonRefusal: (rows) => ctx.checkSeason('game_scores', rows),
      }
    );
    if (result.error) return result;
    if (target.score_home == null) ctx.markDeleted(db, 'game_scores', [id]);
  } else if (review.kind === 'membership') {
    const player = find(db, 'players', org, review.relatedId);
    const denied = ctx.checkSeason('players', [player]);
    if (denied) return denied;
    const old = (db.team_players ?? []).filter(
      (r) => r.organization_id === org && r.player_id === player.id
    );
    ctx.markDeleted(
      db,
      'team_players',
      old.map((r) => r.team_id + ':' + player.id)
    );
    db.team_players = (db.team_players ?? []).filter(
      (r) => !(r.organization_id === org && r.player_id === player.id)
    );
    if (target.team_id)
      db.team_players.push({
        organization_id: org,
        team_id: target.team_id,
        player_id: player.id,
        role: 'player',
        source: 'manual',
      });
    player.team_id = target.team_id;
  } else {
    const table = review.kind === 'team' ? 'teams' : 'game_assignments';
    const row = find(db, table, org, id);
    const denied = ctx.checkSeason(table, [row]);
    if (denied) return denied;
    Object.assign(row, target, { updated_at: new Date().toISOString() });
  }
  captureMockLeagueVersions(prior, db, actor, source);
  const revision = db.__leagueVersions[org].at(-1).revision;
  if (BigInt(revision) <= BigInt(expected))
    return versionFailure('40001', 'The restore did not produce a new version');
  const result = { recordId: id, revision, sourceRevision: source, operationId: p.p_operation_id };
  (db.__leagueRestoreReceipts ??= {})[receiptKey] = { source, side, expected, result };
  (db.audit_log ??= []).push({
    id: crypto.randomUUID(),
    organization_id: org,
    user_id: actor,
    action: 'league.version_restored',
    resource_type: 'league_record_versions',
    resource_id: id,
    metadata: { ...result, kind: review.kind, side, before: review.before, after: target },
    created_at: new Date().toISOString(),
  });
  return { data: result, error: null };
}
