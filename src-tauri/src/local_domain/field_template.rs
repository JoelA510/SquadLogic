//! Weekly field imports use ordinary facility writes and keep each change in
//! the league's existing history. A preview exercises the same writes and rolls
//! them back. A confirmation either records the entire reviewed batch or none.
use super::*;
use serde::Serialize;
use sha2::{Digest, Sha256};

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Edit {
    line: u32,
    new_id: Option<String>,
    record: Value,
}

pub(super) fn run(
    db: &mut Connection,
    profile: &str,
    league_id: &str,
    season: &str,
    expected: i64,
    edits: &[Edit],
    confirmation: Option<(&str, &str)>,
) -> Result<Value> {
    if edits.is_empty() || edits.len() > 10000 {
        return Err(invalid(
            "Choose between one and 10,000 field changes for a preview.",
        ));
    }
    let payload = serde_json::to_vec(&(profile, league_id, season, expected, edits))?;
    let digest = format!("{:x}", Sha256::digest(payload));
    let tx = db.transaction()?;
    league(&tx, profile, league_id)?;
    if let Some((operation, review)) = confirmation {
        id(operation)?;
        if review != digest {
            return Err(invalid("The field template changed. Review it again."));
        }
        let prior=tx.query_row("SELECT league_id,season_id,profile_id,digest,result FROM local_field_template_receipts WHERE operation_id=?",
          [operation],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?,r.get::<_,String>(3)?,r.get::<_,String>(4)?))).optional()?;
        if let Some((l, s, p, d, result)) = prior {
            if l != league_id || s != season || p != profile || d != digest {
                return Err(invalid(
                    "This field import identifier belongs to another review.",
                ));
            }
            return Ok(serde_json::from_str(&result)?);
        }
    }
    seasons::write_scope(&tx, profile, league_id, expected, Some(season))?;
    let mut blocked = Vec::new();
    let mut revision = expected;
    for edit in edits {
        if edit.line < 2
            || !matches!(
                edit.record["kind"].as_str(),
                Some("location" | "field" | "practiceSlot" | "gameSlot")
            )
            || edit.new_id.is_some() == edit.record["id"].is_string()
        {
            return Err(invalid(
                "A field template row has an invalid resource or identity.",
            ));
        }
        let record: facilities::Record = serde_json::from_value(edit.record.clone())?;
        tx.execute_batch("SAVEPOINT field_window")?;
        let change = facilities::template_record(
            &tx,
            league_id,
            season,
            record,
            revision + 1,
            edit.new_id.as_deref(),
        );
        match change {
            Ok((result, changes)) => {
                revision += 1;
                if confirmation.is_some() {
                    let op = Uuid::new_v4().to_string();
                    let request = json!({"type":"saveFacility","leagueId":league_id,"seasonId":season,
                        "operationId":op,"expectedRevision":revision-1,"record":edit.record});
                    tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES (?,?,?,?,?,?,?)",
                        params![op,league_id,profile,revision,request.to_string(),result.to_string(),changes.to_string()])?;
                }
                tx.execute_batch("RELEASE field_window")?;
            }
            Err(error) if error.0.starts_with("INVALID:") || error.0.starts_with("CONFLICT:") => {
                tx.execute_batch("ROLLBACK TO field_window; RELEASE field_window")?;
                if confirmation.is_some() {
                    return Err(Error(format!("Row {}: {}", edit.line, error.0)));
                }
                blocked.push(json!({"line":edit.line,"reason":error.0}));
            }
            Err(error) => return Err(error),
        }
    }
    if let Some((operation, _)) = confirmation {
        let receipt = json!({"revision":revision,"applied":edits.len()});
        tx.execute(
            "UPDATE local_leagues SET revision=? WHERE id=?",
            params![revision, league_id],
        )?;
        tx.execute("INSERT INTO local_field_template_receipts(operation_id,league_id,season_id,profile_id,digest,result) VALUES (?,?,?,?,?,?)",
            params![operation,league_id,season,profile,digest,receipt.to_string()])?;
        tx.commit()?;
        Ok(receipt)
    } else {
        let token = blocked.is_empty().then_some(digest);
        tx.rollback()?;
        Ok(json!({"previewToken":token,"blocked":blocked,"revision":expected}))
    }
}
