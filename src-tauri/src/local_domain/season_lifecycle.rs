use super::*;
#[cfg(test)]
#[path = "season_lifecycle_tests.rs"]
mod tests;
use chrono::{Datelike, NaiveDate};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Cutoff {
    mode: String,
    month: Option<u8>,
    day: Option<u8>,
}
impl Cutoff {
    pub(super) fn validate(&self) -> Result<()> {
        match self.mode.as_str() {
            "birth_year" | "school_year_aug_jul" if self.month.is_none() && self.day.is_none() => {
                Ok(())
            }
            "custom"
                if self.month.zip(self.day).is_some_and(|(m, d)| {
                    NaiveDate::from_ymd_opt(2000, m.into(), d.into()).is_some()
                }) =>
            {
                Ok(())
            }
            _ => Err(invalid(
                "Choose a preset or a real month and day for the custom age cutoff.",
            )),
        }
    }
}
pub(super) fn cutoff(
    db: &Connection,
    s: &str,
    next: Cutoff,
    revision: i64,
) -> Result<(Value, Value)> {
    next.validate()?;
    let (mode,month,day,status):(String,Option<u8>,Option<u8>,String)=db.query_row("SELECT age_cutoff_mode,age_cutoff_month,age_cutoff_day,status FROM local_seasons WHERE id=?",[s],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?)))?;
    if (mode.as_str(), month, day) != (next.mode.as_str(), next.month, next.day) {
        if status != "draft" {
            return Err(Error(
                "LOCKED: Age cutoffs can be changed on a draft season only.".into(),
            ));
        }
        no_players(db, s)?;
        db.execute("UPDATE local_seasons SET age_cutoff_mode=?,age_cutoff_month=?,age_cutoff_day=? WHERE id=?",params![next.mode,next.month,next.day,s])?;
    }
    Ok((
        json!({"seasonId":s,"revision":revision}),
        json!({"action":"season.cutoff_changed","seasonId":s,"before":{"mode":mode,"month":month,"day":day},"after":next}),
    ))
}
pub(super) fn no_players(db: &Connection, s: &str) -> Result<()> {
    if db.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_players WHERE season_id=?)",
        [s],
        |r| r.get::<_, bool>(0),
    )? {
        return Err(Error("LOCKED: Players already have natural ages under this season’s registration rules. Set a new rule in a new draft season.".into()));
    }
    Ok(())
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Rollover {
    season_name: String,
    season_year: i32,
    start_date: Option<String>,
    end_date: Option<String>,
}
fn token(profile: &str, l: &str, s: &str, r: i64, details: &Value) -> Result<String> {
    Ok(format!(
        "{:x}",
        Sha256::digest(serde_json::to_vec(&(
            "season-lifecycle-v1",
            profile,
            l,
            s,
            r,
            details
        ))?)
    ))
}
fn require_token(receipt: &Value, expected: &str) -> Result<()> {
    if receipt["previewToken"] != expected {
        return Err(Error(
            "STALE: Review these season changes again before confirming.".into(),
        ));
    }
    Ok(())
}
fn shifted(value: Option<&str>, years: i32) -> Result<Option<String>> {
    let Some(value) = value else { return Ok(None) };
    let date = NaiveDate::parse_from_str(value, "%Y-%m-%d")
        .map_err(|_| invalid("A division has an invalid eligibility window."))?;
    let year = date.year() + years;
    let shifted = date
        .with_year(year)
        .or_else(|| {
            if date.month() == 2 && date.day() == 29 {
                NaiveDate::from_ymd_opt(year, 2, 28)
            } else {
                None
            }
        })
        .ok_or_else(|| {
            invalid("The shifted eligibility date is outside the supported calendar.")
        })?;
    Ok(Some(shifted.to_string()))
}
pub(super) fn preview_rollover(
    db: &Connection,
    profile: &str,
    l: &str,
    s: &str,
    r: i64,
    opt: &Rollover,
) -> Result<Value> {
    scope(db, profile, l, r)?;
    let source = seasons::for_read(db, profile, l, Some(s))?;
    let name = label(&opt.season_name, 160)?;
    if !(1900..=2200).contains(&opt.season_year) {
        return Err(invalid("Choose a valid season year."));
    }
    facilities::date_range(opt.start_date.as_deref(), opt.end_date.as_deref())?;
    if db.query_row("SELECT EXISTS(SELECT 1 FROM local_seasons WHERE league_id=? AND name=? COLLATE NOCASE AND season_year=?)",params![l,name,opt.season_year],|r|r.get::<_,bool>(0))?{return Err(Error("CONFLICT: A season with this name and year already belongs to the league.".into()));}
    let delta = opt.season_year - source["seasonYear"].as_i64().unwrap() as i32;
    let divisions=division_rules::read(db,s)?.iter().map(|row|Ok(json!({"name":row["name"],"birthdateStart":shifted(row["birthdate_start"].as_str(),delta)?,"birthdateEnd":shifted(row["birthdate_end"].as_str(),delta)?,"rosterLimits":row["rosterLimits"],"importAliases":row["importAliases"],"minAge":row["min_age"],"maxAge":row["max_age"],"genderPolicy":row["gender_policy"],"practicesPerWeek":row["practices_per_week"],"practiceOnly":row["practice_only"],"practiceMinutes":row["practice_minutes"],"practicePairs":row["practice_pairs"]}))).collect::<Result<Vec<_>>>()?;
    let count =
        |sql: &str, param: &str| -> Result<i64> { Ok(db.query_row(sql, [param], |r| r.get(0))?) };
    let mut shared = json!({"venues":count("SELECT count(*) FROM local_locations WHERE league_id=?",l)?,"fields":count("SELECT count(*) FROM local_fields WHERE league_id=?",l)?});
    let mut excluded = json!({});
    for (key, table) in [
        ("players", "local_players"),
        ("coaches", "local_coaches"),
        ("practices", "local_practices"),
        ("games", "local_games"),
        ("practiceSlots", "local_practice_slots"),
        ("gameSlots", "local_game_slots"),
        ("blackouts", "local_blackouts"),
    ] {
        excluded[key] = json!(count(
            &format!("SELECT count(*) FROM {table} WHERE season_id=?"),
            s
        )?);
    }
    for (key, table) in [
        ("practiceSlots", "local_practice_slots"),
        ("gameSlots", "local_game_slots"),
        ("blackouts", "local_blackouts"),
    ] {
        shared[key]=json!(count(&format!("SELECT count(*) FROM {table} t JOIN local_availability_scope a ON a.resource_id=t.id WHERE t.league_id=? AND a.mode='organization'"),l)?);
        excluded[key]=json!(count(&format!("SELECT count(*) FROM {table} t WHERE {} AND NOT EXISTS(SELECT 1 FROM local_availability_scope a WHERE a.resource_id=t.id AND a.mode='organization')",availability::predicate("t","?1")),s)?);
    }
    excluded["teams"]=json!(count("SELECT count(*) FROM local_teams t JOIN local_divisions d ON t.division_id=d.id WHERE d.season_id=?",s)?);
    excluded["gameScores"]=json!(count("SELECT count(*) FROM local_scores x JOIN local_games g ON g.id=x.game_id WHERE g.season_id=?",s)?);
    for (kind, label) in [("games", "gameTbd"), ("practices", "practiceTbd")] {
        let n:Option<i64>=db.query_row("SELECT json_array_length(unplaced) FROM local_schedule_exceptions WHERE season_id=? AND kind=?",params![s,kind],|r|r.get(0)).optional()?;
        excluded[label] = json!(n.unwrap_or(0));
    }
    let mut v = json!({"source":{"id":s,"name":source["seasonName"]},"draft":{"name":name,"seasonYear":opt.season_year,"startDate":opt.start_date,"endDate":opt.end_date,"timeZone":source["timeZone"],"ageCutoffMode":source["ageCutoffMode"],"ageCutoffMonth":source["ageCutoffMonth"],"ageCutoffDay":source["ageCutoffDay"]},"divisions":divisions,"shared":shared,"excluded":excluded,"revision":r});
    v["previewToken"] = json!(token(profile, l, s, r, &v)?);
    Ok(v)
}
pub(super) fn rollover(
    db: &Connection,
    profile: &str,
    l: &str,
    s: &str,
    r: i64,
    opt: Rollover,
    expected: &str,
) -> Result<(Value, Value)> {
    let preview = preview_rollover(db, profile, l, s, r, &opt)?;
    require_token(&preview, expected)?;
    let (receipt, _) = seasons::create(db, l, &opt.season_name, opt.season_year, r + 1)?;
    let target = receipt["seasonId"].as_str().unwrap().to_owned();
    db.execute("UPDATE local_seasons SET time_zone=?,start_date=?,end_date=?,age_cutoff_mode=?,age_cutoff_month=?,age_cutoff_day=? WHERE id=?",params![preview["draft"]["timeZone"].as_str(),opt.start_date,opt.end_date,preview["draft"]["ageCutoffMode"].as_str(),preview["draft"]["ageCutoffMonth"].as_i64(),preview["draft"]["ageCutoffDay"].as_i64(),target])?;
    for d in preview["divisions"].as_array().unwrap() {
        db.execute("INSERT INTO local_divisions(id,season_id,name,roster_limits,min_age,max_age,gender_policy,birthdate_start,birthdate_end,practices_per_week,practice_only,practice_minutes,practice_pairs,import_aliases) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",params![Uuid::new_v4().to_string(),target,d["name"].as_str(),d["rosterLimits"].to_string(),d["minAge"].as_i64(),d["maxAge"].as_i64(),d["genderPolicy"].as_str(),d["birthdateStart"].as_str(),d["birthdateEnd"].as_str(),d["practicesPerWeek"].as_i64(),d["practiceOnly"].as_bool(),d["practiceMinutes"].as_i64(),d["practicePairs"].to_string(),d.get("importAliases").cloned().unwrap_or_else(||json!([])).to_string()])?;
    }
    Ok((
        receipt,
        json!({"action":"season.created_from","seasonId":target,"sourceSeasonId":s,"after":preview}),
    ))
}
pub(super) fn preview_activation(
    db: &Connection,
    profile: &str,
    l: &str,
    s: &str,
    r: i64,
) -> Result<Value> {
    let selected = scope(db, profile, l, r)?;
    if selected != s {
        return Err(Error(
            "STALE: Open the draft you want to activate and review it again.".into(),
        ));
    }
    let target = seasons::for_read(db, profile, l, Some(s))?;
    if target["status"] != "draft" {
        return Err(Error(
            "LOCKED: Only a draft season can be activated.".into(),
        ));
    }
    if seasons::settings(db, s)?.is_none() {
        return Err(invalid(
            "Save both season dates and a valid time zone before activation.",
        ));
    }
    let previous = db
        .query_row(
            "SELECT id,name FROM local_seasons WHERE league_id=? AND status='active'",
            [l],
            |r| Ok(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?})),
        )
        .optional()?;
    let mut v =
        json!({"target":{"id":s,"name":target["seasonName"]},"previous":previous,"revision":r});
    v["previewToken"] = json!(token(profile, l, s, r, &v)?);
    Ok(v)
}
pub(super) fn activate(
    db: &Connection,
    profile: &str,
    l: &str,
    s: &str,
    r: i64,
    expected: &str,
) -> Result<(Value, Value)> {
    let preview = preview_activation(db, profile, l, s, r)?;
    require_token(&preview, expected)?;
    db.execute(
        "UPDATE local_seasons SET status='completed',status_inferred=0 WHERE league_id=? AND status='active'",
        [l],
    )?;
    db.execute(
        "UPDATE local_seasons SET status='active',status_inferred=0 WHERE id=? AND league_id=? AND status='draft'",
        params![s, l],
    )?;
    Ok((
        json!({"seasonId":s,"revision":r+1}),
        json!({"action":"season.activated","seasonId":s,"before":preview["previous"],"after":preview["target"]}),
    ))
}
