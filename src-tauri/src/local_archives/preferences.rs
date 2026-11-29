use super::{
    history,
    model::{valid_id, Content, Record, Result, INVALID},
    store::db,
};
use rusqlite::{params, Connection};
use serde_json::Value;
use std::collections::BTreeMap;

const META: &[&str] = &[
    "id",
    "teamId",
    "coachId",
    "level",
    "requestedLevel",
    "mustDecision",
    "source",
    "status",
    "createdBy",
    "createdAt",
    "modifiedBy",
    "modifiedAt",
];

fn conditions(row: &Value) -> Result<Value> {
    let mut values = row.as_object().ok_or(INVALID)?.clone();
    for key in META {
        if values.remove(*key).is_none() {
            return Err(INVALID.into());
        }
    }
    Ok(Value::Object(values))
}
pub fn validate(row: &Value) -> Result<()> {
    let date = |key: &str| {
        row[key]
            .as_str()
            .is_some_and(|v| v.len() <= 64 && chrono::DateTime::parse_from_rfc3339(v).is_ok())
    };
    if !["id", "teamId", "coachId", "createdBy", "modifiedBy"]
        .iter()
        .all(|k| row[k].as_str().is_some_and(valid_id))
        || !date("createdAt")
        || !date("modifiedAt")
        || !matches!(
            row["status"].as_str(),
            Some("in_force" | "removed" | "replaced")
        )
        || !matches!(row["source"].as_str(), Some("admin" | "import"))
        || !matches!(
            (
                row["requestedLevel"].as_str(),
                row["level"].as_str(),
                row["mustDecision"].as_str()
            ),
            (Some("must"), Some("must"), Some("accepted"))
                | (
                    Some("must"),
                    Some("prefer"),
                    Some("pending" | "kept_prefer")
                )
                | (Some("prefer"), Some("prefer"), None)
        )
        || (!row["mustDecision"].is_null() && !row["mustDecision"].is_string())
    {
        return Err(INVALID.into());
    }
    crate::local_domain::validate_portable_practice_conditions(&conditions(row)?)
}
pub fn graph(id: &str, season: &str, row: &Value, rows: &BTreeMap<&str, &Content>) -> Result<bool> {
    validate(row)?;
    let team = row["teamId"].as_str().ok_or(INVALID)?;
    let coach = row["coachId"].as_str().ok_or(INVALID)?;
    let team_here = matches!(rows.get(team),Some(Content::Team{division,..}) if matches!(rows.get(division.as_str()),Some(Content::Division{season:s,..}) if s==season));
    let coach_here = matches!(rows.get(coach),Some(Content::Coach{season:s,..}) if s==season);
    let venues_here=row["venueIds"].as_array().into_iter().flatten().all(|v|v.as_str().is_some_and(|venue|matches!(rows.get(venue),Some(Content::Facility{season:None,data,..}) if data["kind"]=="location")));
    Ok(row["id"] == id && team_here && coach_here && venues_here)
}
pub fn read(conn: &Connection, league: &str, map: &impl Fn(&str) -> String) -> Result<Vec<Record>> {
    let mut q = db(conn.prepare("SELECT id FROM local_seasons WHERE league_id=? ORDER BY id"))?;
    let seasons = db(q.query_map([league], |r| r.get::<_, String>(0)))?;
    let mut records = vec![];
    for season in seasons {
        let season = db(season)?;
        for mut rule in crate::local_domain::portable_practice_preferences(conn, &season)? {
            let lineage = rule["id"].as_str().ok_or(INVALID)?.to_owned();
            history::remap(&mut rule, map);
            records.push(Record {
                lineage,
                content: Content::PracticePreference {
                    season: map(&season),
                    rule,
                },
            });
        }
    }
    Ok(records)
}
pub fn check_update(old: &Value, new: &Value) -> Result<()> {
    for key in [
        "id",
        "teamId",
        "coachId",
        "createdBy",
        "createdAt",
        "source",
    ] {
        if old[key] != new[key] {
            return Err("ARCHIVE_CONFLICT: The original practice rule, team, coach and source must be preserved.".into());
        }
    }
    if old["status"] != "in_force" && old != new {
        return Err("ARCHIVE_CONFLICT: A removed or replaced practice preference is historical. Create a new rule instead.".into());
    }
    Ok(())
}
pub fn write(
    conn: &Connection,
    season: &str,
    rule: &Value,
    map: &impl Fn(&str) -> String,
) -> Result<()> {
    let mut row = rule.clone();
    history::remap(&mut row, map);
    let at = |k: &str| row[k].as_str().ok_or(INVALID);
    let n=db(conn.execute("INSERT INTO local_practice_preferences(id,season_id,team_id,coach_id,conditions,level,requested_level,must_decision,status,source,created_by,created_at,modified_by,modified_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14)
        ON CONFLICT(id) DO UPDATE SET conditions=excluded.conditions,level=excluded.level,requested_level=excluded.requested_level,must_decision=excluded.must_decision,status=excluded.status,modified_by=excluded.modified_by,modified_at=excluded.modified_at WHERE season_id=excluded.season_id AND team_id=excluded.team_id AND coach_id=excluded.coach_id AND source=excluded.source AND status='in_force'",
        params![at("id")?,season,at("teamId")?,at("coachId")?,conditions(&row)?.to_string(),at("level")?,at("requestedLevel")?,row["mustDecision"].as_str(),at("status")?,at("source")?,at("createdBy")?,at("createdAt")?,at("modifiedBy")?,at("modifiedAt")?]))?;
    if n != 1 {
        return Err(
            "ARCHIVE_CONFLICT: The practice rule changed. Preview the current records again."
                .into(),
        );
    }
    Ok(())
}
