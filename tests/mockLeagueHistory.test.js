import { describe, expect, it } from 'vitest';
import { captureMockLeagueVersions } from '../frontend/src/lib/mockLeagueVersions.js';
import { handleMockLeagueHistory } from '../frontend/src/lib/mockLeagueRestore.js';

function world() {
  const [org, other, actor, season, division, team, second, player] = Array.from(
    { length: 8 },
    () => crypto.randomUUID()
  );
  const db = {
    organizations: [{ id: org, feature_flags: { score_entry: true } }, { id: other }],
    profiles: [{ id: actor, full_name: 'Test admin' }],
    season_settings: [{ id: season, organization_id: org, status: 'active' }],
    teams: [
      { id: team, organization_id: org, division_id: division, name: 'West' },
      { id: second, organization_id: org, division_id: division, name: 'East' },
    ],
    team_players: [
      { organization_id: org, team_id: team, player_id: player, role: 'player', source: 'manual' },
    ],
    players: [{ id: player, organization_id: org, division_id: division, team_id: team }],
    game_assignments: [],
    game_scores: [],
    scheduler_runs: [],
    game_slots: [],
  };
  const ctx = {
    currentUserId: actor,
    isOrgAdmin: (id) => id === org,
    markDeleted: () => {},
    checkSeason: () => null,
  };
  function edit(op) {
    const old = structuredClone(db);
    op(db);
    captureMockLeagueVersions(old, db, actor);
  }
  const call = (name, params = {}) =>
    handleMockLeagueHistory(db, name, { p_organization_id: org, ...params }, ctx);
  const list = (subject, id, params = {}) =>
    call('list_league_record_versions', { p_subject: subject, p_record_id: id, ...params });
  return { org, other, actor, season, division, team, second, player, db, edit, call, list };
}

describe('the mock mirrors reviewed fixture and roster history', () => {
  it('restores a wall-clock slot only while both slot keys are unoccupied', () => {
    const w = world();
    const [id, run, first, next, field] = Array.from({ length: 5 }, () => crypto.randomUUID());
    w.db.season_settings[0].timezone = 'America/Los_Angeles';
    w.db.scheduler_runs.push({
      id: run,
      organization_id: w.org,
      season_settings_id: w.season,
      run_type: 'game',
      status: 'completed',
      completed_at: '2026-10-01T00:00:00Z',
    });
    w.db.game_slots.push({
      id: first,
      field_id: field,
      organization_id: w.org,
      slot_date: '2026-10-10',
      start_time: '10:00:00',
      end_time: '11:00:00',
      capacity: 2,
    });
    w.edit((db) =>
      db.game_assignments.push({
        id,
        run_id: run,
        organization_id: w.org,
        season_settings_id: w.season,
        home_team_id: w.team,
        away_team_id: w.second,
        game_slot_id: first,
        slot_id: first,
        field_id: field,
        week_index: 1,
        assignment_source: 'auto',
        start: '2026-10-10T17:00:00Z',
        end: '2026-10-10T18:00:00Z',
      })
    );
    w.edit((db) =>
      Object.assign(db.game_assignments[0], {
        game_slot_id: next,
        slot_id: next,
        assignment_source: 'manual',
        start: '2026-10-11T17:00:00Z',
        end: '2026-10-11T18:00:00Z',
      })
    );
    const params = {
      p_source_revision: w.list('game', id).data.versions[0].revision,
      p_side: 'before',
    };
    expect(w.call('preview_league_record_restore', params).data.blockedReason).toBeNull();
    w.edit((db) =>
      db.game_assignments.push({
        id: crypto.randomUUID(),
        organization_id: w.org,
        season_settings_id: w.season,
        run_id: run,
        slot_id: first,
        home_team_id: crypto.randomUUID(),
        away_team_id: crypto.randomUUID(),
      })
    );
    expect(w.call('preview_league_record_restore', params).data.blockedReason).toContain(
      'occupies'
    );
  });

  it('pages real renames, excludes unrelated fields, rejects another org and preserves an idempotent restore', () => {
    const w = world();
    w.edit((db) => Object.assign(db.teams[0], { name: 'River', note: 'synthetic private note' }));
    const first = w.list('team', w.team).data.versions[0];
    expect(first).toMatchObject({
      revision: '1',
      before: { name: 'West' },
      after: { name: 'River' },
      actorId: w.actor,
    });
    expect(JSON.stringify(first)).not.toContain('synthetic private note');
    const args = { p_source_revision: first.revision, p_side: 'before' };
    const stale = w.call('preview_league_record_restore', args).data;
    w.edit((db) => {
      db.teams[1].name = 'North';
    });
    const apply = {
      ...args,
      p_expected_revision: stale.baseRevision,
      p_operation_id: crypto.randomUUID(),
    };
    expect(w.call('apply_league_record_restore', apply).error?.code).toBe('40001');
    expect(w.db.teams.map((t) => t.name)).toEqual(['River', 'North']);
    apply.p_expected_revision = w.call('preview_league_record_restore', args).data.baseRevision;
    const receipt = w.call('apply_league_record_restore', apply).data;
    expect(receipt.revision).toBe('3');
    expect(w.call('apply_league_record_restore', apply).data).toEqual(receipt);
    expect(w.db.teams.map((t) => t.name)).toEqual(['West', 'North']);
    const page = w.list('team', w.team, { p_limit: 1 }).data;
    expect(page.versions[0]).toMatchObject({
      revision: '3',
      source: 'restore',
      sourceRevision: '1',
    });
    expect(
      w.list('team', w.team, { p_before_revision: page.nextBeforeRevision }).data.versions
    ).toEqual([first]);
    expect(w.list('team', w.team, { p_organization_id: w.other }).error.code).toBe('42501');
  });
  it('restores a whole player move from either roster and retains the published-game protection', () => {
    const w = world();
    w.edit((db) => {
      db.team_players[0].team_id = w.second;
      db.players[0].team_id = w.second;
    });
    expect(w.list('player', w.player).data.versions).toHaveLength(2);
    const departure = w.list('team', w.team).data.versions[0];
    const params = { p_source_revision: departure.revision, p_side: 'before' };
    const p = w.call('preview_league_record_restore', params).data;
    expect(p).toMatchObject({
      before: { team_id: w.second },
      proposed: { team_id: w.team },
      blockedReason: null,
    });
    const result = w.call('apply_league_record_restore', {
      ...params,
      p_expected_revision: p.baseRevision,
      p_operation_id: crypto.randomUUID(),
    });
    expect(result.error).toBeNull();
    expect(w.db.team_players).toHaveLength(1);
    expect(w.db.team_players[0].team_id).toBe(w.team);
    const gameId = crypto.randomUUID();
    w.edit((db) =>
      db.game_assignments.push({
        id: gameId,
        organization_id: w.org,
        home_team_id: w.team,
        away_team_id: w.second,
        season_settings_id: w.season,
        published: true,
        week_index: 1,
      })
    );
    w.edit((db) => {
      db.game_assignments[0].week_index = 2;
    });
    const game = w.list('game', gameId).data.versions[0];
    expect(
      w.call('preview_league_record_restore', {
        p_source_revision: game.revision,
        p_side: 'before',
      }).data.blockedReason
    ).toContain('published');
  });
});
