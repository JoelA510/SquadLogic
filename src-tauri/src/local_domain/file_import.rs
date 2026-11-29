use super::*;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
#[path = "file_import_history.rs"]
mod history;
#[path = "file_import_rows.rs"]
mod rows;

#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub(super) enum Kind {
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
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Entity {
    kind: String,
    key: String,
    name: String,
    parent: Option<String>,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GameRow {
    row: u32,
    division: String,
    home: String,
    away: String,
    field: Option<String>,
    external_ref: Option<String>,
    date: String,
    start_time: Option<String>,
    end_time: Option<String>,
    week: u16,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PracticeRow {
    row: u32,
    team: Option<String>,
    division: Option<String>,
    field: String,
    subunit: Option<String>,
    day: String,
    start_time: String,
    end_time: String,
    capacity: u16,
    first_date: String,
    last_date: String,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Plan {
    kind: Kind,
    entities: Vec<Entity>,
    games: Vec<GameRow>,
    practices: Vec<PracticeRow>,
}
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Report {
    created: usize,
    updated: usize,
    unchanged: usize,
    open: usize,
    refused: usize,
    unplaced: usize,
    entities: usize,
    slots: usize,
    changes: Vec<Value>,
    warnings: Vec<Value>,
}
pub(super) fn token(
    p: &Plan,
    profile: &str,
    league: &str,
    season: &str,
    revision: i64,
) -> Result<String> {
    Ok(format!(
        "{:x}",
        Sha256::digest(serde_json::to_vec(&(
            "schedule-file-v1",
            profile,
            league,
            season,
            revision,
            p
        ))?)
    ))
}
fn ref_id<'a>(r: &'a str, map: &'a HashMap<String, String>) -> Result<&'a str> {
    if let Some(k) = map.get(r) {
        return Ok(k);
    }
    id(r)
}
fn entity_ref(refs: &HashMap<String, String>, entity: &Entity) -> Result<String> {
    Ok(ref_id(
        entity
            .parent
            .as_deref()
            .ok_or_else(|| invalid("A mapped record is missing its parent."))?,
        refs,
    )?
    .to_owned())
}
fn facility(
    db: &Connection,
    league: &str,
    season: &str,
    record: Value,
    rev: i64,
) -> Result<String> {
    let (written, _) = facilities::save(db, league, season, serde_json::from_value(record)?, rev)?;
    Ok(written["id"].as_str().unwrap().into())
}
fn ensure_division(db: &Connection, s: &str, d: &str) -> Result<()> {
    if !db.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_divisions WHERE id=? AND season_id=?)",
        params![id(d)?, s],
        |r| r.get::<_, bool>(0),
    )? {
        return Err(invalid("The mapped division is outside this season."));
    }
    Ok(())
}
fn team(db: &Connection, s: &str, d: &str, t: &str) -> Result<bool> {
    db.query_row("SELECT t.is_external FROM local_teams t JOIN local_divisions d ON d.id=t.division_id WHERE d.season_id=? AND d.id=? AND t.id=?",params![s,id(d)?,id(t)?],|row|row.get(0)).optional()?.ok_or_else(||invalid("The selected team belongs to another division or season."))
}
fn make_entities(
    db: &Connection,
    l: &str,
    s: &str,
    rev: i64,
    plan: &Plan,
    report: &mut Report,
) -> Result<HashMap<String, String>> {
    let mut needed = HashSet::new();
    for game in &plan.games {
        for value in [
            Some(&game.division),
            Some(&game.home),
            Some(&game.away),
            game.field.as_ref(),
        ]
        .into_iter()
        .flatten()
        {
            needed.insert(value.as_str());
        }
    }
    for practice in &plan.practices {
        for value in [
            practice.division.as_ref(),
            practice.team.as_ref(),
            Some(&practice.field),
            practice.subunit.as_ref(),
        ]
        .into_iter()
        .flatten()
        {
            needed.insert(value.as_str());
        }
    }
    // Parent references only become valid from a referenced child, in reverse creation order.
    for entity in plan.entities.iter().rev() {
        if !needed.contains(entity.key.as_str()) {
            return Err(invalid("A proposed record is unused by any accepted row."));
        }
        if let Some(parent) = &entity.parent {
            needed.insert(parent);
        }
    }
    let mut refs = HashMap::new();
    for entity in &plan.entities {
        if !entity.key.starts_with("new:")
            || entity.key.len() > 2050
            || refs.contains_key(&entity.key)
        {
            return Err(invalid(
                "A proposed record has an invalid or repeated mapping key.",
            ));
        }
        let name = label(&entity.name, 160)?;
        let result = match entity.kind.as_str() {
            "division" => {
                let key = Uuid::new_v4().to_string();
                db.execute(
                    "INSERT INTO local_divisions(id,season_id,name) VALUES(?,?,?)",
                    params![key, s, name],
                )?;
                key
            }
            "venue" => facility(
                db,
                l,
                s,
                json!({"kind":"location","name":name,"lighting_available":null}),
                rev,
            )?,
            "field" => facility(
                db,
                l,
                s,
                json!({"kind":"field","name":name,"location_id":entity_ref(&refs,entity)?,"supports_halves":false,"active":true,"priority_rating":1}),
                rev,
            )?,
            "subunit" => {
                let field = entity_ref(&refs, entity)?;
                if !matches!(name, "Full" | "Half A" | "Half B") {
                    return Err(invalid(
                        "Map this surface to a whole field, Half A or Half B.",
                    ));
                }
                let raw: String = db
                    .query_row(
                        "SELECT data FROM local_fields WHERE id=? AND league_id=?",
                        params![field, l],
                        |r| r.get(0),
                    )
                    .optional()?
                    .ok_or_else(|| invalid("The field is outside this league."))?;
                if name != "Full" {
                    let mut rec: Value = serde_json::from_str(&raw)?;
                    rec["supports_halves"] = json!(true);
                    facility(db, l, s, rec, rev)?;
                }
                db.query_row(
                    "SELECT id FROM local_field_subunits WHERE field_id=? AND label=? AND active=1",
                    params![field, name],
                    |r| r.get(0),
                )
                .optional()?
                .ok_or_else(|| invalid("The subfield could not be created."))?
            }
            "team" | "outside" => {
                let division = entity_ref(&refs, entity)?;
                ensure_division(db, s, &division)?;
                if db.query_row("SELECT EXISTS(SELECT 1 FROM local_teams WHERE division_id=? AND name=? COLLATE NOCASE)",params![division,name],|r|r.get::<_,bool>(0))?{return Err(invalid("This name already belongs to a team in the selected division. Map the record explicitly."));}
                let key = Uuid::new_v4().to_string();
                db.execute("INSERT INTO local_teams(id,division_id,name,locked,is_external) VALUES(?,?,?,0,?)",params![key,division,name,entity.kind=="outside"])?;
                key
            }
            _ => return Err(invalid("This kind of mapping is not supported.")),
        };
        refs.insert(entity.key.clone(), result);
        report.entities += 1;
    }
    Ok(refs)
}
pub(super) fn run(
    db: &Connection,
    profile: &str,
    l: &str,
    s: &str,
    rev: i64,
    p: &Plan,
    save: bool,
) -> Result<Value> {
    let n = p.games.len() + p.practices.len();
    if !(1..=10000).contains(&n)
        || p.entities.len() > 10000
        || (p.kind == Kind::Games && !p.practices.is_empty())
        || (p.kind == Kind::Practices && !p.games.is_empty())
    {
        return Err(invalid(
            "Choose one to 10,000 accepted rows of one schedule type.",
        ));
    }
    let before = if save {
        Some(history::capture(db, l, s)?)
    } else {
        None
    };
    let mut report = Report::default();
    let refs = make_entities(db, l, s, rev, p, &mut report)?;
    let mut data = facilities::read(db, l, s, rev)?;
    let mut row_numbers = HashSet::new();
    let mut used_games = HashSet::new();
    for g in &p.games {
        if g.row == 0 || !row_numbers.insert(g.row) {
            return Err(invalid("An import row number repeats."));
        }
        rows::save_game(
            db,
            l,
            s,
            rev,
            g,
            &refs,
            &mut data,
            &mut report,
            &mut used_games,
        )?;
    }
    for practice in &p.practices {
        if practice.row == 0 || !row_numbers.insert(practice.row) {
            return Err(invalid("An import row number repeats."));
        }
        rows::save_practice(db, l, s, rev, practice, &refs, &mut data, &mut report)?;
    }
    let mut result = serde_json::to_value(&report)?;
    result["revision"] = json!(rev);
    if let Some(before) = before {
        let after = history::capture(db, l, s)?;
        let journal = history::delta(&before, &after);
        let key = Uuid::new_v4().to_string();
        result["jobId"] = json!(key);
        db.execute("INSERT INTO local_schedule_file_jobs(id,league_id,season_id,kind,status,applied_revision,created_by,receipt,journal) VALUES(?,?,?,?,'applied',?,?,?,?)",params![key,l,s,p.kind.name(),rev,profile,result.to_string(),serde_json::to_string(&journal)?])?;
    }
    Ok(result)
}
pub(super) fn list(db: &Connection, l: &str, s: &str, rev: i64) -> Result<Value> {
    let mut q=db.prepare("SELECT id,kind,status,applied_revision,rolled_back_revision,created_by,created_at,receipt FROM local_schedule_file_jobs WHERE league_id=? AND season_id=? ORDER BY applied_revision DESC")?;
    let mut rows = q.query(params![l, s])?;
    let mut jobs = Vec::new();
    while let Some(row) = rows.next()? {
        let receipt: Value = serde_json::from_str(&row.get::<_, String>(7)?)?;
        jobs.push(json!({"id":row.get::<_,String>(0)?,"kind":row.get::<_,String>(1)?,"status":row.get::<_,String>(2)?,"appliedRevision":row.get::<_,i64>(3)?,"rolledBackRevision":row.get::<_,Option<i64>>(4)?,"actor":row.get::<_,String>(5)?,"at":row.get::<_,String>(6)?,"created":receipt["created"],"updated":receipt["updated"],"unchanged":receipt["unchanged"]}));
    }
    Ok(json!({"leagueId":l,"seasonId":s,"revision":rev,"jobs":jobs}))
}
pub(super) fn rollback(db: &Connection, l: &str, s: &str, rev: i64, job: &str) -> Result<Value> {
    let(status,data):(String,String)=db.query_row("SELECT status,journal FROM local_schedule_file_jobs WHERE id=? AND league_id=? AND season_id=?",params![id(job)?,l,s],|r|Ok((r.get(0)?,r.get(1)?))).optional()?.ok_or_else(||invalid("This schedule import is outside the selected season."))?;
    if status != "applied" {
        return Err(invalid("This import has already been rolled back."));
    }
    history::undo(db, l, s, &history::decode(serde_json::from_str(&data)?)?)?;
    db.execute(
        "UPDATE local_schedule_file_jobs SET status='rolledBack',rolled_back_revision=? WHERE id=?",
        params![rev, job],
    )?;
    Ok(json!({"jobId":job,"revision":rev}))
}

pub(super) fn validate_journal(
    db: &Connection,
    league: &str,
    season: &str,
    raw: &Value,
) -> Result<()> {
    let entries = history::decode(raw.clone())?;
    history::validate(db, league, season, &entries)
}

pub(super) fn retained_file_bookings(
    db: &Connection,
    league: &str,
    season: &str,
) -> Result<std::collections::HashSet<String>> {
    history::retained_bookings(db, league, season)
}
