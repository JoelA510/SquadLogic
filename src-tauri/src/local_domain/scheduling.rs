//! A saved review is bound to the season revision at staging. Earlier applied
//! reviews and the before/after receipt survive later edits.
use super::*;
use serde::Serialize;
use std::collections::{HashMap, HashSet};
#[path = "schedule_records.rs"]
mod records;
#[cfg(test)]
#[path = "schedule_tests.rs"]
mod tests;
#[path = "schedule_validation.rs"]
mod validation;

#[derive(Deserialize, Serialize, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Games,
    Practices,
}
impl Kind {
    fn name(self) -> &'static str {
        match self {
            Self::Games => "games",
            Self::Practices => "practices",
        }
    }
}

#[derive(Deserialize, Serialize, Clone)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Game {
    id: String,
    division_id: String,
    home_team_id: String,
    away_team_id: String,
    slot_id: String,
    week_index: u16,
    start: String,
    end: String,
    published: bool,
    scored: bool,
}
#[derive(Deserialize, Serialize, Clone)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Practice {
    id: String,
    division_id: String,
    team_id: String,
    slot_id: String,
    first_date: String,
    last_date: String,
    locked: bool,
}
#[derive(Deserialize, Serialize, Clone)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Shortage {
    id: String,
    division_id: String,
    team_id: Option<String>,
    home_team_id: Option<String>,
    away_team_id: Option<String>,
    week_index: Option<u16>,
    unit_id: Option<String>,
    reason: String,
}
#[derive(Deserialize, Serialize, Clone)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Bye {
    division_id: String,
    team_id: String,
    week_index: u16,
}
#[derive(Deserialize, Serialize, Clone)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Finding {
    code: String,
    slot_id: Option<String>,
    team_id: Option<String>,
    record_id: Option<String>,
}
#[derive(Deserialize, Serialize, Clone)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Review {
    kind: Kind,
    assignments: Vec<Value>,
    unplaced: Vec<Shortage>,
    byes: Vec<Bye>,
    findings: Vec<Finding>,
}

pub(crate) fn validate_portable_schedule_review(value: &Value) -> std::result::Result<(), String> {
    let review: Review = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: Invalid schedule review.")?;
    for row in review.assignments {
        validate_portable_fixture(review.kind.name(), &row, false)?;
    }
    for absence in &review.unplaced {
        for v in [
            Some(&absence.id),
            Some(&absence.division_id),
            absence.team_id.as_ref(),
            absence.home_team_id.as_ref(),
            absence.away_team_id.as_ref(),
        ]
        .into_iter()
        .flatten()
        {
            id(v).map_err(|e| e.0)?;
        }
        label(&absence.reason, 80).map_err(|e| e.0)?;
        if !absence
            .reason
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b == b'-' || b.is_ascii_digit())
        {
            return Err("ARCHIVE_INVALID: Invalid unplaced fixture reason.".into());
        }
        if let Some(unit) = &absence.unit_id {
            label(unit, 96).map_err(|e| e.0)?;
        }
    }
    for bye in review.byes {
        id(&bye.division_id).map_err(|e| e.0)?;
        id(&bye.team_id).map_err(|e| e.0)?;
        if bye.week_index == 0 {
            return Err("ARCHIVE_INVALID: Invalid bye week.".into());
        }
    }
    for finding in review.findings {
        label(&finding.code, 80).map_err(|e| e.0)?;
        if !finding
            .code
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b == b'-')
        {
            return Err("ARCHIVE_INVALID: Invalid schedule finding.".into());
        }
        for v in [finding.team_id, finding.slot_id, finding.record_id]
            .into_iter()
            .flatten()
        {
            id(&v).map_err(|e| e.0)?;
        }
    }
    Ok(())
}

