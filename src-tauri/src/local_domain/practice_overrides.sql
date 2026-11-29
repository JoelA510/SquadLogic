CREATE TABLE local_practice_exceptions (
    id TEXT PRIMARY KEY,
    season_id TEXT NOT NULL REFERENCES local_seasons(id),
    practice_id TEXT NOT NULL REFERENCES local_practices(id),
    first_date TEXT NOT NULL,
    last_date TEXT,
    kind TEXT NOT NULL CHECK(kind IN ('relocated','time_tbd')),
    slot_id TEXT REFERENCES local_practice_slots(id),
    reason TEXT CHECK(reason IN ('no-legal-slot-at-venue','contended','change-budget','objective-preferred-tbd','coach-preference','declined','past-sunset','sunset-unknown')),
    cause_kind TEXT CHECK(cause_kind IN ('blackout','retirement','daylight')),
    cause_id TEXT,
    created_by TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    withdrawn_by TEXT,
    withdrawn_at TEXT,
    CHECK((kind='relocated')=(slot_id IS NOT NULL) AND (kind='time_tbd')=(reason IS NOT NULL)),
    CHECK(last_date IS NULL OR first_date<=last_date),
    CHECK((withdrawn_by IS NULL)=(withdrawn_at IS NULL))
);
CREATE INDEX local_practice_exception_windows ON local_practice_exceptions(practice_id,first_date,last_date) WHERE withdrawn_at IS NULL;
CREATE TABLE local_practice_lighting (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL REFERENCES local_leagues(id),
    origin_season_id TEXT NOT NULL REFERENCES local_seasons(id),
    slot_id TEXT NOT NULL REFERENCES local_practice_slots(id),
    first_date TEXT NOT NULL,
    last_date TEXT NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('requested','approved','rejected','withdrawn')),
    requested_by TEXT NOT NULL,
    requested_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
    decided_by TEXT, decided_at TEXT,
    withdrawn_by TEXT, withdrawn_at TEXT,
    CHECK(first_date<=last_date),
    CHECK((decided_by IS NULL)=(decided_at IS NULL) AND (withdrawn_by IS NULL)=(withdrawn_at IS NULL)),
    CHECK(status NOT IN ('approved','rejected') OR (decided_by IS NOT NULL AND decided_by<>requested_by)),
    CHECK((status='withdrawn')=(withdrawn_by IS NOT NULL))
);
CREATE INDEX local_practice_lighting_slot ON local_practice_lighting(slot_id,status,first_date,last_date);
