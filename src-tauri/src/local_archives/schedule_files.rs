use super::{
    history,
    model::{valid_id, Content, Record, Result, INVALID},
    store::db,
};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{cell::RefCell, collections::BTreeSet};

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Job {
    pub schedule_kind: String,
    status: String,
    applied_revision: i64,
    rolled_back_revision: Option<i64>,
    actor: String,
    pub at: String,
    receipt: Value,
    journal: Vec<Journal>,
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Journal {
    table: String,
    key: String,
    before: Option<Value>,
    after: Option<Value>,
}
pub(super) fn key_id(fixture: &str) -> String {
    super::schedule::exception_id(fixture, "schedule-file-key")
}
fn check(ok: bool) -> Result<()> {
    if ok {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}
fn fields(value: &Value, allowed: &[&str]) -> Result<()> {
    check(value.as_object().is_some_and(|m| {
        m.len() == allowed.len() && allowed.iter().all(|key| m.contains_key(*key))
    }))
}
fn receipt(v: &Value) -> Result<()> {
    let counts = [
        "created",
        "updated",
        "unchanged",
        "open",
        "refused",
        "unplaced",
        "entities",
        "slots",
        "revision",
    ];
    let mut keys = counts.to_vec();
    keys.extend(["changes", "warnings", "jobId"]);
    fields(v, &keys)?;
    check(
        counts.iter().all(|k| v[k].as_u64().is_some()) && v["jobId"].as_str().is_some_and(valid_id),
    )?;
    for warning in v["warnings"].as_array().ok_or(INVALID)? {
        fields(warning, &["row", "code"])?;
        check(
            warning["row"].as_u64().is_some()
                && matches!(
                    warning["code"].as_str(),
                    Some(
                        "outside-season-dates"
                            | "no-practice-weekday-in-date-range"
                            | "game-overlap"
                            | "inactive-field"
                            | "game-during-field-closure"
                            | "saved-slot-capacity-retained"
                            | "slot-overlaps-another"
                            | "team-practices-same-day"
                            | "practice-over-capacity"
                            | "accepted-coach-preference-conflict"
                    )
                ),
        )?;
    }
    for delta in v["changes"].as_array().ok_or(INVALID)? {
        fields(
            delta,
            &[
                "row",
                "kind",
                "id",
                "before",
                "after",
                "previousActor",
                "previousAt",
            ],
        )?;
        let id = delta["id"].as_str().ok_or(INVALID)?;
        check(
            delta["row"].as_u64().is_some()
                && delta["kind"] == "game"
                && valid_id(id)
                && (delta["previousActor"].is_null()
                    || delta["previousActor"].as_str().is_some_and(valid_id))
                && (delta["previousAt"].is_null()
                    || delta["previousAt"]
                        .as_str()
                        .is_some_and(|s| chrono::DateTime::parse_from_rfc3339(s).is_ok())),
        )?;
        for key in ["before", "after"] {
            let mut value = delta[key].clone();
            if value["reason"].is_string() {
                crate::local_domain::validate_portable_schedule_review(
                    &json!({"kind":"games","assignments":[],"unplaced":[value],"byes":[],"findings":[]}),
                )?;
            } else {
                if let Some(existing) = value.get("id") {
                    check(existing == id)?;
                }
                value["id"] = json!(id);
                crate::local_domain::validate_portable_fixture("games", &value, true)?;
            }
        }
    }
    Ok(())
}
pub(super) fn check_history(action: &str, c: &Value) -> Result<()> {
    check(c["seasonId"].as_str().is_some_and(valid_id))?;
    if action == "applyScheduleFile" {
        fields(c, &["action", "seasonId", "after"])?;
        check(c["action"] == "schedule.file_applied")?;
        receipt(&c["after"])
    } else {
        fields(c, &["action", "seasonId", "jobId"])?;
        check(
            c["action"] == "schedule.file_rolled_back" && c["jobId"].as_str().is_some_and(valid_id),
        )
    }
}
impl Job {
    /// Project only the named fixture's before/after image; the full maintenance journal stays native.
    pub(super) fn assignment(&self, games: bool, id: &str) -> Option<(Value, Value)> {
        let table = if games {
            "local_games"
        } else {
            "local_practices"
        };
        let primary = serde_json::to_string(&[id]).ok()?;
        let entry = self
            .journal
            .iter()
            .find(|e| e.table == table && e.key == primary);
        let tbd = self
            .journal
            .iter()
            .find(|e| games && e.table == "game_tbd" && e.key == id);
        let side = |previous: bool| {
            let image = |e: &Journal| {
                if previous {
                    e.before.clone()
                } else {
                    e.after.clone()
                }
            };
            if let Some(row) = entry.and_then(image) {
                if games {
                    json!({"id":id,"divisionId":row["division_id"],"homeTeamId":row["home_team_id"],"awayTeamId":row["away_team_id"],"slotId":row["slot_id"],
                        "weekIndex":row["week"],"start":row["kickoff"],"end":row["end_time"],"published":row["published"]==1})
                } else {
                    json!({"id":id,"divisionId":row["division_id"],"teamId":row["team_id"],"slotId":row["slot_id"],
                        "firstDate":row["first_date"],"lastDate":row["last_date"],"locked":row["locked"]==1})
                }
            } else if let Some(absence) = tbd.and_then(image) {
                json!({"unplaced":absence})
            } else {
                Value::Null
            }
        };
        let pair = (side(true), side(false));
        (pair.0 != pair.1).then_some(pair)
    }
    pub(super) fn rollback_revision(&self) -> Result<i64> {
        self.rolled_back_revision.ok_or_else(|| INVALID.into())
    }
    pub(super) fn affected(&self, season: &str) -> Result<BTreeSet<String>> {
        let mut ids = BTreeSet::new();
        for row in &self.journal {
            if row.table == "game_tbd" {
                ids.insert(row.key.clone());
                ids.insert(super::schedule::exception_id(season, "games"));
            } else {
                let keys: Vec<String> = serde_json::from_str(&row.key).map_err(|_| INVALID)?;
                let primary = keys.last().ok_or(INVALID)?;
                ids.insert(if row.table == "local_schedule_file_keys" {
                    key_id(primary)
                } else {
                    primary.to_owned()
                });
            }
        }
        Ok(ids)
    }
    fn mapped(&self, map: &impl Fn(&str) -> String) -> Result<Self> {
        let mut job = self.clone();
        history::remap(&mut job.receipt, map);
        for item in &mut job.journal {
            if item.table == "game_tbd" {
                check(valid_id(&item.key))?;
                item.key = map(&item.key);
            } else {
                let mut keys: Vec<String> = serde_json::from_str(&item.key).map_err(|_| INVALID)?;
                check(!keys.is_empty() && keys.len() <= 2 && keys.iter().all(|k| valid_id(k)))?;
                for id in &mut keys {
                    *id = map(id);
                }
                item.key = serde_json::to_string(&keys).map_err(|_| INVALID)?;
            }
            for value in [&mut item.before, &mut item.after].into_iter().flatten() {
                if item.table == "game_tbd" {
                    history::remap(value, map);
                    continue;
                }
                for (key, item) in value.as_object_mut().ok_or(INVALID)? {
                    if key == "id" || key.ends_with("_id") {
                        if let Some(raw) = item.as_str() {
                            check(valid_id(raw))?;
                            *item = json!(map(raw));
                        }
                    } else if key == "data" {
                        let mut payload: Value =
                            serde_json::from_str(item.as_str().ok_or(INVALID)?)
                                .map_err(|_| INVALID)?;
                        history::remap(&mut payload, map);
                        *item = json!(payload.to_string());
                    }
                }
            }
        }
        Ok(job)
    }
    pub(super) fn references(&self, visitor: &mut impl FnMut(&str)) -> Result<()> {
        let mut refs = BTreeSet::new();
        history::references(&self.receipt, &mut |id| {
            refs.insert(id.to_owned());
        });
        for e in &self.journal {
            if e.table == "game_tbd" {
                refs.insert(e.key.clone());
            } else {
                refs.extend(serde_json::from_str::<Vec<String>>(&e.key).map_err(|_| INVALID)?);
            }
            for image in [e.before.as_ref(), e.after.as_ref()].into_iter().flatten() {
                if e.table == "game_tbd" {
                    history::references(image, &mut |id| {
                        refs.insert(id.to_owned());
                    });
                    continue;
                }
                for (key, value) in image.as_object().ok_or(INVALID)? {
                    if key == "id" || key.ends_with("_id") {
                        if let Some(id) = value.as_str() {
                            refs.insert(id.to_owned());
                        }
                    } else if key == "data" {
                        let v = serde_json::from_str(value.as_str().ok_or(INVALID)?)
                            .map_err(|_| INVALID)?;
                        history::references(&v, &mut |id| {
                            refs.insert(id.to_owned());
                        });
                    }
                }
            }
        }
        for id in refs {
            check(valid_id(&id))?;
            visitor(&id);
        }
        Ok(())
    }
    pub(super) fn validate(&self, league: &str, season: &str, id: &str) -> Result<()> {
        check(
            matches!(self.schedule_kind.as_str(), "games" | "practices")
                && valid_id(&self.actor)
                && chrono::DateTime::parse_from_rfc3339(&self.at).is_ok()
                && self.applied_revision >= 0
                && self.receipt["revision"] == self.applied_revision
                && self.receipt["jobId"] == id
                && matches!(
                    (self.status.as_str(), self.rolled_back_revision),
                    ("applied", None) | ("rolledBack", Some(_))
                )
                && self
                    .rolled_back_revision
                    .is_none_or(|r| r >= self.applied_revision),
        )?;
        receipt(&self.receipt)?;
        // This database holds only the installed schema. No archived SQL is executed and no user
        // records are read for journal shape validation.
        SCHEMA.with(|cached| {
            let mut slot = cached.borrow_mut();
            if slot.is_none() {
                let mut schema = db(Connection::open_in_memory())?;
                crate::local_domain::migrate(&mut schema)?;
                *slot = Some(schema);
            }
            crate::local_domain::validate_portable_schedule_journal(
                slot.as_ref().ok_or(INVALID)?,
                league,
                season,
                &json!(self.journal),
            )
        })
    }
}
thread_local! { static SCHEMA: RefCell<Option<Connection>>=const{RefCell::new(None)}; }
pub(super) fn rollbacks<'a>(
    archive: &'a super::model::Archive,
    current: &super::store::LocalRecords,
) -> Vec<(&'a str, &'a str, &'a Job)> {
    let applied = current
        .archive
        .records
        .iter()
        .filter_map(|r| {
            matches!(&r.content,Content::ScheduleFileJob{job,..} if job.status=="applied")
                .then_some(r.lineage.as_str())
        })
        .collect::<BTreeSet<_>>();
    let mut changes = archive
        .records
        .iter()
        .filter_map(|r| match &r.content {
            Content::ScheduleFileJob { job, season }
                if job.status == "rolledBack" && applied.contains(r.lineage.as_str()) =>
            {
                Some((r.lineage.as_str(), season.as_str(), job))
            }
            _ => None,
        })
        .collect::<Vec<_>>();
    changes.sort_by_key(|(_, _, job)| job.rolled_back_revision);
    changes
}
pub(super) fn check_versions(old: Option<&Content>, new: &Content) -> Result<()> {
    if let (
        Some(Content::ScheduleFileJob {
            season: s,
            job: prior,
        }),
        Content::ScheduleFileJob { season, job },
    ) = (old, new)
    {
        let mut unchanged = prior.clone();
        unchanged.status.clone_from(&job.status);
        unchanged.rolled_back_revision = job.rolled_back_revision;
        if s != season
            || &unchanged != job
            || prior.status == "rolledBack" && job.status == "applied"
        {
            return Err("ARCHIVE_CONFLICT: This file import has a different original receipt or a recorded rollback.".into());
        }
    }
    Ok(())
}
pub(super) fn read(
    conn: &Connection,
    league: &str,
    map: &impl Fn(&str) -> String,
    rows: &mut Vec<Record>,
) -> Result<()> {
    let mut keys=db(conn.prepare("SELECT k.season_id,k.fixture_id,k.external_ref FROM local_schedule_file_keys k JOIN local_seasons s ON s.id=k.season_id WHERE s.league_id=?"))?;
    let mut q = db(keys.query([league]))?;
    while let Some(row) = db(q.next())? {
        let season: String = db(row.get(0))?;
        let fixture: String = db(row.get(1))?;
        rows.push(Record {
            lineage: key_id(&fixture),
            content: Content::ScheduleFileKey {
                season: map(&season),
                fixture: map(&fixture),
                external_ref: db(row.get(2))?,
            },
        });
    }
    let mut jobs=db(conn.prepare("SELECT id,season_id,kind,status,applied_revision,rolled_back_revision,created_by,created_at,receipt,journal FROM local_schedule_file_jobs WHERE league_id=?"))?;
    let mut q = db(jobs.query([league]))?;
    while let Some(row) = db(q.next())? {
        let job = Job {
            schedule_kind: db(row.get(2))?,
            status: db(row.get(3))?,
            applied_revision: db(row.get(4))?,
            rolled_back_revision: db(row.get(5))?,
            actor: db(row.get(6))?,
            at: db(row.get(7))?,
            receipt: serde_json::from_str(&db(row.get::<_, String>(8))?).map_err(|_| INVALID)?,
            journal: serde_json::from_str(&db(row.get::<_, String>(9))?).map_err(|_| INVALID)?,
        };
        rows.push(Record {
            lineage: db(row.get(0))?,
            content: Content::ScheduleFileJob {
                season: map(&db(row.get::<_, String>(1))?),
                job: job.mapped(map)?,
            },
        });
    }
    Ok(())
}
pub(super) fn write_job(
    tx: &Connection,
    league: &str,
    season: &str,
    id: &str,
    job: &Job,
    local: &impl Fn(&str) -> String,
) -> Result<()> {
    let mapped = job.mapped(local)?;
    mapped.validate(league, season, id)?;
    let old:Option<String>=db(tx.query_row("SELECT status FROM local_schedule_file_jobs WHERE league_id=? AND season_id=? AND id=?",params![league,season,id],|r|r.get(0)).optional())?;
    if old.as_deref() == Some("applied") && mapped.status == "rolledBack" {
        crate::local_domain::rollback_portable_schedule_journal(
            tx,
            league,
            season,
            id,
            mapped.rolled_back_revision.ok_or(INVALID)?,
        )?;
    } else if old.is_none() {
        db(tx.execute("INSERT INTO local_schedule_file_jobs(id,league_id,season_id,kind,status,applied_revision,rolled_back_revision,created_by,created_at,receipt,journal) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
            params![id,league,season,mapped.schedule_kind,mapped.status,mapped.applied_revision,mapped.rolled_back_revision,mapped.actor,mapped.at,mapped.receipt.to_string(),serde_json::to_string(&mapped.journal).map_err(|_|INVALID)?]))?;
    }
    Ok(())
}
pub(super) fn undo_items(
    conn: &Connection,
    league: &str,
    season: &str,
    id: &str,
) -> Result<(bool, Vec<(String, String, bool)>)> {
    let (status,journal):(String,String)=db(conn.query_row("SELECT status,journal FROM local_schedule_file_jobs WHERE id=? AND league_id=? AND season_id=?",params![id,league,season],|r|Ok((r.get(0)?,r.get(1)?))).optional())?.ok_or(INVALID)?;
    let records: Vec<Journal> = serde_json::from_str(&journal).map_err(|_| INVALID)?;
    let mut result = Vec::new();
    for row in records {
        let key = if row.table == "game_tbd" {
            row.key.clone()
        } else {
            let keys: Vec<String> = serde_json::from_str(&row.key).map_err(|_| INVALID)?;
            let key = keys.last().ok_or(INVALID)?;
            if row.table == "local_schedule_file_keys" {
                key_id(key)
            } else {
                key.clone()
            }
        };
        let entry = row.after.as_ref().or(row.before.as_ref()).ok_or(INVALID)?;
        let kind = match row.table.as_str() {
            "local_games" => "Game",
            "local_practices" => "Practice",
            "local_practice_slots" => "Practice slot",
            "local_game_slots" => "Game slot",
            "local_teams" => "Team",
            "local_locations" => "Venue",
            "local_fields" => "Field",
            "local_field_subunits" => "Field area",
            "local_divisions" => "Division",
            "local_schedule_file_keys" => "Source fixture reference",
            "game_tbd" => "TIME TBD game",
            _ => return Err(INVALID.into()),
        };
        let display = [
            "name",
            "external_ref",
            "start",
            "first_date",
            "date",
            "label",
        ]
        .iter()
        .find_map(|k| entry[*k].as_str())
        .unwrap_or(&key);
        result.push((
            key.clone(),
            format!("{kind} - {display}"),
            row.before.is_some(),
        ));
    }
    Ok((status == "rolledBack", result))
}