pub(crate) fn validate_portable_fixture(
    kind: &str,
    value: &Value,
    with_score: bool,
) -> std::result::Result<(), String> {
    let error = "ARCHIVE_INVALID: Invalid scheduled assignment.";
    if kind == "games" {
        let mut data = value.clone();
        if with_score {
            if let Some(score) = data.as_object_mut().and_then(|v| v.remove("score")) {
                if !score.is_null()
                    && !(score.as_object().is_some_and(|o| o.len() == 2)
                        && ["homeScore", "awayScore"]
                            .iter()
                            .all(|k| score[k].as_u64().is_some_and(|n| n <= 32767)))
                {
                    return Err(error.into());
                }
            }
        }
        let g: Game = serde_json::from_value(data).map_err(|_| error)?;
        for key in [
            &g.id,
            &g.division_id,
            &g.home_team_id,
            &g.away_team_id,
            &g.slot_id,
        ] {
            id(key).map_err(|e| e.0)?;
        }
        let start = chrono::DateTime::parse_from_rfc3339(&g.start).map_err(|_| error)?;
        let end = chrono::DateTime::parse_from_rfc3339(&g.end).map_err(|_| error)?;
        if start >= end || g.home_team_id == g.away_team_id || g.week_index == 0 {
            return Err(error.into());
        }
    } else if kind == "practices" {
        let p: Practice = serde_json::from_value(value.clone()).map_err(|_| error)?;
        for key in [&p.id, &p.division_id, &p.team_id, &p.slot_id] {
            id(key).map_err(|e| e.0)?;
        }
        facilities::date_range(Some(&p.first_date), Some(&p.last_date)).map_err(|e| e.0)?;
    } else {
        return Err(error.into());
    }
    Ok(())
}

pub(crate) fn validate_restored_schedule(
    db: &Connection,
    league: &str,
    season: &str,
) -> std::result::Result<(), String> {
    let valid = || -> Result<()> {
        if let Some(settings) = seasons::settings(db, season)? {
            seasons::validate_fixture_dates(db, season, &settings)?;
        }
        let facilities = facilities::read(db, league, season, 0)?;
        validation::game_placements(&facilities, &records::saved_games(db, season)?)?;
        validation::practice_placements(&facilities, &records::saved_practices(db, season)?)?;
        Ok(())
    };
    valid().map_err(|error| error.0)
}

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(super) enum Edit {
    Stage {
        review: Review,
    },
    Apply {
        run_id: String,
    },
    MoveGame {
        game_id: String,
        slot_id: String,
    },
    PublishGame {
        game_id: String,
        published: bool,
    },
    ScoreGame {
        game_id: String,
        home_score: Value,
        away_score: Value,
    },
    MovePractice {
        practice_id: String,
        slot_id: String,
        locked: bool,
        first_date: Option<String>,
        last_date: Option<String>,
    },
    DivisionRules {
        division_id: String,
        practices_per_week: u8,
        practice_only: bool,
    },
}

pub(super) fn read(db: &Connection, league: &str, season: &str, revision: i64) -> Result<Value> {
    let games = records::games(db, season)?;
    let practices = records::practices(db, season)?;
    let mut runs = Vec::new();
    let mut staged = json!({"games":null,"practices":null});
    let mut stmt=db.prepare("SELECT id,kind,status,stage_revision,applied_revision,review FROM local_schedule_runs WHERE season_id=? AND league_id=? ORDER BY stage_revision DESC")?;
    let mut entries = stmt.query(params![season, league])?;
    while let Some(row) = entries.next()? {
        let kind: String = row.get(1)?;
        let status: String = row.get(2)?;
        let entry = json!({"id":row.get::<_,String>(0)?,"kind":kind,"status":status,"stageRevision":row.get::<_,i64>(3)?,"appliedRevision":row.get::<_,Option<i64>>(4)?});
        if status == "staged" {
            let mut current = entry.clone();
            current["review"] = serde_json::from_str(&row.get::<_, String>(5)?)?;
            staged[&kind] = current;
        }
        runs.push(entry);
    }
    let mut unplaced = json!({"games":[],"practices":[]});
    let mut byes = json!([]);
    let mut stmt =
        db.prepare("SELECT kind,unplaced,byes FROM local_schedule_exceptions WHERE season_id=?")?;
    let mut rows = stmt.query([season])?;
    while let Some(r) = rows.next()? {
        let k: String = r.get(0)?;
        unplaced[&k] = serde_json::from_str(&r.get::<_, String>(1)?)?;
        if k == "games" {
            byes = serde_json::from_str(&r.get::<_, String>(2)?)?;
        }
    }
    Ok(
        json!({"leagueId":league,"seasonId":season,"revision":revision,"games":games,"practices":practices,"unplaced":unplaced,"byes":byes,"staged":staged,"runs":runs}),
    )
}

