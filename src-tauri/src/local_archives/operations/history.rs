use super::{
    super::{
        model::{valid_id, Content, Result, INVALID},
        store::db,
    },
    types::*,
};
use crate::local_vault::LocalVault;
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use uuid::Uuid;

#[derive(Serialize, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(crate) enum Query {
    List {
        league_id: String,
        season_id: String,
        #[serde(default)]
        offset: u32,
    },
    Read {
        league_id: String,
        season_id: String,
        id: String,
    },
    PreviewUndo {
        league_id: String,
        season_id: String,
        id: String,
        expected_revision: i64,
    },
    ConfirmUndo {
        league_id: String,
        season_id: String,
        id: String,
        expected_revision: i64,
        preview_token: String,
        operation_id: String,
    },
}
pub(in crate::local_archives) fn scope(
    conn: &Connection,
    profile: &str,
    league: &str,
    season: &str,
) -> Result<(i64, String)> {
    let row=db(conn.query_row("SELECT l.revision,s.status FROM local_leagues l JOIN local_seasons s ON s.league_id=l.id WHERE l.id IN(SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND l.id=? AND s.id=?",params![profile,league,season],|r|Ok((r.get(0)?,r.get(1)?))).optional())?.ok_or("ARCHIVE_SCOPE: This league or season is unavailable in the unlocked profile.")?;
    Ok(row)
}
fn undo_availability(
    conn: &Connection,
    league: &str,
    season: Option<&str>,
    receipt: &Receipt,
) -> Result<Value> {
    if !matches!(
        receipt.status,
        Terminal::Completed | Terminal::CompletedWithWarnings
    ) {
        return Ok(
            json!({"available":false,"reason":"This receipt records an earlier terminal outcome."}),
        );
    }
    Ok(match &receipt.effect_set {
        Effects::Facilities { .. } => json!({"available":true,"kind":"facilities"}),
        Effects::Coaches { .. } => json!({"available":true,"kind":"coaches"}),
        Effects::ScheduleJob { job_id } => {
            let status: Option<String> = db(conn.query_row(
                "SELECT status FROM local_schedule_file_jobs WHERE league_id=? AND season_id=? AND id=?",
                params![league,season,job_id], |r|r.get(0)).optional())?;
            match status.as_deref() {
                Some("applied") => json!({"available":true,"kind":"scheduleJob","jobId":job_id}),
                Some("rolledBack") => {
                    json!({"available":false,"reason":"This schedule import was already rolled back."})
                }
                _ => return Err(INVALID.into()),
            }
        }
        Effects::Unavailable { reason } => json!({"available":false,"reason":match reason{
            Reason::NoJobUndo=>"This type of operation has no whole-job rollback.",
            Reason::NoChanges=>"This import made no changes to undo.",
            Reason::MissingJournal=>"The source did not retain every change needed for rollback.",
            Reason::UnsupportedEffects=>"This app cannot verify every effect of this job.",
            Reason::SourceOnly=>"This operation can only be reviewed at its source.",
            Reason::AlreadyRolledBack=>"This operation was already rolled back."
        }}),
    })
}
fn recorded_here(conn: &Connection, league: &str, key: &str) -> Result<bool> {
    db(conn.query_row("SELECT NOT EXISTS(SELECT 1 FROM local_operation_receipts WHERE league_id=?1 AND id=?2)
        OR EXISTS(SELECT 1 FROM local_league_changes WHERE league_id=?1 AND ((json_extract(request,'$.type')='undoTerminalOperation' AND json_extract(result,'$.id')=?2) OR (json_extract(request,'$.type')='saveReportExport' AND json_extract(result,'$.historyId')=?2)))",
        params![league,key],|r|r.get(0)))
}
fn summary(
    conn: &Connection,
    league: &str,
    id: &str,
    season: Option<&str>,
    r: &Receipt,
) -> Result<Value> {
    Ok(
        json!({"id":id,"seasonId":season,"operationKind":r.operation_kind,"source":r.source,"recordedHere":recorded_here(conn,league,id)?,"status":r.status,"sourceLabel":r.source_label,"completedAt":r.completed_at,"createdAt":r.created_at,"actor":r.actor,"counts":r.counts,"totalRows":r.total_rows,"processedRows":r.processed_rows,"undo":undo_availability(conn,league,season,r)?}),
    )
}
fn coach_plan(conn: &Connection, season: &str, effect: &CoachEffect) -> Result<UndoRow> {
    let blocked = |why: &str| UndoRow {
        id: effect.entity_id.clone(),
        result: "blocked".into(),
        reason: Some(why.into()),
    };
    let data:Option<(String,String,String,bool,String)>=db(conn.query_row("SELECT email,full_name,status,can_coach_multiple_teams,certifications FROM local_coaches WHERE id=? AND season_id=?",params![effect.entity_id,season],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?))).optional())?;
    let Some((email, name, status, multi, certs)) = data else {
        return Ok(blocked("missingRecord"));
    };
    let mut q = db(conn
        .prepare("SELECT player_id FROM local_coach_children WHERE coach_id=? ORDER BY position"))?;
    let child_player_ids = db(
        db(q.query_map([&effect.entity_id], |r| r.get::<_, String>(0)))?
            .collect::<rusqlite::Result<Vec<_>>>(),
    )?;
    let now = CoachState {
        full_name: name,
        status,
        can_coach_multiple_teams: multi,
        certifications: serde_json::from_str(&certs).map_err(|_| INVALID)?,
        child_player_ids,
    };
    if email != effect.email || now != effect.after {
        return Ok(blocked("changedRecord"));
    }
    let assigned: i64 = db(conn.query_row(
        "SELECT count(*) FROM local_team_coaches WHERE coach_id=?",
        [&effect.entity_id],
        |r| r.get(0),
    ))?;
    if let Some(before) = &effect.before {
        if (before.status == "inactive" && assigned > 0)
            || (!before.can_coach_multiple_teams && assigned > 1)
        {
            return Ok(blocked("changedAssignment"));
        }
        for child in &before.child_player_ids {
            if !db(conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM local_players WHERE id=? AND season_id=?)",
                params![child, season],
                |r| r.get::<_, bool>(0),
            ))? {
                return Ok(blocked("missingChild"));
            }
        }
    } else {
        if assigned > 0 {
            return Ok(blocked("assignedCoach"));
        }
        if db(conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM local_practice_preferences WHERE coach_id=?)",
            [&effect.entity_id],
            |r| r.get::<_, bool>(0),
        ))? {
            return Ok(blocked("historicRule"));
        }
    }
    Ok(UndoRow {
        id: effect.entity_id.clone(),
        result: if effect.before.is_some() {
            "restored"
        } else {
            "deleted"
        }
        .into(),
        reason: None,
    })
}
fn restore_coach(
    conn: &Connection,
    league: &str,
    profile: &str,
    season: &str,
    entry: &CoachEffect,
    at: &str,
) -> Result<()> {
    if let Some(before) = &entry.before {
        let value = super::super::people::Coach {
            full_name: before.full_name.clone(),
            email: entry.email.clone(),
            status: before.status.clone(),
            can_coach_multiple_teams: before.can_coach_multiple_teams,
            certifications: before.certifications.clone(),
            child_player_ids: before.child_player_ids.clone(),
            modified_by: profile.into(),
            modified_at: at.into(),
        };
        super::super::people::write_coach(conn, &entry.entity_id, season, &value, &str::to_owned)?;
    } else {
        super::removed_coach::record_deleted(conn, league, season, entry)?;
    }
    Ok(())
}
fn page(
    conn: &Connection,
    league: &str,
    season: &str,
    revision: i64,
    offset: u32,
) -> Result<Value> {
    let sql=format!("SELECT k,stored FROM (
        SELECT id k,1 stored,sector.season_id scope,coalesce(json_extract(receipt,'$.completedAt'),json_extract(receipt,'$.createdAt')) at FROM local_operation_receipts sector WHERE league_id=?1
        UNION ALL SELECT operation_id,0,{},c.created_at FROM local_league_changes c WHERE league_id=?1 AND json_extract(request,'$.type') IN ('applyRegistrations','applyPeople','applyScheduleFile')
    ) WHERE scope IS NULL OR scope=?2 ORDER BY julianday(at) DESC,k DESC LIMIT 26 OFFSET ?3",super::RECORDED_SEASON);
    let mut q = db(conn.prepare(&sql))?;
    let mut ids = db(db(q.query_map(params![league, season, offset], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, bool>(1)?))
    }))?
    .collect::<rusqlite::Result<Vec<_>>>())?;
    let has_more = ids.len() > 25;
    ids.truncate(25);
    let mut items = vec![];
    for (key, stored) in ids {
        let row = super::read_selected(conn, league, &str::to_owned, Some((&key, stored)))?
            .pop()
            .ok_or(INVALID)?;
        if let Content::OperationReceipt { season, receipt } = row.content {
            items.push(summary(
                conn,
                league,
                &row.lineage,
                season.as_deref(),
                &receipt,
            )?);
        }
    }
    Ok(json!({"revision":revision,"receipts":items,"hasMore":has_more}))
}
fn selected_record(conn: &Connection, league: &str, key: &str) -> Result<super::Record> {
    if let Some(row) = super::read_selected(conn, league, &str::to_owned, Some((key, true)))?.pop()
    {
        return Ok(row);
    }
    // Earlier native operation IDs predate portable receipt lineages. Scan just their 16-byte
    // identifiers, then open the single matching receipt without loading other import payloads.
    let mut q=db(conn.prepare("SELECT operation_id FROM local_league_changes WHERE league_id=? AND json_extract(request,'$.type') IN ('applyRegistrations','applyPeople','applyScheduleFile')"))?;
    let mut rows = db(q.query([league]))?;
    while let Some(row) = db(rows.next())? {
        let original: String = db(row.get(0))?;
        if super::receipt_id(&original) == key {
            return super::read_selected(conn, league, &str::to_owned, Some((&original, false)))?
                .pop()
                .ok_or_else(|| INVALID.into());
        }
    }
    Err("ARCHIVE_SCOPE: This terminal receipt is outside the selected league or season.".into())
}
fn past_rollback(
    conn: &Connection,
    league: &str,
    season: &str,
    job: &str,
) -> Result<std::collections::BTreeMap<String, bool>> {
    let mut q=db(conn.prepare("SELECT json_extract(j.value,'$.id'),max(EXISTS(SELECT 1 FROM local_league_changes c WHERE c.league_id=r.league_id AND json_extract(c.request,'$.type')='undoTerminalOperation' AND json_extract(c.result,'$.id')=r.id)) FROM local_operation_receipts r JOIN json_each(r.receipt,'$.outcome.results') j WHERE r.league_id=? AND r.season_id=? AND json_extract(r.receipt,'$.outcome.jobId')=? AND json_extract(j.value,'$.result') IN ('restored','deleted') GROUP BY json_extract(j.value,'$.id')"))?;
    let values = db(q.query_map(params![league, season, job], |r| Ok((r.get(0)?, r.get(1)?))))?;
    db(values.collect())
}
struct UndoPlan {
    results: Vec<UndoRow>,
    labels: std::collections::BTreeMap<String, String>,
    done: usize,
}
fn plan(
    tx: &mut rusqlite::Transaction,
    league: &str,
    season: &str,
    receipt: &Receipt,
    key: &str,
    revision: i64,
) -> Result<UndoPlan> {
    let mut plan = UndoPlan {
        results: vec![],
        labels: Default::default(),
        done: 0,
    };
    match &receipt.effect_set {
        Effects::Unavailable { .. } => {
            return Err(
                "ARCHIVE_CONFLICT: No verified rollback is available for this operation.".into(),
            )
        }
        Effects::Facilities { records } => {
            let earlier = past_rollback(tx, league, season, key)?;
            let mut review = db(tx.savepoint())?;
            (plan.results, plan.done) =
                super::facilities::process(&mut review, league, season, records, &earlier)?;
            db(review.rollback())?;
            for r in records {
                plan.labels.insert(r.entity_id.clone(), r.label());
            }
        }
        Effects::Coaches { records } => {
            let earlier = past_rollback(tx, league, season, key)?;
            for effect in records {
                let candidate = coach_plan(tx, season, effect)?;
                let reported = earlier.get(&effect.entity_id);
                if reported == Some(&true)
                    || (reported.is_some()
                        && candidate.reason.as_deref() == Some("missingRecord")
                        && effect.before.is_none())
                {
                    plan.done += 1;
                } else {
                    plan.results.push(candidate);
                }
                plan.labels
                    .insert(effect.entity_id.clone(), effect.after.full_name.clone());
            }
        }
        Effects::ScheduleJob { job_id } => {
            let (undone, items) =
                super::super::schedule_files::undo_items(tx, league, season, job_id)?;
            if undone {
                plan.done = items.len();
                return Ok(plan);
            }
            let mut review = db(tx.savepoint())?;
            let decision = crate::local_domain::rollback_portable_schedule_journal(
                &review,
                league,
                season,
                job_id,
                revision + 1,
            );
            db(review.rollback())?;
            decision?;
            for (id, label, restore) in items {
                plan.labels.insert(id.clone(), label);
                plan.results.push(UndoRow {
                    id,
                    result: if restore { "restored" } else { "deleted" }.into(),
                    reason: None,
                });
            }
        }
    }
    Ok(plan)
}
pub(crate) fn run(vault: &LocalVault, session: &str, query: Query) -> Result<Value> {
    let league = match &query {
        Query::List { league_id, .. }
        | Query::Read { league_id, .. }
        | Query::PreviewUndo { league_id, .. }
        | Query::ConfirmUndo { league_id, .. } => league_id.clone(),
    };
    vault.with_league(session, &league, |conn, profile| {
        authorized(conn, profile, query)
    })
}
fn authorized(conn: &mut Connection, profile: &str, query: Query) -> Result<Value> {
    let (league, season) = match &query {
        Query::List {
            league_id,
            season_id,
            ..
        }
        | Query::Read {
            league_id,
            season_id,
            ..
        }
        | Query::PreviewUndo {
            league_id,
            season_id,
            ..
        }
        | Query::ConfirmUndo {
            league_id,
            season_id,
            ..
        } => (league_id, season_id),
    };
    let txn = if matches!(query, Query::ConfirmUndo { .. }) {
        TransactionBehavior::Immediate
    } else {
        TransactionBehavior::Deferred
    };
    let mut tx = db(conn.transaction_with_behavior(txn))?;
    let (revision, status) = scope(&tx, profile, league, season)?;
    if let Query::ConfirmUndo { operation_id, .. } = &query {
        if !valid_id(operation_id) {
            return Err(INVALID.into());
        }
        let prior:Option<(String,String,String,String)>=db(tx.query_row("SELECT league_id,profile_id,request,result FROM local_league_changes WHERE operation_id=?",[operation_id],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional())?;
        if let Some((l, p, q, result)) = prior {
            if l != *league
                || p != profile
                || serde_json::from_str::<Value>(&q).map_err(|_| INVALID)?
                    != json!({"type":"undoTerminalOperation","decision":query})
            {
                return Err(
                    "ARCHIVE_CONFLICT: That operation identifier belongs to a different decision."
                        .into(),
                );
            }
            return serde_json::from_str(&result).map_err(|_| INVALID.into());
        }
    }
    let (key, expected) = match &query {
        Query::List { offset, .. } => return page(&tx, league, season, revision, *offset),
        Query::Read { id, .. } => (id, None),
        Query::PreviewUndo {
            id,
            expected_revision,
            ..
        }
        | Query::ConfirmUndo {
            id,
            expected_revision,
            ..
        } => (id, Some(*expected_revision)),
    };
    let record = selected_record(&tx, league, key)?;
    let Content::OperationReceipt {
        season: scope_id,
        receipt: r,
    } = &record.content
    else {
        return Err(INVALID.into());
    };
    if scope_id.as_ref().is_some_and(|s| s != season) {
        return Err("ARCHIVE_SCOPE: The operation is outside this season.".into());
    }
    if expected.is_none() {
        let historical_games:u32=db(tx.query_row("SELECT COUNT(*) FROM local_historical_game_assignments WHERE league_id=? AND season_id=? AND run_id=?",params![league,season,key],|r|r.get(0)))?;
        return Ok(
            json!({"revision":revision,"historicalGameCount":historical_games,"receipt":r,"id":key,"recordedHere":recorded_here(&tx,league,key)?,"seasonId":scope_id,"undo":undo_availability(&tx,league,scope_id.as_deref(),r)?}),
        );
    }
    if status == "completed" || scope_id.as_deref() != Some(season.as_str()) {
        return Err("ARCHIVE_LOCKED: Choose an editable season that owns the import.".into());
    }
    if expected != Some(revision) {
        return Err("STALE: The league changed. Review the job again before rollback.".into());
    }
    if !matches!(
        r.status,
        Terminal::Completed | Terminal::CompletedWithWarnings
    ) {
        return Err("ARCHIVE_CONFLICT: This receipt cannot be rolled back.".into());
    }
    let UndoPlan {
        results,
        labels,
        done,
    } = plan(&mut tx, league, season, r, key, revision)?;
    let token = format!(
        "{:x}",
        Sha256::digest(
            serde_json::to_vec(&(
                "terminal-undo-v1",
                profile,
                league,
                season,
                key,
                revision,
                &results
            ))
            .map_err(|_| INVALID)?
        )
    );
    let blocked = results.iter().filter(|r| r.result == "blocked").count() as u32;
    let actionable = results.len() - blocked as usize;
    let Query::ConfirmUndo {
        operation_id,
        preview_token,
        ..
    } = &query
    else {
        return Ok(
            json!({"revision":revision,"previewToken":token,"results":results,"alreadyUndone":done,"canApply":actionable>0,"labels":labels}),
        );
    };
    if *preview_token != token || actionable == 0 {
        return Err("ARCHIVE_CONFLICT: No current reviewed changes can be undone. Open the latest job history.".into());
    }
    let at: String = db(
        tx.query_row("SELECT strftime('%Y-%m-%dT%H:%M:%fZ','now')", [], |r| {
            r.get(0)
        }),
    )?;
    match &r.effect_set {
        Effects::Facilities { records } => {
            let earlier = past_rollback(&tx, league, season, key)?;
            let mut change = db(tx.savepoint())?;
            let (observed, _) =
                super::facilities::process(&mut change, league, season, records, &earlier)?;
            if observed != results {
                return Err(
                    "ARCHIVE_CONFLICT: The reviewed facility changes no longer match.".into(),
                );
            }
            db(change.commit())?;
        }
        Effects::Coaches { records } => {
            let by_id: std::collections::BTreeMap<_, _> =
                records.iter().map(|e| (e.entity_id.as_str(), e)).collect();
            for result in results.iter().filter(|r| r.result != "blocked") {
                restore_coach(&tx, league, profile, season, by_id[result.id.as_str()], &at)?;
            }
        }
        Effects::ScheduleJob { job_id } => crate::local_domain::rollback_portable_schedule_journal(
            &tx,
            league,
            season,
            job_id,
            revision + 1,
        )?,
        Effects::Unavailable { .. } => return Err(INVALID.into()),
    }
    let rollback = Receipt {
        operation_kind: r.operation_kind,
        source: Origin::Local,
        status: if blocked == 0 {
            Terminal::RolledBack
        } else {
            Terminal::PartiallyRolledBack
        },
        created_at: None,
        completed_at: Some(at),
        actor: Some(profile.into()),
        source_label: r.source_label.clone(),
        total_rows: None,
        processed_rows: None,
        counts: Counts {
            restored: Some(results.iter().filter(|v| v.result == "restored").count() as u32),
            deleted: Some(results.iter().filter(|v| v.result == "deleted").count() as u32),
            blocked: Some(blocked),
            ..Default::default()
        },
        effect_set: Effects::Unavailable {
            reason: Reason::AlreadyRolledBack,
        },
        outcome: Outcome::Rollback {
            job_id: key.clone(),
            results: results.clone(),
        },
    };
    let new_id = Uuid::new_v4().to_string();
    super::write(
        &tx,
        &new_id,
        league,
        Some(season),
        &rollback,
        &str::to_owned,
    )?;
    let result = json!({"revision":revision+1,"id":new_id,"jobId":key,"status":rollback.status,"results":results,"counts":rollback.counts});
    db(tx.execute(
        "UPDATE local_leagues SET revision=? WHERE id=? AND id IN(SELECT league_id FROM temp.session_league_access WHERE profile_id=?)",
        params![revision + 1, league, profile],
    ))?;
    let request = json!({"type":"undoTerminalOperation","decision":query});
    let changes = json!({"seasonId":season,"jobId":key,"entityId":new_id,"results":results});
    db(tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES(?,?,?,?,?,?,?)",params![operation_id,league,profile,revision+1,request.to_string(),result.to_string(),changes.to_string()]))?;
    db(tx.commit())?;
    Ok(result)
}
