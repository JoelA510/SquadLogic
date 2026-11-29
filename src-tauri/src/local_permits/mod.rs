mod file;
pub(crate) mod pdf;
#[cfg(test)]
mod tests;
use crate::{
    local_archives::{self, FileSelection},
    local_vault::LocalVault,
};
use chrono::NaiveDate;
pub(crate) use file::Attachment;
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::Digest;
use std::{
    collections::BTreeSet,
    io::Write,
    path::PathBuf,
    time::{Duration, Instant},
};
use uuid::Uuid;
use zeroize::Zeroizing;

type Result<T> = std::result::Result<T, String>;
const INVALID: &str = "PERMIT_INVALID: Check the issuer, dates and selected facilities.";
const SCOPE: &str =
    "PERMIT_SCOPE: This profile cannot open the selected league, facility or permit.";
const STALE: &str = "STALE: The league changed. Reopen the permit and review it again.";
const PREVIEW: &str = "PERMIT_PREVIEW: Choose the attachment again before confirming.";
fn db<T>(value: rusqlite::Result<T>) -> Result<T> {
    value.map_err(|_| "PERMIT_DATABASE: The local permit operation could not be completed.".into())
}
fn uuid(id: &str) -> bool {
    Uuid::parse_str(id).is_ok_and(|value| value.hyphenated().to_string() == id)
}
pub(crate) fn migrate(conn: &mut Connection) -> Result<()> {
    let tx = db(conn.transaction())?;
    db(tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS local_permit_migrations(version INTEGER PRIMARY KEY)",
    ))?;
    let version: i64 = db(tx.query_row(
        "SELECT COALESCE(MAX(version),0) FROM local_permit_migrations",
        [],
        |r| r.get(0),
    ))?;
    match version {
        0 => db(tx.execute_batch(include_str!("schema.sql")))?,
        1 => (),
        _ => {
            return Err(
                "PERMIT_VERSION: This profile requires a newer version of SquadLogic.".into(),
            )
        }
    }
    db(tx.commit())
}

