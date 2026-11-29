ALTER TABLE local_teams ADD COLUMN is_external INTEGER NOT NULL DEFAULT 0 CHECK(is_external IN (0,1));
CREATE TABLE local_schedule_file_keys (
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    fixture_id TEXT NOT NULL,
    external_ref TEXT,
    PRIMARY KEY(season_id,fixture_id),
    UNIQUE(season_id,external_ref)
);
CREATE TABLE local_schedule_file_jobs (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL,
    season_id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK(kind IN('games','practices')),
    status TEXT NOT NULL CHECK(status IN ('applied','rolledBack')),
    applied_revision INTEGER NOT NULL,
    rolled_back_revision INTEGER,
    created_by TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT(strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    receipt TEXT NOT NULL,
    journal TEXT NOT NULL,
    FOREIGN KEY(league_id,season_id) REFERENCES local_seasons(league_id,id)
);
CREATE INDEX local_schedule_file_season ON local_schedule_file_jobs(season_id,applied_revision);
