use super::{store::Saved, sync::Record};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

const DB:&str="SYNC_STORAGE: The desktop could not read or save the transfer checkpoint. Local league data is available.";
const DIFFERENT:&str="SYNC_FAMILY: This organization is linked to a different league family. Choose the matching league or open an independent copy.";
const PENDING:&str="SYNC_PENDING: A reviewed transfer is already pending for this league. Resume or cancel it first.";
pub(super) struct Scope {
    pub profile: String,
    pub origin: String,
    pub org: Uuid,
    pub league: Uuid,
    pub actor: Uuid,
}
impl Scope {
    pub fn new(connection: &Saved, league: Uuid, profile: &str) -> Self {
        Self {
            profile: profile.to_owned(),
            origin: connection.project.deployment.api_origin.clone(),
            org: connection.org.organization_id,
            league,
            actor: connection.user,
        }
    }
}
#[derive(Default)]
pub(super) struct Baseline {
    pub family: Option<Uuid>,
    pub revision: Option<String>,
    pub records: BTreeMap<Uuid, Option<Value>>,
}
pub(super) fn baseline(db: &Connection, s: &Scope) -> Result<Baseline, String> {
    let binding:Option<(String,String)>=db.query_row("SELECT family_id,revision FROM local_sync_bindings WHERE profile_id=?1 AND api_origin=?2 AND organization_id=?3 AND league_id=?4",params![s.profile,s.origin,s.org.to_string(),s.league.to_string()],|r|Ok((r.get(0)?,r.get(1)?))).optional().map_err(|_|DB)?;
    let Some((id, revision)) = binding else {
        return Ok(Baseline::default());
    };
    super::sync::revision(&revision)?;
    let mut result = Baseline {
        family: Some(Uuid::parse_str(&id).map_err(|_| DB)?),
        revision: Some(revision),
        records: BTreeMap::new(),
    };
    let mut q=db.prepare("SELECT lineage,content FROM local_sync_baseline WHERE profile_id=?1 AND api_origin=?2 AND organization_id=?3 AND league_id=?4").map_err(|_|DB)?;
    let mut rows = q
        .query(params![
            s.profile,
            s.origin,
            s.org.to_string(),
            s.league.to_string()
        ])
        .map_err(|_| DB)?;
    while let Some(r) = rows.next().map_err(|_| DB)? {
        let id = Uuid::parse_str(&r.get::<_, String>(0).map_err(|_| DB)?).map_err(|_| DB)?;
        let content = r
            .get::<_, Option<String>>(1)
            .map_err(|_| DB)?
            .map(|c| serde_json::from_str(&c))
            .transpose()
            .map_err(|_| DB)?;
        result.records.insert(id, content);
    }
    Ok(result)
}
pub(super) fn save_checkpoint(
    db: &Connection,
    s: &Scope,
    family: Uuid,
    revision: &str,
    records: &BTreeMap<Uuid, Option<Value>>,
) -> Result<(), String> {
    super::sync::revision(revision)?;
    // Called inside the transaction that records the verified outcome.
    let changed=db.execute("INSERT INTO local_sync_bindings(profile_id,api_origin,organization_id,league_id,family_id,revision) VALUES (?1,?2,?3,?4,?5,?6) ON CONFLICT(profile_id,api_origin,organization_id,league_id) DO UPDATE SET revision=excluded.revision WHERE local_sync_bindings.family_id=excluded.family_id AND CAST(local_sync_bindings.revision AS INTEGER)<=CAST(excluded.revision AS INTEGER)",params![s.profile,s.origin,s.org.to_string(),s.league.to_string(),family.to_string(),revision]).map_err(|_|DB)?;
    if changed != 1 {
        return Err(DIFFERENT.into());
    }
    db.execute("INSERT INTO local_sync_confirmation_times(profile_id,api_origin,organization_id,league_id,confirmed_at) VALUES (?1,?2,?3,?4,strftime('%Y-%m-%dT%H:%M:%fZ','now')) ON CONFLICT(profile_id,api_origin,organization_id,league_id) DO UPDATE SET confirmed_at=excluded.confirmed_at",params![s.profile,s.origin,s.org.to_string(),s.league.to_string()]).map_err(|_|DB)?;
    let mut save=db.prepare("INSERT INTO local_sync_baseline(profile_id,api_origin,organization_id,league_id,lineage,content) VALUES (?1,?2,?3,?4,?5,?6) ON CONFLICT(profile_id,api_origin,organization_id,league_id,lineage) DO UPDATE SET content=excluded.content").map_err(|_|DB)?;
    for (id, content) in records {
        let encoded = content
            .as_ref()
            .map(serde_json::to_string)
            .transpose()
            .map_err(|_| DB)?;
        save.execute(params![
            s.profile,
            s.origin,
            s.org.to_string(),
            s.league.to_string(),
            id.to_string(),
            encoded
        ])
        .map_err(|_| DB)?;
    }
    Ok(())
}