pub(super) fn write(
    db: &Connection,
    league: &str,
    season: &str,
    expected: i64,
    edit: Edit,
) -> Result<(Value, Value)> {
    let next = expected + 1;
    match edit {
        Edit::Stage { review } => {
            validation::review(db, league, season, &review)?;
            let kind = review.kind.name();
            let key = Uuid::new_v4().to_string();
            db.execute("UPDATE local_schedule_runs SET status='superseded' WHERE season_id=? AND kind=? AND status='staged'",params![season,kind])?;
            db.execute("INSERT INTO local_schedule_runs(id,league_id,season_id,kind,status,stage_revision,review) VALUES(?,?,?,?,'staged',?,?)",params![key,league,season,kind,next,serde_json::to_string(&review)?])?;
            Ok((
                json!({"revision":next,"runId":key}),
                json!({"seasonId":season,"kind":kind,"after":{"runId":key,"status":"staged"}}),
            ))
        }
        Edit::Apply { run_id } => {
            let (status,staged_at,raw):(String,i64,String)=db.query_row("SELECT status,stage_revision,review FROM local_schedule_runs WHERE id=? AND league_id=? AND season_id=?",params![id(&run_id)?,league,season],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?))).optional()?.ok_or_else(||Error("NOT_FOUND: This schedule review is outside this season.".into()))?;
            if status != "staged" || staged_at != expected {
                return Err(Error("STALE: The schedule inputs changed. Generate and review the current season again.".into()));
            }
            let review: Review = serde_json::from_str(&raw)?;
            validation::review(db, league, season, &review)?;
            let before = records::applied(db, season, review.kind)?;
            records::apply(db, season, &review)?;
            db.execute("UPDATE local_schedule_runs SET status='applied',applied_revision=? WHERE id=? AND season_id=?",params![next,run_id,season])?;
            let after = records::applied(db, season, review.kind)?;
            Ok((
                json!({"revision":next,"runId":run_id}),
                json!({"seasonId":season,"kind":review.kind.name(),"runId":run_id,"before":before,"after":after}),
            ))
        }
        Edit::PublishGame { game_id, published } => {
            let (before, _) = records::game(db, season, &game_id)?;
            db.execute(
                "UPDATE local_games SET published=? WHERE season_id=? AND id=?",
                params![published, season, game_id],
            )?;
            changed(
                next,
                season,
                &game_id,
                json!({"published":before.published}),
                json!({"published":published}),
            )
        }
        Edit::ScoreGame {
            game_id,
            home_score,
            away_score,
        } => {
            let (_, score) = records::game(db, season, &game_id)?;
            let after = if home_score.is_null() && away_score.is_null() {
                db.execute("DELETE FROM local_scores WHERE game_id=?", [&game_id])?;
                Value::Null
            } else {
                let read = |value: &Value| {
                    value
                        .as_i64()
                        .filter(|n| (0..=32767).contains(n))
                        .ok_or_else(|| {
                            invalid(
                                "Enter two nonnegative whole scores up to 32,767, or clear both.",
                            )
                        })
                };
                let home = read(&home_score)?;
                let away = read(&away_score)?;
                db.execute("INSERT INTO local_scores(game_id,home_score,away_score) VALUES(?,?,?) ON CONFLICT(game_id) DO UPDATE SET home_score=excluded.home_score,away_score=excluded.away_score",params![game_id,home,away])?;
                json!({"homeScore":home,"awayScore":away})
            };
            changed(next, season, &game_id, score, after)
        }
        Edit::MoveGame { game_id, slot_id } => {
            records::move_game(db, league, season, &game_id, &slot_id, next)
        }
        Edit::MovePractice {
            practice_id,
            slot_id,
            locked,
            first_date,
            last_date,
        } => records::move_practice(
            db,
            league,
            season,
            &practice_id,
            &slot_id,
            locked,
            first_date,
            last_date,
            next,
        ),
        Edit::DivisionRules {
            division_id,
            practices_per_week,
            practice_only,
        } => {
            if practices_per_week > 7 {
                return Err(invalid("Choose zero to seven practices each week."));
            }
            let before=db.query_row("SELECT practices_per_week,practice_only FROM local_divisions WHERE id=? AND season_id=?",params![id(&division_id)?,season],|r|Ok(json!({"practicesPerWeek":r.get::<_,u8>(0)?,"practiceOnly":r.get::<_,bool>(1)?}))).optional()?.ok_or_else(||Error("NOT_FOUND: The division is outside this season.".into()))?;
            db.execute("UPDATE local_divisions SET practices_per_week=?,practice_only=? WHERE id=? AND season_id=?",params![practices_per_week,practice_only,division_id,season])?;
            changed(
                next,
                season,
                &division_id,
                before,
                json!({"practicesPerWeek":practices_per_week,"practiceOnly":practice_only}),
            )
        }
    }
}

fn changed(
    next: i64,
    season: &str,
    key: &str,
    before: Value,
    after: Value,
) -> Result<(Value, Value)> {
    Ok((
        json!({"id":key,"revision":next}),
        json!({"seasonId":season,"id":key,"before":before,"after":after}),
    ))
}
