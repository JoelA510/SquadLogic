//! Shared grounds and season-scoped availability. Civil dates are league-local.
use super::*;
use serde::Serialize;
#[cfg(test)]
#[path = "facilities_tests.rs"]
mod tests;

// An existing form may omit newer fields. Explicit null still clears the saved value.
fn optional_text<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<Option<String>>, D::Error> {
    Option::<String>::deserialize(d).map(Some)
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Equipment {
    Game,
    PracticeOnly,
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
pub(super) enum Record {
    Location {
        id: Option<String>,
        name: String,
        lighting_available: Option<bool>,
        latitude: Option<f64>,
        longitude: Option<f64>,
        #[serde(
            default,
            skip_serializing_if = "Option::is_none",
            deserialize_with = "optional_text"
        )]
        address: Option<Option<String>>,
        #[serde(
            default,
            skip_serializing_if = "Option::is_none",
            deserialize_with = "optional_text"
        )]
        effective_to: Option<Option<String>>,
    },
    Field {
        id: Option<String>,
        location_id: String,
        name: String,
        surface_type: Option<String>,
        size: Option<String>,
        supports_halves: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        equipment: Option<Equipment>,
        priority_rating: i32,
        active: bool,
        #[serde(
            default,
            skip_serializing_if = "Option::is_none",
            deserialize_with = "optional_text"
        )]
        max_age: Option<Option<String>>,
        #[serde(
            default,
            skip_serializing_if = "Option::is_none",
            deserialize_with = "optional_text"
        )]
        effective_to: Option<Option<String>>,
    },
    PracticeSlot {
        id: Option<String>,
        field_id: String,
        division_id: Option<String>,
        field_subunit_id: Option<String>,
        day_of_week: String,
        start_time: String,
        end_time: String,
        capacity: u16,
        valid_from: Option<String>,
        valid_until: Option<String>,
        #[serde(
            default,
            skip_serializing_if = "Option::is_none",
            deserialize_with = "optional_text"
        )]
        label: Option<Option<String>>,
    },
    GameSlot {
        id: Option<String>,
        field_id: String,
        division_id: Option<String>,
        field_subunit_id: Option<String>,
        slot_date: String,
        start_time: String,
        end_time: String,
        week_index: Option<u16>,
        capacity: u16,
    },
    #[serde(rename_all = "camelCase")]
    Blackout {
        id: Option<String>,
        scope: String,
        scope_id: String,
        blackout_from: String,
        blackout_until: String,
        all_day: bool,
        start_minutes: Option<u16>,
        end_minutes: Option<u16>,
        reason: String,
        note: Option<String>,
    },
}

fn date(value: &str) -> Result<()> {
    let bytes = value.as_bytes();
    if bytes.len() == 10
        && bytes[4] == b'-'
        && bytes[7] == b'-'
        && bytes
            .iter()
            .enumerate()
            .all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit())
    {
        let year: u32 = value[0..4].parse().unwrap();
        let month: usize = value[5..7].parse().unwrap();
        let day: u32 = value[8..10].parse().unwrap();
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        if (1..=12).contains(&month)
            && day > 0
            && day
                <= [
                    31,
                    if leap { 29 } else { 28 },
                    31,
                    30,
                    31,
                    30,
                    31,
                    31,
                    30,
                    31,
                    30,
                    31,
                ][month - 1]
            && year > 0
        {
            return Ok(());
        }
    }
    Err(invalid("Choose a real calendar date in YYYY-MM-DD format."))
}

pub(super) fn date_range(first: Option<&str>, last: Option<&str>) -> Result<()> {
    for day in [first, last].into_iter().flatten() {
        date(day)?;
    }
    if let (Some(a), Some(b)) = (first, last) {
        if a > b {
            return Err(invalid("The end date must be on or after the start date."));
        }
    }
    Ok(())
}

