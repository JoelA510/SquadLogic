use super::{
    history,
    model::{Archive, Content, Result, INVALID},
    store::{self, db, LocalRecords},
};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Change {
    pub id: String,
    pub kind: String,
    pub label: String,
    pub action: &'static str,
    pub conflict: bool,
    pub fields: Vec<Value>,
    pub actor: Option<String>,
    pub at: Option<String>,
    pub previous_actor: Option<String>,
    pub previous_at: Option<String>,
    pub blocked_reason: Option<String>,
    #[serde(skip)]
    replacement: Option<Content>,
}

fn readable(value: &Value) -> Value {
    match value {
        Value::Array(values) => {
            json!({"count":values.len(),"sample":values.iter().take(5).map(|v|v.get("name").or_else(||v.get("label")).cloned().unwrap_or_else(||if v.is_object(){json!("Recorded entry")}else{v.clone()})).collect::<Vec<_>>() })
        }
        Value::Object(values) => json!({"fields":values.keys().collect::<Vec<_>>() }),
        _ => value.clone(),
    }
}
/// Form the incoming result one field at a time. A decision on a conflicting record never
/// discards a different field that only the destination changed. Arrays retain their order.
fn merge_fields(
    base: Option<&Value>,
    before: &Value,
    after: &Value,
    prefix: &str,
    output: &mut Vec<Value>,
) -> Value {
    if before == after || base == Some(after) {
        return before.clone();
    }
    if let (Some(old), Some(new)) = (before.as_object(), after.as_object()) {
        let mut merged = before.clone();
        for key in old.keys().chain(new.keys()).collect::<BTreeSet<_>>() {
            if key == "kind"
                || (prefix.is_empty() && matches!(key.as_str(), "modifiedBy" | "modifiedAt"))
            {
                continue;
            }
            let path = if prefix.is_empty() {
                key.to_string()
            } else {
                format!("{prefix}.{key}")
            };
            let value = merge_fields(
                base.map(|v| &v[key]),
                &before[key],
                &after[key],
                &path,
                output,
            );
            if !new.contains_key(key) && value.is_null() {
                merged.as_object_mut().unwrap().remove(key);
            } else {
                merged[key] = value;
            }
        }
        merged
    } else {
        output.push(json!({"field":prefix,"before":readable(before),"incoming":readable(after),"conflict":base != Some(before)}));
        after.clone()
    }
}

