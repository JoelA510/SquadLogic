use super::*;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

#[derive(Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Kind {
    PracticeSlot,
    GameSlot,
    Blackout,
}
impl Kind {
    fn table(self) -> &'static str {
        match self {
            Self::PracticeSlot => "local_practice_slots",
            Self::GameSlot => "local_game_slots",
            Self::Blackout => "local_blackouts",
        }
    }
    fn column(self) -> &'static str {
        match self {
            Self::PracticeSlot => "practice_slot_id",
            Self::GameSlot => "game_slot_id",
            Self::Blackout => "blackout_id",
        }
    }
    fn booking_table(self) -> Option<&'static str> {
        match self {
            Self::PracticeSlot => Some("local_practices"),
            Self::GameSlot => Some("local_games"),
            Self::Blackout => None,
        }
    }
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Change {
    kind: Kind,
    record_id: String,
    mode: String,
    season_ids: Vec<String>,
    record: Option<facilities::Record>,
}

pub(super) fn shared(db: &Connection, key: &str) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_availability_scope WHERE resource_id=?)",
        [key],
        |r| r.get(0),
    )?)
}

pub(super) fn predicate(table: &str, season: &str) -> String {
    format!("({table}.season_id={season} OR EXISTS(SELECT 1 FROM local_availability_scope a WHERE a.league_id={table}.league_id AND a.resource_id={table}.id AND (a.mode='organization' OR EXISTS(SELECT 1 FROM local_availability_seasons m WHERE m.resource_id=a.resource_id AND m.season_id={season}))))")
}

