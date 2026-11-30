use super::model::{Content, Record, Result, INVALID};
use super::store::db;
use rusqlite::{params, Connection};
use serde_json::Value;
use sha2::{Digest, Sha256};
use uuid::Uuid;

mod evaluations;
pub(super) mod facilities;
mod generated_games;
mod generated_practices;
mod generated_teams;
pub(super) mod historical_games;
pub(crate) mod history;
pub(super) mod registrations;
pub(super) mod removed_coach;
pub(super) mod reports;
pub(super) mod scheduler;
pub(super) mod types;
pub(super) use types::*;

pub fn install(conn: &Connection) -> Result<()> {
    db(conn.execute_batch("CREATE TABLE local_operation_receipts(id TEXT PRIMARY KEY,league_id TEXT NOT NULL REFERENCES local_leagues(id),season_id TEXT REFERENCES local_seasons(id),receipt TEXT NOT NULL);
    CREATE INDEX local_operation_season ON local_operation_receipts(league_id,season_id);
    CREATE TABLE local_removed_coaches(id TEXT PRIMARY KEY,league_id TEXT NOT NULL REFERENCES local_leagues(id),season_id TEXT NOT NULL REFERENCES local_seasons(id), before TEXT NOT NULL);
    CREATE TABLE local_fixture_sources(league_id TEXT NOT NULL REFERENCES local_leagues(id),season_id TEXT NOT NULL REFERENCES local_seasons(id),fixture_id TEXT PRIMARY KEY,run_id TEXT NOT NULL REFERENCES local_operation_receipts(id));"))
}
fn receipt_id(operation: &str) -> String {
    let hash = Sha256::digest(format!("SquadLogic terminal operation/{operation}"));
    let mut bytes = [0u8; 16];
    bytes.copy_from_slice(&hash[..16]);
    bytes[6] = (bytes[6] & 15) | 128;
    bytes[8] = (bytes[8] & 63) | 128;
    Uuid::from_bytes(bytes).to_string()
}
fn count(v: &Value, k: &str) -> Result<Option<u32>> {
    v.get(k)
        .map(|n| {
            n.as_u64()
                .and_then(|v| u32::try_from(v).ok())
                .ok_or_else(|| INVALID.to_string())
        })
        .transpose()
}
impl Receipt {
    pub fn map_ids(&mut self, map: &impl Fn(&str) -> String) {
        match &mut self.effect_set {
            Effects::Unavailable { .. } => (),
            Effects::ScheduleJob { job_id } => *job_id = map(job_id),
            Effects::Facilities { records } => {
                for r in records {
                    r.map(map);
                }
            }
            Effects::Coaches { records } => {
                for record in records {
                    record.entity_id = map(&record.entity_id);
                    for snapshot in record
                        .before
                        .iter_mut()
                        .chain(std::iter::once(&mut record.after))
                    {
                        for id in &mut snapshot.child_player_ids {
                            *id = map(id);
                        }
                    }
                }
            }
        }
        match &mut self.outcome {
            Outcome::SchedulerRun(run) => run.map_ids(map),
            Outcome::HostedEvaluation(e) => {
                if let Some(id) = &mut e.scheduler_run_id {
                    *id = map(id);
                }
            }
            Outcome::Rollback { job_id, results } => {
                *job_id = map(job_id);
                for r in results {
                    r.id = map(&r.id);
                }
            }
            Outcome::Evaluation { findings, .. } => {
                for finding in findings {
                    for id in &mut finding.entity_ids {
                        *id = map(id)
                    }
                }
            }
            _ => (),
        }
    }
    pub fn references(&self, mut visit: impl FnMut(&str)) {
        match &self.effect_set {
            Effects::Unavailable { .. } => (),
            Effects::ScheduleJob { job_id } => visit(job_id),
            Effects::Facilities { records } => {
                for r in records {
                    r.references(&mut visit);
                }
            }
            Effects::Coaches { records } => {
                for r in records {
                    visit(&r.entity_id);
                    for p in r
                        .before
                        .iter()
                        .chain(std::iter::once(&r.after))
                        .flat_map(|s| &s.child_player_ids)
                    {
                        visit(p)
                    }
                }
            }
        }
        match &self.outcome {
            Outcome::SchedulerRun(run) => run.references(&mut visit),
            Outcome::HostedEvaluation(e) => {
                if let Some(id) = &e.scheduler_run_id {
                    visit(id);
                }
            }
            Outcome::Rollback { job_id, results } => {
                visit(job_id);
                for r in results {
                    visit(&r.id);
                }
            }
            Outcome::Evaluation { findings, .. } => {
                for id in findings.iter().flat_map(|f| &f.entity_ids) {
                    visit(id)
                }
            }
            _ => (),
        }
    }
}
fn coach_effects(changes: &Value) -> Result<Effects> {
    let records = changes["records"].as_array().ok_or(INVALID)?;
    if records.is_empty() {
        return Ok(Effects::Unavailable {
            reason: Reason::NoChanges,
        });
    }
    let mut result = Vec::new();
    for row in records {
        let Some(email) = row.get("email").and_then(Value::as_str) else {
            return Ok(Effects::Unavailable {
                reason: Reason::MissingJournal,
            });
        };
        let entity = row["id"].as_str().ok_or(INVALID)?;
        let before = serde_json::from_value(row["before"].clone()).map_err(|_| INVALID)?;
        let after = serde_json::from_value(row["after"].clone()).map_err(|_| INVALID)?;
        result.push(CoachEffect {
            entity_id: entity.to_string(),
            email: email.to_string(),
            before,
            after,
        });
    }
    Ok(Effects::Coaches { records: result })
}
// Scope older imports to the season that was selected when their version was committed.
const RECORDED_SEASON:&str="coalesce(json_extract(c.result,'$.seasonId'),json_extract(c.request,'$.seasonId'),
      (SELECT CASE json_extract(h.request,'$.type') WHEN 'setActiveSeason' THEN json_extract(h.changes,'$.after') ELSE json_extract(h.result,'$.seasonId') END FROM local_league_changes h WHERE h.league_id=c.league_id AND h.revision<c.revision AND json_extract(h.request,'$.type') IN ('createLeague','importLeagueArchive','setActiveSeason') ORDER BY h.revision DESC LIMIT 1))";
pub fn read(conn: &Connection, league: &str, map: &impl Fn(&str) -> String) -> Result<Vec<Record>> {
    read_selected(conn, league, map, None)
}
pub(super) fn read_selected(
    conn: &Connection,
    league: &str,
    map: &impl Fn(&str) -> String,
    selected: Option<(&str, bool)>,
) -> Result<Vec<Record>> {
    let key = selected.map(|p| p.0);
    let stored = selected.map(|p| p.1);
    let sql=format!("SELECT operation_id,profile_id,created_at,json_extract(request,'$.type'),coalesce(json_extract(request,'$.import.kind'),json_extract(request,'$.plan.kind')),{RECORDED_SEASON},
      json_extract(request,'$.sourceLabel'),coalesce(json_array_length(request,'$.rows'),json_array_length(request,'$.import.rows'),json_array_length(request,'$.plan.games')+json_array_length(request,'$.plan.practices')),result,changes
      FROM local_league_changes c WHERE league_id=?1 AND (?2 IS NULL OR operation_id=?2) AND (?3 IS NULL OR ?3=0) AND json_extract(request,'$.type') IN ('applyRegistrations','applyPeople','applyScheduleFile') ORDER BY revision");
    let mut q = db(conn.prepare(&sql))?;
    let mut rowset = db(q.query(params![league, key, stored]))?;
    let mut rows = Vec::new();
    while let Some(row) = db(rowset.next())? {
        let op: String = db(row.get(0))?;
        let actor: String = db(row.get(1))?;
        let at: String = db(row.get(2))?;
        let action: String = db(row.get(3))?;
        let kind: Option<String> = db(row.get(4))?;
        let season: Option<String> = db(row.get(5))?;
        let total: Option<u32> = db(row.get(7))?;
        let result: Value =
            serde_json::from_str(&db(row.get::<_, String>(8))?).map_err(|_| INVALID)?;
        let changes: Value =
            serde_json::from_str(&db(row.get::<_, String>(9))?).map_err(|_| INVALID)?;
        let kind = match (action.as_str(), kind.as_deref()) {
            ("applyRegistrations", _) => Kind::Registrations,
            ("applyScheduleFile", Some("games")) => Kind::Games,
            ("applyScheduleFile", Some("practices")) => Kind::Practices,
            ("applyPeople", Some("coaches")) => Kind::Coaches,
            ("applyPeople", Some("evaluations")) => Kind::Evaluation,
            _ => return Err(INVALID.into()),
        };
        let effects = if kind == Kind::Coaches {
            coach_effects(&changes)?
        } else if matches!(kind, Kind::Games | Kind::Practices) {
            Effects::ScheduleJob {
                job_id: result["jobId"].as_str().ok_or(INVALID)?.into(),
            }
        } else {
            Effects::Unavailable {
                reason: Reason::NoJobUndo,
            }
        };
        let warnings = result
            .get("warnings")
            .and_then(Value::as_array)
            .map(|v| u32::try_from(v.len()).map_err(|_| INVALID))
            .transpose()?;
        let mut receipt = Receipt {
            operation_kind: kind,
            source: Origin::Local,
            status: if warnings.unwrap_or(0) > 0 {
                Terminal::CompletedWithWarnings
            } else {
                Terminal::Completed
            },
            created_at: None,
            completed_at: Some(at),
            actor: Some(actor),
            source_label: db(row.get(6))?,
            total_rows: total,
            processed_rows: total,
            counts: Counts {
                created: count(&result, "created")?,
                updated: count(&result, "updated")?,
                unchanged: count(&result, "unchanged")?,
                unmatched: count(&result, "unmatched")?,
                warnings,
                ..Default::default()
            },
            effect_set: effects,
            outcome: if kind == Kind::Evaluation {
                Outcome::PlayerRatings
            } else {
                Outcome::Import {
                    registration_review: None,
                }
            },
        };
        receipt.map_ids(map);
        receipt.validate()?;
        rows.push(Record {
            lineage: receipt_id(&op),
            content: Content::OperationReceipt {
                season: season.as_deref().map(map),
                receipt,
            },
        });
    }
    let mut q = db(conn.prepare(
        "SELECT id,season_id,receipt FROM local_operation_receipts WHERE league_id=?1 AND (?2 IS NULL OR id=?2) AND (?3 IS NULL OR ?3=1) ORDER BY id",
    ))?;
    let mut rs = db(q.query(params![league, key, stored]))?;
    while let Some(row) = db(rs.next())? {
        let mut receipt: Receipt =
            serde_json::from_str(&db(row.get::<_, String>(2))?).map_err(|_| INVALID)?;
        receipt.map_ids(map);
        receipt.validate()?;
        rows.push(Record {
            lineage: db(row.get(0))?,
            content: Content::OperationReceipt {
                season: db(row.get::<_, Option<String>>(1))?.as_deref().map(map),
                receipt,
            },
        });
    }
    Ok(rows)
}
pub fn write(
    conn: &Connection,
    id: &str,
    league: &str,
    season: Option<&str>,
    receipt: &Receipt,
    local: &impl Fn(&str) -> String,
) -> Result<()> {
    let mut receipt = receipt.clone();
    receipt.map_ids(local);
    receipt.validate()?;
    db(conn.execute(
        "INSERT INTO local_operation_receipts(id,league_id,season_id,receipt) VALUES(?,?,?,?)",
        params![
            id,
            league,
            season,
            serde_json::to_string(&receipt).map_err(|_| INVALID)?
        ],
    ))?;
    Ok(())
}

pub(super) fn fixture_source_id(fixture: &str) -> String {
    super::schedule::exception_id(fixture, "hosted-fixture-source")
}
pub fn read_fixture_sources(
    conn: &Connection,
    league: &str,
    map: &impl Fn(&str) -> String,
) -> Result<Vec<Record>> {
    super::store::read_rows(conn,"SELECT season_id,fixture_id,run_id FROM local_fixture_sources f WHERE league_id=? AND (EXISTS(SELECT 1 FROM local_games g WHERE g.season_id=f.season_id AND g.id=f.fixture_id) OR EXISTS(SELECT 1 FROM local_practices p WHERE p.season_id=f.season_id AND p.id=f.fixture_id))",league,|r|{
        let fixture:String=r.get(1)?;
        Ok(Record{lineage:fixture_source_id(&fixture),content:Content::FixtureSource{season:map(&r.get::<_,String>(0)?),fixture:map(&fixture),run:map(&r.get::<_,String>(2)?),}})
    })
}
pub fn write_fixture_source(
    conn: &Connection,
    league: &str,
    season: &str,
    fixture: &str,
    run: &str,
) -> Result<()> {
    let n=db(conn.execute("INSERT INTO local_fixture_sources(league_id,season_id,fixture_id,run_id) VALUES(?,?,?,?) ON CONFLICT(fixture_id) DO UPDATE SET run_id=excluded.run_id WHERE league_id=excluded.league_id AND season_id=excluded.season_id",params![league,season,fixture,run]))?;
    if n == 1 {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}