pub(super) fn differences(archive: &Archive, local: Option<&LocalRecords>) -> Result<Vec<Change>> {
    let source_actors = super::attribution::by_record(archive);
    let destination_actors = local.map(|v| super::attribution::by_record(&v.archive));
    let names: BTreeMap<_, _> = local
        .into_iter()
        .flat_map(|v| v.archive.records.iter())
        .chain(archive.records.iter())
        .filter(|v| matches!(v.content, Content::Player { .. }))
        .map(|v| (v.lineage.as_str(), v.content.label()))
        .collect();
    let current: BTreeMap<_, _> = local
        .into_iter()
        .flat_map(|v| &v.archive.records)
        .map(|v| (v.lineage.as_str(), &v.content))
        .collect();
    let known = current.keys().copied().collect::<BTreeSet<_>>();
    let unseen = super::attribution::recorded(archive, Some(&known));
    let mut changes = Vec::new();
    for incoming in &archive.records {
        let old = current.get(incoming.lineage.as_str()).copied();
        if old == Some(&incoming.content) {
            continue;
        }
        let removal_transition = matches!(
            (old.map(Content::kind), incoming.content.kind()),
            (Some("blackout"), "removedBlackout")
                | (Some("removedBlackout"), "blackout")
                | (Some("game"), "removedGame")
                | (Some("removedGame"), "game")
                | (Some("practice"), "removedPractice")
                | (Some("removedPractice"), "practice")
        );
        if !removal_transition && old.is_some_and(|v| v.kind() != incoming.content.kind()) {
            return Err(INVALID.into());
        }
        if old.is_some()
            && matches!(
                incoming.content,
                Content::History { .. } | Content::RosterRun { .. }
            )
        {
            return Err("ARCHIVE_CONFLICT: An immutable history entry already exists with different contents.".into());
        }
        let mut baseline = local.and_then(|v| v.baseline.get(&incoming.lineage));
        if old.is_some() && baseline == Some(&incoming.content) {
            if !unseen.contains_key(&incoming.lineage) {
                continue;
            }
            // A peer deliberately returned to a former value. Let the recipient choose.
            baseline = None;
        }
        let mut fields = Vec::new();
        let fixture_transition = removal_transition
            && !matches!(incoming.content.kind(), "blackout" | "removedBlackout");
        let (replacement, action) = if fixture_transition {
            let removing = matches!(incoming.content, Content::RemovedFixture { .. });
            fields.push(json!({"field":"Fixture","before":old.map(Content::label),"incoming":if removing {"Remove fixture"} else {"Restore fixture"},"conflict":true}));
            (None, if removing { "remove" } else { "restore" })
        } else if removal_transition {
            let removing = matches!(incoming.content, Content::RemovedBlackout { .. });
            let matched = matches!((old,&incoming.content),(Some(Content::Facility{season:Some(local_season),data}),Content::RemovedBlackout{season,before}) if local_season==season&&data==before);
            fields.push(json!({"field":"Closure","before":if removing{"Saved"}else{"Removed"},"incoming":if removing{"Removed"}else{"Restore closure"},"conflict":!matched}));
            if let (Some(Content::Facility { data, .. }), Content::RemovedBlackout { before, .. }) =
                (old, &incoming.content)
            {
                merge_fields(None, data, before, "lastRecorded", &mut fields);
            }
            (None, if removing { "remove" } else { "restore" })
        } else if let Some(old) = old {
            let base = baseline
                .map(serde_json::to_value)
                .transpose()
                .map_err(|_| INVALID)?;
            let old = serde_json::to_value(old).map_err(|_| INVALID)?;
            let mut source = serde_json::to_value(&incoming.content).map_err(|_| INVALID)?;
            if archive.schema_version < 3 && source["kind"] == "division" {
                if let Some(rules) = old.get("scheduleRules") {
                    source["scheduleRules"] = rules.clone();
                }
            }
            if archive.schema_version == 1 {
                for key in ["settings", "eligibility", "scheduleRules"] {
                    if let Some(local) = old.get(key) {
                        source[key] = local.clone();
                    }
                }
            }
            let mut result = merge_fields(base.as_ref(), &old, &source, "", &mut fields);
            if fields.is_empty() {
                continue;
            }
            if let Content::Player { .. } = incoming.content {
                for name in ["modifiedAt", "modifiedBy"] {
                    result[name] = source[name].clone();
                }
            }
            (
                Some(serde_json::from_value(result).map_err(|_| INVALID)?),
                "update",
            )
        } else {
            (None, "add")
        };
        let blocked_reason = if let (
            Some(Content::Schedule { data, .. }),
            Content::RemovedFixture { .. },
        ) = (old, &incoming.content)
        {
            data.removal_guard()
        } else if let Some(Content::Team {
            locked: true, name, ..
        }) = old
        {
            Some(format!("Unlock the {name} roster in Teams, then preview this archive again to change its name or members."))
        } else if let (
            Some(Content::Schedule { data: prior, .. }),
            Some(Content::Schedule { data: incoming, .. }),
        ) = (old, replacement.as_ref())
        {
            prior.protected_reason(incoming, &prior.label())
        } else {
            None
        };
        let conflict = blocked_reason.is_some() || fields.iter().any(|f| f["conflict"] == true);
        super::attribution::roster_members(&mut fields, old, replacement.as_ref(), &names);
        let (actor, at) =
            super::attribution::display(archive, source_actors.get(&incoming.lineage));
        let (previous_actor, previous_at) = local
            .zip(destination_actors.as_ref())
            .map(|(v, events)| {
                super::attribution::display(&v.archive, events.get(&incoming.lineage))
            })
            .unwrap_or_default();
        changes.push(Change {
            id: incoming.lineage.clone(),
            kind: incoming.content.kind().into(),
            label: incoming.content.label(),
            action,
            conflict,
            fields,
            actor,
            at,
            previous_actor,
            previous_at,
            blocked_reason,
            replacement,
        });
    }
    Ok(changes)
}

