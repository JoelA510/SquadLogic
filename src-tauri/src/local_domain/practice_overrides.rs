use super::*;
use chrono::NaiveDate;
use serde::Serialize;
use sha2::{Digest, Sha256};

#[derive(Serialize, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(super) enum Change {
    RecordException {
        id: String,
        practice_id: String,
        first_date: String,
        last_date: Option<String>,
        kind: String,
        slot_id: Option<String>,
        reason: Option<String>,
        cause_kind: Option<String>,
        cause_id: Option<String>,
    },
    WithdrawException {
        id: String,
    },
    RequestLighting {
        id: String,
        slot_id: String,
        first_date: String,
        last_date: String,
    },
    DecideLighting {
        id: String,
        decision: String,
    },
    WithdrawLighting {
        id: String,
    },
}
impl Change {
    pub(super) fn token(
        &self,
        profile: &str,
        league: &str,
        season: &str,
        rev: i64,
    ) -> Result<String> {
        Ok(format!(
            "{:x}",
            Sha256::digest(serde_json::to_vec(&(
                "practiceOverrides",
                profile,
                league,
                season,
                rev,
                self
            ))?)
        ))
    }
}
fn columns(row: &rusqlite::Row<'_>) -> rusqlite::Result<Value> {
    let mut value = json!({});
    for (i, name) in row.as_ref().column_names().enumerate() {
        value[name] = json!(row.get::<_, Option<String>>(i)?);
    }
    Ok(value)
}
pub(super) fn exceptions(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut q=db.prepare("SELECT e.id,e.practice_id practiceId,p.team_id teamId,e.first_date firstDate,e.last_date lastDate,e.kind,e.slot_id slotId,e.reason,e.cause_kind causeKind,e.cause_id causeId,e.created_by createdBy,e.created_at createdAt,e.withdrawn_by withdrawnBy,e.withdrawn_at withdrawnAt FROM local_practice_exceptions e JOIN local_practices p ON p.id=e.practice_id WHERE e.season_id=? ORDER BY e.first_date,e.created_at,e.id")?;
    let rows = q
        .query_map([season], columns)?
        .collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}
pub(super) fn lighting(db: &Connection, league: &str, season: &str) -> Result<Vec<Value>> {
    let membership = availability::predicate("s", "?2");
    let mut q=db.prepare(&format!("SELECT o.id,o.origin_season_id originSeasonId,o.slot_id slotId,o.first_date firstDate,o.last_date lastDate,'portable-lighting' kind,o.status,o.requested_by requestedBy,o.requested_at requestedAt,o.decided_by decidedBy,o.decided_at decidedAt,o.withdrawn_by withdrawnBy,o.withdrawn_at withdrawnAt,s.season_id slotOrigin,s.data slotData FROM local_practice_lighting o JOIN local_practice_slots s ON s.id=o.slot_id WHERE o.league_id=?1 AND (o.origin_season_id=?2 OR {membership}) ORDER BY o.first_date,o.id"))?;
    let rows = q
        .query_map(params![league, season], columns)?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut visible = Vec::new();
    for mut r in rows {
        let source = r["slotOrigin"].as_str().unwrap();
        if r["originSeasonId"] != season
            && availability::projection_reason(
                db,
                source,
                season,
                &serde_json::from_str(r["slotData"].as_str().unwrap())?,
            )?
            .is_some()
        {
            continue;
        }
        r.as_object_mut().unwrap().remove("slotOrigin");
        r.as_object_mut().unwrap().remove("slotData");
        visible.push(r);
    }
    Ok(visible)
}
fn day(text: &str) -> Result<NaiveDate> {
    NaiveDate::parse_from_str(text, "%Y-%m-%d")
        .map_err(|_| invalid("Choose a valid practice date."))
}