fn membership(db: &Connection, league: &str, key: &str, origin: &str) -> Result<Value> {
    let mode: Option<String> = db
        .query_row(
            "SELECT mode FROM local_availability_scope WHERE league_id=? AND resource_id=?",
            params![league, key],
            |r| r.get(0),
        )
        .optional()?;
    let mode = mode.as_deref().unwrap_or("selected");
    let mut stmt=db.prepare("SELECT s.id,s.name,s.status FROM local_seasons s WHERE s.league_id=?1 AND (?4='organization' OR s.id=?3 OR EXISTS(SELECT 1 FROM local_availability_seasons m WHERE m.season_id=s.id AND m.resource_id=?2)) ORDER BY s.name COLLATE NOCASE,s.id")?;
    let seasons=stmt.query_map(params![league,key,origin,mode],|r|Ok(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?,"status":r.get::<_,String>(2)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(json!({"mode":mode,"seasons":seasons}))
}

fn in_membership(membership: &Value, season: &str) -> bool {
    membership["seasons"]
        .as_array()
        .is_some_and(|list| list.iter().any(|s| s["id"] == season))
}

pub(super) fn projection_reason(
    db: &Connection,
    origin: &str,
    target: &str,
    record: &Value,
) -> Result<Option<&'static str>> {
    if origin == target {
        return Ok(None);
    }
    if record.get("division_id").and_then(Value::as_str).is_some() {
        return Ok(Some("reserved-division"));
    }
    let a = seasons::settings(db, origin)?;
    let b = seasons::settings(db, target)?;
    let (Some(a), Some(b)) = (a, b) else {
        return Ok(Some("missing-season-settings"));
    };
    let civil = record["kind"] != "blackout" || record["allDay"] != true;
    if civil && a.time_zone != b.time_zone {
        return Ok(Some("different-time-zone"));
    }
    let (first, last) = match record["kind"].as_str() {
        Some("gameSlot") => (record["slot_date"].as_str(), record["slot_date"].as_str()),
        Some("practiceSlot") => (
            record["valid_from"].as_str(),
            record["valid_until"].as_str(),
        ),
        Some("blackout") => (
            record["blackoutFrom"].as_str(),
            record["blackoutUntil"].as_str(),
        ),
        _ => return Err(invalid("Unknown shared facility record.")),
    };
    if first.is_some_and(|d| d > b.end_date.as_str())
        || last.is_some_and(|d| d < b.start_date.as_str())
    {
        return Ok(Some("outside-season-dates"));
    }
    Ok(None)
}

pub(super) fn info(
    db: &Connection,
    league: &str,
    season: &str,
) -> Result<(Vec<Value>, Vec<Value>)> {
    let mut metadata = Vec::new();
    let mut unavailable = Vec::new();
    for kind in [Kind::PracticeSlot, Kind::GameSlot, Kind::Blackout] {
        let table = kind.table();
        let mut stmt=db.prepare(&format!("SELECT t.id,t.season_id,t.data FROM {table} t JOIN local_availability_scope a ON a.resource_id=t.id AND a.league_id=t.league_id WHERE t.league_id=?1 AND {} ORDER BY t.id",predicate("t","?2")))?;
        let mut cursor = stmt.query(params![league, season])?;
        while let Some(r) = cursor.next()? {
            let key: String = r.get(0)?;
            let origin: String = r.get(1)?;
            let data: Value = serde_json::from_str(&r.get::<_, String>(2)?)?;
            let membership = membership(db, league, &key, &origin)?;
            metadata.push(json!({"id":key,"kind":kind,"originSeasonId":origin,"mode":membership["mode"],"seasons":membership["seasons"]}));
            if let Some(reason) = projection_reason(db, &origin, season, &data)? {
                unavailable
                    .push(json!({"id":key,"kind":kind,"originSeasonId":origin,"reason":reason}));
            }
        }
    }
    Ok((metadata, unavailable))
}

// Called inside either a rollback-only preview or the guarded write transaction.
pub(super) fn apply(
    db: &Connection,
    profile: &str,
    league: &str,
    season: &str,
    revision: i64,
    change: &Change,
    token: Option<&str>,
) -> Result<(Value, Value)> {
    seasons::write_scope(db, profile, league, revision, Some(season))?;
    apply_scoped(db, profile, league, season, revision, change, token, false)
}

// Archive callers have already checked the profile, owner, revision and selected changes.
// A fresh independent copy restores historical completed seasons, too.
pub(crate) fn restore_portable_sharing(
    db: &Connection,
    profile: &str,
    league: &str,
    origin: &str,
    value: Value,
    new_copy: bool,
) -> std::result::Result<(), String> {
    let change: Change = serde_json::from_value(value)
        .map_err(|_| "ARCHIVE_INVALID: Invalid portable availability scope.")?;
    apply_scoped(db, profile, league, origin, 0, &change, None, new_copy)
        .map(|_| ())
        .map_err(|e| e.0)
}
fn apply_scoped(
    db: &Connection,
    profile: &str,
    league: &str,
    season: &str,
    revision: i64,
    change: &Change,
    token: Option<&str>,
    new_copy: bool,
) -> Result<(Value, Value)> {
    let key = id(&change.record_id)?;
    let table = change.kind.table();
    let (origin, previous): (String, String) = db
        .query_row(
            &format!("SELECT season_id,data FROM {table} WHERE id=? AND league_id=?"),
            params![key, league],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?
        .ok_or_else(|| {
            Error("NOT_FOUND: The availability record is outside this league.".into())
        })?;
    let before = membership(db, league, key, &origin)?;
    if !in_membership(&before, season) {
        return Err(invalid(
            "Select a season that already uses this availability.",
        ));
    }
    let mut ids = std::collections::BTreeSet::new();
    for s in &change.season_ids {
        if !ids.insert(id(s)?)
            || !db.query_row(
                "SELECT EXISTS(SELECT 1 FROM local_seasons WHERE id=? AND league_id=?)",
                params![s, league],
                |r| r.get::<_, bool>(0),
            )?
        {
            return Err(invalid(
                "Each selected season must belong to this league and appear once.",
            ));
        }
    }
    match change.mode.as_str(){"organization" if ids.is_empty()=>(),"selected" if ids.contains(origin.as_str())=>(),_=>return Err(invalid("Choose every season, or individual seasons including the availability's original season."))}
    let previous: Value = serde_json::from_str(&previous)?;
    let mut updated = previous.clone();
    if let Some(record) = &change.record {
        if facilities::table_and_id(record) != (table, Some(key)) {
            return Err(invalid(
                "The changed record must identify the same saved slot or closure.",
            ));
        }
        let copy: facilities::Record = serde_json::from_value(serde_json::to_value(record)?)?;
        let (_, details) = facilities::save_reviewed(db, league, &origin, copy, revision + 1)?;
        updated = details["after"].clone();
    }
    // Keep the original season implicit. A season-only record has no scope row, as before v9.
    db.execute(
        "DELETE FROM local_availability_seasons WHERE resource_id=? AND league_id=?",
        params![key, league],
    )?;
    if change.mode == "organization" || ids.len() > 1 {
        let column = change.kind.column();
        db.execute(&format!("INSERT INTO local_availability_scope(league_id,resource_id,mode,{column}) VALUES(?1,?2,?3,?2) ON CONFLICT(resource_id) DO UPDATE SET mode=excluded.mode"),params![league,key,change.mode])?;
        for s in ids.iter().filter(|s| **s != origin) {
            db.execute("INSERT INTO local_availability_seasons(league_id,resource_id,season_id) VALUES(?,?,?)",params![league,key,s])?;
        }
    } else {
        db.execute(
            "DELETE FROM local_availability_scope WHERE league_id=? AND resource_id=?",
            params![league, key],
        )?;
    }
    let after = membership(db, league, key, &origin)?;
    let mut impact = Vec::new();
    let mut stmt=db.prepare("SELECT id,name,status FROM local_seasons WHERE league_id=? ORDER BY name COLLATE NOCASE,id")?;
    let mut cursor = stmt.query([league])?;
    while let Some(row) = cursor.next()? {
        let s: String = row.get(0)?;
        let old = in_membership(&before, &s);
        let new = in_membership(&after, &s);
        if !new && !old {
            continue;
        }
        let previous_reason = projection_reason(db, &origin, &s, &previous)?;
        let reason = projection_reason(db, &origin, &s, &updated)?;
        let status: String = row.get(2)?;
        let affects_content =
            old && new && updated != previous && (previous_reason.is_none() || reason.is_none());
        if !new_copy
            && status == "completed"
            && (affects_content
                || old != new && (old && previous_reason.is_none() || new && reason.is_none()))
        {
            return Err(Error(
                "LOCKED: This change would alter availability in a completed season.".into(),
            ));
        }
        if old && (!new || reason.is_some()) {
            if matches!(change.kind,Kind::PracticeSlot) && db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_exceptions WHERE slot_id=?1 AND season_id=?2 AND withdrawn_at IS NULL UNION ALL SELECT 1 FROM local_practice_lighting WHERE slot_id=?1 AND origin_season_id=?2 AND status IN ('requested','approved'))",params![key,s],|r|r.get::<_,bool>(0))?{
                return Err(Error("CONFLICT: A dated practice change or lighting arrangement uses this slot in the selected season.".into()));
            }
            if let Some(booking) = change.kind.booking_table() {
                if db.query_row(
                    &format!(
                        "SELECT EXISTS(SELECT 1 FROM {booking} WHERE slot_id=? AND season_id=?)"
                    ),
                    params![key, s],
                    |r| r.get::<_, bool>(0),
                )? {
                    return Err(Error("CONFLICT: Move the saved fixture before removing availability from its season.".into()));
                }
            }
        }
        impact.push(json!({"id":s,"name":row.get::<_,String>(1)?,"status":status,"wasShared":old,"willBeShared":new,"unavailableReason":if new {reason} else {None}}));
    }
    let mut details = json!({"id":key,"kind":change.kind,"seasonId":season,"originSeasonId":origin,"revision":revision,"before":before,"after":after,"previousRecord":previous,"record":updated,"affectedSeasons":impact});
    let digest = format!(
        "{:x}",
        Sha256::digest(serde_json::to_vec(&(
            "availability-v1",
            profile,
            league,
            revision,
            &details
        ))?)
    );
    if token.is_some_and(|t| t != digest) {
        return Err(Error(
            "STALE: Review the affected seasons and availability again before confirming.".into(),
        ));
    }
    details["previewToken"] = json!(digest);
    if token.is_some() {
        Ok((
            json!({"id":key,"revision":revision+1}),
            json!({"action":"facility.sharing_changed","seasonId":season,"before":before,"after":after,"previousRecord":previous,"record":updated,"affectedSeasons":impact}),
        ))
    } else {
        Ok((details, Value::Null))
    }
}
/// Includes bookings brought in by schedule files whose historical placement is retained.
pub(crate) fn validate_portable_shared_bookings(
    db: &Connection,
    league: &str,
) -> std::result::Result<(), String> {
    let check = || -> Result<()> {
        for (bookings, slots) in [
            ("local_games", "local_game_slots"),
            ("local_practices", "local_practice_slots"),
        ] {
            let applicable = predicate("s", "b.season_id");
            let sql=format!("SELECT DISTINCT s.season_id,b.season_id,s.data,{applicable} FROM {bookings} b JOIN {slots} s ON s.id=b.slot_id WHERE s.league_id=?1 AND s.season_id<>b.season_id");
            let mut stmt = db.prepare(&sql)?;
            let mut rows = stmt.query([league])?;
            while let Some(row) = rows.next()? {
                let origin: String = row.get(0)?;
                let target: String = row.get(1)?;
                let data: Value = serde_json::from_str(&row.get::<_, String>(2)?)?;
                if !row.get::<_, bool>(3)?
                    || projection_reason(db, &origin, &target, &data)?.is_some()
                {
                    return Err(Error("CONFLICT: A saved fixture uses availability that is unavailable in its season.".into()));
                }
            }
        }
        Ok(())
    };
    check().map_err(|e| e.0)
}
pub(super) fn external_load(
    facility: &Value,
    slot: &str,
    first: &str,
    last: &str,
    weekday: Option<&str>,
) -> Result<usize> {
    Ok(booking_load(facility, slot, first, last, weekday, &[])?.1)
}

