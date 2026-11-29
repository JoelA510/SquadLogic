use super::*;
use serde::Serialize;

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct RosterLimits {
    min_roster_size: u32,
    max_roster_size: u32,
    target_team_size: u32,
}

impl RosterLimits {
    fn validate(&self) -> Result<()> {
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

pub(crate) fn validate_portable_limits(value: &Value) -> std::result::Result<(), String> {
    let limits: RosterLimits = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: A division has unknown roster limits.")?;
    limits.validate().map_err(|error| error.0)
}

// The same initial values as packages/core/src/rosterSizing.js::DEFAULT_ROSTER_LIMITS.
// An unconfigured division stores NULL; no rewrite of existing teams is required.
fn effective(stored: Option<String>) -> Result<RosterLimits> {
    let limits = match stored {
        Some(s) => serde_json::from_str(&s)?,
        None => RosterLimits {
            min_roster_size: 10,
            max_roster_size: 14,
            target_team_size: 12,
        },
    };
    limits.validate()?;
    Ok(limits)
}

pub(super) fn read(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut stmt=db.prepare("SELECT id,name,roster_limits,min_age,max_age,gender_policy,birthdate_start,birthdate_end,practices_per_week,practice_only,practice_minutes,practice_pairs FROM local_divisions WHERE season_id=? ORDER BY name COLLATE NOCASE,id")?;
    let mut rows = stmt.query([season])?;
    let mut divisions = Vec::new();
    while let Some(r) = rows.next()? {
        divisions.push(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?,"rosterLimits":effective(r.get(2)?)?,
        "min_age":r.get::<_,Option<u8>>(3)?,"max_age":r.get::<_,Option<u8>>(4)?,"gender_policy":r.get::<_,Option<String>>(5)?,"birthdate_start":r.get::<_,Option<String>>(6)?,"birthdate_end":r.get::<_,Option<String>>(7)?,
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
    limits: RosterLimits,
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
    let before = effective(previous)?;
    db.execute(
        "UPDATE local_divisions SET roster_limits=? WHERE id=? AND season_id=?",
        params![serde_json::to_string(&limits)?, division, season],
    )?;
    Ok((
        json!({"divisionId":division,"revision":revision,"rosterLimits":limits}),
        json!({"divisionId":division,"before":before,"after":limits}),
    ))
}
