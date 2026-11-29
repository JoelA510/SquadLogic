// Mirror the hosted trigger allowlists. Only these values enter fixture and roster history.
import { z } from 'zod';

const definitions = [
  [
    'game_assignments',
    'game',
    'id',
    '',
    'season_settings_id game_slot_id slot_id field_id home_team_id away_team_id division week_index start end assignment_source published published_at published_by external_ref',
  ],
  ['game_scores', 'score', 'game_id', '', 'home_team_id away_team_id score_home score_away'],
  [
    'practice_assignments',
    'practice',
    'id',
    '',
    'team_id slot_id practice_slot_id day_of_week start_time end_time field_id effective_date_range source assigned_via',
  ],
  [
    'practice_exceptions',
    'practiceException',
    'id',
    'assignment_id',
    'team_id assignment_id season_settings_id window kind practice_slot_id tbd_reason cause_kind cause_id withdrawn_at',
  ],
  [
    'teams',
    'team',
    'id',
    '',
    'division_id name coach_id assistant_coach_ids practice_slot_id is_external',
  ],
  ['team_players', 'membership', 'team_id', 'player_id', 'team_id player_id role source'],
  [
    'schedule_tbd',
    'unplaced',
    'id',
    '',
    'season_settings_id kind division_id team_id home_team_id away_team_id week_index missing_count reason game_date external_ref',
  ],
];

export function versionFields(row, keys) {
  return row ? Object.fromEntries(keys.map((key) => [key, row[key] ?? null])) : null;
}

export function versionLabels(db, org, value) {
  const labels = {};
  const get = (table, id) =>
    (db[table] ?? []).find((r) => r.organization_id === org && r.id === id);
  for (const [key, id] of Object.entries(value ?? {})) {
    if (!id) continue;
    if (['team_id', 'home_team_id', 'away_team_id'].includes(key))
      labels[key] = get('teams', id)?.name;
    if (key === 'division_id') labels[key] = get('divisions', id)?.name;
    if (key === 'field_id') labels[key] = get('fields', id)?.name;
    if (key === 'coach_id') labels[key] = get('coaches', id)?.full_name;
    if (key === 'player_id') {
      const p = get('players', id);
      if (p) labels[key] = [p.first_name, p.last_name].filter(Boolean).join(' ');
    }
    if (['slot_id', 'game_slot_id', 'practice_slot_id'].includes(key)) {
      const slot = get('game_slots', id) ?? get('practice_slots', id);
      if (slot)
        labels[key] = [
          get('fields', slot.field_id)?.name,
          slot.slot_date ?? slot.day_of_week,
          slot.start_time?.slice(0, 5),
        ]
          .filter(Boolean)
          .join(' · ');
    }
  }
  return Object.fromEntries(
    Object.entries(labels).filter(([, label]) => typeof label === 'string' && label.length > 0)
  );
}

export function captureMockLeagueVersions(prior, db, actor, sourceRevision = null) {
  const command = crypto.randomUUID();
  const changedAt = new Date().toISOString();
  for (const [table, kind, idKey, relatedKey, columns] of definitions) {
    const fields = columns.split(' ');
    const index = (state) =>
      new Map(
        (state[table] ?? [])
          .filter((r) => r.organization_id && r[idKey])
          .map((r) => [JSON.stringify([r.organization_id, r[idKey], r[relatedKey] ?? null]), r])
      );
    const old = index(prior),
      current = index(db);
    for (const key of new Set([...old.keys(), ...current.keys()])) {
      const before = versionFields(old.get(key), fields);
      const after = versionFields(current.get(key), fields);
      if (JSON.stringify(before) === JSON.stringify(after)) continue;
      const [org, recordId, relatedId] = JSON.parse(key);
      if (!(db.organizations ?? []).some((r) => r.id === org)) continue;
      const journal = (db.__leagueVersions ??= {});
      const entries = journal[org] ?? [];
      const revision = String(BigInt(entries.at(-1)?.revision ?? 0) + 1n);
      journal[org] = [
        ...entries,
        {
          revision,
          kind,
          recordId,
          relatedId,
          before,
          after,
          command,
          changedAt,
          beforeLabels: versionLabels(prior, org, before),
          afterLabels: versionLabels(db, org, after),
          actorId: actor,
          actorName: (db.profiles ?? []).find((p) => p.id === actor)?.full_name ?? null,
          source: sourceRevision == null ? 'server' : 'restore',
          sourceRevision,
        },
      ];
    }
  }
}

export const versionFailure = (code, message) => ({ data: null, error: { code, message } });

export function readMockLeagueVersions(db, p) {
  const { p_subject: subject, p_record_id: id, p_limit: limit = 50, p_before_revision: cursor } = p;
  if (
    !['game', 'practice', 'team', 'player'].includes(subject) ||
    !id ||
    !Number.isInteger(limit) ||
    limit < 1 ||
    limit > 100 ||
    (cursor != null && !/^[1-9]\d*$/.test(String(cursor)))
  ) {
    return versionFailure('22023', 'Choose a fixture or roster and a valid history page');
  }
  const entries = (db.__leagueVersions?.[p.p_organization_id] ?? [])
    .filter((v) => {
      if (cursor != null && BigInt(v.revision) >= BigInt(cursor)) return false;
      if (subject === 'player') return v.kind === 'membership' && v.relatedId === id;
      if (subject === 'practice' && v.kind === 'practiceException') return v.relatedId === id;
      if (v.recordId !== id) return false;
      if (subject === 'team') return ['team', 'membership'].includes(v.kind);
      if (v.kind === 'unplaced') return (v.after ?? v.before)?.kind === subject;
      return subject === 'game' ? ['game', 'score'].includes(v.kind) : v.kind === 'practice';
    })
    .reverse();
  const versions = entries.slice(0, limit).map(({ command: _command, ...row }) => {
    // Seeded mock accounts use role-based keys. Keep their recorded display name for older journals too.
    if (row.actorId && !z.uuid().safeParse(row.actorId).success) {
      return { ...row, actorId: null, actorName: row.actorName || row.actorId };
    }
    return row;
  });
  return {
    data: {
      versions,
      nextBeforeRevision: entries.length > limit ? versions.at(-1).revision : null,
    },
    error: null,
  };
}