#[derive(Clone, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Permit {
    pub id: Option<String>,
    pub issuer: String,
    pub permit_number: Option<String>,
    pub valid_from: String,
    pub valid_to: String,
    pub notes: Option<String>,
    pub location_ids: Vec<String>,
    pub field_ids: Vec<String>,
}
impl Permit {
    pub(crate) fn validate(&self) -> Result<()> {
        let text = |s: &str, n| {
            !s.trim().is_empty() && s.chars().count() <= n && !s.chars().any(char::is_control)
        };
        let valid_date =
            |s: &str| s.len() == 10 && NaiveDate::parse_from_str(s, "%Y-%m-%d").is_ok();
        let unique = |ids: &[String]| {
            ids.iter().all(|i| uuid(i)) && ids.iter().collect::<BTreeSet<_>>().len() == ids.len()
        };
        if self.id.as_deref().is_some_and(|id| !uuid(id))
            || !text(&self.issuer, 200)
            || self.permit_number.as_deref().is_some_and(|s| !text(s, 100))
            || self.notes.as_deref().is_some_and(|s| {
                s.trim().is_empty()
                    || s.chars().count() > 2000
                    || s.chars()
                        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
            })
            || !valid_date(&self.valid_from)
            || !valid_date(&self.valid_to)
            || self.valid_from > self.valid_to
            || !(1..=200).contains(&(self.location_ids.len() + self.field_ids.len()))
            || !unique(&self.location_ids)
            || !unique(&self.field_ids)
        {
            return Err(INVALID.into());
        }
        Ok(())
    }
}
#[derive(Deserialize, Serialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(crate) enum Action {
    List {
        league_id: String,
    },
    Save {
        league_id: String,
        expected_revision: i64,
        operation_id: String,
        permit: Permit,
    },
    ChooseAttachment {
        league_id: String,
        permit_id: String,
        expected_revision: i64,
    },
    ConfirmAttachment {
        league_id: String,
        permit_id: String,
        expected_revision: i64,
        preview_id: String,
        operation_id: String,
    },
    CancelAttachment {
        preview_id: String,
    },
    ExportAttachment {
        league_id: String,
        permit_id: String,
    },
}
pub(crate) struct Staged {
    id: String,
    league: String,
    permit: String,
    revision: i64,
    info: Attachment,
    bytes: Zeroizing<Vec<u8>>,
    expires: Instant,
}
fn owned(conn: &Connection, actor: &str, league: &str) -> Result<i64> {
    if !uuid(league) {
        return Err(SCOPE.into());
    }
    db(conn
        .query_row(
            "SELECT revision FROM local_leagues WHERE id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND id=?",
            params![actor, league],
            |r| r.get(0),
        )
        .optional())?
    .ok_or_else(|| SCOPE.into())
}
pub(crate) fn record(conn: &Connection, league: &str, id: &str) -> Result<Option<Value>> {
    let row: Option<(String, Option<String>)> = db(conn
        .query_row(
            "SELECT data,file FROM local_permits WHERE league_id=? AND id=?",
            params![league, id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional())?;
    row.map(|(data, f)| {
        let mut value: Value = serde_json::from_str(&data).map_err(|_| INVALID)?;
        value["file"] = f
            .map(|s| serde_json::from_str(&s))
            .transpose()
            .map_err(|_| INVALID)?
            .unwrap_or(Value::Null);
        Ok(value)
    })
    .transpose()
}
pub(crate) fn put(
    conn: &Connection,
    league: &str,
    data: &Permit,
    file: Option<&Attachment>,
    existing: bool,
) -> Result<()> {
    data.validate()?;
    let id = data.id.as_deref().ok_or(INVALID)?;
    for (table, ids) in [
        ("local_locations", &data.location_ids),
        ("local_fields", &data.field_ids),
    ] {
        let mut stmt = db(conn.prepare(&format!(
            "SELECT EXISTS(SELECT 1 FROM {table} WHERE league_id=? AND id=?)"
        )))?;
        for id in ids {
            if !db(stmt.query_row(params![league, id], |r| r.get::<_, bool>(0)))? {
                return Err(SCOPE.into());
            }
        }
    }
    if let Some(f) = file {
        f.validate()?;
    }
    let metadata = serde_json::to_string(data).map_err(|_| INVALID)?;
    let f = file
        .map(serde_json::to_string)
        .transpose()
        .map_err(|_| INVALID)?;
    let hash = file.map(|f| &f.sha256);
    let count = if existing {
        db(conn.execute(
            "UPDATE local_permits SET data=?,file=?,sha256=? WHERE league_id=? AND id=?",
            params![metadata, f, hash, league, id],
        ))?
    } else {
        db(conn.execute(
            "INSERT INTO local_permits(data,file,sha256,league_id,id) VALUES (?,?,?,?,?)",
            params![metadata, f, hash, league, id],
        ))?
    };
    if count != 1 {
        return Err(SCOPE.into());
    }
    for (table, column, ids) in [
        ("local_permit_locations", "location_id", &data.location_ids),
        ("local_permit_fields", "field_id", &data.field_ids),
    ] {
        db(conn.execute(
            &format!("DELETE FROM {table} WHERE league_id=? AND permit_id=?"),
            params![league, id],
        ))?;
        let mut stmt = db(conn.prepare(&format!(
            "INSERT INTO {table}(league_id,permit_id,{column}) VALUES (?,?,?)"
        )))?;
        for facility in ids {
            db(stmt.execute(params![league, id, facility]))?;
        }
    }
    Ok(())
}
fn attachment(row: &Value) -> Result<Option<Attachment>> {
    serde_json::from_value(row["file"].clone()).map_err(|_| INVALID.into())
}
fn bytes(
    conn: &Connection,
    league: &str,
    permit: &str,
    expected: Option<&str>,
) -> Result<(Attachment, Vec<u8>)> {
    let row = record(conn, league, permit)?.ok_or(SCOPE)?;
    let f = attachment(&row)?.ok_or("PERMIT_FILE: This permit has no current attachment.")?;
    if expected.is_some_and(|digest| digest != f.sha256) {
        return Err(STALE.into());
    }
    let data = db(conn.query_row(
        "SELECT bytes FROM local_permit_blobs WHERE league_id=? AND sha256=?",
        params![league, f.sha256],
        |r| r.get::<_, Vec<u8>>(0),
    ))?;
    f.verify(&data)?;
    Ok((f, data))
}
pub(crate) fn preview_bytes(
    vault: &LocalVault,
    session: &str,
    league: &str,
    permit: &str,
    expected: &str,
) -> Result<Vec<u8>> {
    vault.with_league(session, league, |conn, actor| {
        owned(conn, actor, league)?;
        Ok(bytes(conn, league, permit, Some(expected))?.1)
    })
}
fn write(
    conn: &mut Connection,
    actor: &str,
    league: &str,
    revision: i64,
    op: &str,
    request: &Value,
    change: impl FnOnce(&Connection) -> Result<(Value, Value)>,
) -> Result<Value> {
    if !uuid(op) {
        return Err(INVALID.into());
    }
    let tx = db(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
    let current = owned(&tx, actor, league)?;
    let prior:Option<(String,String,String,String)>=db(tx.query_row("SELECT league_id,profile_id,request,result FROM local_league_changes WHERE operation_id=?",[op],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional())?;
    if let Some((l, p, q, r)) = prior {
        if l != league
            || p != actor
            || serde_json::from_str::<Value>(&q).map_err(|_| INVALID)? != *request
        {
            return Err(
                "CONFLICT: This operation already identifies a different local change.".into(),
            );
        }
        return serde_json::from_str(&r).map_err(|_| INVALID.into());
    }
    if current != revision {
        return Err(STALE.into());
    }
    crate::local_domain::editable_profile_season(&tx, actor, league, revision, None)?;
    let next = revision.checked_add(1).ok_or(INVALID)?;
    let (mut result, changes) = change(&tx)?;
    result["revision"] = json!(next);
    db(tx.execute(
        "UPDATE local_leagues SET revision=? WHERE id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND id=?",
        params![next, actor, league],
    ))?;
    db(tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES (?,?,?,?,?,?,?)",
        params![op,league,actor,next,request.to_string(),result.to_string(),changes.to_string()]))?;
    db(tx.commit())?;
    Ok(result)
}
pub(crate) fn run(
    vault: &LocalVault,
    session: &str,
    action: Action,
    choose: impl FnOnce(FileSelection) -> Result<Option<PathBuf>>,
) -> Result<Value> {
    let mut request = serde_json::to_value(&action).map_err(|_| INVALID)?;
    // Use distinct durable action names so audit history and archive readers recognize the
    // narrow facility operations independently of the user-facing command tags.
    match &action {
        Action::Save { .. } => request["type"] = json!("saveFacilityPermit"),
        Action::ConfirmAttachment { .. } => request["type"] = json!("setFacilityPermitFile"),
        _ => (),
    }
    match action{
        Action::List{league_id}=>vault.with_league(session,&league_id,|conn,actor|{
            let revision=owned(conn,actor,&league_id)?;
            let mut stmt=db(conn.prepare("SELECT id FROM local_permits WHERE league_id=? ORDER BY json_extract(data,'$.issuer') COLLATE NOCASE,id"))?;
            let mut rows=db(stmt.query([&league_id]))?; let mut all=vec![];
            while let Some(row)=db(rows.next())?{all.push(record(conn,&league_id,&db(row.get::<_,String>(0))?)?.ok_or(SCOPE)?);}
            Ok(json!({"revision":revision,"permits":all}))
        }),
        Action::Save{league_id,expected_revision,operation_id,mut permit}=>vault.with_league(session,&league_id,|conn,actor|{
            write(conn,actor,&league_id,expected_revision,&operation_id,&request,|tx|{
                permit.issuer=permit.issuer.trim().into();
                permit.permit_number=permit.permit_number.as_deref().map(str::trim).filter(|s|!s.is_empty()).map(str::to_owned);
                permit.notes=permit.notes.as_deref().map(str::trim).filter(|s|!s.is_empty()).map(str::to_owned);
                permit.location_ids.sort();permit.field_ids.sort();permit.validate()?;
                let before=if let Some(id)=&permit.id{Some(record(tx,&league_id,id)?.ok_or(SCOPE)?)}else{None};
                let f=before.as_ref().map(attachment).transpose()?.flatten();
                let id=permit.id.get_or_insert_with(||Uuid::new_v4().to_string()).clone();
                put(tx,&league_id,&permit,f.as_ref(),before.is_some())?;
                Ok((json!({"id":id}),json!({"entityId":id,"before":before,"after":record(tx,&league_id,&id)?})))
            })
        }),
        Action::ChooseAttachment{league_id,permit_id,expected_revision}=>{
            let _transfer=vault.claim_transfer()?;
            let check=|conn:&Connection,actor:&str|{if owned(conn,actor,&league_id)?!=expected_revision{return Err(STALE.into())}
                record(conn,&league_id,&permit_id)?.ok_or_else(||SCOPE.into())};
            vault.with_league(session,&league_id,|db,actor|check(db,actor))?;
            let Some(path)=choose(FileSelection::OpenPermit)? else{return Ok(json!({"status":"canceled"}))};
            let (info,data)=file::read(&path)?;
            vault.with_permit(session,Some(&league_id),|db,actor,_,held|{
                let old=check(db,actor)?;
                let id=Uuid::new_v4().to_string();
                let result=json!({"status":"ready","previewId":id,"file":info,"previousFile":old["file"]});
                *held=Some(Staged{id,league:league_id.clone(),permit:permit_id.clone(),revision:expected_revision,info,bytes:data,expires:Instant::now()+Duration::from_secs(1800)});
                Ok(result)
            })
        },
        Action::ConfirmAttachment{league_id,permit_id,expected_revision,preview_id,operation_id}=>vault.with_permit(session,Some(&league_id),|db,actor,_,held|{
            let result=write(db,actor,&league_id,expected_revision,&operation_id,&request,|tx|{
                let stage=held.as_ref().filter(|p|p.expires>Instant::now() && p.id==preview_id && p.league==league_id && p.permit==permit_id && p.revision==expected_revision).ok_or(PREVIEW)?;
                let before=record(tx,&league_id,&permit_id)?.ok_or(SCOPE)?;
                store_blob(tx,&league_id,&stage.info,&stage.bytes)?;
                let f=serde_json::to_string(&stage.info).map_err(|_|INVALID)?;
                db_update_file(tx,&league_id,&permit_id,&f,&stage.info.sha256)?;
                Ok((json!({"id":permit_id,"file":stage.info}),json!({"entityId":permit_id,"before":before,"after":record(tx,&league_id,&permit_id)?})))
            })?;
            if held.as_ref().is_some_and(|p|p.id==preview_id){*held=None;}
            Ok(result)
        }),
        Action::CancelAttachment{preview_id}=>vault.with_permit(session,None,|_,_,_,held|{if held.as_ref().is_some_and(|p|p.id==preview_id){*held=None;}Ok(json!({"status":"canceled"}))}),
        Action::ExportAttachment{league_id,permit_id}=>{
            let _transfer=vault.claim_transfer()?;
            let info=vault.with_league(session,&league_id,|db,actor|{owned(db,actor,&league_id)?;
                attachment(&record(db,&league_id,&permit_id)?.ok_or(SCOPE)?)?.ok_or_else(||"PERMIT_FILE: This permit has no current attachment.".into())})?;
            let Some(path)=choose(FileSelection::SavePermit(info.name.clone()))? else{return Ok(json!({"status":"canceled"}))};
            vault.with_permit(session,Some(&league_id),|conn,actor,root,_|{
                owned(conn,actor,&league_id)?;
                let (_,data)=bytes(conn,&league_id,&permit_id,Some(&info.sha256))?;
                local_archives::save_external(&path,root,|file|file.write_all(&data).map_err(|_|"PERMIT_IO: Windows could not save the attachment.".into()))
            })
        }
    }
}
fn db_update_file(tx: &Connection, league: &str, id: &str, json: &str, hash: &str) -> Result<()> {
    if db(tx.execute(
        "UPDATE local_permits SET file=?,sha256=? WHERE league_id=? AND id=?",
        params![json, hash, league, id],
    ))? != 1
    {
        return Err(SCOPE.into());
    }
    Ok(())
}
pub(crate) fn store_blob(tx: &Connection, league: &str, f: &Attachment, data: &[u8]) -> Result<()> {
    f.verify(data)?;
    let inserted=db(tx.execute("INSERT INTO local_permit_blobs(league_id,sha256,bytes) VALUES (?,?,?) ON CONFLICT(league_id,sha256) DO NOTHING",params![league,f.sha256,data]))?;
    if inserted == 0 {
        let stored = db(tx.query_row(
            "SELECT bytes FROM local_permit_blobs WHERE league_id=? AND sha256=?",
            params![league, f.sha256],
            |r| r.get::<_, Vec<u8>>(0),
        ))?;
        f.verify(&stored)?;
    }
    Ok(())
}
