mod events;
mod restore;
use super::{
    model::{Content, Result, INVALID},
    store::{self, db, LocalRecords},
};
use crate::local_vault::{Destination, LocalVault, Profile};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    time::{Duration, Instant},
};
use uuid::Uuid;
#[derive(Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Kind {
    Game,
    Practice,
    Roster,
    PlayerAssignment,
}
#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Side {
    Before,
    After,
}
#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(crate) enum Action {
    List {
        league_id: String,
        season_id: String,
        kind: Kind,
        entity_id: String,
        offset: Option<usize>,
    },
    PreviewRestore {
        league_id: String,
        season_id: String,
        kind: Kind,
        entity_id: String,
        version_id: String,
        side: Side,
    },
    ConfirmRestore {
        preview_id: String,
        operation_id: String,
    },
    CancelRestore {
        preview_id: String,
    },
}
struct Scope {
    league: String,
    season: String,
    season_lineage: String,
    entity_lineage: String,
    kind: Kind,
}
pub(crate) struct Staged {
    id: String,
    scope: Scope,
    version: String,
    side: Side,
    revision: i64,
    expires: Instant,
}
impl Staged {
    pub(crate) fn destination(&self) -> (&str, &str) {
        (&self.id, &self.scope.league)
    }
}
const SCOPE: &str =
    "HISTORY_SCOPE: This record is unavailable in the selected profile, league or season.";
