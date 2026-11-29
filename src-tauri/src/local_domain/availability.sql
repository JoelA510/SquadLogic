-- Existing availability keeps its creation season and UUID. Shared scope is additive.
CREATE TABLE local_availability_scope (
    resource_id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL REFERENCES local_leagues(id),
    mode TEXT NOT NULL CHECK(mode IN ('selected','organization')),
    practice_slot_id TEXT REFERENCES local_practice_slots(id),
    game_slot_id TEXT REFERENCES local_game_slots(id),
    blackout_id TEXT REFERENCES local_blackouts(id),
    CHECK ((practice_slot_id IS NOT NULL) + (game_slot_id IS NOT NULL) + (blackout_id IS NOT NULL) = 1),
    CHECK (resource_id=coalesce(practice_slot_id,game_slot_id,blackout_id)),
    UNIQUE(league_id,resource_id)
);
CREATE TABLE local_availability_seasons (
    league_id TEXT NOT NULL,
    resource_id TEXT NOT NULL,
    season_id TEXT NOT NULL,
    PRIMARY KEY(resource_id,season_id),
    FOREIGN KEY(league_id,resource_id) REFERENCES local_availability_scope(league_id,resource_id),
    FOREIGN KEY(league_id,season_id) REFERENCES local_seasons(league_id,id)
);
CREATE INDEX local_availability_seasons_by_season ON local_availability_seasons(season_id);
