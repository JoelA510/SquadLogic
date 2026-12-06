use super::*;
use serde::Serialize;

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct RosterLimits {
    min_roster_size: u32,
    max_roster_size: u32,
    target_team_size: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    play_format: Option<String>,
}

impl RosterLimits {
    fn validate(&self) -> Result<()> {
        if self.play_format.as_ref().is_some_and(|format| {
            format.trim().is_empty()
                || format.trim() != format
                || format.chars().count() > 80
                || format.chars().any(char::is_control)
        }) {
            return Err(invalid(
                "Choose a play format of 1 to 80 printable characters.",
            ));
        }
        if self.min_roster_size == 0
            || self.min_roster_size > self.target_team_size
            || self.target_team_size > self.max_roster_size
            || self.max_roster_size > 10000
        {
            return Err(invalid("Choose positive roster sizes up to 10,000. The target must be between the minimum and maximum."));
        }
        Ok(())
    }
}

// A hosted division may have a format and no configured sizes. Its portable
// image stays sparse. Only its editor uses the program's default sizes.
fn stored_limits(value: &Value) -> Result<RosterLimits> {
    if value.get("playFormat").is_some_and(Value::is_null) {
        return Err(invalid("Omit an unset play format from the league file."));
    }
    let limits = if let Some(format) = value
        .as_object()
        .filter(|v| v.len() == 1)
        .and_then(|v| v.get("playFormat"))
    {
        RosterLimits {
            play_format: Some(
                format
                    .as_str()
                    .ok_or_else(|| invalid("Choose a text play format."))?
                    .to_owned(),
            ),
            ..default_limits()
        }
    } else {
        serde_json::from_value(value.clone())
            .map_err(|_| invalid("The division has unknown roster limits."))?
    };
    limits.validate()?;
    Ok(limits)
}

pub(crate) fn validate_portable_limits(value: &Value) -> std::result::Result<(), String> {
    stored_limits(value)
        .map(|_| ())
        .map_err(|error| format!("ARCHIVE_INVALID: {}", error.0))
}

// Same initial values as packages/core/src/rosterSizing.js::DEFAULT_ROSTER_LIMITS.
fn default_limits() -> RosterLimits {
    RosterLimits {
        min_roster_size: 10,
        max_roster_size: 14,
        target_team_size: 12,
        play_format: None,
    }
}

fn effective(stored: Option<String>) -> Result<RosterLimits> {
    match stored {
        Some(s) => stored_limits(&serde_json::from_str(&s)?),
        None => Ok(default_limits()),
    }
}

pub(super) fn read(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut stmt=db.prepare("SELECT id,name,roster_limits,min_age,max_age,gender_policy,birthdate_start,birthdate_end,practices_per_week,practice_only,practice_minutes,practice_pairs,import_aliases FROM local_divisions WHERE season_id=? ORDER BY name COLLATE NOCASE,id")?;
    let mut rows = stmt.query([season])?;
    let mut divisions = Vec::new();
    while let Some(r) = rows.next()? {
        divisions.push(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?,"rosterLimits":effective(r.get(2)?)?,
        "min_age":r.get::<_,Option<u8>>(3)?,"max_age":r.get::<_,Option<u8>>(4)?,"gender_policy":r.get::<_,Option<String>>(5)?,"birthdate_start":r.get::<_,Option<String>>(6)?,"birthdate_end":r.get::<_,Option<String>>(7)?,
        "importAliases":serde_json::from_str::<Vec<String>>(&r.get::<_,String>(12)?)?,
        "practices_per_week":r.get::<_,u8>(8)?,"practice_only":r.get::<_,bool>(9)?,"practice_minutes":r.get::<_,Option<u16>>(10)?,"practice_pairs":serde_json::from_str::<Vec<String>>(&r.get::<_,String>(11)?)?}));
    }
    Ok(divisions)
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct AgeBand {
    min_age: Option<u8>,
    max_age: Option<u8>,
    gender_policy: Option<String>,
    birthdate_start: Option<String>,
    birthdate_end: Option<String>,
}

