CREATE TABLE local_leagues (
    id TEXT PRIMARY KEY,
    owner_id TEXT NOT NULL,
    name TEXT NOT NULL,
    season_id TEXT UNIQUE NOT NULL,
    revision INTEGER NOT NULL DEFAULT 0 CHECK (revision >= 0)
);
CREATE TABLE local_seasons (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL REFERENCES local_leagues(id),
    name TEXT NOT NULL,
    season_year INTEGER NOT NULL,
    UNIQUE (league_id, id)
);
CREATE TABLE local_divisions (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    name TEXT NOT NULL,
    UNIQUE (season_id, name COLLATE NOCASE)
);
CREATE TABLE local_players (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    division_id TEXT REFERENCES local_divisions(id),
    external_id TEXT,
    attributes TEXT NOT NULL,
    modified_by TEXT NOT NULL,
    modified_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    UNIQUE (season_id, external_id)
);
CREATE TABLE local_teams (
    id TEXT PRIMARY KEY,
    division_id TEXT NOT NULL REFERENCES local_divisions(id),
    name TEXT NOT NULL,
    locked INTEGER NOT NULL CHECK (locked IN (0,1))
);
CREATE TABLE local_team_members (
    team_id TEXT NOT NULL REFERENCES local_teams(id),
    player_id TEXT PRIMARY KEY REFERENCES local_players(id),
    position INTEGER NOT NULL
);
CREATE TABLE local_roster_runs (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    division_id TEXT NOT NULL REFERENCES local_divisions(id),
    revision INTEGER NOT NULL,
    snapshot TEXT NOT NULL
);
CREATE TABLE local_league_changes (
    operation_id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL REFERENCES local_leagues(id),
    profile_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    request TEXT NOT NULL,
    result TEXT NOT NULL,
    changes TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    sync_state TEXT NOT NULL DEFAULT 'pending',
    UNIQUE (league_id, revision)
);
