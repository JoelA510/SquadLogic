CREATE TABLE IF NOT EXISTS local_sync_bindings (
    profile_id TEXT NOT NULL,
    api_origin TEXT NOT NULL,
    organization_id TEXT NOT NULL,
    league_id TEXT NOT NULL,
    family_id TEXT NOT NULL,
    revision TEXT NOT NULL,
    PRIMARY KEY (profile_id, api_origin, organization_id, league_id)
);
CREATE TABLE IF NOT EXISTS local_sync_confirmation_times (
    profile_id TEXT NOT NULL,
    api_origin TEXT NOT NULL,
    organization_id TEXT NOT NULL,
    league_id TEXT NOT NULL,
    confirmed_at TEXT NOT NULL,
    PRIMARY KEY (profile_id, api_origin, organization_id, league_id)
);
CREATE TABLE IF NOT EXISTS local_sync_baseline (
    profile_id TEXT NOT NULL,
    api_origin TEXT NOT NULL,
    organization_id TEXT NOT NULL,
    league_id TEXT NOT NULL,
    lineage TEXT NOT NULL,
    content TEXT,
    PRIMARY KEY (profile_id, api_origin, organization_id, league_id, lineage)
);
CREATE TABLE IF NOT EXISTS local_sync_intents (
    profile_id TEXT NOT NULL,
    id TEXT NOT NULL,
    api_origin TEXT NOT NULL,
    organization_id TEXT NOT NULL,
    league_id TEXT NOT NULL,
    actor TEXT NOT NULL,
    request TEXT NOT NULL,
    stage TEXT NOT NULL,
    preview TEXT,
    overrides TEXT,
    receipt TEXT,
    PRIMARY KEY (profile_id, id)
);
CREATE TABLE IF NOT EXISTS local_sync_pulls (
    profile_id TEXT NOT NULL,
    id TEXT NOT NULL,
    api_origin TEXT NOT NULL,
    organization_id TEXT NOT NULL,
    league_id TEXT NOT NULL,
    actor TEXT NOT NULL,
    preview TEXT NOT NULL,
    selection TEXT NOT NULL,
    receipt TEXT NOT NULL,
    PRIMARY KEY (profile_id, id)
);
CREATE TABLE IF NOT EXISTS local_sync_audits (
    profile_id TEXT NOT NULL,
    api_origin TEXT NOT NULL,
    organization_id TEXT NOT NULL,
    league_id TEXT NOT NULL,
    operation_id TEXT NOT NULL,
    PRIMARY KEY (profile_id, api_origin, organization_id, league_id, operation_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS local_sync_one_pending
ON local_sync_intents(profile_id, api_origin, organization_id, league_id)
WHERE stage IN ('prepared', 'review', 'confirming', 'acknowledged');
