CREATE TABLE local_practice_preferences (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    team_id TEXT NOT NULL REFERENCES local_teams(id),
    coach_id TEXT NOT NULL REFERENCES local_coaches(id),
    conditions TEXT NOT NULL,
    level TEXT NOT NULL CHECK (level IN ('prefer','must')),
    requested_level TEXT NOT NULL CHECK (requested_level IN ('prefer','must')),
    must_decision TEXT CHECK (must_decision IN ('pending','accepted','kept_prefer')),
    status TEXT NOT NULL CHECK (status IN ('in_force','removed','replaced')),
    source TEXT NOT NULL CHECK (source IN ('import','admin')),
    created_by TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    modified_by TEXT NOT NULL,
    modified_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    CHECK ((requested_level = 'must') = (must_decision IS NOT NULL)),
    CHECK ((level = 'must') = coalesce(must_decision = 'accepted',0))
);
CREATE INDEX local_practice_preference_team ON local_practice_preferences(season_id,team_id,status);