pub(super) fn changes(base: &Baseline, local: &[Record]) -> Result<Vec<Value>, String> {
    let current: BTreeMap<_, _> = local.iter().map(|r| (r.lineage, &r.content)).collect();
    if current.len() != local.len() {
        return Err(DB.into());
    }
    let mut rows = Vec::new();
    let lineages: BTreeSet<_> = current.keys().chain(base.records.keys()).copied().collect();
    for id in lineages {
        let before = base.records.get(&id).and_then(Option::as_ref);
        let after = current.get(&id).copied();
        if before != after
            && !before.zip(after).is_some_and(|(before, after)| {
                crate::local_archives::connected::same_content(before, after)
            })
        {
            rows.push(json!({"lineage":id,"base":before,"incoming":after}));
        }
    }
    Ok(rows)
}
pub(super) fn confirmed_at(db: &Connection, s: &Scope) -> Result<Option<String>, String> {
    db.query_row("SELECT confirmed_at FROM local_sync_confirmation_times WHERE profile_id=?1 AND api_origin=?2 AND organization_id=?3 AND league_id=?4",params![s.profile,s.origin,s.org.to_string(),s.league.to_string()],|r|r.get(0)).optional().map_err(|_|DB.into())
}
#[derive(Clone)]
pub(super) struct Intent {
    pub id: Uuid,
    pub stage: String,
    pub request: Value,
    pub preview: Option<Value>,
    pub overrides: Option<Vec<Uuid>>,
    pub receipt: Option<Value>,
}
pub(super) fn put(db: &Connection, s: &Scope, id: Uuid, request: &Value) -> Result<(), String> {
    if let Some(previous) = read(db, s, id)? {
        if previous.request == *request {
            return Ok(());
        }
        return Err("SYNC_OPERATION: This request already identifies different changes.".into());
    }
    let size = serde_json::to_vec(request).map_err(|_| DB)?.len();
    if size > 4 * 1024 * 1024 {
        return Err("SYNC_SIZE: The reviewed change exceeds 4 MiB. No change was sent.".into());
    }
    let applied=db.execute("INSERT OR IGNORE INTO local_sync_intents(profile_id,id,api_origin,organization_id,league_id,actor,request,stage) VALUES (?1,?2,?3,?4,?5,?6,?7,'prepared')",params![s.profile,id.to_string(),s.origin,s.org.to_string(),s.league.to_string(),s.actor.to_string(),serde_json::to_string(request).map_err(|_|DB)?]).map_err(|_|DB)?;
    if applied != 1 {
        return Err(PENDING.into());
    }
    Ok(())
}
pub(super) fn read(db: &Connection, s: &Scope, id: Uuid) -> Result<Option<Intent>, String> {
    let result:Option<(String,String,Option<String>,Option<String>,Option<String>)>=db.query_row("SELECT stage,request,preview,overrides,receipt FROM local_sync_intents WHERE profile_id=?1 AND id=?2 AND api_origin=?3 AND organization_id=?4 AND league_id=?5 AND actor=?6",params![s.profile,id.to_string(),s.origin,s.org.to_string(),s.league.to_string(),s.actor.to_string()],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?))).optional().map_err(|_|DB)?;
    result
        .map(|(stage, request, preview, overrides, receipt)| {
            Ok(Intent {
                id,
                stage,
                request: serde_json::from_str(&request).map_err(|_| DB)?,
                preview: preview
                    .as_deref()
                    .map(serde_json::from_str)
                    .transpose()
                    .map_err(|_| DB)?,
                overrides: overrides
                    .as_deref()
                    .map(serde_json::from_str)
                    .transpose()
                    .map_err(|_| DB)?,
                receipt: receipt
                    .as_deref()
                    .map(serde_json::from_str)
                    .transpose()
                    .map_err(|_| DB)?,
            })
        })
        .transpose()
}
pub(super) fn advance(
    db: &Connection,
    s: &Scope,
    id: Uuid,
    from: &str,
    to: &str,
    preview: Option<&Value>,
    overrides: Option<&[Uuid]>,
    receipt: Option<&Value>,
) -> Result<(), String> {
    let encode =
        |value: Option<&Value>| value.map(serde_json::to_string).transpose().map_err(|_| DB);
    let applied=db.execute("UPDATE local_sync_intents SET stage=?8,preview=coalesce(?9,preview),overrides=coalesce(?10,overrides),receipt=coalesce(?11,receipt) WHERE profile_id=?1 AND id=?2 AND api_origin=?3 AND organization_id=?4 AND league_id=?5 AND actor=?6 AND stage=?7",params![s.profile,id.to_string(),s.origin,s.org.to_string(),s.league.to_string(),s.actor.to_string(),from,to,encode(preview)?,overrides.map(serde_json::to_string).transpose().map_err(|_|DB)?,encode(receipt)?]).map_err(|_|DB)?;
    if applied != 1 {
        return Err(
            "SYNC_OPERATION: This transfer changed. Open its current status before continuing."
                .into(),
        );
    }
    Ok(())
}

