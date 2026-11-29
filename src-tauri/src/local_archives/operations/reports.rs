use super::super::{
    model::{Result, INVALID},
    store::db,
};
use super::{history::scope, types::*};
use crate::local_vault::LocalVault;
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use uuid::Uuid;

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct ExportContext {
    league_id: String,
    season_id: String,
    expected_revision: i64,
    operation_id: String,
    report_kind: String,
}
impl ExportContext {
    fn request(&self, name: &str, content: &str) -> Result<Value> {
        if !valid_id(&self.operation_id)
            || !valid_id(&self.league_id)
            || !valid_id(&self.season_id)
            || self.expected_revision < 0
            || !matches!(
                self.report_kind.as_str(),
                "master" | "team" | "games" | "practices" | "calendar" | "roster" | "equipment"
            )
        {
            return Err(
                "REPORT_INVALID: Choose a report from the current league and season.".into(),
            );
        }
        Ok(
            json!({"type":"saveReportExport","seasonId":self.season_id,"reportKind":self.report_kind,"suggestedName":name,"expectedRevision":self.expected_revision,"contentHash":format!("{:x}",Sha256::digest(content.as_bytes()))}),
        )
    }
    fn verify(&self, conn: &Connection, actor: &str, request: &Value) -> Result<Option<Value>> {
        let (revision, _) = scope(conn, actor, &self.league_id, &self.season_id)?;
        let prior:Option<(String,String,String,String)>=db(conn.query_row("SELECT league_id,profile_id,request,result FROM local_league_changes WHERE operation_id=?",[&self.operation_id],
            |r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional())?;
        if let Some((league, who, original, result)) = prior {
            if league != self.league_id
                || who != actor
                || serde_json::from_str::<Value>(&original).map_err(|_| INVALID)? != *request
            {
                return Err("REPORT_CONFLICT: This identifier belongs to a different report. Review the selection again.".into());
            }
            return Ok(Some(serde_json::from_str(&result).map_err(|_| INVALID)?));
        }
        if revision != self.expected_revision {
            return Err("STALE: The league changed. Review the report before saving it.".into());
        }
        Ok(None)
    }
    pub(crate) fn previous(
        &self,
        vault: &LocalVault,
        session: &str,
        name: &str,
        content: &str,
    ) -> Result<Option<Value>> {
        let request = self.request(name, content)?;
        vault.with_league(session, &self.league_id, |db, profile| {
            self.verify(db, profile, &request)
        })
    }
}
pub(crate) fn save_with_receipt(
    vault: &LocalVault,
    session: &str,
    scope: &ExportContext,
    name: &str,
    content: &str,
    save: impl FnOnce() -> Result<Value>,
) -> Result<Value> {
    let request = scope.request(name, content)?;
    vault.with_league(session,&scope.league_id,|conn,actor|{
        let tx=db(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
        if let Some(receipt)=scope.verify(&tx,actor,&request)?{return Ok(receipt);}
        let mut received=save()?;
        // Windows and SQLite cannot share an atomic commit. Preserve the verified file receipt
        // if the durable operation record fails after the file has already been delivered.
        let saved=(||->Result<Value>{
            let at:String=db(tx.query_row("SELECT strftime('%Y-%m-%dT%H:%M:%fZ','now')",[],|r|r.get(0)))?;
            if received["sha256"]!=request["contentHash"] || received["byteLength"].as_u64()!=Some(content.len() as u64){return Err("REPORT_IO: The saved report did not match the reviewed bytes.".into());}
            let row=Receipt{operation_kind:Kind::Export,source:Origin::Local,status:Terminal::Completed,created_at:None,completed_at:Some(at),actor:Some(actor.into()),source_label:None,total_rows:None,processed_rows:None,counts:Default::default(),effect_set:Effects::Unavailable{reason:Reason::NoJobUndo},
                outcome:Outcome::Export{report_kind:scope.report_kind.clone(),schema:None,file_name:Some(received["fileName"].as_str().ok_or(INVALID)?.into()),byte_length:received["byteLength"].as_u64(),sha256:Some(received["sha256"].as_str().ok_or(INVALID)?.into())}};
            let key=Uuid::new_v4().to_string();let revision=scope.expected_revision+1;
            super::write(&tx,&key,&scope.league_id,Some(&scope.season_id),&row,&str::to_owned)?;
            let mut result=received.clone();result["historyId"]=json!(key);result["revision"]=json!(revision);
            let changed=db(tx.execute("UPDATE local_leagues SET revision=? WHERE id=? AND revision=? AND id IN(SELECT league_id FROM temp.session_league_access WHERE profile_id=?)",params![revision,scope.league_id,scope.expected_revision,actor]))?;
            if changed!=1{return Err("STALE: The league has changed.".into());}
            let changes=json!({"seasonId":scope.season_id,"entityId":key});
            db(tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES(?,?,?,?,?,?,?)",params![scope.operation_id,scope.league_id,actor,revision,request.to_string(),result.to_string(),changes.to_string()]))?;
            db(tx.commit())?;Ok(result)
        })();
        match saved{Ok(result)=>Ok(result),Err(reason)=>{
            received["historyWarning"]=json!(format!("Windows saved the file. The operation history could not be recorded. {reason}"));
            Ok(received)
        }}
    })
}
