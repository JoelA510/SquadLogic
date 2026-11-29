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
    let mut stmt=db.prepare("SELECT id,name,roster_limits FROM local_divisions WHERE season_id=? ORDER BY name COLLATE NOCASE,id")?;
    let mut rows = stmt.query([season])?;
    let mut divisions = Vec::new();
    while let Some(r) = rows.next()? {
        divisions.push(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?,"rosterLimits":effective(r.get(2)?)?}));
    }
    Ok(divisions)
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