pub(super) fn active(db: &Connection, s: &Scope) -> Result<Option<Intent>, String> {
    let id:Option<String>=db.query_row("SELECT id FROM local_sync_intents WHERE profile_id=?1 AND api_origin=?2 AND organization_id=?3 AND league_id=?4 AND actor=?5 AND stage IN ('prepared','review','confirming','acknowledged')",params![s.profile,s.origin,s.org.to_string(),s.league.to_string(),s.actor.to_string()],|r|r.get(0)).optional().map_err(|_|DB)?;
    match id {
        Some(id) => read(db, s, Uuid::parse_str(&id).map_err(|_| DB)?),
        None => Ok(None),
    }
}
pub(super) fn ignore_own_audits(
    db: &Connection,
    s: &Scope,
    rows: &mut Vec<Record>,
) -> Result<(), String> {
    let mut q=db.prepare("SELECT operation_id FROM local_sync_audits WHERE profile_id=?1 AND api_origin=?2 AND organization_id=?3 AND league_id=?4").map_err(|_|DB)?;
    let ids = q
        .query_map(
            params![s.profile, s.origin, s.org.to_string(), s.league.to_string()],
            |r| r.get::<_, String>(0),
        )
        .map_err(|_| DB)?
        .collect::<rusqlite::Result<BTreeSet<_>>>()
        .map_err(|_| DB)?;
    rows.retain(|r| r.content["kind"] != "history" || !ids.contains(&r.lineage.to_string()));
    Ok(())
}
pub(super) fn mark_audit(db: &Connection, s: &Scope, id: Uuid) -> Result<(), String> {
    db.execute("INSERT OR IGNORE INTO local_sync_audits(profile_id,api_origin,organization_id,league_id,operation_id) VALUES(?1,?2,?3,?4,?5)",params![s.profile,s.origin,s.org.to_string(),s.league.to_string(),id.to_string()]).map_err(|_|DB)?;
    Ok(())
}
pub(super) fn pull_receipt(
    db: &Connection,
    c: &Saved,
    profile: &str,
    operation: Uuid,
    preview: Uuid,
    selection: &Value,
) -> Result<Option<Value>, String> {
    let row:Option<(String,String,String,String,String,String)>=db.query_row("SELECT api_origin,organization_id,actor,preview,selection,receipt FROM local_sync_pulls WHERE profile_id=?1 AND id=?2",params![profile,operation.to_string()],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?,r.get(5)?))).optional().map_err(|_|DB)?;
    let Some((origin, org, actor, prior, choice, receipt)) = row else {
        return Ok(None);
    };
    if origin != c.project.deployment.api_origin
        || org != c.org.organization_id.to_string()
        || actor != c.user.to_string()
        || prior != preview.to_string()
        || serde_json::from_str::<Value>(&choice).map_err(|_| DB)? != *selection
    {
        return Err(
            "SYNC_OPERATION: That pull operation belongs to a different review or selection."
                .into(),
        );
    }
    Ok(Some(serde_json::from_str(&receipt).map_err(|_| DB)?))
}
pub(super) fn save_pull(
    db: &Connection,
    s: &Scope,
    op: Uuid,
    preview: Uuid,
    selection: &Value,
    receipt: &Value,
) -> Result<(), String> {
    db.execute("INSERT INTO local_sync_pulls(profile_id,id,api_origin,organization_id,league_id,actor,preview,selection,receipt) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)",params![s.profile,op.to_string(),s.origin,s.org.to_string(),s.league.to_string(),s.actor.to_string(),preview.to_string(),selection.to_string(),receipt.to_string()]).map_err(|_|DB)?;
    mark_audit(db, s, op)
}
