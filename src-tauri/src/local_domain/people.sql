CREATE TABLE local_coaches (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    email TEXT NOT NULL COLLATE NOCASE,
    full_name TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('active','inactive','pending-confirmation')),
    can_coach_multiple_teams INTEGER NOT NULL CHECK (can_coach_multiple_teams IN (0,1)),
    certifications TEXT NOT NULL,
    modified_by TEXT NOT NULL,
    modified_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    UNIQUE(season_id,email)
);
CREATE TABLE local_coach_children (
    coach_id TEXT NOT NULL REFERENCES local_coaches(id),
    player_id TEXT NOT NULL REFERENCES local_players(id),
    position INTEGER NOT NULL,
    PRIMARY KEY(coach_id,player_id),
    UNIQUE(coach_id,position)
);
CREATE TABLE local_team_coaches (
    team_id TEXT NOT NULL REFERENCES local_teams(id),
    coach_id TEXT NOT NULL REFERENCES local_coaches(id),
    role TEXT NOT NULL CHECK(role IN ('lead','assistant')),
    position INTEGER NOT NULL,
    PRIMARY KEY(team_id,coach_id),
    UNIQUE(team_id,role,position)
);
ALTER TABLE local_players ADD COLUMN rating INTEGER CHECK(rating BETWEEN 1 AND 5);
ALTER TABLE local_divisions ADD COLUMN practice_minutes INTEGER CHECK(practice_minutes BETWEEN 15 AND 240);
ALTER TABLE local_divisions ADD COLUMN practice_pairs TEXT NOT NULL DEFAULT '[]';
