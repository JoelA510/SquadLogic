use super::checkpoint::{self, Scope};
use super::checkpoint_schema::initialize_league_checkpoints;
use super::sync::Record;
use rusqlite::Connection;
use serde_json::json;
use std::collections::BTreeMap;
use uuid::Uuid;

const PREVIOUS_SCHEMA: &str = r#"
CREATE TABLE IF NOT EXISTS local_sync_bindings(
   api_origin TEXT NOT NULL,organization_id TEXT NOT NULL,league_id TEXT NOT NULL,family_id TEXT NOT NULL,
   revision TEXT NOT NULL,PRIMARY KEY(api_origin,organization_id,league_id));
 CREATE TABLE IF NOT EXISTS local_sync_confirmation_times(api_origin TEXT NOT NULL,organization_id TEXT NOT NULL,league_id TEXT NOT NULL,confirmed_at TEXT NOT NULL,PRIMARY KEY(api_origin,organization_id,league_id));
 CREATE TABLE IF NOT EXISTS local_sync_baseline(
   api_origin TEXT NOT NULL,organization_id TEXT NOT NULL,league_id TEXT NOT NULL,lineage TEXT NOT NULL,
   content TEXT,PRIMARY KEY(api_origin,organization_id,league_id,lineage));
 CREATE TABLE IF NOT EXISTS local_sync_intents(
   id TEXT PRIMARY KEY,api_origin TEXT NOT NULL,organization_id TEXT NOT NULL,league_id TEXT NOT NULL,
   actor TEXT NOT NULL,request TEXT NOT NULL,stage TEXT NOT NULL,preview TEXT,overrides TEXT,receipt TEXT);
 CREATE TABLE IF NOT EXISTS local_sync_pulls(id TEXT PRIMARY KEY,api_origin TEXT NOT NULL,organization_id TEXT NOT NULL,league_id TEXT NOT NULL,actor TEXT NOT NULL,preview TEXT NOT NULL,selection TEXT NOT NULL,receipt TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS local_sync_audits(api_origin TEXT NOT NULL,organization_id TEXT NOT NULL,league_id TEXT NOT NULL,operation_id TEXT NOT NULL,PRIMARY KEY(api_origin,organization_id,league_id,operation_id));
 CREATE UNIQUE INDEX IF NOT EXISTS local_sync_one_pending ON local_sync_intents(api_origin,organization_id,league_id) WHERE stage IN ('prepared','review','confirming','acknowledged');
"#;

fn has_profile_column(db: &Connection) -> bool {
    db.query_row("SELECT EXISTS(SELECT 1 FROM pragma_table_info('local_sync_bindings') WHERE name='profile_id')", [], |r| r.get(0)).unwrap()
}

#[test]
fn moves_the_original_owners_existing_bindings_without_creating_credentials_or_losing_a_pending_save(
) {
    let mut db = Connection::open_in_memory().unwrap();
    let owner = Uuid::new_v4().to_string();
    let other = Uuid::new_v4().to_string();
    let scope = Scope {
        profile: owner.clone(),
        origin: "https://local.example".into(),
        org: Uuid::new_v4(),
        league: Uuid::new_v4(),
        actor: Uuid::new_v4(),
    };
    let family = Uuid::new_v4();
    let lineage = Uuid::new_v4();
    let operation = Uuid::new_v4();
    db.execute_batch(
        "CREATE TABLE vault_identity(version INTEGER PRIMARY KEY,profile_id TEXT NOT NULL);",
    )
    .unwrap();
    db.execute("INSERT INTO vault_identity VALUES(1,?)", [&owner])
        .unwrap();
    db.execute_batch(PREVIOUS_SCHEMA).unwrap();
    let org = scope.org.to_string();
    let league = scope.league.to_string();
    let actor = scope.actor.to_string();
    let op = operation.to_string();
    db.execute(
        "INSERT INTO local_sync_bindings VALUES(?,?,?,?,?)",
        (&scope.origin, &org, &league, family.to_string(), "7"),
    )
    .unwrap();
    db.execute(
        "INSERT INTO local_sync_confirmation_times VALUES(?,?,?,?)",
        (&scope.origin, &org, &league, "2026-09-01T00:00:00Z"),
    )
    .unwrap();
    db.execute(
        "INSERT INTO local_sync_baseline VALUES(?,?,?,?,?)",
        (
            &scope.origin,
            &org,
            &league,
            lineage.to_string(),
            Option::<&str>::None,
        ),
    )
    .unwrap();
    db.execute("INSERT INTO local_sync_intents(id,api_origin,organization_id,league_id,actor,request,stage) VALUES(?,?,?,?,?,?,?)",(&op,&scope.origin,&org,&league,&actor,"{}","prepared")).unwrap();
    db.execute(
        "INSERT INTO local_sync_pulls VALUES(?,?,?,?,?,?,?,?)",
        (
            &op,
            &scope.origin,
            &org,
            &league,
            &actor,
            lineage.to_string(),
            "[]",
            "{}",
        ),
    )
    .unwrap();
    db.execute(
        "INSERT INTO local_sync_audits VALUES(?,?,?,?)",
        (&scope.origin, &org, &league, &op),
    )
    .unwrap();
    for who in [None, Some(other.as_str())] {
        assert!(initialize_league_checkpoints(&mut db, who).is_err());
        assert!(!has_profile_column(&db));
    }
    initialize_league_checkpoints(&mut db, Some(&owner)).unwrap();
    initialize_league_checkpoints(&mut db, None).unwrap();
    let base = checkpoint::baseline(&db, &scope).unwrap();
    assert_eq!(base.family, Some(family));
    assert_eq!(base.records.get(&lineage), Some(&None));
    assert_eq!(
        checkpoint::confirmed_at(&db, &scope).unwrap().as_deref(),
        Some("2026-09-01T00:00:00Z")
    );
    assert_eq!(
        checkpoint::active(&db, &scope).unwrap().unwrap().id,
        operation
    );
    let other_scope = Scope {
        profile: other,
        ..scope
    };
    assert!(checkpoint::baseline(&db, &other_scope)
        .unwrap()
        .family
        .is_none());
    assert!(checkpoint::active(&db, &other_scope).unwrap().is_none());
    assert!(checkpoint::confirmed_at(&db, &other_scope)
        .unwrap()
        .is_none());
    let other_family = Uuid::new_v4();
    let second = BTreeMap::from([(
        lineage,
        Some(json!({"kind":"team","name":"Different baseline"})),
    )]);
    checkpoint::save_checkpoint(&db, &other_scope, other_family, "8", &second).unwrap();
    checkpoint::put(&db, &other_scope, operation, &json!({"test":"independent"})).unwrap();
    assert_eq!(
        checkpoint::active(&db, &other_scope)
            .unwrap()
            .unwrap()
            .request,
        json!({"test":"independent"})
    );
    let source = Scope {
        profile: owner,
        ..other_scope
    };
    assert_eq!(
        checkpoint::baseline(&db, &source)
            .unwrap()
            .revision
            .as_deref(),
        Some("7")
    );
    assert_eq!(
        checkpoint::active(&db, &source).unwrap().unwrap().request,
        json!({})
    );
    let mut rows = vec![Record {
        lineage: operation,
        content: json!({"kind":"history"}),
    }];
    checkpoint::ignore_own_audits(
        &db,
        &Scope {
            profile: Uuid::new_v4().to_string(),
            origin: source.origin.clone(),
            org: source.org,
            league: source.league,
            actor: source.actor,
        },
        &mut rows,
    )
    .unwrap();
    assert_eq!(rows.len(), 1);
    checkpoint::ignore_own_audits(&db, &source, &mut rows).unwrap();
    assert!(rows.is_empty());
    let connections: i64 = db
        .query_row(
            "SELECT count(*) FROM sqlite_schema WHERE name='local_deployment_connections'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(connections, 0);
}

#[test]
fn a_missing_previous_table_rolls_back_the_entire_upgrade() {
    let mut db = Connection::open_in_memory().unwrap();
    let owner = Uuid::new_v4().to_string();
    db.execute_batch(
        "CREATE TABLE vault_identity(version INTEGER PRIMARY KEY,profile_id TEXT NOT NULL);",
    )
    .unwrap();
    db.execute("INSERT INTO vault_identity VALUES(1,?)", [&owner])
        .unwrap();
    db.execute_batch(PREVIOUS_SCHEMA).unwrap();
    db.execute_batch("ALTER TABLE local_sync_pulls RENAME TO missing_old_receipts;")
        .unwrap();
    assert!(initialize_league_checkpoints(&mut db, Some(&owner)).is_err());
    assert!(!has_profile_column(&db));
    let leftovers: i64 = db
        .query_row(
            "SELECT count(*) FROM sqlite_schema WHERE name LIKE '%_private_v1'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(leftovers, 0);
    db.execute_batch("ALTER TABLE missing_old_receipts RENAME TO local_sync_pulls;")
        .unwrap();
    initialize_league_checkpoints(&mut db, Some(&owner)).unwrap();
    assert!(has_profile_column(&db));
}