/// Split one original series into its actual booked slot/date spans. A TIME TBD window
/// releases the original booking; an open historical window has no timed replacement.
pub(super) fn spans(
    practice: &str,
    source_slot: &str,
    first: &str,
    last: &str,
    all: &[Value],
) -> Result<Vec<(String, String, String)>> {
    let mut cursor = day(first)?;
    let end = day(last)?;
    let mut out = Vec::new();
    for ex in all
        .iter()
        .filter(|r| r["practiceId"] == practice && r["withdrawnAt"].is_null())
    {
        let start = day(ex["firstDate"].as_str().unwrap())?;
        let last = ex["lastDate"].as_str().map(day).transpose()?;
        if start > end || last.is_some_and(|v| v < cursor) {
            continue;
        }
        if cursor < start {
            out.push((
                source_slot.to_owned(),
                cursor.to_string(),
                start.pred_opt().unwrap().to_string(),
            ));
        }
        if let Some(until) = last {
            let until = until.min(end);
            if ex["kind"] == "relocated" {
                let dest = id(ex["slotId"].as_str().unwrap_or(""))?;
                out.push((
                    dest.to_owned(),
                    start.max(cursor).to_string(),
                    until.to_string(),
                ));
            }
            if until == end {
                return Ok(out);
            }
            cursor = until.succ_opt().unwrap();
        } else {
            return Ok(out);
        }
    }
    if cursor <= end {
        out.push((source_slot.to_owned(), cursor.to_string(), end.to_string()));
    }
    Ok(out)
}
fn scope_slot(db: &Connection, league: &str, season: &str, slot: &str) -> Result<Value> {
    let q=format!("SELECT s.season_id,s.data FROM local_practice_slots s WHERE s.league_id=?1 AND s.id=?3 AND {}",availability::predicate("s","?2"));
    let (origin, text): (String, String) = db
        .query_row(&q, params![league, season, id(slot)?], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .optional()?
        .ok_or_else(|| invalid("The selected practice slot is outside this league season."))?;
    let record = serde_json::from_str(&text)?;
    if availability::projection_reason(db, &origin, season, &record)?.is_some() {
        return Err(invalid(
            "This shared practice slot is unavailable in this season.",
        ));
    }
    Ok(record)
}
fn key<'a>(rows: &'a [Value], id: &str) -> Result<&'a Value> {
    rows.iter().find(|r| r["id"] == id).ok_or_else(|| {
        Error("NOT_FOUND: This practice change is outside the selected season.".into())
    })
}
fn exception_cause(
    db: &Connection,
    league: &str,
    season: &str,
    kind: Option<&str>,
    record: Option<&str>,
    reason: Option<&str>,
) -> Result<()> {
    match (kind,record) {
        (None,None)=>Ok(()),
        (Some("daylight"),None) if matches!(reason,Some("past-sunset"|"sunset-unknown"))=>Ok(()),
        (Some("blackout"),Some(k))=>{
            let query=format!("SELECT EXISTS(SELECT 1 FROM local_blackouts b WHERE b.league_id=?1 AND b.id=?3 AND {})",availability::predicate("b","?2"));
            if db.query_row(&query,params![league,season,id(k)?],|r|r.get::<_,bool>(0))?{Ok(())}else{Err(invalid("The closure causing this change is outside this season."))}
        }
        (Some("retirement"),Some(k))=>{
            if db.query_row("SELECT EXISTS(SELECT 1 FROM local_locations WHERE id=?1 AND league_id=?2 UNION ALL SELECT 1 FROM local_fields WHERE id=?1 AND league_id=?2 UNION ALL SELECT 1 FROM local_field_subunits u JOIN local_fields f ON f.id=u.field_id WHERE u.id=?1 AND f.league_id=?2)",params![id(k)?,league],|r|r.get::<_,bool>(0))?{Ok(())}else{Err(invalid("The retired ground is outside this league."))}
        }
        _=>Err(invalid("Choose a recognized cause and its matching facility record."))
    }
}
/// An imported live window must meet the same calendar and slot rules used by a new change.
pub(super) fn exception_window(
    db: &Connection,
    league: &str,
    season: &str,
    practice_id: &str,
    first_date: &str,
    last_date: Option<&str>,
    kind: &str,
    slot_id: Option<&str>,
    reason: Option<&str>,
) -> Result<()> {
    facilities::date_range(Some(first_date), last_date)?;
    let base:(String,String,String)=db.query_row("SELECT p.first_date,p.last_date,s.data FROM local_practices p JOIN local_practice_slots s ON s.id=p.slot_id WHERE p.id=? AND p.season_id=?",params![id(practice_id)?,season],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?))).optional()?.ok_or_else(||invalid("Choose a saved practice from the current season."))?;
    let settings = seasons::settings(db, season)?
        .ok_or_else(|| invalid("Save the season dates before changing a practice."))?;
    if !settings.contains_range(first_date, last_date.unwrap_or(first_date))
        || first_date < base.0.as_str()
    {
        return Err(invalid(
            "Choose a practice window from the start of the series through the end of its season.",
        ));
    }
    let original: Value = serde_json::from_str(&base.2)?;
    let end = last_date.unwrap_or(&settings.end_date);
    if !scheduling::practice_has_occurrence(
        first_date,
        end,
        original["day_of_week"].as_str().unwrap_or(""),
    )? {
        return Err(invalid(
            "This window contains no occurrence of the original practice weekday.",
        ));
    }
    if kind == "relocated" {
        if reason.is_some() || last_date.is_none() || end > base.1.as_str() {
            return Err(invalid(
                "Relocate practices within the original series, with a bounded window.",
            ));
        }
        let destination = scope_slot(db, league, season, slot_id.unwrap_or(""))?;
        if !scheduling::practice_has_occurrence(
            first_date,
            end,
            destination["day_of_week"].as_str().unwrap_or(""),
        )? {
            return Err(invalid(
                "Include the new slot's weekday in the relocation window.",
            ));
        }
    } else if kind != "time_tbd"
        || slot_id.is_some()
        || !matches!(
            reason,
            Some(
                "no-legal-slot-at-venue"
                    | "contended"
                    | "change-budget"
                    | "objective-preferred-tbd"
                    | "coach-preference"
                    | "declined"
                    | "past-sunset"
                    | "sunset-unknown"
            )
        )
    {
        return Err(invalid(
            "Choose a relocation slot or a named reason for a TIME TBD occurrence.",
        ));
    }
    Ok(())
}
pub(super) fn lighting_window(
    db: &Connection,
    league: &str,
    season: &str,
    slot_id: &str,
    first_date: &str,
    last_date: &str,
) -> Result<()> {
    let slot = scope_slot(db, league, season, slot_id)?;
    facilities::date_range(Some(first_date), Some(last_date))?;
    if !seasons::settings(db, season)?.is_some_and(|s| s.contains_range(first_date, last_date))
        || !scheduling::practice_has_occurrence(
            first_date,
            last_date,
            slot["day_of_week"].as_str().unwrap_or(""),
        )?
    {
        return Err(invalid(
            "Choose a lighting window covering a practice slot date in the selected season.",
        ));
    }
    if slot["valid_from"].as_str().is_some_and(|d| last_date < d)
        || slot["valid_until"].as_str().is_some_and(|d| first_date > d)
    {
        return Err(invalid("The lighting window is outside the slot's dates."));
    }
    Ok(())
}
pub(super) fn apply(
    db: &Connection,
    profile: &str,
    league: &str,
    season: &str,
    change: &Change,
    revision: i64,
) -> Result<(Value, Value)> {
    let (key_id, is_lighting) = match change {
        Change::WithdrawException { id } | Change::RecordException { id, .. } => (id, false),
        Change::RequestLighting { id, .. }
        | Change::DecideLighting { id, .. }
        | Change::WithdrawLighting { id } => (id, true),
    };
    id(key_id)?;
    let read = || {
        if is_lighting {
            lighting(db, league, season)
        } else {
            exceptions(db, season)
        }
    };
    let rows = read()?;
    let before = rows.iter().find(|r| r["id"] == *key_id);
    let mut recheck = None;
    let action = match change {
        Change::RecordException {
            id: key,
            practice_id,
            first_date,
            last_date,
            kind,
            slot_id,
            reason,
            cause_kind,
            cause_id,
        } => {
            exception_window(
                db,
                league,
                season,
                practice_id,
                first_date,
                last_date.as_deref(),
                kind,
                slot_id.as_deref(),
                reason.as_deref(),
            )?;
            exception_cause(
                db,
                league,
                season,
                cause_kind.as_deref(),
                cause_id.as_deref(),
                reason.as_deref(),
            )?;
            if db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_exceptions WHERE practice_id=? AND withdrawn_at IS NULL AND (last_date IS NULL OR last_date>=?) AND (?3 IS NULL OR first_date<=?3))",params![practice_id,first_date,last_date],|r|r.get::<_,bool>(0))?{
                return Err(Error("CONFLICT: This practice already has a dated change in the selected window. Review it before adding another.".into()));
            }
            db.execute("INSERT INTO local_practice_exceptions(id,season_id,practice_id,first_date,last_date,kind,slot_id,reason,cause_kind,cause_id,created_by) VALUES(?,?,?,?,?,?,?,?,?,?,?)",params![key,season,practice_id,first_date,last_date,kind,slot_id,reason,cause_kind,cause_id,profile])?;
            if kind == "relocated" {
                recheck = Some(practice_id.clone());
            }
            "practice.exception_created"
        }
        Change::WithdrawException { id: key_id } => {
            let old = key(&rows, key_id)?;
            if !old["withdrawnAt"].is_null() {
                return Err(invalid("This dated practice change was already withdrawn."));
            }
            let practice = old["practiceId"].as_str().unwrap();
            let locked: bool = db.query_row(
                "SELECT locked FROM local_practices WHERE id=? AND season_id=?",
                params![practice, season],
                |r| r.get(0),
            )?;
            if locked {
                return Err(Error(
                    "LOCKED: Unlock this practice before withdrawing its dated change.".into(),
                ));
            }
            db.execute("UPDATE local_practice_exceptions SET withdrawn_by=?,withdrawn_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=?",params![profile,key_id,season])?;
            recheck = Some(practice.to_owned());
            "practice.exception_withdrawn"
        }
        Change::RequestLighting {
            id: key_id,
            slot_id,
            first_date,
            last_date,
        } => {
            lighting_window(db, league, season, slot_id, first_date, last_date)?;
            db.execute("INSERT INTO local_practice_lighting(id,league_id,origin_season_id,slot_id,first_date,last_date,status,requested_by) VALUES(?,?,?,?,?,?,'requested',?)",params![key_id,league,season,slot_id,first_date,last_date,profile])?;
            "practice.lighting_requested"
        }
        Change::DecideLighting {
            id: key_id,
            decision,
        } => {
            let old = key(&rows, key_id)?;
            if old["status"] != "requested" {
                return Err(invalid("Only a pending lighting request can be decided."));
            }
            if old["requestedBy"] == profile {
                return Err(Error("CONFLICT: A different authorized administrator must decide this lighting request.".into()));
            }
            let target = match decision.as_str() {
                "approve" => "approved",
                "reject" => "rejected",
                _ => {
                    return Err(invalid(
                        "Choose approve or reject for this lighting request.",
                    ))
                }
            };
            if target=="approved" && db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_lighting WHERE slot_id=? AND status='approved' AND first_date<=? AND last_date>=?)",params![old["slotId"].as_str(),old["lastDate"].as_str(),old["firstDate"].as_str()],|r|r.get::<_,bool>(0))? {return Err(Error("CONFLICT: A lighting approval already covers part of this slot's requested window.".into()));}
            db.execute("UPDATE local_practice_lighting SET status=?,decided_by=?,decided_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND league_id=?",params![target,profile,key_id,league])?;
            if target == "approved" {
                "practice.lighting_approved"
            } else {
                "practice.lighting_rejected"
            }
        }
        Change::WithdrawLighting { id: key_id } => {
            let old = key(&rows, key_id)?;
            if !matches!(old["status"].as_str(), Some("requested" | "approved")) {
                return Err(invalid(
                    "Only a requested or approved lighting window can be withdrawn.",
                ));
            }
            db.execute("UPDATE local_practice_lighting SET status='withdrawn',withdrawn_by=?,withdrawn_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND league_id=?",params![profile,key_id,league])?;
            "practice.lighting_withdrawn"
        }
    };
    if let Some(practice) = recheck {
        scheduling::check_exception_bookings(db, league, season, &practice)?;
    }
    let after = read()?;
    let record = key(&after, key_id)?;
    Ok((
        json!({"revision":revision,"id":key_id,"before":before,"after":record}),
        json!({"seasonId":season,"action":action,"entityId":key_id,"before":before,"after":record}),
    ))
}
