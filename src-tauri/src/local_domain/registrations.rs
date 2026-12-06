use super::{invalid, label, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

#[derive(Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct PlacementAttributes {
    #[serde(skip_serializing_if = "Option::is_none")]
    team_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    team_age: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    team_gender: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    coaching_answer: Option<String>,
}

/// The entire list of values the registration command may persist. Date of birth is intentionally absent.
#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Player {
    #[serde(default)]
    custom_attributes: PlacementAttributes,
    first_name: String,
    last_name: String,
    preferred_name: Option<String>,
    external_registration_id: Option<String>,
    division_name: Option<String>,
    natural_age: Option<u8>,
    gender: Option<String>,
    grade: Option<String>,
    status: String,
    skill_tier: Option<String>,
    years_played: Option<u8>,
    play_up_requested: Option<bool>,
    willing_to_coach: Option<bool>,
    buddy_request: Option<String>,
    mutual_buddy_code: Option<String>,
}

impl Player {
    fn validate(&self) -> Result<()> {
        label(&self.first_name, 500)?;
        label(&self.last_name, 500)?;
        for value in [
            &self.custom_attributes.team_name,
            &self.custom_attributes.team_age,
            &self.custom_attributes.team_gender,
            &self.custom_attributes.coaching_answer,
        ]
        .into_iter()
        .flatten()
        {
            label(value, 500)?;
        }
        for value in [
            &self.preferred_name,
            &self.external_registration_id,
            &self.division_name,
            &self.gender,
            &self.grade,
            &self.buddy_request,
            &self.mutual_buddy_code,
        ]
        .into_iter()
        .flatten()
        {
            label(value, 500)?;
        }
        if self.natural_age.is_some_and(|age| !(1..=25).contains(&age))
            || self.years_played.is_some_and(|years| years > 30)
            || !known_status(&self.status)
            || self
                .skill_tier
                .as_deref()
                .is_some_and(|v| !matches!(v, "novice" | "developing" | "advanced"))
        {
            return Err(invalid(
                "A registration has an invalid age, status, experience or skill tier.",
            ));
        }
        Ok(())
    }
}

pub(crate) fn validate_portable_player(value: &Value) -> std::result::Result<(), String> {
    let player: Player = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: A registration contains unsupported fields.")?;
    player.validate().map_err(|error| error.0)
}

pub(super) fn read(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut query = db.prepare(
        "SELECT id,division_id,attributes,rating,age_exception_division FROM local_players WHERE season_id=? ORDER BY id",
    )?;
    let mut rows = query.query([season])?;
    let mut result = Vec::new();
    while let Some(row) = rows.next()? {
        let mut item: Value = serde_json::from_str(&row.get::<_, String>(2)?)?;
        item["id"] = json!(row.get::<_, String>(0)?);
        item["division_id"] = json!(row.get::<_, Option<String>>(1)?);
        if let Some(division) = row.get::<_, Option<String>>(4)? {
            item["ageExceptionDivisionId"] = json!(division);
        }
        if let Some(rating) = row.get::<_, Option<u8>>(3)? {
            item["rating"] = json!(rating);
        }
        result.push(item);
    }
    Ok(result)
}