pub(super) fn minutes(time: &str) -> Result<u16> {
    let bytes = time.as_bytes();
    if bytes.len() == 5
        && bytes[2] == b':'
        && [0, 1, 3, 4].iter().all(|&i| bytes[i].is_ascii_digit())
    {
        let hour: u16 = time[..2].parse().unwrap();
        let minute: u16 = time[3..].parse().unwrap();
        if hour < 24 && minute < 60 {
            return Ok(hour * 60 + minute);
        }
    }
    Err(invalid("Enter local times in 24-hour HH:MM format."))
}

pub(super) fn table_and_id(record: &Record) -> (&'static str, Option<&str>) {
    match record {
        Record::Location { id, .. } => ("local_locations", id.as_deref()),
        Record::Field { id, .. } => ("local_fields", id.as_deref()),
        Record::PracticeSlot { id, .. } => ("local_practice_slots", id.as_deref()),
        Record::GameSlot { id, .. } => ("local_game_slots", id.as_deref()),
        Record::Blackout { id, .. } => ("local_blackouts", id.as_deref()),
    }
}

fn registry(table: &str) -> bool {
    matches!(table, "local_fields" | "local_locations")
}

fn scoped_record(
    db: &Connection,
    table: &str,
    league: &str,
    season: &str,
    which: &str,
) -> Result<Value> {
    let query = if registry(table) {
        format!("SELECT data FROM {table} WHERE id=?1 AND league_id=?2 AND ?3 IS NOT NULL")
    } else {
        format!("SELECT data FROM {table} WHERE id=?1 AND league_id=?2 AND season_id=?3")
    };
    let data: Option<String> = db
        .query_row(&query, params![id(which)?, league, season], |r| r.get(0))
        .optional()?;
    serde_json::from_str(&data.ok_or_else(|| {
        Error(
            "NOT_FOUND: This facility record does not belong to the selected league or season."
                .into(),
        )
    })?)
    .map_err(Into::into)
}

fn rows(db: &Connection, table: &str, league: &str, season: &str) -> Result<Vec<Value>> {
    let query = if registry(table) {
        format!("SELECT data FROM {table} WHERE league_id=?1 AND ?2 IS NOT NULL ORDER BY name,id")
    } else {
        format!(
            "SELECT data FROM {table} WHERE league_id=?1 AND {} ORDER BY id",
            availability::predicate(table, "?2")
        )
    };
    let mut stmt = db.prepare(&query)?;
    let mut cursor = stmt.query(params![league, season])?;
    let mut result = Vec::new();
    while let Some(r) = cursor.next()? {
        result.push(serde_json::from_str(&r.get::<_, String>(0)?)?);
    }
    Ok(result)
}

