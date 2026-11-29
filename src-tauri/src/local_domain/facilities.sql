ALTER TABLE local_seasons ADD COLUMN time_zone TEXT;
ALTER TABLE local_seasons ADD COLUMN start_date TEXT;
ALTER TABLE local_seasons ADD COLUMN end_date TEXT;
ALTER TABLE local_divisions ADD COLUMN min_age INTEGER;
ALTER TABLE local_divisions ADD COLUMN max_age INTEGER;
ALTER TABLE local_divisions ADD COLUMN gender_policy TEXT;
ALTER TABLE local_divisions ADD COLUMN birthdate_start TEXT;
ALTER TABLE local_divisions ADD COLUMN birthdate_end TEXT;
CREATE TABLE local_locations (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL REFERENCES local_leagues(id),
    name TEXT NOT NULL COLLATE NOCASE,
    data TEXT NOT NULL,
    UNIQUE(league_id,name),
    UNIQUE(league_id,id)
);
CREATE TABLE local_fields (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL,
    location_id TEXT NOT NULL,
    name TEXT NOT NULL COLLATE NOCASE,
    data TEXT NOT NULL,
    FOREIGN KEY(league_id,location_id) REFERENCES local_locations(league_id,id),
    UNIQUE(location_id,name),
    UNIQUE(league_id,id)
);
CREATE TABLE local_field_subunits (
    id TEXT PRIMARY KEY,
    field_id TEXT NOT NULL REFERENCES local_fields(id),
    label TEXT NOT NULL,
    active INTEGER NOT NULL CHECK(active IN (0,1)),
    UNIQUE(field_id,label),
    UNIQUE(field_id,id)
);
CREATE TABLE local_practice_slots (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL,
    season_id TEXT NOT NULL,
    field_id TEXT NOT NULL,
    division_id TEXT REFERENCES local_divisions(id),
    field_subunit_id TEXT,
    data TEXT NOT NULL,
    FOREIGN KEY(league_id,season_id) REFERENCES local_seasons(league_id,id),
    FOREIGN KEY(league_id,field_id) REFERENCES local_fields(league_id,id),
    FOREIGN KEY(field_id,field_subunit_id) REFERENCES local_field_subunits(field_id,id)
);
CREATE TABLE local_game_slots (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL,
    season_id TEXT NOT NULL,
    field_id TEXT NOT NULL,
    division_id TEXT REFERENCES local_divisions(id),
    field_subunit_id TEXT,
    data TEXT NOT NULL,
    FOREIGN KEY(league_id,season_id) REFERENCES local_seasons(league_id,id),
    FOREIGN KEY(league_id,field_id) REFERENCES local_fields(league_id,id),
    FOREIGN KEY(field_id,field_subunit_id) REFERENCES local_field_subunits(field_id,id)
);
CREATE TABLE local_blackouts (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL,
    season_id TEXT NOT NULL,
    location_id TEXT,
    field_id TEXT,
    data TEXT NOT NULL,
    CHECK ((location_id IS NULL) <> (field_id IS NULL)),
    FOREIGN KEY(league_id,season_id) REFERENCES local_seasons(league_id,id),
    FOREIGN KEY(league_id,field_id) REFERENCES local_fields(league_id,id),
    FOREIGN KEY(league_id,location_id) REFERENCES local_locations(league_id,id)
);
CREATE INDEX local_practice_slots_season ON local_practice_slots(season_id);
CREATE INDEX local_game_slots_season ON local_game_slots(season_id);
CREATE INDEX local_blackouts_season ON local_blackouts(season_id);