// Return peak local usage and peak combined usage on dates with an outside reservation.
pub(super) fn booking_load(
    facility: &Value,
    slot: &str,
    first: &str,
    last: &str,
    weekday: Option<&str>,
    local: &[(String, String)],
) -> Result<(usize, usize)> {
    let mut marks = std::collections::BTreeMap::<i32, (i64, i64)>::new();
    let mut record = |from: &str, until: &str, own: i64, outside: i64| -> Result<()> {
        let from = first.max(from);
        let until = last.min(until);
        if until < from {
            return Ok(());
        }
        use chrono::Datelike;
        let ordinal = |s: &str| {
            chrono::NaiveDate::parse_from_str(s, "%Y-%m-%d")
                .map(|d| d.num_days_from_ce())
                .map_err(|_| invalid("A shared booking has an unreadable date."))
        };
        let span = match weekday {
            Some(day) => scheduling::practice_span(from, until, day)?,
            None => Some((ordinal(from)?, ordinal(until)?)),
        };
        if let Some((lo, hi)) = span {
            let start = marks.entry(lo).or_default();
            start.0 += own;
            start.1 += outside;
            let end = marks.entry(hi + 1).or_default();
            end.0 -= own;
            end.1 -= outside;
        }
        Ok(())
    };
    for b in facility["otherSeasonBookings"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|b| b["slotId"] == slot)
    {
        record(
            b["firstDate"]
                .as_str()
                .ok_or_else(|| invalid("A shared booking has an unreadable start date."))?,
            b["lastDate"]
                .as_str()
                .ok_or_else(|| invalid("A shared booking has an unreadable end date."))?,
            0,
            b["units"].as_i64().unwrap_or(1),
        )?;
    }
    for (from, to) in local {
        record(from, to, 1, 0)?;
    }
    let (mut own, mut outside, mut own_peak, mut combined_peak) = (0, 0, 0, 0);
    for (a, b) in marks.into_values() {
        own += a;
        outside += b;
        own_peak = own_peak.max(own);
        if outside > 0 {
            combined_peak = combined_peak.max(own + outside);
        }
    }
    Ok((own_peak as usize, combined_peak as usize))
}