pub(super) fn read(db: &Connection, league: &str, season: &str, revision: i64) -> Result<Value> {
    let mut stmt=db.prepare("SELECT u.id,u.field_id,u.label,u.effective_to FROM local_field_subunits u JOIN local_fields f ON f.id=u.field_id WHERE f.league_id=? AND u.active=1 ORDER BY f.name,u.label,u.id")?;
    let units=stmt.query_map([league],|r|Ok(json!({"id":r.get::<_,String>(0)?,"field_id":r.get::<_,String>(1)?,"label":r.get::<_,String>(2)?,"effective_to":r.get::<_,Option<String>>(3)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let settings = seasons::settings(db, season)?;
    let (shared, unavailable) = availability::info(db, league, season)?;
    let hidden: std::collections::HashSet<&str> = unavailable
        .iter()
        .filter_map(|u| u["id"].as_str())
        .collect();
    let visible = |table: &str| -> Result<Vec<Value>> {
        Ok(rows(db, table, league, season)?
            .into_iter()
            .filter(|r| !r["id"].as_str().is_some_and(|k| hidden.contains(k)))
            .collect())
    };
    let mut games = visible("local_game_slots")?;
    for game in &mut games {
        let Record::GameSlot {
            slot_date,
            start_time,
            end_time,
            ..
        } = serde_json::from_value(game.clone())?
        else {
            return Err(invalid("The saved game availability is unreadable."));
        };
        let endpoints = settings
            .as_ref()
            .map(|s| s.game_instants(&slot_date, &start_time, &end_time))
            .transpose()?;
        let (start, end) = endpoints.unzip();
        game["start"] = json!(start);
        game["end"] = json!(end);
    }
    let mut result = json!({"leagueId":league,"seasonId":season,"revision":revision,"locations":rows(db,"local_locations",league,season)?,"fields":rows(db,"local_fields",league,season)?,"fieldSubunits":units,"sharedAvailability":shared,"unavailableShared":unavailable,"practiceSlots":visible("local_practice_slots")?,"gameSlots":games,"closures":visible("local_blackouts")?});
    result["fieldAgeLimits"] = json!(facility_limits::read_age_limits(
        db,
        season,
        &result["fields"]
    )?);
    result["otherSeasonBookings"] = json!(super::availability_bookings::read(
        db,
        league,
        season,
        settings.as_ref(),
        &result
    )?);
    Ok(result)
}

fn slot(
    db: &Connection,
    league: &str,
    season: &str,
    field: &str,
    division: &Option<String>,
    unit: &Option<String>,
    start: &str,
    end: &str,
    capacity: u16,
    restoring: bool,
) -> Result<()> {
    let f = scoped_record(db, "local_fields", league, season, field)?;
    if !restoring && f["active"] != true {
        return Err(invalid(
            "Choose an active field to add or change availability.",
        ));
    }
    if minutes(start)? >= minutes(end)? || capacity == 0 {
        return Err(invalid(
            "The slot needs positive capacity and a later end time.",
        ));
    }
    if let Some(d) = division {
        if !db.query_row(
            "SELECT EXISTS(SELECT 1 FROM local_divisions WHERE id=? AND season_id=?)",
            params![id(d)?, season],
            |r| r.get::<_, bool>(0),
        )? {
            return Err(invalid("Choose a division in the selected season."));
        }
    }
    if let Some(u) = unit {
        if !db.query_row("SELECT EXISTS(SELECT 1 FROM local_field_subunits WHERE id=? AND field_id=? AND (active=1 OR ?))",params![id(u)?,field,restoring],|r|r.get::<_,bool>(0))?{return Err(invalid("Choose an active subfield of this field."))}
    }
    Ok(())
}

fn field_units(db: &Connection, field: &str, halves: bool) -> Result<()> {
    if !halves && db.query_row("SELECT EXISTS(SELECT 1 FROM local_field_subunits u WHERE u.field_id=? AND u.label!='Full' AND (EXISTS(SELECT 1 FROM local_game_slots s WHERE s.field_subunit_id=u.id) OR EXISTS(SELECT 1 FROM local_practice_slots s WHERE s.field_subunit_id=u.id)))",[field],|r|r.get::<_,bool>(0))?{return Err(Error("CONFLICT: A saved availability slot uses one of the field halves. Move it before removing halves.".into()))}
    for (name, enabled) in [("Full", true), ("Half A", halves), ("Half B", halves)] {
        if enabled {
            db.execute("INSERT INTO local_field_subunits(id,field_id,label,active) VALUES(?,?,?,1) ON CONFLICT(field_id,label) DO UPDATE SET active=1",params![Uuid::new_v4().to_string(),field,name])?;
        } else {
            db.execute(
                "UPDATE local_field_subunits SET active=0 WHERE field_id=? AND label=?",
                params![field, name],
            )?;
        }
    }
    Ok(())
}

pub(super) fn set_subfield_end(
    db: &Connection,
    league: &str,
    season: &str,
    subfield: &str,
    end: Option<&str>,
    revision: i64,
) -> Result<(Value, Value)> {
    date_range(end, None)?;
    let previous=db.query_row("SELECT u.id,u.field_id,u.label,u.active,u.effective_to FROM local_field_subunits u JOIN local_fields f ON f.id=u.field_id WHERE u.id=? AND f.league_id=?",params![id(subfield)?,league],|r|Ok(json!({"id":r.get::<_,String>(0)?,"field_id":r.get::<_,String>(1)?,"label":r.get::<_,String>(2)?,"active":r.get::<_,bool>(3)?,"effective_to":r.get::<_,Option<String>>(4)?}))).optional()?.ok_or_else(||invalid("Select a subfield in this league."))?;
    if previous["active"] != true {
        return Err(invalid(
            "Choose an active subfield before editing its last available date.",
        ));
    }
    if let Some(end) = end.filter(|e| previous["effective_to"].as_str().is_none_or(|old| *e < old))
    {
        facility_limits::check_subfield_end(db, league, subfield, end)?;
    }
    let mut after = previous.clone();
    after["effective_to"] = json!(end);
    db.execute(
        "UPDATE local_field_subunits SET effective_to=? WHERE id=? AND field_id=?",
        params![end, subfield, previous["field_id"].as_str()],
    )?;
    Ok((
        json!({"id":subfield,"revision":revision}),
        json!({"seasonId":season,"source":"admin","before":previous,"after":after}),
    ))
}

pub(super) fn save(
    db: &Connection,
    league: &str,
    season: &str,
    record: Record,
    revision: i64,
) -> Result<(Value, Value)> {
    if let (_, Some(key)) = table_and_id(&record) {
        if availability::shared(db, key)? {
            return Err(Error(
                "CONFLICT: Review the affected seasons before changing shared availability.".into(),
            ));
        }
    }
    save_reviewed(db, league, season, record, revision)
}
pub(super) fn save_reviewed(
    db: &Connection,
    league: &str,
    season: &str,
    record: Record,
    revision: i64,
) -> Result<(Value, Value)> {
    persist_record(db, league, season, record, revision, None, None)
}

pub(crate) fn validate_portable_facility(value: &Value) -> std::result::Result<(), String> {
    let record: Record = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: The facility contains unsupported fields.")?;
    let (_, key) = table_and_id(&record);
    id(key.unwrap_or_default()).map_err(|error| error.0)?;
    if let Record::Blackout {
        note: Some(note), ..
    } = record
    {
        blackout_note::validate(&note).map_err(|error| error.0)?;
    }
    Ok(())
}

/// The archive receiver has already mapped the row identity to this destination. Exact subunit
/// rows are restored separately, including inactive historical subunits referenced by old slots.
pub(crate) fn restore_portable_facility(
    db: &Connection,
    league: &str,
    season: &str,
    value: Value,
    existing: bool,
) -> std::result::Result<(), String> {
    validate_portable_facility(&value)?;
    let record: Record =
        serde_json::from_value(value).map_err(|_| "ARCHIVE_INVALID: The facility is invalid.")?;
    persist_record(db, league, season, record, 0, Some(existing), None)
        .map(|_| ())
        .map_err(|error| error.0)
}

/// A reviewed template can reference a venue or field it creates earlier in the
/// same transaction. Its proposed UUID is insert-only and never replaces a row.
pub(super) fn template_record(
    db: &Connection,
    league: &str,
    season: &str,
    record: Record,
    revision: i64,
    new_id: Option<&str>,
) -> Result<(Value, Value)> {
    let (table, original_id) = table_and_id(&record);
    let proposed = serde_json::to_value(&record)?;
    if let Some(key) = original_id {
        if availability::shared(db, key)? {
            return Err(invalid("Review shared availability across its affected seasons before changing this window."));
        }
    }
    if new_id.is_some() && registry(table) {
        let duplicate = match &record {
            Record::Location { name, .. } => db.query_row(
                "SELECT EXISTS(SELECT 1 FROM local_locations WHERE league_id=? AND trim(name)=trim(?) COLLATE NOCASE)",
                params![league, name], |r| r.get::<_, bool>(0))?,
            Record::Field { name, location_id, .. } => db.query_row(
                "SELECT EXISTS(SELECT 1 FROM local_fields WHERE league_id=? AND location_id=? AND trim(name)=trim(?) COLLATE NOCASE)",
                params![league, location_id, name], |r| r.get::<_, bool>(0))?,
            _ => false,
        };
        if duplicate {
            return Err(invalid(
                "A venue or field with this name already exists here. Review the current fields.",
            ));
        }
    }
    if matches!(
        record,
        Record::PracticeSlot { .. } | Record::GameSlot { .. }
    ) {
        let day_key = if matches!(record, Record::GameSlot { .. }) {
            "slot_date"
        } else {
            "day_of_week"
        };
        let field = proposed["field_id"].as_str();
        let settings = seasons::settings(db, season)?;
        let latest_use = match proposed["slot_date"].as_str() {
            Some(day) => {
                if settings.is_none() {
                    return Err(invalid(
                        "Set both season dates before importing weekly game availability.",
                    ));
                }
                Some(day.to_owned())
            }
            None => proposed["valid_until"]
                .as_str()
                .map(str::to_owned)
                .or_else(|| settings.as_ref().map(|s| s.end_date.clone())),
        };
        let retirement: Option<String> = db.query_row(
            "SELECT min(until) FROM (SELECT json_extract(f.data,'$.effective_to') AS until FROM local_fields f WHERE f.id=?1 AND f.league_id=?2
             UNION ALL SELECT json_extract(l.data,'$.effective_to') FROM local_fields f JOIN local_locations l ON l.id=f.location_id WHERE f.id=?1 AND f.league_id=?2)",
             params![field,league], |r| r.get(0))?;
        if retirement.is_some_and(|end| latest_use.as_ref().is_none_or(|last| last > &end)) {
            return Err(invalid(
                "This window extends beyond the field or venue retirement.",
            ));
        }
        let mut matches = db.prepare(&format!(
            "SELECT json_extract(data,'$.valid_from'),json_extract(data,'$.valid_until')
             FROM {table} WHERE league_id=?1 AND {} AND field_id=?3 AND id IS NOT ?4
             AND json_extract(data,'$.{day_key}')=?5
             AND json_extract(data,'$.start_time')<?6 AND ?7<json_extract(data,'$.end_time')",
            availability::predicate(table, "?2")
        ))?;
        let mut windows = matches.query(params![
            league,
            season,
            field,
            original_id,
            proposed[day_key].as_str(),
            proposed["end_time"].as_str(),
            proposed["start_time"].as_str()
        ])?;
        while let Some(other) = windows.next()? {
            if let Some(day) = proposed["day_of_week"].as_str() {
                let other_start: Option<String> = other.get(0)?;
                let other_end: Option<String> = other.get(1)?;
                let first = [
                    other_start.as_deref(),
                    proposed["valid_from"].as_str(),
                    settings.as_ref().map(|s| s.start_date.as_str()),
                ]
                .into_iter()
                .flatten()
                .max();
                let last = [
                    other_end.as_deref(),
                    proposed["valid_until"].as_str(),
                    settings.as_ref().map(|s| s.end_date.as_str()),
                ]
                .into_iter()
                .flatten()
                .min();
                if let (Some(first), Some(last)) = (first, last) {
                    if !scheduling::practice_has_occurrence(first, last, day)? {
                        continue;
                    }
                }
            }
            return Err(invalid(
                "This window overlaps existing availability. Review it in Fields.",
            ));
        }
    }
    if let Some(key) = new_id {
        let (table, old) = table_and_id(&record);
        if old.is_some()
            || db.query_row(
                &format!("SELECT EXISTS(SELECT 1 FROM {table} WHERE id=?)"),
                [id(key)?],
                |r| r.get::<_, bool>(0),
            )?
        {
            return Err(invalid(
                "This proposed field record already exists. Reopen the preview.",
            ));
        }
        persist_record(db, league, season, record, revision, None, Some(key))
    } else {
        let (table, key) = table_and_id(&record);
        let key = key.ok_or_else(|| invalid("Choose the original field record."))?;
        let before = scoped_record(db, table, league, season, key)?;
        let allowed: &[&str] = match &record {
            Record::Location { .. } => &["lighting_available"],
            Record::Field { .. } => &["equipment", "size", "surface_type", "supports_halves"],
            Record::PracticeSlot { .. } | Record::GameSlot { .. } => &["start_time", "end_time"],
            _ => return Err(invalid("Choose a weekly field record.")),
        };
        if proposed.as_object().is_none_or(|fields| {
            fields
                .iter()
                .any(|(name, value)| !allowed.contains(&name.as_str()) && &before[name] != value)
        }) {
            return Err(invalid("This template would change values outside its columns. Review the original field record."));
        }
        if proposed["kind"]=="location" && proposed["lighting_available"]!=before["lighting_available"] &&
            db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_lighting o JOIN local_practice_slots p ON p.id=o.slot_id
              JOIN local_fields f ON f.id=p.field_id WHERE f.league_id=? AND f.location_id=? AND o.status IN ('requested','approved'))",
              params![league,key],|r|r.get::<_,bool>(0))? {
            return Err(invalid("A lighting arrangement uses this venue. Review it before changing venue lighting."));
        }
        save(db, league, season, record, revision)
    }
}

fn persist_record(
    db: &Connection,
    league: &str,
    season: &str,
    record: Record,
    revision: i64,
    restore_existing: Option<bool>,
    proposed_id: Option<&str>,
) -> Result<(Value, Value)> {
    let restoring = restore_existing.is_some();
    let (table, old) = table_and_id(&record);
    if restore_existing == Some(false)
        && db.query_row(
            &format!("SELECT EXISTS(SELECT 1 FROM {table} WHERE id=?)"),
            [old.ok_or_else(|| invalid("Missing facility identity."))?],
            |r| r.get::<_, bool>(0),
        )?
    {
        return Err(invalid("The imported facility has an occupied identity."));
    }
    let before = old
        .filter(|_| restore_existing != Some(false))
        .map(|key| scoped_record(db, table, league, season, key))
        .transpose()?;
    let key = old
        .or(proposed_id)
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| Uuid::new_v4().to_string());
    let mut data = serde_json::to_value(&record)?;
    data["id"] = json!(key);
    if matches!(record, Record::Field { .. }) && data.get("equipment").is_none() {
        if let Some(saved) = before.as_ref().and_then(|r| r.get("equipment")) {
            data["equipment"] = saved.clone();
        }
    }
    let metadata: &[(&str, usize)] = match record {
        Record::Location { .. } => &[("address", 500), ("effective_to", 10)],
        Record::Field { .. } => &[("max_age", 80), ("effective_to", 10)],
        Record::PracticeSlot { .. } => &[("label", 160)],
        _ => &[],
    };
    for &(name, limit) in metadata {
        if data.get(name).is_none() {
            if let Some(previous) = before.as_ref().and_then(|r| r.get(name)) {
                data[name] = previous.clone();
            }
        }
        if let Some(value) = data[name].as_str() {
            if name == "effective_to" {
                date(value)?;
            } else {
                data[name] = json!(label(value, limit)?);
            }
        }
    }
    // Archive confirmation checks retirement on the whole output transaction, after dated moves.
    if let Some(previous) = before.as_ref().filter(|_| !restoring) {
        if let Some(end) = data["effective_to"].as_str().filter(|end| {
            previous["effective_to"]
                .as_str()
                .is_none_or(|old| *end < old)
        }) {
            facility_limits::check_retirement(db, league, &key, table == "local_locations", end)?;
        }
    }
    if before.as_ref().is_some_and(|previous| {
        let mut comparable = previous.clone();
        if matches!(record, Record::PracticeSlot { .. }) {
            comparable.as_object_mut().unwrap().remove("label");
            if let Some(new) = data.get("label") {
                comparable["label"] = new.clone();
            }
        }
        comparable != data
    }) {
        let booking = match record {
            Record::GameSlot { .. } => Some("local_games"),
            Record::PracticeSlot { .. } => Some("local_practices"),
            _ => None,
        };
        if let Some(booking) = booking {
            let occupied = db.query_row(
                &format!("SELECT EXISTS(SELECT 1 FROM {booking} WHERE slot_id=?)"),
                params![key],
                |r| r.get::<_, bool>(0),
            )?;
            let booked_exception=matches!(record,Record::PracticeSlot{..}) && db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_exceptions WHERE slot_id=?1 AND withdrawn_at IS NULL UNION ALL SELECT 1 FROM local_practice_lighting WHERE slot_id=?1 AND status IN ('requested','approved'))",[&key],|r|r.get::<_,bool>(0))?;
            if occupied || booked_exception {
                return Err(Error("CONFLICT: A saved fixture uses this slot. Move its assignments before changing the availability.".into()));
            }
        }
    }
    let persist = |d: &Value| d.to_string();
    match &record {
        Record::Location {
            name,
            latitude,
            longitude,
            ..
        } => {
            data["name"] = json!(label(name, 160)?);
            if latitude.is_some() != longitude.is_some()
                || latitude.is_some_and(|v| !(-90.0..=90.0).contains(&v))
                || longitude.is_some_and(|v| !(-180.0..=180.0).contains(&v))
            {
                return Err(invalid(
                    "Supply both venue coordinates in degrees, or leave both empty.",
                ));
            }
            db.execute("INSERT INTO local_locations(id,league_id,name,data) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,data=excluded.data",params![key,league,data["name"].as_str(),persist(&data)])?;
        }
        Record::Field {
            name,
            location_id,
            surface_type,
            size,
            supports_halves,
            priority_rating,
            ..
        } => {
            if data["equipment"] == "practice_only"
                && db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM local_game_slots WHERE field_id=?)",
                    [&key],
                    |r| r.get::<_, bool>(0),
                )?
            {
                return Err(invalid("This field has game availability. Review its game slots before selecting practice-only equipment."));
            }
            let venue = scoped_record(db, "local_locations", league, season, location_id)?;
            if !restoring
                && before
                    .as_ref()
                    .is_some_and(|prior| prior["location_id"] != *location_id)
            {
                if let Some(end) = venue["effective_to"].as_str() {
                    facility_limits::check_retirement(db, league, &key, false, end)?;
                }
            }
            data["name"] = json!(label(name, 160)?);
            for text in [surface_type, size].into_iter().flatten() {
                label(text, 80)?;
            }
            if *priority_rating < 1 {
                return Err(invalid("Field priority must be a positive number."));
            }
            db.execute("INSERT INTO local_fields(id,league_id,location_id,name,data) VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET location_id=excluded.location_id,name=excluded.name,data=excluded.data",params![key,league,location_id,data["name"].as_str(),persist(&data)])?;
            if !restoring {
                field_units(db, &key, *supports_halves)?;
            }
        }
        Record::PracticeSlot {
            field_id,
            division_id,
            field_subunit_id,
            day_of_week,
            start_time,
            end_time,
            capacity,
            valid_from,
            valid_until,
            ..
        } => {
            if !matches!(
                day_of_week.as_str(),
                "mon" | "tue" | "wed" | "thu" | "fri" | "sat" | "sun"
            ) {
                return Err(invalid("Choose a valid day of the week."));
            }
            date_range(valid_from.as_deref(), valid_until.as_deref())?;
            slot(
                db,
                league,
                season,
                field_id,
                division_id,
                field_subunit_id,
                start_time,
                end_time,
                *capacity,
                restoring,
            )?;
            write_slot(
                db,
                table,
                &key,
                league,
                season,
                field_id,
                division_id,
                field_subunit_id,
                &data,
            )?;
        }
        Record::GameSlot {
            field_id,
            division_id,
            field_subunit_id,
            slot_date,
            start_time,
            end_time,
            capacity,
            week_index,
            ..
        } => {
            let field = scoped_record(db, "local_fields", league, season, field_id)?;
            if field["equipment"] == "practice_only" {
                return Err(invalid("This field has practice-only equipment. Choose another field for game availability."));
            }
            if *week_index == Some(0) {
                return Err(invalid("The first week in a schedule is week 1."));
            }
            date(slot_date)?;
            if let Some(settings) = seasons::settings(db, season)? {
                settings.game_instants(slot_date, start_time, end_time)?;
            }
            slot(
                db,
                league,
                season,
                field_id,
                division_id,
                field_subunit_id,
                start_time,
                end_time,
                *capacity,
                restoring,
            )?;
            write_slot(
                db,
                table,
                &key,
                league,
                season,
                field_id,
                division_id,
                field_subunit_id,
                &data,
            )?;
        }
        Record::Blackout {
            scope,
            scope_id,
            blackout_from,
            blackout_until,
            all_day,
            start_minutes,
            end_minutes,
            reason,
            note,
            ..
        } => {
            date_range(Some(blackout_from), Some(blackout_until))?;
            if !matches!(
                reason.as_str(),
                "maintenance" | "weather" | "event" | "permit" | "closed" | "other"
            ) {
                return Err(invalid("Choose a listed closure reason."));
            }
            if !matches!((all_day, start_minutes, end_minutes), (true, None, None))
                && !matches!((all_day,start_minutes,end_minutes),(false,Some(a),Some(b)) if a<b && *b<=1440)
            {
                return Err(invalid(
                    "Choose all day or a valid start and end for the closure.",
                ));
            }
            if let Some(text) = note {
                blackout_note::validate(text)?;
            }
            let (location, field) = match scope.as_str() {
                "location" => {
                    scoped_record(db, "local_locations", league, season, scope_id)?;
                    (Some(scope_id), None)
                }
                "field" => {
                    scoped_record(db, "local_fields", league, season, scope_id)?;
                    (None, Some(scope_id))
                }
                _ => return Err(invalid("Choose a venue or field to close.")),
            };
            db.execute("INSERT INTO local_blackouts(id,league_id,season_id,location_id,field_id,data) VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET location_id=excluded.location_id,field_id=excluded.field_id,data=excluded.data",params![key,league,season,location,field,persist(&data)])?;
        }
    }
    Ok((
        json!({"id":key,"revision":revision}),
        json!({"seasonId":season,"source":"admin","before":before,"after":data}),
    ))
}