fn validate_band(band: &AgeBand) -> Result<()> {
    if !matches!((band.min_age, band.max_age), (None, None))
        && !matches!((band.min_age,band.max_age),(Some(a),Some(b)) if a>0 && a<=b && b<=25)
    {
        return Err(invalid(
            "Supply both division ages from 1 to 25, in order, or leave both blank.",
        ));
    }
    if band
        .gender_policy
        .as_deref()
        .is_some_and(|v| !matches!(v, "girls" | "boys" | "coed"))
    {
        return Err(invalid("Choose a listed division gender policy."));
    }
    if band.birthdate_start.is_some() != band.birthdate_end.is_some() {
        return Err(invalid(
            "Enter both eligibility dates or leave the window blank.",
        ));
    }
    facilities::date_range(
        band.birthdate_start.as_deref(),
        band.birthdate_end.as_deref(),
    )
}

pub(crate) fn validate_portable_band(value: &Value) -> std::result::Result<(), String> {
    let band: AgeBand = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: The division eligibility is incomplete.")?;
    validate_band(&band).map_err(|error| error.0)
}

pub(super) fn save_age_band(
    db: &Connection,
    season: &str,
    division: &str,
    band: AgeBand,
    revision: i64,
) -> Result<(Value, Value)> {
    validate_band(&band)?;
    let previous=db.query_row("SELECT min_age,max_age,gender_policy,birthdate_start,birthdate_end FROM local_divisions WHERE id=? AND season_id=?",params![id(division)?,season],|r|Ok(AgeBand{min_age:r.get(0)?,max_age:r.get(1)?,gender_policy:r.get(2)?,birthdate_start:r.get(3)?,birthdate_end:r.get(4)?})).optional()?.ok_or_else(||Error("NOT_FOUND: This division does not belong to the selected season.".into()))?;
    if previous.birthdate_start != band.birthdate_start
        || previous.birthdate_end != band.birthdate_end
    {
        season_lifecycle::no_players(db, season)?;
    }
    db.execute("UPDATE local_divisions SET min_age=?,max_age=?,gender_policy=?,birthdate_start=?,birthdate_end=? WHERE id=? AND season_id=?",params![band.min_age,band.max_age,band.gender_policy,band.birthdate_start,band.birthdate_end,division,season])?;
    Ok((
        json!({"divisionId":division,"revision":revision,"band":band}),
        json!({"seasonId":season,"divisionId":division,"before":previous,"after":band}),
    ))
}

pub(super) fn save(
    db: &Connection,
    season: &str,
    division: &str,
    mut limits: RosterLimits,
    clear_play_format: bool,
    format_only: bool,
    revision: i64,
) -> Result<(Value, Value)> {
    limits.validate()?;
    let previous: Option<String> = db
        .query_row(
            "SELECT roster_limits FROM local_divisions WHERE id=? AND season_id=?",
            params![id(division)?, season],
            |r| r.get(0),
        )
        .optional()?
        .ok_or_else(|| {
            Error("NOT_FOUND: This division does not belong to the selected season.".into())
        })?;
    let previous: Option<Value> = previous.as_deref().map(serde_json::from_str).transpose()?;
    let before = match previous.as_ref() {
        Some(value) => stored_limits(value)?,
        None => default_limits(),
    };
    if format_only
        && (limits.min_roster_size != before.min_roster_size
            || limits.max_roster_size != before.max_roster_size
            || limits.target_team_size != before.target_team_size)
    {
        return Err(invalid(
            "A format-only change must keep the current roster sizes.",
        ));
    }
    if clear_play_format && limits.play_format.is_some() {
        return Err(invalid("Choose either a format or the age guideline."));
    }
    if !clear_play_format && limits.play_format.is_none() {
        limits.play_format.clone_from(&before.play_format);
    }
    let configured = previous
        .as_ref()
        .is_some_and(|value| value.get("minRosterSize").is_some());
    let stored = if format_only && !configured {
        limits
            .play_format
            .as_ref()
            .map(|format| json!({"playFormat":format}).to_string())
    } else {
        Some(serde_json::to_string(&limits)?)
    };
    db.execute(
        "UPDATE local_divisions SET roster_limits=? WHERE id=? AND season_id=?",
        params![stored, division, season],
    )?;
    Ok((
        json!({"divisionId":division,"revision":revision,"rosterLimits":limits}),
        json!({"divisionId":division,"before":before,"after":limits}),
    ))
}