pub(super) fn apply(
    db: &Connection,
    profile: &str,
    season: &str,
    rows: &[Player],
    revision: i64,
) -> Result<(Value, Value)> {
    if rows.is_empty() || rows.len() > 10000 {
        return Err(invalid("Choose between one and 10,000 registrations."));
    }
    // SQLite NOCASE folds ASCII only. Index the season once using the same case
    // conversion as the portable alias validator, including accented names.
    let mut names: HashMap<String, Vec<String>> = HashMap::new();
    let mut aliases: HashMap<String, Vec<String>> = HashMap::new();
    let mut stmt =
        db.prepare("SELECT id,name,import_aliases FROM local_divisions WHERE season_id=?")?;
    let mut existing = stmt.query([season])?;
    while let Some(row) = existing.next()? {
        let id: String = row.get(0)?;
        names
            .entry(row.get::<_, String>(1)?.to_lowercase())
            .or_default()
            .push(id.clone());
        for alias in serde_json::from_str::<Vec<String>>(&row.get::<_, String>(2)?)? {
            aliases
                .entry(alias.to_lowercase())
                .or_default()
                .push(id.clone());
        }
    }
    let mut changes = Vec::new();
    let mut seen = HashSet::new();
    let (mut created, mut updated, mut unchanged) = (0, 0, 0);
    let mut overwrites = Vec::new();
    for player in rows {
        player.validate()?;
        if !matches!(player.status.as_str(), "active" | "waitlist") {
            return Err(invalid("A registration file may mark a player active or waitlisted. Use the player status action for other changes."));
        }
        if let Some(reg) = &player.external_registration_id {
            if !seen.insert(reg.clone()) {
                return Err(invalid(
                    "The reviewed rows repeat a registration identifier.",
                ));
            }
        }
        let prior=db.query_row("SELECT id,division_id,attributes,modified_by,modified_at FROM local_players WHERE season_id=? AND external_id=?",
            params![season,player.external_registration_id], |r|Ok((r.get::<_,String>(0)?,r.get::<_,Option<String>>(1)?,r.get::<_,String>(2)?,r.get::<_,String>(3)?,r.get::<_,String>(4)?))).optional()?;
        let division_id = match &player.division_name {
            Some(name) => {
                let key = name.to_lowercase();
                if let Some(matches) = names.get(&key).or_else(|| aliases.get(&key)) {
                    if matches.len() != 1 {
                        return Err(invalid("Several divisions match this label. Choose a current division before applying the import."));
                    }
                    Some(matches[0].clone())
                } else {
                    let division_id = Uuid::new_v4().to_string();
                    db.execute(
                        "INSERT INTO local_divisions(id,season_id,name) VALUES (?,?,?)",
                        params![division_id, season, name],
                    )?;
                    names.insert(key, vec![division_id.clone()]);
                    Some(division_id)
                }
            }
            None => prior
                .as_ref()
                .and_then(|(_, division, ..)| division.clone()),
        };
        let mut attributes = serde_json::to_value(&player)?;
        let (player_id, before) = if let Some((player_id, old_division, old_json, actor, at)) =
            prior
        {
            let old: Value = serde_json::from_str(&old_json)?;
            // A renamed division still owns the original registration. Keep its
            // source label when the same player and division are re-imported.
            if old_division.is_some()
                && old_division == division_id
                && old["division_name"].is_string()
                && attributes["division_name"].is_string()
            {
                attributes["division_name"] = old["division_name"].clone();
            }
            // The GotSport waitlist bit cannot reactivate an inactive or pending enrollment.
            // This follows the hosted season_enrollment merge, including an explicit waitlist row.
            if player.status == "active"
                && matches!(old["status"].as_str(), Some("inactive" | "pending"))
            {
                attributes["status"] = old["status"].clone();
            }
            for (key, val) in attributes.as_object_mut().unwrap() {
                if val.is_null() && key != "natural_age" {
                    if let Some(previous) = old.get(key) {
                        *val = previous.clone();
                    }
                }
            }
            if let (Some(old_fields), Some(new_fields)) = (
                old["custom_attributes"].as_object(),
                attributes["custom_attributes"].as_object_mut(),
            ) {
                for (key, value) in old_fields {
                    new_fields.entry(key).or_insert_with(|| value.clone());
                }
            }
            if old_division == division_id && old == attributes {
                unchanged += 1;
                continue;
            }
            let mut fields: Vec<_> = attributes
                .as_object()
                .unwrap()
                .iter()
                .filter(|(key, value)| {
                    key.as_str() != "custom_attributes" && old.get(key) != Some(*value)
                })
                .map(|(field, value)| json!({"field":field,"before":old.get(field),"after":value}))
                .collect();
            if let Some(custom) = attributes["custom_attributes"].as_object() {
                for (key, value) in custom {
                    if old["custom_attributes"].get(key) != Some(value) {
                        fields.push(json!({"field":format!("custom_attributes.{key}"),"before":old["custom_attributes"].get(key),"after":value}));
                    }
                }
            }
            overwrites.push(json!({"playerId":player_id,"name":format!("{} {}",player.first_name,player.last_name),
                "fields":fields,"previousActor":actor,"previousAt":at}));
            db.execute(
                "UPDATE local_players SET division_id=?,attributes=?,modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=?",
                params![division_id, attributes.to_string(),profile,player_id, season],
            )?;
            updated += 1;
            (
                player_id,
                json!({"divisionId":old_division,"attributes":old}),
            )
        } else {
            let player_id = Uuid::new_v4().to_string();
            db.execute("INSERT INTO local_players(id,season_id,division_id,external_id,attributes,modified_by) VALUES (?,?,?,?,?,?)",
                params![player_id,season,division_id,player.external_registration_id,attributes.to_string(),profile])?;
            created += 1;
            (player_id, Value::Null)
        };
        changes.push(json!({"id":player_id,"before":before,"after":{"divisionId":division_id,"attributes":attributes}}));
    }
    Ok((
        json!({"revision":revision,"created":created,"updated":updated,"unchanged":unchanged,"changes":overwrites}),
        Value::Array(changes),
    ))
}

