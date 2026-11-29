use rusqlite::{Connection, OptionalExtension, TransactionBehavior};

const STORAGE: &str = "SYNC_STORAGE: SquadLogic could not prepare this league's transfer history. Its saved transfers have been preserved.";
const OWNER: &str = "SYNC_STORAGE: Open the original local profile to update its saved transfers before sharing this league.";
const SCHEMA: &str = include_str!("checkpoint_schema.sql");

// Names and column order are the shipped, unpartitioned format. Enumerate
// columns explicitly and keep credentials out of all shared-database creation.
const PREVIOUS: &[(&str, &str)] = &[
    (
        "local_sync_bindings",
        "api_origin,organization_id,league_id,family_id,revision",
    ),
    (
        "local_sync_confirmation_times",
        "api_origin,organization_id,league_id,confirmed_at",
    ),
    (
        "local_sync_baseline",
        "api_origin,organization_id,league_id,lineage,content",
    ),
    (
        "local_sync_intents",
        "id,api_origin,organization_id,league_id,actor,request,stage,preview,overrides,receipt",
    ),
    (
        "local_sync_pulls",
        "id,api_origin,organization_id,league_id,actor,preview,selection,receipt",
    ),
    (
        "local_sync_audits",
        "api_origin,organization_id,league_id,operation_id",
    ),
];

pub(crate) fn initialize_league_checkpoints(
    db: &mut Connection,
    legacy_owner: Option<&str>,
) -> Result<(), String> {
    let tx = db
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let legacy: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name='local_sync_bindings') AND NOT EXISTS(SELECT 1 FROM pragma_table_info('local_sync_bindings') WHERE name='profile_id')", [], |r|r.get(0)).map_err(|_| STORAGE)?;
    if legacy {
        let owner = legacy_owner.ok_or(OWNER)?;
        let stored: Option<String> = tx
            .query_row(
                "SELECT profile_id FROM vault_identity WHERE version=1",
                [],
                |r| r.get(0),
            )
            .optional()
            .map_err(|_| OWNER)?;
        if stored.as_deref() != Some(owner) || uuid::Uuid::parse_str(owner).is_err() {
            return Err(OWNER.into());
        }
        tx.execute_batch("DROP INDEX IF EXISTS local_sync_one_pending")
            .map_err(|_| STORAGE)?;
        for (table, _) in PREVIOUS {
            tx.execute_batch(&format!("ALTER TABLE {table} RENAME TO {table}_private_v1"))
                .map_err(|_| STORAGE)?;
        }
        tx.execute_batch(SCHEMA).map_err(|_| STORAGE)?;
        for (table, columns) in PREVIOUS {
            tx.execute(&format!("INSERT INTO {table}(profile_id,{columns}) SELECT ?1,{columns} FROM {table}_private_v1"), [owner]).map_err(|_| STORAGE)?;
            tx.execute_batch(&format!("DROP TABLE {table}_private_v1"))
                .map_err(|_| STORAGE)?;
        }
    } else {
        tx.execute_batch(SCHEMA).map_err(|_| STORAGE)?;
    }
    tx.commit().map_err(|_| STORAGE.into())
}
