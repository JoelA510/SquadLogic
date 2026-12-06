//! Read the age convention once for both the scheduler preview and the native write boundary.
//! Hosted field max_age is free text. Preserve it, and never guess at descriptive labels.
use super::*;
use chrono::NaiveDate;
use std::collections::HashMap;
use std::sync::LazyLock;

// Same U-number convention as core ageGroups.parseAgeNumbersFromName, including ranges.
pub(super) fn division_age_range(name: &str) -> Option<(u8, u8)> {
    static AGES: LazyLock<regex::Regex> =
        LazyLock::new(|| regex::Regex::new(r"(?i)u\s*0*([0-9]{1,2})").unwrap());
    AGES.captures_iter(name)
        .filter_map(|m| m[1].parse::<u8>().ok())
        .map(|v| (v, v))
        .reduce(|(lo, hi), (next, _)| (lo.min(next), hi.max(next)))
}

fn age(label: &str) -> Option<u8> {
    let text = label.trim().to_ascii_uppercase();
    let number = text
        .strip_prefix('U')
        .or_else(|| text.strip_suffix('U'))
        .unwrap_or(&text)
        .trim();
    if number.is_empty() || !number.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    number.parse::<u8>().ok().filter(|v| (1..=25).contains(v))
}
pub(super) fn read_age_limits(db: &Connection, season: &str, fields: &Value) -> Result<Vec<Value>> {
    let mut stmt =
        db.prepare("SELECT id,name,max_age FROM local_divisions WHERE season_id=? ORDER BY id")?;
    let divisions = stmt
        .query_map([season], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, Option<u8>>(2)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut result = Vec::new();
    for field in fields.as_array().into_iter().flatten() {
        let Some(raw) = field["max_age"].as_str() else {
            continue;
        };
        let limit = age(raw);
        let mut eligible = Vec::new();
        let mut unknown = Vec::new();
        for (id, name, maximum) in &divisions {
            match (
                limit,
                maximum.or_else(|| division_age_range(name).map(|(_, max)| max)),
            ) {
                (Some(limit), Some(division)) if division <= limit => eligible.push(id),
                (Some(_), Some(_)) => {}
                _ => unknown.push(id),
            }
        }
        result.push(json!({"fieldId":field["id"],"limit":limit,"eligibleDivisionIds":eligible,"unknownDivisionIds":unknown}));
    }
    Ok(result)
}

/// Check the actual last occurrence. An end-of-series civil date can fall after the final weekday.
pub(super) fn check_placement(
    facilities: &Value,
    field: &str,
    division: Option<&str>,
    last: &str,
) -> Result<()> {
    let ground = facilities["fields"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|r| r["id"] == field)
        .ok_or_else(|| invalid("Select a field in the current league."))?;
    let venue = facilities["locations"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|r| r["id"] == ground["location_id"])
        .ok_or_else(|| invalid("Select a venue in the current league."))?;
    if [ground, venue]
        .iter()
        .any(|r| r["effective_to"].as_str().is_some_and(|d| d < last))
    {
        return Err(invalid("A fixture falls after the venue or field's last available date. Choose another field or change the date."));
    }
    if let (Some(division), Some(_)) = (division, ground["max_age"].as_str()) {
        let policy = facilities["fieldAgeLimits"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|r| r["fieldId"] == field)
            .ok_or_else(|| {
                invalid("Reopen the field and review its age limit before placing this fixture.")
            })?;
        if policy["limit"].is_null()
            || policy["unknownDivisionIds"]
                .as_array()
                .is_some_and(|v| v.iter().any(|x| x == division))
        {
            return Err(invalid("Review the field's maximum age and the division's age band before assigning this fixture."));
        }
        if !policy["eligibleDivisionIds"]
            .as_array()
            .is_some_and(|v| v.iter().any(|x| x == division))
        {
            return Err(invalid(
                "The division exceeds this field's maximum age. Choose an eligible field.",
            ));
        }
    }
    Ok(())
}
pub(super) fn last_occurrence(first: &str, last: &str, day: &str) -> Result<Option<String>> {
    let span = scheduling::practice_span(first, last, day)?;
    span.map(|(_, n)| {
        NaiveDate::from_num_days_from_ce_opt(n)
            .map(|d| d.to_string())
            .ok_or_else(|| invalid("Invalid final practice date."))
    })
    .transpose()
}

pub(super) fn check_retirement(
    db: &Connection,
    league: &str,
    ground: &str,
    venue: bool,
    end: &str,
) -> Result<()> {
    check_occupied(
        db,
        league,
        ground,
        if venue { "f.location_id=?2" } else { "f.id=?2" },
        end,
    )
}
pub(super) fn check_subfield_end(
    db: &Connection,
    league: &str,
    subfield: &str,
    end: &str,
) -> Result<()> {
    if !db.query_row("SELECT EXISTS(SELECT 1 FROM local_field_subunits u JOIN local_fields f ON f.id=u.field_id WHERE f.league_id=? AND u.id=?)",params![id(league)?,id(subfield)?],|r|r.get::<_,bool>(0))? {
        return Err(invalid("Choose a subfield in this league."));
    }
    check_occupied(db, league, subfield, "s.field_subunit_id=?2", end)
}
pub(super) fn subfield_placement(
    facilities: &Value,
    subfield: Option<&str>,
    last: &str,
) -> Result<()> {
    if let Some(id) = subfield {
        let unit = facilities["fieldSubunits"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|r| r["id"] == id)
            .ok_or_else(|| invalid("Select an active subfield in this league."))?;
        if unit["effective_to"].as_str().is_some_and(|end| end < last) {
            return Err(invalid("A fixture falls after its subfield's last available date. Choose a different subfield or change the date."));
        }
    }
    Ok(())
}
fn check_occupied(
    db: &Connection,
    league: &str,
    ground: &str,
    matches: &str,
    end: &str,
) -> Result<()> {
    let games=format!("SELECT EXISTS(SELECT 1 FROM local_games g JOIN local_game_slots s ON s.id=g.slot_id JOIN local_fields f ON f.id=s.field_id WHERE f.league_id=?1 AND {matches} AND json_extract(s.data,'$.slot_date')>?3)");
    if db.query_row(&games, params![league, ground, end], |r| {
        r.get::<_, bool>(0)
    })? {
        return Err(Error("CONFLICT: A saved game uses this ground after its proposed last available date. Move the game or choose a later date.".into()));
    }
    let query=format!("SELECT s.id,json_extract(s.data,'$.day_of_week') FROM local_practice_slots s JOIN local_fields f ON s.field_id=f.id WHERE f.league_id=?1 AND {matches}");
    let mut stmt = db.prepare(&query)?;
    let grounds = stmt
        .query_map(params![league, ground], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?
        .collect::<rusqlite::Result<HashMap<_, _>>>()?;
    if grounds.is_empty() {
        return Ok(());
    }
    let mut stmt=db.prepare("SELECT p.season_id,p.id,p.slot_id,p.first_date,p.last_date FROM local_practices p JOIN local_seasons t ON t.id=p.season_id WHERE t.league_id=? AND p.last_date>? ORDER BY p.season_id,p.id")?;
    let mut cursor = stmt.query(params![league, end])?;
    let mut previously_read = String::new();
    let mut exceptions = Vec::new();
    while let Some(row) = cursor.next()? {
        let season: String = row.get(0)?;
        if season != previously_read {
            exceptions = practice_overrides::exceptions(db, &season)?;
            previously_read = season;
        }
        let practice: String = row.get(1)?;
        for (slot, from, until) in practice_overrides::spans(
            &practice,
            &row.get::<_, String>(2)?,
            &row.get::<_, String>(3)?,
            &row.get::<_, String>(4)?,
            &exceptions,
        )? {
            if let Some(weekday) = grounds.get(&slot) {
                if last_occurrence(&from, &until, weekday)?.is_some_and(|d| d.as_str() > end) {
                    return Err(Error("CONFLICT: A saved practice uses this ground after its proposed last available date. Move the affected occurrences or choose a later date.".into()));
                }
            }
        }
    }
    Ok(())
}
