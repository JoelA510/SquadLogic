ALTER TABLE local_divisions ADD COLUMN practices_per_week INTEGER NOT NULL DEFAULT 1 CHECK(practices_per_week BETWEEN 0 AND 7);
ALTER TABLE local_divisions ADD COLUMN practice_only INTEGER NOT NULL DEFAULT 0 CHECK(practice_only IN (0,1));
CREATE TABLE local_schedule_runs (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL,
    season_id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK(kind IN ('games','practices')),
    status TEXT NOT NULL CHECK(status IN ('staged','applied','superseded')),
    stage_revision INTEGER NOT NULL,
    applied_revision INTEGER,
    review TEXT NOT NULL,
    FOREIGN KEY(league_id,season_id) REFERENCES local_seasons(league_id,id)
);
CREATE UNIQUE INDEX local_schedule_one_stage ON local_schedule_runs(season_id,kind) WHERE status='staged';
CREATE TABLE local_games (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    division_id TEXT NOT NULL REFERENCES local_divisions(id),
    home_team_id TEXT NOT NULL REFERENCES local_teams(id),
    away_team_id TEXT NOT NULL REFERENCES local_teams(id),
    slot_id TEXT NOT NULL REFERENCES local_game_slots(id),
    week INTEGER NOT NULL,
    kickoff TEXT NOT NULL,
    end_time TEXT NOT NULL,
    published INTEGER NOT NULL DEFAULT 0,
    CHECK(home_team_id<>away_team_id)
);
CREATE INDEX local_games_by_season ON local_games(season_id);
CREATE TABLE local_scores (
    game_id TEXT PRIMARY KEY REFERENCES local_games(id),
    home_score INTEGER NOT NULL CHECK(home_score>=0),
    away_score INTEGER NOT NULL CHECK(away_score>=0)
);
CREATE TABLE local_practices (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    division_id TEXT NOT NULL REFERENCES local_divisions(id),
    team_id TEXT NOT NULL REFERENCES local_teams(id),
    slot_id TEXT NOT NULL REFERENCES local_practice_slots(id),
    first_date TEXT NOT NULL,
    last_date TEXT NOT NULL,
    locked INTEGER NOT NULL DEFAULT 0 CHECK(locked IN(0,1))
);
CREATE INDEX local_practices_by_season ON local_practices(season_id);
CREATE TABLE local_schedule_exceptions (
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    kind TEXT NOT NULL CHECK(kind IN('games','practices')),
    unplaced TEXT NOT NULL,
    byes TEXT NOT NULL,
    PRIMARY KEY(season_id,kind)
);