pub(crate) fn valid_division_aliases(name: &str, aliases: &[String]) -> bool {
    let mut seen = std::collections::HashSet::new();
    seen.insert(name.to_lowercase());
    aliases.iter().all(|alias| {
        !alias.is_empty()
            && alias.trim() == alias
            && alias.chars().count() <= 160
            && !alias.chars().any(char::is_control)
            && seen.insert(alias.to_lowercase())
    })
}

pub(super) fn rename(
    db: &Connection,
    season: &str,
    division: &str,
    name: &str,
    gender: &str,
    revision: i64,
) -> Result<(Value, Value)> {
    let name = label(name, 160)?;
    if !matches!(gender, "boys" | "girls" | "coed") {
        return Err(invalid("Choose boys, girls or coed."));
    }
    let (prior,previous_gender,stored,mut min_age,mut max_age): (String,Option<String>,String,Option<u8>,Option<u8>) = db.query_row(
        "SELECT name,gender_policy,import_aliases,min_age,max_age FROM local_divisions WHERE id=? AND season_id=?",
        params![id(division)?,season], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?))).optional()?
        .ok_or_else(||Error("NOT_FOUND: Choose a division in this season.".into()))?;
    let key = name.to_lowercase();
    let mut candidates =
        db.prepare("SELECT name FROM local_divisions WHERE season_id=? AND id<>?")?;
    for other in candidates.query_map(params![season, division], |r| r.get::<_, String>(0))? {
        if other?.to_lowercase() == key {
            return Err(Error(
                "CONFLICT: Another division in this season already has that name.".into(),
            ));
        }
    }
    let old_aliases: Vec<String> = serde_json::from_str(&stored)?;
    let mut aliases = old_aliases.clone();
    let old_key = prior.to_lowercase();
    if key != old_key && !aliases.iter().any(|v| v.to_lowercase() == old_key) {
        aliases.push(prior.clone());
    }
    aliases.retain(|v| v.to_lowercase() != key);
    if !valid_division_aliases(&name, &aliases) {
        return Err(invalid(
            "Review this division’s previous import names before renaming it.",
        ));
    }
    if prior != name && (min_age.is_none() || max_age.is_none()) {
        if let Some((lo, hi)) = facility_limits::division_age_range(&prior) {
            min_age = Some(min_age.unwrap_or(lo));
            max_age = Some(max_age.unwrap_or(hi));
            if !matches!((min_age,max_age),(Some(a),Some(b)) if a>0 && a<=b && b<=25) {
                return Err(invalid(
                    "Set a valid age band before renaming this division.",
                ));
            }
        }
    }
    db.execute("UPDATE local_divisions SET name=?,gender_policy=?,import_aliases=?,min_age=?,max_age=? WHERE id=? AND season_id=?",
        params![name,gender,serde_json::to_string(&aliases)?,min_age,max_age,division,season])?;
    Ok((
        json!({"divisionId":division,"name":name,"genderPolicy":gender,"importAliases":aliases,"revision":revision}),
        json!({"seasonId":season,"divisionId":division,"before":{"name":prior,"genderPolicy":previous_gender,"importAliases":old_aliases},"after":{"name":name,"genderPolicy":gender,"importAliases":aliases}}),
    ))
}