pub(super) fn previous(
    db_conn: &Connection,
    profile: &str,
    preview_id: &str,
    operation: &str,
    overrides: &BTreeSet<String>,
) -> Result<Option<Value>> {
    let prior:Option<(String,String,String,String)>=db(db_conn.query_row("SELECT profile_id,preview_id,selection,result FROM local_archive_receipts WHERE operation_id=?",[operation],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional())?;
    if let Some((owner, preview, selection, result)) = prior {
        if owner != profile
            || preview != preview_id
            || selection != serde_json::to_string(overrides).map_err(|_| INVALID)?
        {
            return Err(
                "ARCHIVE_CONFLICT: This confirmation belongs to a different archive decision."
                    .into(),
            );
        }
        return Ok(Some(serde_json::from_str(&result).map_err(|_| INVALID)?));
    }
    Ok(None)
}

pub(super) fn confirm(
    conn: &mut Connection,
    profile: &str,
    stage: &super::Staged,
    operation: &str,
    overrides: &BTreeSet<String>,
) -> Result<Value> {
    let tx = db(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
    if let Some(prior) = previous(&tx, profile, &stage.id, operation, overrides)? {
        return Ok(prior);
    }
    if !super::model::valid_id(operation) {
        return Err(INVALID.into());
    }
    let target = stage
        .target
        .as_deref()
        .map(|id| store::read(&tx, profile, id))
        .transpose()?;
    if target.as_ref().map(|v| v.archive.source.revision) != stage.base_revision {
        return Err(
            "ARCHIVE_STALE: The destination changed. Open a new preview before confirming.".into(),
        );
    }
    let changes = differences(&stage.archive, target.as_ref())?;
    if let Some(message) = changes
        .iter()
        .find(|c| overrides.contains(&c.id) && c.blocked_reason.is_some())
        .and_then(|c| c.blocked_reason.as_deref())
    {
        return Err(format!("ARCHIVE_LOCKED: {message}"));
    }
    if overrides
        .iter()
        .any(|id| !changes.iter().any(|v| v.conflict && &v.id == id))
    {
        return Err("ARCHIVE_CONFLICT: Only conflicts in this preview may be overwritten.".into());
    }
    let selected: BTreeSet<_> = changes
        .iter()
        .filter(|v| !v.conflict || overrides.contains(&v.id))
        .map(|v| v.id.as_str())
        .collect();
    let mut ids = target.as_ref().map(|v| v.ids.clone()).unwrap_or_default();
    for row in &stage.archive.records {
        ids.entry(row.lineage.clone())
            .or_insert_with(|| Uuid::new_v4().to_string());
    }
    for row in &stage.archive.records {
        if let Content::Schedule {
            season,
            data: super::schedule::Entry::Exceptions { schedule_kind, .. },
        } = &row.content
        {
            let scope = ids.get(season).ok_or(INVALID)?;
            ids.insert(
                row.lineage.clone(),
                super::schedule::exception_id(scope, schedule_kind),
            );
        }
    }
    let mut historical_ids = BTreeSet::new();
    let mut observe = |id: &str| {
        if !ids.contains_key(id) {
            historical_ids.insert(id.to_owned());
        }
    };
    for record in &stage.archive.records {
        match &record.content {
            Content::RosterRun {
                snapshot,
                diagnostics,
                ..
            } => {
                history::references(snapshot, &mut observe);
                if let Some(data) = diagnostics {
                    history::references(data, &mut observe);
                }
            }
            Content::History { changes, .. } => history::references(changes, &mut observe),
            Content::Schedule { data, .. } => data.references(&mut observe),
            _ => (),
        }
    }
    if ids.len() + historical_ids.len() > super::model::MAX_RECORDS * 2 {
        return Err("ARCHIVE_SIZE: This archive has too many historical identities.".into());
    }
    for id in &historical_ids {
        ids.insert(id.clone(), Uuid::new_v4().to_string());
    }
    let local = |id: &str| ids.get(id).cloned().unwrap_or_else(|| id.to_owned());
    let league = local(&stage.archive.league_lineage);
    // A staged schedule is tied to the revision of the league it reviewed. An independent copy
    // with archived reviews therefore starts on the source revision.
    let archived_review = stage
        .archive
        .records
        .iter()
        .any(|r| matches!(r.content.kind(), "scheduleRun" | "rosterRun"));
    let starting_revision = if archived_review {
        stage.archive.source.revision.max(1)
    } else {
        0
    };
    let highest_roster = stage
        .archive
        .records
        .iter()
        .filter_map(|row| match &row.content {
            Content::RosterRun { revision, .. } if selected.contains(row.lineage.as_str()) => {
                Some(*revision)
            }
            _ => None,
        })
        .max()
        .unwrap_or(0);
    let revision = stage
        .base_revision
        .map_or(starting_revision.max(highest_roster), |n| {
            if selected.is_empty() {
                n
            } else {
                n.saturating_add(1).max(highest_roster)
            }
        });
    if revision == i64::MAX {
        return Err(INVALID.into());
    }
    let previous_records: BTreeMap<_, _> = target
        .as_ref()
        .into_iter()
        .flat_map(|v| v.archive.records.iter())
        .map(|v| (&v.lineage, &v.content))
        .collect();
    let mut result_records: BTreeMap<_, _> = previous_records
        .iter()
        .map(|(id, data)| ((*id).clone(), (*data).clone()))
        .collect();
    let changes_by_id: BTreeMap<_, _> = changes.iter().map(|c| (c.id.as_str(), c)).collect();
    for row in &stage.archive.records {
        if selected.contains(row.lineage.as_str()) {
            let result = changes_by_id[row.lineage.as_str()]
                .replacement
                .as_ref()
                .unwrap_or(&row.content);
            result_records.insert(row.lineage.clone(), result.clone());
        }
    }
    let (active, league_name) = match result_records.get(&stage.archive.league_lineage) {
        Some(Content::League {
            name,
            active_season,
        }) => (local(active_season), name),
        _ => return Err(INVALID.into()),
    };
    super::model::validate_graph(&stage.archive.league_lineage,league_name,result_records.iter().map(|(id,data)|(id.as_str(),data)))
        .map_err(|_|"ARCHIVE_CONFLICT: The selected changes and preserved local records would leave an inconsistent league. Review this import or open it as a separate league.")?;
    // Populate parent rows first. Clear membership only for the teams selected by this exact preview.
    for row in &stage.archive.records {
        if selected.contains(row.lineage.as_str()) && matches!(row.content, Content::Team { .. }) {
            db(tx.execute(
                "DELETE FROM local_team_members WHERE team_id=?",
                [local(&row.lineage)],
            ))?;
        }
    }
    for kind in [
        "league",
        "season",
        "division",
        "player",
        "team",
        "rosterRun",
        "location",
        "field",
        "subfield",
        "practiceSlot",
        "gameSlot",
        "blackout",
        "removedBlackout",
        "removedGame",
        "removedPractice",
        "game",
        "practice",
        "scheduleExceptions",
        "finishedScheduleRun",
        "scheduleRun",
        "history",
    ] {
        for row in stage.archive.records.iter().filter(|r| {
            selected.contains(r.lineage.as_str())
                && result_records[&r.lineage].write_phase() == kind
        }) {
            let id = local(&row.lineage);
            let result = &result_records[&row.lineage];
            match result {
                Content::League {
                    name,
                    active_season,
                } => {
                    wrote(tx.execute("INSERT INTO local_leagues(id,owner_id,name,season_id,revision) VALUES (?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,season_id=excluded.season_id WHERE owner_id=excluded.owner_id",params![id,profile,name,local(active_season),revision]))?;
                }
                Content::Season {
                    league: family,
                    name,
                    year,
                    settings,
                } => {
                    let settings = settings.as_ref().unwrap_or(&Value::Null);
                    wrote(tx.execute("INSERT INTO local_seasons(id,league_id,name,season_year,time_zone,start_date,end_date) VALUES (?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,season_year=excluded.season_year,time_zone=excluded.time_zone,start_date=excluded.start_date,end_date=excluded.end_date WHERE league_id=excluded.league_id",params![id,local(family),name,year,settings["timeZone"].as_str(),settings["startDate"].as_str(),settings["endDate"].as_str()]))?;
                }
                Content::Division {
                    season,
                    name,
                    roster_limits,
                    eligibility,
                    schedule_rules,
                } => {
                    let band = eligibility.as_ref().unwrap_or(&Value::Null);
                    let rules = schedule_rules.as_ref();
                    wrote(tx.execute("INSERT INTO local_divisions(id,season_id,name,roster_limits,min_age,max_age,gender_policy,birthdate_start,birthdate_end,practices_per_week,practice_only) VALUES (?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,roster_limits=excluded.roster_limits,min_age=excluded.min_age,max_age=excluded.max_age,gender_policy=excluded.gender_policy,birthdate_start=excluded.birthdate_start,birthdate_end=excluded.birthdate_end,practices_per_week=excluded.practices_per_week,practice_only=excluded.practice_only WHERE season_id=excluded.season_id",params![id,local(season),name,roster_limits.as_ref().map(Value::to_string),band["minAge"].as_i64(),band["maxAge"].as_i64(),band["genderPolicy"].as_str(),band["birthdateStart"].as_str(),band["birthdateEnd"].as_str(),rules.map_or(1,|v|v.practices_per_week),rules.is_some_and(|v|v.practice_only)]))?;
                }
                Content::Player {
                    season,
                    division,
                    external_id,
                    attributes,
                    modified_by,
                    modified_at,
                } => {
                    wrote(tx.execute("INSERT INTO local_players(id,season_id,division_id,external_id,attributes,modified_by,modified_at) VALUES (?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET division_id=excluded.division_id,external_id=excluded.external_id,attributes=excluded.attributes,modified_by=excluded.modified_by,modified_at=excluded.modified_at WHERE season_id=excluded.season_id",params![id,local(season),division.as_deref().map(&local),external_id,attributes.to_string(),modified_by,modified_at]))?;
                }
                Content::Team {
                    division,
                    name,
                    locked,
                    players,
                } => {
                    wrote(tx.execute("INSERT INTO local_teams(id,division_id,name,locked) VALUES (?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,locked=excluded.locked WHERE division_id=excluded.division_id",params![id,local(division),name,locked]))?;
                    for (position, player) in players.iter().enumerate() {
                        db(tx.execute("INSERT INTO local_team_members(team_id,player_id,position) VALUES (?,?,?)",params![id,local(player),position as i64]))?;
                    }
                }
                Content::RosterRun {
                    season,
                    division,
                    revision,
                    snapshot,
                    diagnostics,
                } => {
                    let mut snapshot = snapshot.clone();
                    history::remap(&mut snapshot, &local);
                    let mut diagnostic = diagnostics.clone();
                    if let Some(ref mut d) = diagnostic {
                        history::remap(d, &local);
                    }
                    db(tx.execute("INSERT INTO local_roster_runs(id,season_id,division_id,revision,snapshot,diagnostics) VALUES (?,?,?,?,?,?)",params![id,local(season),local(division),revision,snapshot.to_string(),diagnostic.map(|v|v.to_string())]))?;
                }
                Content::History { .. } => {
                    db(tx.execute("INSERT INTO local_archive_history(league_id,lineage,content) VALUES (?,?,?)",params![league,row.lineage,serde_json::to_string(&row.content).map_err(|_|INVALID)?]))?;
                }
                Content::Facility { season, data } => {
                    let mut adjusted = data.clone();
                    history::remap(&mut adjusted, &local);
                    let season = season
                        .as_deref()
                        .map(&local)
                        .unwrap_or_else(|| active.clone());
                    crate::local_domain::restore_portable_facility(
                        &tx, &league, &season, adjusted,
                    )?;
                }
                Content::Subfield {
                    field,
                    label,
                    active,
                } => {
                    wrote(tx.execute("INSERT INTO local_field_subunits(id,field_id,label,active) VALUES (?,?,?,?) ON CONFLICT(id) DO UPDATE SET label=excluded.label,active=excluded.active WHERE field_id=excluded.field_id",params![id,local(field),label,active]))?;
                }
                Content::RemovedFixture { season, before } => {
                    if matches!(
                        previous_records.get(&row.lineage),
                        Some(Content::Schedule { .. })
                    ) {
                        let sql = match before.kind() {
                            "game" => "DELETE FROM local_games WHERE season_id=? AND id=? AND published=0 AND NOT EXISTS(SELECT 1 FROM local_scores WHERE game_id=local_games.id)",
                            "practice" => "DELETE FROM local_practices WHERE season_id=? AND id=? AND locked=0",
                            _ => return Err(INVALID.into()),
                        };
                        wrote(tx.execute(sql, params![local(season), id]))?;
                    }
                }
                Content::RemovedBlackout { season, .. } => {
                    if matches!(
                        previous_records.get(&row.lineage),
                        Some(Content::Facility { .. })
                    ) {
                        wrote(tx.execute("DELETE FROM local_blackouts WHERE id=? AND season_id=? AND league_id=?",params![id,local(season),league]))?;
                    }
                }
                Content::Schedule { season, data } => {
                    super::schedule::write(
                        &tx,
                        &league,
                        &local(season),
                        &id,
                        data,
                        &local,
                        revision,
                        target.is_none(),
                    )?;
                }
            }
            let baseline = serde_json::to_string(&row.content).map_err(|_| INVALID)?;
            let data = serde_json::to_string(result).map_err(|_| INVALID)?;
            db(tx.execute("INSERT INTO local_archive_records(league_id,local_id,lineage,baseline) VALUES (?,?,?,?) ON CONFLICT(league_id,local_id) DO UPDATE SET lineage=excluded.lineage,baseline=excluded.baseline",params![league,id,row.lineage,baseline]))?;
            db(tx.execute("INSERT INTO local_archive_versions(league_id,operation_id,lineage,before_content,after_content) VALUES (?,?,?,?,?)",params![league,operation,row.lineage,previous_records.get(&row.lineage).map(|v|serde_json::to_string(v)).transpose().map_err(|_|INVALID)?,data]))?;
        }
    }
    for (id, content) in &result_records {
        if matches!(content, Content::Season { .. }) {
            crate::local_domain::validate_restored_schedule(&tx, &league, &local(id))?;
        }
    }
    for lineage in historical_ids {
        db(tx.execute("INSERT INTO local_archive_records(league_id,local_id,lineage,baseline) VALUES (?,?,?,NULL) ON CONFLICT(league_id,lineage) DO NOTHING",params![league,local(&lineage),lineage]))?;
    }
    for (actor, name) in &stage.archive.source.actors {
        if actor != profile {
            db(tx.execute("INSERT INTO local_archive_actors(league_id,actor,name) VALUES (?,?,?) ON CONFLICT(league_id,actor) DO NOTHING",params![league,actor,name]))?;
        }
    }
    let result = json!({"leagueId":league,"seasonId":active,"revision":revision,"applied":selected.len(),"kept":changes.len()-selected.len()});
    if !selected.is_empty() {
        db(tx.execute(
            "UPDATE local_leagues SET revision=? WHERE owner_id=? AND id=?",
            params![revision, profile, league],
        ))?;
        let summary = json!({"sourceArchive":stage.archive.archive_id,"sourceRevision":stage.archive.source.revision,"mode":if target.is_some(){"update"}else{"copy"},"applied":selected.len(),"kept":changes.len()-selected.len()});
        db(tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES (?,?,?,?,?,?,?)",params![operation,league,profile,revision,json!({"type":"importLeagueArchive","operationId":operation}).to_string(),result.to_string(),summary.to_string()]))?;
    }
    db(tx.execute("INSERT INTO local_archive_receipts(operation_id,league_id,profile_id,preview_id,selection,result) VALUES (?,?,?,?,?,?)",params![operation,league,profile,stage.id,serde_json::to_string(overrides).map_err(|_|INVALID)?,result.to_string()]))?;
    db(tx.commit())?;
    Ok(result)
}

pub(super) fn wrote(result: rusqlite::Result<usize>) -> Result<()> {
    if db(result)? != 1 {
        return Err(
            "ARCHIVE_SCOPE: A record could not be updated in its reviewed league and season."
                .into(),
        );
    }
    Ok(())
}