const PREVIEW: &str = "HISTORY_PREVIEW: Review this version again before restoring it.";
fn scope(
    input: &LocalRecords,
    league: String,
    season: String,
    kind: Kind,
    entity: &str,
) -> Result<Scope> {
    if !super::model::valid_id(entity) || !super::model::valid_id(&season) {
        return Err(SCOPE.into());
    }
    let lineage = |id: &str| {
        input
            .ids
            .iter()
            .find_map(|(lineage, local)| (local == id).then_some(lineage.as_str()))
            .unwrap_or(id)
            .to_owned()
    };
    let sl = lineage(&season);
    let en = lineage(entity);
    let current = input
        .archive
        .records
        .iter()
        .find(|r| r.lineage == en)
        .map(|r| &r.content);
    let matches_kind = |schedule_kind: &str| {
        matches!(
            (kind, schedule_kind),
            (Kind::Game, "games") | (Kind::Practice, "practices")
        )
    };
    let within = match (kind, current) {
        (
            Kind::Roster,
            Some(Content::Team {
                division,
                external: false,
                ..
            }),
        ) => input.archive.records.iter().any(|r| {
            r.lineage == *division
                && matches!(&r.content, Content::Division{season,..} if season == &sl)
        }),
        (Kind::PlayerAssignment, Some(Content::Player { season, .. })) => season == &sl,
        (Kind::Game | Kind::Practice, Some(Content::Schedule { season, data })) => {
            season == &sl
                && matches!(
                    (kind, data.kind()),
                    (Kind::Game, "game") | (Kind::Practice, "practice")
                )
        }
        (
            Kind::Game | Kind::Practice,
            Some(Content::RemovedFixture {
                season,
                schedule_kind,
                ..
            }),
        ) => season == &sl && matches_kind(schedule_kind),
        (Kind::Game | Kind::Practice, None) => input.archive.records.iter().any(|r| {
            if let Content::ScheduleFileJob { season, job } = &r.content {
                return season == &sl && job.assignment(kind == Kind::Game, &en).is_some();
            }
            if let Content::Schedule {
                season: s,
                data:
                    super::schedule::Entry::Exceptions {
                        schedule_kind,
                        unplaced,
                        ..
                    },
            } = &r.content
            {
                s == &sl && matches_kind(schedule_kind) && !events::located(unplaced, &en).is_null()
            } else {
                false
            }
        }),
        _ => false,
    };
    if !within {
        return Err(SCOPE.into());
    }
    Ok(Scope {
        league,
        season,
        season_lineage: sl,
        entity_lineage: en,
        kind,
    })
}
fn preview_plan(
    input: &LocalRecords,
    conn: &Connection,
    profile: &Profile,
    scope: &Scope,
    version: &str,
    side: Side,
) -> Result<restore::Plan> {
    if let Err(error) = crate::local_domain::editable_profile_season(
        conn,
        &profile.id,
        &scope.league,
        input.archive.source.revision,
        Some(&scope.season),
    ) {
        return Err(format!(
            "HISTORY_RESTORE: {}",
            error
                .split_once(": ")
                .map_or(error.as_str(), |(_, reason)| reason)
        ));
    }
    let event = events::list(input, conn, profile, scope)?
        .into_iter()
        .find(|e| e.version_id == version)
        .ok_or(PREVIEW)?;
    if event.action == "setPlayerAgeException" {
        return Err("HISTORY_RESTORE: Manage this player's age exception in Teams.".into());
    }
    if event.action == "setPlayerDivision" {
        return Err("HISTORY_RESTORE: This entry records the registration division. Roster restores change team seats.".into());
    }
    let data = match side {
        Side::Before => event.before,
        Side::After => event.after,
    };
    restore::plan(input, scope, &data)
}
fn previous(
    conn: &Connection,
    profile: &str,
    operation: &str,
    preview: &str,
) -> Result<Option<Value>> {
    if !super::model::valid_id(operation) {
        return Err(INVALID.into());
    }
    let existing: Option<(String, String, String)> = db(conn
        .query_row(
            "SELECT profile_id,request,result FROM local_league_changes WHERE operation_id=?",
            [operation],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional())?;
    if let Some((actor, request, result)) = existing {
        let q: Value = serde_json::from_str(&request).map_err(|_| INVALID)?;
        if actor != profile || q["type"] != "restoreLocalVersion" || q["previewId"] != preview {
            return Err("CONFLICT: This operation belongs to another recorded decision.".into());
        }
        return Ok(Some(serde_json::from_str(&result).map_err(|_| INVALID)?));
    }
    Ok(None)
}
/// The persistent journal uses common lineage IDs. The visible receipt names the current copy's
/// records, which have different local IDs after a transfer.
struct DisplayIndex<'a> {
    local: &'a BTreeMap<String, String>,
    rows: BTreeMap<&'a str, &'a Content>,
}
impl<'a> DisplayIndex<'a> {
    fn new(input: &'a LocalRecords) -> Self {
        Self {
            local: &input.ids,
            rows: input
                .archive
                .records
                .iter()
                .map(|r| (r.lineage.as_str(), &r.content))
                .collect(),
        }
    }
    fn id(&self, lineage: &str) -> String {
        self.local
            .get(lineage)
            .cloned()
            .unwrap_or_else(|| lineage.to_owned())
    }
    fn label(&self, row: &Content) -> String {
        if let Content::Facility { data, .. } = row {
            if matches!(data["kind"].as_str(), Some("practiceSlot" | "gameSlot")) {
                if let Some(field) = data["field_id"].as_str().and_then(|id| self.rows.get(id)) {
                    return format!("{}, {}", field.label(), row.label());
                }
            }
        }
        row.label()
    }
    fn present(&self, before: &mut Value, after: &mut Value) -> BTreeMap<String, Value> {
        let mut labels = BTreeMap::new();
        for value in [before, after] {
            super::history::references(value, &mut |lineage| {
                if let Some(row) = self.rows.get(lineage) {
                    labels
                        .entry(self.id(lineage))
                        .or_insert_with(|| json!({"kind":row.kind(),"label":self.label(row)}));
                }
            });
            super::history::remap(value, &|id| self.id(id));
        }
        labels
    }
    fn event(&self, event: &events::Event) -> Result<Value> {
        let mut out = serde_json::to_value(event).map_err(|_| INVALID)?;
        let mut before = event.before.clone();
        let mut after = event.after.clone();
        out["entities"] = json!(self.present(&mut before, &mut after));
        out["before"] = before;
        out["after"] = after;
        Ok(out)
    }
    fn change(&self, lineage: &str, current: &Content, scope: &Scope) -> Value {
        let snapshot = |row: &Content| match row {
            Content::Team { .. } => events::roster(lineage, row).unwrap_or(Value::Null),
            Content::Schedule {
                data: super::schedule::Entry::Exceptions { unplaced, .. },
                ..
            } => {
                json!({"unplaced":events::located(unplaced,&scope.entity_lineage)})
            }
            Content::Schedule { data, .. } => data.assignment(lineage).unwrap_or(Value::Null),
            Content::RemovedFixture { .. } => Value::Null,
            _ => Value::Null,
        };
        let mut before = self
            .rows
            .get(lineage)
            .map(|r| snapshot(r))
            .unwrap_or(Value::Null);
        let mut after = snapshot(current);
        let entities = self.present(&mut before, &mut after);
        json!({"id":self.id(lineage),"kind":current.kind(),"label":current.label(),"before":before,"after":after,"entities":entities})
    }
}
fn labels(rows: &[Value]) -> BTreeMap<String, String> {
    rows.iter()
        .filter_map(|r| r["entities"].as_object())
        .flatten()
        .filter_map(|(id, entity)| {
            entity["label"]
                .as_str()
                .map(|name| (id.clone(), name.to_owned()))
        })
        .collect()
}
fn refusal(revision: i64, reason: &str) -> Value {
    json!({"baseRevision":revision,"previewId":null,"changes":[],"labels":{},"blockedReason":reason})
}
pub(crate) fn run(vault: &LocalVault, session: &str, request: Action) -> Result<Value> {
    match request {
        Action::List{league_id,season_id,kind,entity_id,offset} => vault.with_activity(session,Destination::League(&league_id.clone()),|conn,profile,_| {
            let tx = db(conn.transaction())?;
            let data = store::read_metadata(&tx,&profile.id,&league_id)?;
            let scope = scope(&data,league_id,season_id,kind,&entity_id)?;
            let rows = events::list(&data,&tx,profile,&scope)?;
            let start = offset.unwrap_or(0).min(rows.len());
            let end = start.saturating_add(25).min(rows.len());
            let index=DisplayIndex::new(&data);
            let entries=rows[start..end].iter().map(|event|index.event(event)).collect::<Result<Vec<_>>>()?;
            Ok(json!({"revision":data.archive.source.revision,"entries":entries,"labels":labels(&entries),"hasMore":end<rows.len(),
                "recordedVersionCount":rows.len(),"earliestRetainedAt":rows.last().map(|r|&r.at)}))
        }),
        Action::PreviewRestore{league_id,season_id,kind,entity_id,version_id,side} =>
            vault.with_activity(session,Destination::League(&league_id.clone()),|conn,profile,held| {
                let tx=db(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
                let data=store::read_metadata(&tx,&profile.id,&league_id)?;
                let scope=scope(&data,league_id,season_id,kind,&entity_id)?;
                let revision=data.archive.source.revision;
                let proposed=preview_plan(&data,&tx,profile,&scope,&version_id,side).and_then(|plan| {
                    restore::write(&tx,&data,&scope,&plan)?;
                    Ok(plan)
                });
                db(tx.rollback())?;
                let plan=match proposed {
                    Ok(plan)=>plan,
                    Err(error) if ["HISTORY_RESTORE:","COACH_ASSIGNMENT:","INVALID:"].iter().any(|code|error.starts_with(code)) => {
                        *held=None;
                        let reason=error.split_once(": ").map_or(error.as_str(),|(_,msg)|msg);
                        return Ok(refusal(revision,reason));
                    }
                    Err(error)=>return Err(error),
                };
                if plan.is_empty() {
                    *held=None;
                    return Ok(refusal(revision,"The selected version already matches the current records."));
                }
                let index=DisplayIndex::new(&data);
                let changes:Vec<_>=plan.iter().map(|(id,row)|index.change(id,row,&scope)).collect();
                let id=Uuid::new_v4().to_string();
                *held=Some(Staged{id:id.clone(),scope,version:version_id,side,revision,
                    expires:Instant::now()+Duration::from_secs(1800)});
                Ok(json!({"previewId":id,"baseRevision":revision,"changes":changes,"labels":labels(&changes),"blockedReason":null}))
            }),
        Action::CancelRestore{preview_id} => vault.with_activity(session,Destination::Personal,|_,_,held| {
            if held.as_ref().is_some_and(|p|p.id==preview_id) { *held=None; }
            Ok(json!({"status":"canceled"}))
        }),
        Action::ConfirmRestore{preview_id,operation_id} => vault.with_activity(session,Destination::Preview(&preview_id),|conn,profile,held| {
            let tx=db(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
            if let Some(result)=previous(&tx,&profile.id,&operation_id,&preview_id)? {return Ok(result);}
            let stage=held.as_ref().filter(|s|s.id==preview_id && s.expires>Instant::now()).ok_or(PREVIEW)?;
            let data=store::read_metadata(&tx,&profile.id,&stage.scope.league)?;
            if data.archive.source.revision!=stage.revision {
                return Err("STALE: The league changed. Review this version again before restoring it.".into());
            }
            let plan=preview_plan(&data,&tx,profile,&stage.scope,&stage.version,stage.side)?;
            restore::write(&tx,&data,&stage.scope,&plan)?;
            let prior=DisplayIndex::new(&data);
            let versions:Vec<_>=plan.iter().map(|(id,value)|json!({"lineage":id,"before":prior.rows.get(id.as_str()),"after":value})).collect();
            let revision=stage.revision.checked_add(1).ok_or(INVALID)?;
            let result=json!({"revision":revision,"changed":versions.len(),"versionId":operation_id});
            let request=json!({"type":"restoreLocalVersion","previewId":preview_id});
            let changes=json!({"seasonId":stage.scope.season_lineage,"entityId":stage.scope.entity_lineage,
                "kind":stage.scope.kind,"sourceVersion":stage.version,"side":stage.side,"versions":versions});
            super::apply::wrote(tx.execute(
                "UPDATE local_leagues SET revision=? WHERE id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND id=? AND revision=?",
                params![revision,profile.id,stage.scope.league,stage.revision]))?;
            db(tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES (?,?,?,?,?,?,?)",
                params![operation_id,stage.scope.league,profile.id,revision,request.to_string(),result.to_string(),changes.to_string()]))?;
            db(tx.commit())?;
            *held=None;
            Ok(result)
        }),
    }
}