fn write_slot(
    db: &Connection,
    table: &str,
    key: &str,
    league: &str,
    season: &str,
    field: &str,
    division: &Option<String>,
    unit: &Option<String>,
    data: &Value,
) -> Result<()> {
    db.execute(&format!("INSERT INTO {table}(id,league_id,season_id,field_id,division_id,field_subunit_id,data) VALUES(?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET field_id=excluded.field_id,division_id=excluded.division_id,field_subunit_id=excluded.field_subunit_id,data=excluded.data"),
        params![key,league,season,field,division,unit,data.to_string()])?;
    Ok(())
}

pub(super) fn remove_blackout(
    db: &Connection,
    league: &str,
    season: &str,
    key: &str,
    revision: i64,
) -> Result<(Value, Value)> {
    if availability::shared(db, key)? {
        return Err(Error("CONFLICT: Review sharing and remove this closure from other seasons before deleting it.".into()));
    }
    let before = scoped_record(db, "local_blackouts", league, season, key)?;
    db.execute(
        "DELETE FROM local_blackouts WHERE league_id=? AND season_id=? AND id=?",
        params![league, season, key],
    )?;
    Ok((
        json!({"id":key,"revision":revision}),
        json!({"seasonId":season,"source":"admin","before":before,"after":null}),
    ))
}