pub(super) fn review_token(
    profile: &str,
    league: &str,
    season: &str,
    revision: i64,
    rows: &[Player],
) -> Result<String> {
    let data = serde_json::to_vec(&(
        "registration-preview-v2",
        profile,
        league,
        season,
        revision,
        rows,
    ))?;
    Ok(format!("{:x}", Sha256::digest(data)))
}

pub(super) fn set_age_exception(
    db: &Connection,
    profile: &str,
    season: &str,
    player: &str,
    division: &str,
    enabled: bool,
    revision: i64,
) -> Result<(Value, Value)> {
    let previous: Option<Option<String>>=db.query_row(
        "SELECT p.age_exception_division FROM local_players p JOIN local_divisions d ON d.id=p.division_id AND d.season_id=p.season_id
         WHERE p.id=? AND p.season_id=? AND d.id=?",params![super::id(player)?,season,super::id(division)?],|r|r.get(0)).optional()?;
    let prior = previous
        .ok_or_else(|| invalid("Choose a player registered in this division and season."))?;
    if prior.is_some() == enabled {
        return Err(invalid(
            "The age exception has already changed. Reload the player.",
        ));
    }
    let next = enabled.then_some(division);
    db.execute("UPDATE local_players SET age_exception_division=?,modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=? AND division_id=?",
        params![next,profile,player,season,division])?;
    Ok((
        json!({"id":player,"divisionId":division,"enabled":enabled,"revision":revision}),
        json!({"seasonId":season,"playerId":player,"divisionId":division,"before":prior.is_some(),"after":enabled}),
    ))
}

pub(super) fn assign_division(
    db: &Connection,
    profile: &str,
    season: &str,
    player: &str,
    division: &str,
    revision: i64,
) -> Result<(Value, Value)> {
    let name: String = db
        .query_row(
            "SELECT name FROM local_divisions WHERE id=? AND season_id=?",
            params![super::id(division)?, season],
            |row| row.get(0),
        )
        .optional()?
        .ok_or_else(|| invalid("Choose a division in the selected season."))?;
    let changed = db.execute(
        "UPDATE local_players SET division_id=?1,attributes=json_set(attributes,'$.division_name',?2),
         modified_by=?3,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now')
         WHERE id=?4 AND season_id=?5 AND division_id IS NULL",
        params![division, name, profile, super::id(player)?, season],
    )?;
    if changed != 1 {
        return Err(invalid("Choose a player without a division in the selected season. Reload to see the current assignment."));
    }
    Ok((
        json!({"id":player,"divisionId":division,"revision":revision}),
        json!({"action":"player.division_assigned","seasonId":season,"playerId":player,"before":null,"after":{"divisionId":division}}),
    ))
}

fn known_status(value: &str) -> bool {
    matches!(value, "active" | "pending" | "inactive" | "waitlist")
}
pub(super) fn set_status(
    db: &Connection,
    profile: &str,
    season: &str,
    player: &str,
    status: &str,
    revision: i64,
) -> Result<(Value, Value)> {
    if !known_status(status) {
        return Err(invalid("Choose active, pending, waitlist or inactive."));
    }
    let before: String = db.query_row("SELECT json_extract(attributes,'$.status') FROM local_players WHERE id=? AND season_id=?",params![super::id(player)?,season],|r|r.get(0)).optional()?.ok_or_else(||super::Error("NOT_FOUND: This player is outside the selected season.".into()))?;
    if before != status {
        db.execute("UPDATE local_players SET attributes=json_set(attributes,'$.status',?),modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=?",params![status,profile,player,season])?;
    }
    Ok((
        json!({"id":player,"revision":revision,"status":status}),
        json!({"action":"player.status_changed","seasonId":season,"playerId":player,"before":before,"after":status}),
    ))
}
