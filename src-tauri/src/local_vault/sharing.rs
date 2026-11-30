//! Shared league keys are issued to authenticated profiles. The catalog contains opaque IDs,
//! public keys and wrapped keys. All league records and enrollment grants remain in SQLCipher.
use super::*;
use rusqlite::{params, OptionalExtension, TransactionBehavior};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
mod keys;
mod transfer;

const SCOPE: &str = "NOT_FOUND: This local profile cannot open the selected league.";
const IO:&str="SHARING_IO: SquadLogic could not read or save the shared workspace. Reopen the league and retry.";
const OWNER: &str = "SHARING_OWNER: Only the league owner can change who has access.";
const STALE: &str =
    "STALE: The league or its access changed. Review the current league and try again.";
fn sql<T>(r: rusqlite::Result<T>) -> Result<T, String> {
    r.map_err(|e| {
        if matches!(
            e.sqlite_error_code(),
            Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked)
        ) {
            "LOCAL_BUSY: Another profile is saving this workspace. Wait briefly and retry.".into()
        } else {
            IO.into()
        }
    })
}
fn catalog(root: &Path) -> Result<(PathBuf, Connection), String> {
    let dir = root.parent().ok_or(IO)?.join("shared-workspaces");
    fs::create_dir_all(&dir).map_err(|_| IO)?;
    safe_entry(&dir, true)?;
    let path = dir.join("index.sqlite3");
    if entry_exists(&path)? {
        safe_entry(&path, false)?;
    }
    let c = sql(Connection::open_with_flags(
        &path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    ))?;
    sql(c.busy_timeout(std::time::Duration::from_secs(5)))?;
    sql(c.execute_batch("PRAGMA foreign_keys=ON; PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS enrolled(profile_id TEXT PRIMARY KEY,public_key BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS catalog_identity(singleton INTEGER PRIMARY KEY CHECK(singleton=1),id TEXT NOT NULL);
        INSERT OR IGNORE INTO catalog_identity VALUES(1,lower(hex(randomblob(16))));
        CREATE TABLE IF NOT EXISTS workspace(league_id TEXT PRIMARY KEY,owner_id TEXT NOT NULL,generation TEXT NOT NULL UNIQUE);
        CREATE TABLE IF NOT EXISTS access(league_id TEXT NOT NULL REFERENCES workspace(league_id),profile_id TEXT NOT NULL REFERENCES enrolled(profile_id),wrapped BLOB NOT NULL,PRIMARY KEY(league_id,profile_id));
        CREATE TABLE IF NOT EXISTS completed(operation_id TEXT PRIMARY KEY,league_id TEXT NOT NULL REFERENCES workspace(league_id),actor TEXT NOT NULL,request TEXT NOT NULL,result TEXT NOT NULL);
    "))?;
    Ok((dir, c))
}
pub(super) fn enroll(root: &Path, db: &Connection, profile: &str) -> Result<(), String> {
    let (_, catalog) = catalog(root)?;
    keys::enrolled(db, &catalog, profile)
}
fn file(dir: &Path, generation: &str) -> Result<PathBuf, String> {
    profile_id(generation)?;
    Ok(dir.join(format!("{generation}.sqlite3")))
}
fn active_generation(
    catalog: &Connection,
    league: &str,
) -> Result<Option<(String, String)>, String> {
    sql(catalog
        .query_row(
            "SELECT owner_id,generation FROM workspace WHERE league_id=?",
            [league],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional())
}
fn read_shared(
    dir: &Path,
    catalog: &Connection,
    personal: &Connection,
    actor: &str,
    league: &str,
) -> Result<Option<Connection>, String> {
    profile_id(league)?;
    let Some((owner, generation)) = active_generation(catalog, league)? else {
        if sql(personal.query_row(
            "SELECT EXISTS(SELECT 1 FROM vault_shared_origins WHERE league_id=?)",
            [league],
            |r| r.get::<_, bool>(0),
        ))? {
            return Err(IO.into());
        }
        let pending: Option<String> = sql(personal
            .query_row(
                "SELECT catalog_id FROM vault_share_preparations WHERE league_id=?",
                [league],
                |r| r.get(0),
            )
            .optional())?;
        if let Some(pending) = pending {
            let current: String = sql(catalog.query_row(
                "SELECT id FROM catalog_identity WHERE singleton=1",
                [],
                |r| r.get(0),
            ))?;
            if pending != current {
                return Err(IO.into());
            }
            // Same catalog, no published generation. The previous first share stopped before
            // its atomic publication, so the original owner database is still authoritative.
        }
        return Ok(None);
    };
    let envelope: Vec<u8> = sql(catalog
        .query_row(
            "SELECT wrapped FROM access WHERE league_id=? AND profile_id=?",
            params![league, actor],
            |r| r.get(0),
        )
        .optional())?
    .ok_or(SCOPE)?;
    let key = keys::unwrap(personal, &envelope, league, &generation, actor)?;
    let db = open_shared_database(&file(dir, &generation)?, &key, league, false)?;
    let authorized=sql(db.query_row("SELECT EXISTS(SELECT 1 FROM workspace_authority a JOIN workspace_members m ON m.profile_id=?1 JOIN local_leagues l ON l.id=a.league_id AND l.owner_id=a.owner_id WHERE a.league_id=?2 AND a.owner_id=?3 AND a.generation=?4)",params![actor,league,owner,generation],|r|r.get::<_,bool>(0)))?;
    if !authorized {
        return Err(SCOPE.into());
    }
    if actor == owner {
        sql(personal.execute(
            "INSERT OR IGNORE INTO vault_shared_origins VALUES(?)",
            [league],
        ))?;
    }
    sql(db.execute(
        "INSERT INTO temp.session_league_grants(league_id,profile_id) VALUES(?,?)",
        params![league, actor],
    ))?;
    Ok(Some(db))
}
pub(super) fn route<T>(
    root: &Path,
    personal: &mut Connection,
    actor: &str,
    league: &str,
    operation: impl FnOnce(&mut Connection) -> Result<T, String>,
) -> Result<T, String> {
    let (dir, mut c) = catalog(root)?;
    // The same cross-process lease protects rotation and the complete read/write on the current file.
    let tx = sql(c.transaction_with_behavior(TransactionBehavior::Immediate))?;
    let mut shared = read_shared(&dir, &tx, personal, actor, league)?;
    let result = operation(shared.as_mut().unwrap_or(personal))?;
    sql(tx.commit())?;
    Ok(result)
}
pub(crate) enum Destination<'a> {
    Personal,
    League(&'a str),
    Preview(&'a str),
}
impl Destination<'_> {
    pub(super) fn resolve(&self, db: &Connection) -> Result<Option<String>, String> {
        match self {
            Self::Personal => Ok(None),
            Self::League(id) => Ok(Some((*id).to_owned())),
            Self::Preview(id) => sql(db
                .query_row(
                    "SELECT league_id FROM vault_preview_destinations WHERE id=?",
                    [id],
                    |r| r.get(0),
                )
                .optional()),
        }
    }
}
pub(super) fn scoped<T>(
    root: &Path,
    personal: &mut Connection,
    actor: &str,
    league: Option<&str>,
    operation: impl FnOnce(&mut Connection) -> Result<T, String>,
) -> Result<T, String> {
    if let Some(id) = league {
        route(root, personal, actor, id, operation)
    } else {
        operation(personal)
    }
}
pub(super) fn remember_preview(db: &Connection, id: &str, league: &str) -> Result<(), String> {
    sql(db.execute(
        "INSERT OR IGNORE INTO vault_preview_destinations VALUES(?,?)",
        params![id, league],
    ))?;
    Ok(())
}
fn perform(db: &mut Connection, actor: &str, request: Value) -> Result<Value, String> {
    let action = request["type"].as_str().unwrap_or_default().to_owned();
    let mut result = crate::local_domain::dispatch(db, actor, request)?;
    crate::local_archives::decorate_league(db, actor, &action, &mut result)?;
    Ok(result)
}
#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum Access {
    ReadLocalAccess {
        league_id: String,
    },
    PreviewLocalAccess {
        league_id: String,
        expected_revision: i64,
        profile_id: String,
        change: Change,
    },
    ApplyLocalAccess {
        league_id: String,
        expected_revision: i64,
        profile_id: String,
        change: Change,
        preview_token: String,
        operation_id: String,
    },
}
#[derive(Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Change {
    Grant,
    Revoke,
}

impl LocalVault {
    pub(crate) fn with_league<T>(
        &self,
        session: &str,
        league: &str,
        operation: impl FnOnce(&mut Connection, &str) -> Result<T, String>,
    ) -> Result<T, String> {
        self.with_connection(session, |db, actor| {
            route(&self.root, db, actor, league, |conn| operation(conn, actor))
        })
    }
    pub(crate) fn league_action(&self, session: &str, request: Value) -> Result<Value, String> {
        match request["type"].as_str() {
            Some("listLeagues") => {
                self.with_connection(session, |personal, actor| {
                    let (dir, mut c) = catalog(&self.root)?;
                    let tx = sql(c.transaction_with_behavior(TransactionBehavior::Immediate))?;
                    let own = perform(personal, actor, request.clone())?;
                    let mut all: BTreeMap<String, Value> = own
                        .as_array()
                        .ok_or(IO)?
                        .iter()
                        .map(|v| Ok((v["id"].as_str().ok_or(IO)?.to_owned(), v.clone())))
                        .collect::<Result<_, &str>>()?;
                    let mut query = sql(tx.prepare(
                        "SELECT league_id FROM access WHERE profile_id=? ORDER BY league_id",
                    ))?;
                    let ids = sql(sql(query.query_map([actor], |r| r.get::<_, String>(0)))?
                        .collect::<rusqlite::Result<Vec<_>>>())?;
                    drop(query);
                    let granted: BTreeSet<_> = ids.iter().cloned().collect();
                    for id in ids {
                        let mut shared = read_shared(&dir, &tx, personal, actor, &id)?.ok_or(IO)?;
                        let listed = perform(&mut shared, actor, request.clone())?;
                        let entry = listed
                            .as_array()
                            .filter(|v| v.len() == 1)
                            .and_then(|v| v.first())
                            .filter(|v| v["id"] == id)
                            .ok_or(IO)?;
                        all.insert(id, entry.clone());
                    }
                    // A missing catalog entry must never expose an old privately retained snapshot.
                    let mut refs =
                        sql(personal.prepare("SELECT league_id FROM vault_shared_origins"))?;
                    for item in sql(refs.query_map([], |r| r.get::<_, String>(0)))? {
                        if !granted.contains(&sql(item)?) {
                            return Err(IO.into());
                        }
                    }
                    let mut rows: Vec<_> = all.into_values().collect();
                    rows.sort_by_key(|v| {
                        v["displayName"]
                            .as_str()
                            .or(v["name"].as_str())
                            .unwrap_or("")
                            .to_lowercase()
                    });
                    Ok(json!(rows))
                })
            }
            Some("readLocalAccess" | "previewLocalAccess" | "applyLocalAccess") => {
                let op: Access = serde_json::from_value(request.clone()).map_err(|_| {
                    "INVALID: Review the selected league, profile and access change."
                })?;
                let profiles = self.list()?;
                self.with_connection(session, |personal, actor| {
                    access(&self.root, personal, actor, &profiles, op, &request)
                })
            }
            _ => {
                if let Some(id) = request["leagueId"].as_str().map(str::to_owned) {
                    self.with_league(session, &id, |db, actor| perform(db, actor, request))
                } else {
                    self.with_connection(session, |db, actor| perform(db, actor, request))
                }
            }
        }
    }
}

fn members(
    conn: &Connection,
    shared: bool,
    catalog: &Connection,
    owner: &str,
) -> Result<BTreeMap<String, Vec<u8>>, String> {
    if !shared {
        return Ok(BTreeMap::from([(
            owner.to_owned(),
            keys::public_key(catalog, owner)?.ok_or(IO)?,
        )]));
    }
    let mut q = sql(
        conn.prepare("SELECT profile_id,public_key FROM workspace_members ORDER BY profile_id")
    )?;
    let users = sql(
        sql(q.query_map([], |r| Ok((r.get(0)?, r.get(1)?))))?.collect::<rusqlite::Result<_>>()
    )?;
    Ok(users)
}
fn access(
    root: &Path,
    personal: &mut Connection,
    actor: &str,
    profiles: &[Profile],
    op: Access,
    request: &Value,
) -> Result<Value, String> {
    let league = match &op {
        Access::ReadLocalAccess { league_id }
        | Access::PreviewLocalAccess { league_id, .. }
        | Access::ApplyLocalAccess { league_id, .. } => league_id.as_str(),
    };
    profile_id(league)?;
    let (dir, mut c) = catalog(root)?;
    let tx = sql(c.transaction_with_behavior(TransactionBehavior::Immediate))?;
    let current = active_generation(&tx, league)?;
    let source = read_shared(&dir, &tx, personal, actor, league)?;
    let db = source.as_ref().unwrap_or(personal);
    let (owner, revision): (String, i64) = sql(db
        .query_row(
            "SELECT owner_id,revision FROM local_leagues WHERE id=?",
            [league],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional())?
    .ok_or(SCOPE)?;
    if source.is_none() && owner != actor {
        return Err(SCOPE.into());
    }
    let mut grants = members(db, source.is_some(), &tx, &owner)?;
    if let Access::ReadLocalAccess { .. } = op {
        let mut visible = Vec::new();
        for p in profiles
            .iter()
            .filter(|p| p.id == owner || owner == actor || grants.contains_key(&p.id))
        {
            visible.push(json!({"id":p.id,"name":p.name,"enrolled":!p.unavailable&&keys::public_key(&tx,&p.id)?.is_some(),"granted":grants.contains_key(&p.id)}));
        }
        for id in grants
            .keys()
            .filter(|id| !profiles.iter().any(|p| p.id.as_str() == id.as_str()))
        {
            visible.push(
                json!({"id":id,"name":"Unavailable local profile","enrolled":false,"granted":true}),
            );
        }
        return Ok(
            json!({"leagueId":league,"revision":revision,"ownerId":owner,"role":if owner==actor{"owner"}else{"member"},"profiles":visible}),
        );
    }
    if owner != actor {
        return Err(OWNER.into());
    }
    let (expected, recipient, change) = match &op {
        Access::PreviewLocalAccess {
            expected_revision,
            profile_id,
            change,
            ..
        }
        | Access::ApplyLocalAccess {
            expected_revision,
            profile_id,
            change,
            ..
        } => (*expected_revision, profile_id.as_str(), change),
        _ => unreachable!(),
    };
    if recipient == actor {
        return Err("SHARING_OWNER: The owner must retain access to this league.".into());
    }
    profile_id(recipient)?;
    if let Access::ApplyLocalAccess { operation_id, .. } = &op {
        profile_id(operation_id)?;
        let prior: Option<(String, String, String, String)> = sql(tx
            .query_row(
                "SELECT league_id,actor,request,result FROM completed WHERE operation_id=?",
                [operation_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional())?;
        if let Some((prior_league, prior_actor, prior_request, result)) = prior {
            if prior_league != league
                || prior_actor != actor
                || prior_request != request.to_string()
            {
                return Err(STALE.into());
            }
            sql(personal.execute(
                "INSERT OR IGNORE INTO vault_shared_origins VALUES(?)",
                [league],
            ))?;
            return serde_json::from_str(&result).map_err(|_| IO.into());
        }
    }
    if revision != expected {
        return Err(STALE.into());
    }
    let recipient_profile = profiles.iter().find(|p| p.id == recipient);
    let public = match change {
        Change::Grant => {
            if grants.contains_key(recipient) {
                return Err("SHARING_CONFLICT: This profile already has access.".into());
            }
            if recipient_profile.is_none_or(|p| p.unavailable) {
                return Err("SHARING_PROFILE: This profile is unavailable.".into());
            }
            keys::public_key(&tx,recipient)?.ok_or("SHARING_PROFILE: Ask this person to unlock their local profile once before granting access.")?
        }
        Change::Revoke => grants
            .get(recipient)
            .cloned()
            .ok_or("SHARING_CONFLICT: This profile no longer has access.")?,
    };
    let intent = json!([
        league,
        actor,
        recipient,
        change,
        revision,
        current.as_ref().map(|x| &x.1),
        format!("{:x}", Sha256::digest(&public))
    ]);
    let token = format!("{:x}", Sha256::digest(intent.to_string().as_bytes()));
    if let Access::PreviewLocalAccess { .. } = &op {
        return Ok(
            json!({"leagueId":league,"revision":revision,"profileId":recipient,"profileName":recipient_profile.map_or("Unavailable local profile",|p|p.name.as_str()),"change":change,"previewToken":token}),
        );
    }
    let Access::ApplyLocalAccess {
        ref preview_token,
        ref operation_id,
        ..
    } = op
    else {
        unreachable!()
    };
    if token != *preview_token {
        return Err(STALE.into());
    }
    match change {
        Change::Grant => {
            grants.insert(recipient.to_owned(), public);
        }
        Change::Revoke => {
            grants.remove(recipient);
        }
    }
    let next = revision.checked_add(1).ok_or(IO)?;
    let receipt = json!({"leagueId":league,"revision":next,"profileId":recipient,"change":change});
    let generation = Uuid::new_v4().to_string();
    let path = file(&dir, &generation)?;
    let mut key = Zeroizing::new(vec![0_u8; 32]);
    getrandom::fill(&mut key).map_err(|_| IO)?;
    let image = File::create_new(&path).map_err(|_| IO)?;
    drop(image);
    let stage = (|| {
        let mut dest = open_shared_database(&path, &key, league, true)?;
        transfer::copy(db, &mut dest, league)?;
        let write = sql(dest.transaction())?;
        sql(write.execute(
            "INSERT OR IGNORE INTO local_domain_migrations(version) VALUES(14)",
            [],
        ))?;
        sql(write.execute_batch("CREATE TABLE workspace_authority(league_id TEXT PRIMARY KEY REFERENCES local_leagues(id),owner_id TEXT NOT NULL,generation TEXT NOT NULL);
            CREATE TABLE workspace_members(profile_id TEXT PRIMARY KEY,public_key BLOB NOT NULL);"))?;
        sql(write.execute(
            "INSERT INTO workspace_authority VALUES(?,?,?)",
            params![league, owner, generation],
        ))?;
        sql(tx.execute("INSERT INTO workspace VALUES(?,?,?) ON CONFLICT(league_id) DO UPDATE SET generation=excluded.generation",params![league,owner,generation]))?;
        sql(tx.execute("DELETE FROM access WHERE league_id=?", [league]))?;
        for (profile, public) in &grants {
            let wrapped = keys::wrap(public, &key, league, &generation, profile)?;
            sql(tx.execute(
                "INSERT INTO access VALUES(?,?,?)",
                params![league, profile, wrapped],
            ))?;
            sql(write.execute(
                "INSERT INTO workspace_members VALUES(?,?)",
                params![profile, public],
            ))?;
        }
        let changed = sql(write.execute(
            "UPDATE local_leagues SET revision=? WHERE id=? AND owner_id=? AND revision=?",
            params![next, league, actor, revision],
        ))?;
        if changed != 1 {
            return Err(STALE.to_owned());
        }
        sql(write.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES(?,?,?,?,?,?,?)",params![operation_id,league,actor,next,json!({"type":"changeLocalAccess","change":change}).to_string(),receipt.to_string(),json!({"profileId":recipient,"change":change,"source":"admin"}).to_string()]))?;
        sql(write.commit())?;
        sql(tx.execute(
            "INSERT INTO completed VALUES(?,?,?,?,?)",
            params![
                operation_id,
                league,
                actor,
                request.to_string(),
                receipt.to_string()
            ],
        ))?;
        if current.is_none() {
            let catalog_id: String = sql(tx.query_row(
                "SELECT id FROM catalog_identity WHERE singleton=1",
                [],
                |r| r.get(0),
            ))?;
            let guard = sql(personal.unchecked_transaction())?;
            sql(guard.execute(
                "INSERT OR REPLACE INTO vault_share_preparations VALUES(?,?)",
                params![league, catalog_id],
            ))?;
            sql(guard.execute(
                "INSERT OR IGNORE INTO local_domain_migrations(version) VALUES(14)",
                [],
            ))?;
            sql(guard.commit())?;
        }
        sql(tx.commit())?;
        Ok::<(), String>(())
    })();
    if let Err(error) = stage {
        // A failed SQLite commit can have an uncertain outcome. Only clean the file after a
        // fresh independent catalog read positively confirms that it was never published.
        if let Ok((_, catalog_now)) = catalog(root) {
            if active_generation(&catalog_now, league)
                .is_ok_and(|active| active.is_none_or(|(_, g)| g != generation))
            {
                let _ = fs::remove_file(path);
            }
        }
        return Err(error);
    }
    drop(source);
    sql(personal.execute(
        "INSERT OR IGNORE INTO vault_shared_origins VALUES(?)",
        [league],
    ))?;
    if let Some((_, old)) = current {
        // Old generations contain only past data. A file retained by backup software is never selected again.
        let _ = fs::remove_file(file(&dir, &old)?);
    }
    Ok(receipt)
}
