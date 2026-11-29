use super::{facilities, id, invalid, Error, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Conditions {
    weekdays: Option<Vec<String>>,
    start_minutes: Option<Vec<u16>>,
    venue_ids: Option<Vec<String>>,
    #[serde(default)]
    keep_weekday: bool,
    #[serde(default)]
    keep_start: bool,
    #[serde(default)]
    keep_venue: bool,
    coach_priority: Option<String>,
    effective_from: Option<String>,
    effective_to: Option<String>,
}

fn dimension<T: Eq + std::hash::Hash>(
    set: Option<&Vec<T>>,
    keep: bool,
    limit: usize,
) -> Result<bool> {
    if let Some(s) = set {
        if keep
            || s.is_empty()
            || s.len() > limit
            || s.iter().collect::<HashSet<_>>().len() != s.len()
        {
            return Err(invalid("Choose distinct values or keep the existing value for each practice preference condition."));
        }
    }
    Ok(set.is_some() || keep)
}
impl Conditions {
    fn validate_shape(&self) -> Result<()> {
        let dimensions = [
            dimension(self.weekdays.as_ref(), self.keep_weekday, 7)?,
            dimension(self.start_minutes.as_ref(), self.keep_start, 1440)?,
            dimension(self.venue_ids.as_ref(), self.keep_venue, 10000)?,
        ];
        if !dimensions.contains(&true)
            || self.weekdays.iter().flatten().any(|v| {
                !matches!(
                    v.as_str(),
                    "SUN" | "MON" | "TUE" | "WED" | "THU" | "FRI" | "SAT"
                )
            })
            || self.start_minutes.iter().flatten().any(|n| *n >= 1440)
            || self
                .coach_priority
                .as_deref()
                .is_some_and(|p| !matches!(p, "low" | "medium" | "high"))
        {
            return Err(invalid("Choose a valid weekday, start time, venue, or keep-current condition and a known priority."));
        }
        facilities::date_range(self.effective_from.as_deref(), self.effective_to.as_deref())?;
        for venue in self.venue_ids.iter().flatten() {
            id(venue)?;
        }
        Ok(())
    }
    fn validate(&self, db: &Connection, league: &str) -> Result<()> {
        self.validate_shape()?;
        for area in self.venue_ids.iter().flatten() {
            if !db.query_row(
                "SELECT EXISTS(SELECT 1 FROM local_locations WHERE id=? AND league_id=?)",
                params![id(area)?, league],
                |r| r.get::<_, bool>(0),
            )? {
                return Err(invalid(
                    "A practice preference names a venue outside this league.",
                ));
            }
        }
        Ok(())
    }
}
pub(super) fn validate_portable(value: &Value) -> Result<()> {
    let conditions: Conditions = serde_json::from_value(value.clone())?;
    conditions.validate_shape()
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Rule {
    id: String,
    team_id: String,
    coach_id: String,
    level: String,
    #[serde(flatten)]
    conditions: Conditions,
}
#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
pub(super) enum Change {
    Add { rule: Rule },
    Edit { rule: Rule },
    Import { rules: Vec<Rule> },
    Remove { id: String },
    DecideMust { id: String, decision: String },
}
impl Change {
    pub(super) fn token(
        &self,
        profile: &str,
        league: &str,
        season: &str,
        revision: i64,
    ) -> Result<String> {
        Ok(format!(
            "{:x}",
            Sha256::digest(serde_json::to_vec(&(
                "practicePreferences",
                profile,
                league,
                season,
                revision,
                self
            ))?)
        ))
    }
}
fn record(row: &rusqlite::Row<'_>) -> rusqlite::Result<Value> {
    let text: String = row.get(3)?;
    let mut out = serde_json::from_str::<Conditions>(&text)
        .and_then(serde_json::to_value)
        .map_err(|err| {
            rusqlite::Error::FromSqlConversionFailure(3, rusqlite::types::Type::Text, Box::new(err))
        })?;
    for (i, key) in [
        "id",
        "teamId",
        "coachId",
        "",
        "level",
        "requestedLevel",
        "mustDecision",
        "status",
        "source",
        "createdBy",
        "createdAt",
        "modifiedBy",
        "modifiedAt",
    ]
    .iter()
    .enumerate()
    {
        if !key.is_empty() {
            out[*key] = json!(row.get::<_, Option<String>>(i)?);
        }
    }
    Ok(out)
}
pub(super) fn read(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut q=db.prepare("SELECT id,team_id,coach_id,conditions,level,requested_level,must_decision,status,source,created_by,created_at,modified_by,modified_at FROM local_practice_preferences WHERE season_id=? ORDER BY created_at,id")?;
    let rows = q
        .query_map([season], record)?
        .collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}
fn require_current<'a>(prior: &'a HashMap<&str, &Value>, key: &str) -> Result<&'a Value> {
    let row = prior.get(id(key)?).copied().ok_or_else(|| {
        Error("NOT_FOUND: This practice preference is outside the selected season.".into())
    })?;
    if row["status"] != "in_force" {
        return Err(invalid(
            "Only a practice preference currently in force can change.",
        ));
    }
    Ok(row)
}
fn put(
    db: &Connection,
    profile: &str,
    league: &str,
    season: &str,
    r: &Rule,
    existing: Option<&Value>,
    source: &str,
) -> Result<()> {
    id(&r.id)?;
    id(&r.team_id)?;
    id(&r.coach_id)?;
    if !matches!(r.level.as_str(), "prefer" | "must") {
        return Err(invalid("Choose prefer or must for the practice rule."));
    }
    r.conditions.validate(db, league)?;
    let asked = r.level == "must";
    let imported = source == "import";
    let effective = if imported { "prefer" } else { r.level.as_str() };
    let prior_must = existing.is_some_and(|old| old["requestedLevel"] == "must");
    let requested = if asked || prior_must {
        "must"
    } else {
        "prefer"
    };
    let decision = if asked && imported {
        Some("pending")
    } else if asked {
        Some("accepted")
    } else if prior_must {
        Some("kept_prefer")
    } else {
        None
    };
    let data = serde_json::to_string(&r.conditions)?;
    if let Some(old) = existing {
        if old["coachId"] != r.coach_id || old["teamId"] != r.team_id {
            return Err(invalid(
                "An existing practice preference must retain its team and requesting coach.",
            ));
        }
        db.execute("UPDATE local_practice_preferences SET conditions=?,level=?,requested_level=?,must_decision=?,modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=?",params![data,effective,requested,decision,profile,r.id,season])?;
    } else {
        let assigned:bool=db.query_row("SELECT EXISTS(SELECT 1 FROM local_team_coaches a JOIN local_teams t ON t.id=a.team_id JOIN local_divisions d ON d.id=t.division_id JOIN local_coaches c ON c.id=a.coach_id WHERE t.id=? AND c.id=? AND d.season_id=? AND c.season_id=d.season_id AND c.status<>'inactive')",params![r.team_id,r.coach_id,season],|row|row.get(0))?;
        if !assigned {
            return Err(invalid(
                "Choose a current lead or assistant coach of this team in the selected season.",
            ));
        }
        if db
            .query_row(
                "SELECT 1 FROM local_practice_preferences WHERE id=?",
                [&r.id],
                |x| x.get::<_, i32>(0),
            )
            .optional()?
            .is_some()
        {
            return Err(invalid(
                "A practice preference with this identity already exists.",
            ));
        }
        db.execute("INSERT INTO local_practice_preferences(id,season_id,team_id,coach_id,conditions,level,requested_level,must_decision,status,source,created_by,modified_by) VALUES(?,?,?,?,?,?,?,?,'in_force',?,?,?)",params![r.id,season,r.team_id,r.coach_id,data,effective,requested,decision,source,profile,profile])?;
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
    let original = read(db, season)?;
    let prior: HashMap<_, _> = original
        .iter()
        .map(|v| (v["id"].as_str().unwrap(), v))
        .collect();
    match change {
        Change::Add { rule } => put(db, profile, league, season, rule, None, "admin")?,
        Change::Edit { rule } => put(
            db,
            profile,
            league,
            season,
            rule,
            Some(require_current(&prior, &rule.id)?),
            "admin",
        )?,
        Change::Remove { id: key } => {
            require_current(&prior, key)?;
            db.execute("UPDATE local_practice_preferences SET status='removed',modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=?",params![profile,key,season])?;
        }
        Change::DecideMust { id: key, decision } => {
            let prior = require_current(&prior, key)?;
            if prior["mustDecision"] != "pending" {
                return Err(invalid(
                    "Only a pending requested must can receive a decision.",
                ));
            }
            let (effective, decided) = match decision.as_str() {
                "accept" => ("must", "accepted"),
                "keep_prefer" => ("prefer", "kept_prefer"),
                _ => return Err(invalid("Choose accept or keep as a preference.")),
            };
            db.execute("UPDATE local_practice_preferences SET level=?,must_decision=?,modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=?",params![effective,decided,profile,key,season])?;
        }
        Change::Import { rules } => {
            if rules.is_empty() || rules.len() > 10000 {
                return Err(invalid(
                    "Choose between one and 10,000 practice preference rules.",
                ));
            }
            let teams: HashSet<_> = rules.iter().map(|r| r.team_id.as_str()).collect();
            for team in teams {
                db.execute("UPDATE local_practice_preferences SET status='replaced',modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE season_id=? AND team_id=? AND source='import' AND status='in_force'",params![profile,season,team])?;
            }
            for rule in rules {
                put(db, profile, league, season, rule, None, "import")?;
            }
        }
    }
    let changes: Vec<_> = read(db, season)?
        .into_iter()
        .filter_map(|after| {
            let before = prior.get(after["id"].as_str().unwrap()).copied();
            (before != Some(&after))
                .then(|| json!({"id":after["id"],"before":before,"after":after}))
        })
        .collect();
    Ok((
        json!({"revision":revision,"changes":changes}),
        json!({"action":"practice.preferences_changed","seasonId":season,"rules":changes}),
    ))
}
