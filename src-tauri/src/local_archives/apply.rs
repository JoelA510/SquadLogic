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

// Both copies may have imported under names the other copy has never seen.
fn merge_division_aliases(base: Option<&Value>, local: &Value, incoming: &mut Value) {
    if incoming["kind"] != "division" {
        return;
    }
    let renamed =
        local["name"] != incoming["name"] && !base.is_some_and(|b| b["name"] == incoming["name"]);
    let aliases_changed = local["importAliases"] != incoming["importAliases"]
        && incoming["importAliases"].is_array()
        && !base.is_some_and(|b| b["importAliases"] == incoming["importAliases"]);
    if !renamed && !aliases_changed {
        return;
    }
    let canonical = if renamed {
        &incoming["name"]
    } else {
        &local["name"]
    };
    let Some(name) = canonical.as_str() else {
        return;
    };
    let mut seen = BTreeSet::from([name.to_lowercase()]);
    let mut aliases = Vec::new();
    for item in [local, incoming] {
        for alias in item["importAliases"]
            .as_array()
            .into_iter()
            .flatten()
            .chain(std::iter::once(&item["name"]))
            .filter_map(Value::as_str)
        {
            if seen.insert(alias.to_lowercase()) {
                aliases.push(alias.to_owned());
            }
        }
    }
    if !aliases.is_empty() || incoming.get("importAliases").is_some() {
        incoming["importAliases"] = json!(aliases);
    }
}

fn ground_end_dates<'a>(
    data: &'a Value,
    rows: &BTreeMap<&str, &'a Content>,
) -> Vec<(bool, &'a str)> {
    let venue = match data["kind"].as_str() {
        Some("location") => true,
        Some("field") => false,
        _ => return vec![],
    };
    let mut limits = Vec::new();
    if let Some(end) = data["effective_to"].as_str() {
        limits.push((venue, end));
    }
    if !venue {
        if let Some(Content::Facility { data: parent, .. }) =
            data["location_id"].as_str().and_then(|k| rows.get(k))
        {
            if let Some(end) = parent["effective_to"].as_str() {
                limits.push((false, end));
            }
        }
    }
    limits
}

pub(super) fn reviewed_differences(
    tx: &mut rusqlite::Transaction,
    archive: &Archive,
    current: Option<&LocalRecords>,
    profile: &str,
) -> Result<Vec<Change>> {
    let mut changes = differences(archive, current)?;
    let Some(data) = current else {
        return Ok(changes);
    };
    let local = |id: &str| data.ids.get(id).cloned().unwrap_or_else(|| id.to_owned());
    let current: BTreeMap<_, _> = data
        .archive
        .records
        .iter()
        .map(|r| (r.lineage.as_str(), &r.content))
        .collect();
    let incoming: BTreeMap<_, _> = archive
        .records
        .iter()
        .map(|r| (r.lineage.as_str(), &r.content))
        .collect();
    // If the same review moves an occurrence, only the complete set of confirmed records
    // can establish whether its previous field can retire on the proposed date.
    let changes_bookings = changes.iter().any(|r| {
        matches!(
            r.kind.as_str(),
            "game" | "practice" | "removedFixture" | "practiceException"
        )
    });
    if !changes_bookings {
        for row in &mut changes {
            let next = row
                .replacement
                .as_ref()
                .or_else(|| incoming.get(row.id.as_str()).copied());
            if let (
                Some(Content::Subfield {
                    effective_to: Some(end),
                    ..
                }),
                Some(Content::Subfield { .. }),
            ) = (next, current.get(row.id.as_str()).copied())
            {
                if let Err(e) = crate::local_domain::check_portable_subfield_end(
                    tx,
                    &local(&archive.league_lineage),
                    &local(&row.id),
                    end,
                ) {
                    if let Some(reason) = e.strip_prefix("CONFLICT: ") {
                        row.blocked_reason = Some(reason.into());
                        row.conflict = true;
                    } else {
                        return Err(e);
                    }
                }
            }
            if let Some(Content::Facility { data: ground, .. }) = next {
                for (venue, end) in ground_end_dates(ground, &incoming) {
                    if let Err(e) = crate::local_domain::check_portable_ground_end(
                        tx,
                        &local(&archive.league_lineage),
                        &local(&row.id),
                        venue,
                        end,
                    ) {
                        if let Some(reason) = e.strip_prefix("CONFLICT: ") {
                            row.blocked_reason = Some(reason.into());
                            row.conflict = true;
                        } else {
                            return Err(e);
                        }
                    }
                }
            }
        }
    }
    for row in &mut changes {
        if row.blocked_reason.is_none()
            && matches!(
                incoming.get(row.id.as_str()),
                Some(Content::RemovedCoach { .. })
            )
            && matches!(current.get(row.id.as_str()), Some(Content::Coach { .. }))
        {
            if let Some(reason) =
                super::operations::removed_coach::dependencies(tx, &local(&row.id))?
            {
                row.blocked_reason = Some(reason.into());
                row.conflict = true;
            }
        }
    }
    for row in &mut changes {
        if row.blocked_reason.is_some() {
            continue;
        }
        let Some(Content::Facility {
            data: old,
            sharing: old_scope,
            ..
        }) = current.get(row.id.as_str())
        else {
            continue;
        };
        let next = row
            .replacement
            .as_ref()
            .or_else(|| incoming.get(row.id.as_str()).copied());
        let Some(Content::Facility {
            season: Some(origin),
            data: record,
            sharing,
        }) = next
        else {
            continue;
        };
        if old_scope.is_none() && sharing.is_none() {
            continue;
        }
        if sharing
            .iter()
            .flat_map(|s| &s.season_ids)
            .any(|s| !data.ids.contains_key(s))
        {
            continue;
        }
        let mut adjusted = record.clone();
        history::remap(&mut adjusted, &local);
        let mut savepoint = store::db(tx.savepoint())?;
        let result = super::shared::restore(
            &savepoint,
            profile,
            &local(&archive.league_lineage),
            &local(origin),
            &local(&row.id),
            &adjusted,
            sharing.as_ref(),
            &local,
            old != record,
            false,
        );
        store::db(savepoint.rollback())?;
        if let Err(error) = result {
            if let Some(reason) = error
                .strip_prefix("CONFLICT: ")
                .or_else(|| error.strip_prefix("LOCKED: "))
            {
                row.blocked_reason = Some(reason.to_string());
                row.conflict = true;
            } else {
                return Err(error);
            }
        }
    }
    let mut preview = store::db(tx.savepoint())?;
    for (lineage, season, job) in super::schedule_files::rollbacks(archive, data) {
        let outcome = crate::local_domain::rollback_portable_schedule_journal(
            &preview,
            &local(&archive.league_lineage),
            &local(season),
            &local(lineage),
            job.rollback_revision()?,
        );
        let ids = job.affected(season)?;
        if let Some(row) = changes.iter_mut().find(|r| r.id == lineage) {
            row.fields.push(json!({"field":"Schedule file rollback","before":"Applied","incoming":format!("Restore the prior values of {} affected records",ids.len()),"conflict":false}));
        }
        if let Err(error) = outcome {
            let reason = error
                .strip_prefix("CONFLICT: ")
                .ok_or_else(|| error.clone())?;
            for row in changes
                .iter_mut()
                .filter(|r| r.id == lineage || ids.contains(&r.id))
            {
                row.blocked_reason = Some(reason.to_owned());
                row.conflict = true;
            }
        }
    }
    store::db(preview.rollback())?;
    Ok(changes)
}
pub(super) fn differences(archive: &Archive, local: Option<&LocalRecords>) -> Result<Vec<Change>> {
    let source_actors = super::attribution::by_record(archive);
    let destination_actors = local.map(|v| super::attribution::by_record(&v.archive));
    let names: BTreeMap<_, _> = local
        .into_iter()
        .flat_map(|v| v.archive.records.iter())
        .chain(archive.records.iter())
        .filter(|v| {
            matches!(
                v.content,
                Content::Player { .. } | Content::Team { .. } | Content::Coach { .. }
            )
        })
        .map(|v| (v.lineage.as_str(), v.content.label()))
        .collect();
    let current: BTreeMap<_, _> = local
        .into_iter()
        .flat_map(|v| &v.archive.records)
        .map(|v| (v.lineage.as_str(), &v.content))
        .collect();
    let known = current.keys().copied().collect::<BTreeSet<_>>();
    let unseen = super::attribution::recorded(archive, Some(&known));
    let locked = super::lifecycle::LockedSeasons::new(&current, &archive.records);
    let mut changes = Vec::new();
    for incoming in &archive.records {
        let old = current.get(incoming.lineage.as_str()).copied();
        // An organization's copy of a history record says which facility
        // documents it does not hold; this league still holds them. That is
        // the same change, so the richer local record stays as it is.
        if old.is_some_and(|saved| saved.equivalent(&incoming.content)) {
            continue;
        }
        let removal_transition = matches!(
            (old.map(Content::kind), incoming.content.kind()),
            (
                Some("location" | "field" | "subfield" | "practiceSlot" | "gameSlot"),
                "removedFacility"
            ) | (
                Some("removedFacility"),
                "location" | "field" | "subfield" | "practiceSlot" | "gameSlot"
            ) | (Some("coach"), "removedCoach")
                | (Some("removedCoach"), "coach")
                | (Some("blackout"), "removedBlackout")
                | (Some("removedBlackout"), "blackout")
                | (Some("game" | "practice"), "removedFixture")
                | (Some("removedFixture"), "game" | "practice")
        );
        let retire = matches!((old,&incoming.content),(Some(Content::Schedule{data,..}), Content::HistoricalGame{..}) if data.kind()=="game");
        let promote = matches!((old,&incoming.content),(Some(Content::HistoricalGame{original_fixture:None,..}),Content::Schedule{data,..}) if data.kind()=="game");
        if !retire
            && !promote
            && !removal_transition
            && old.is_some_and(|v| v.kind() != incoming.content.kind())
        {
            return Err(INVALID.into());
        }
        if old.is_some()
            && !retire
            && matches!(
                incoming.content,
                Content::History { .. }
                    | Content::RosterRun { .. }
                    | Content::Publication { .. }
                    | Content::OperationReceipt { .. }
                    | Content::HistoricalGame { .. }
            )
        {
            return Err("ARCHIVE_CONFLICT: An immutable history entry already exists with different contents.".into());
        }
        if let (
            Some(Content::Schedule {
                season: left,
                data:
                    super::schedule::Entry::Run {
                        schedule_kind: k,
                        review: r,
                        stage_revision: v,
                        ..
                    },
            }),
            Content::Schedule {
                season: right,
                data:
                    super::schedule::Entry::Run {
                        schedule_kind: n,
                        review: a,
                        stage_revision: i,
                        ..
                    },
            },
        ) = (old, &incoming.content)
        {
            if left != right || k != n || r != a || v != i {
                return Err("ARCHIVE_CONFLICT: A saved schedule review has different original assignments or scope.".into());
            }
        }
        let mut baseline = local.and_then(|v| v.baseline.get(&incoming.lineage));
        if old.is_some() && baseline == Some(&incoming.content) {
            if !unseen.contains_key(&incoming.lineage) {
                continue;
            }
            // The peer changed this record and deliberately returned to its former value.
            baseline = None;
        }
        if let (
            Some(Content::PracticePreference {
                season: prior_season,
                rule: prior,
            }),
            Content::PracticePreference { season, rule },
        ) = (old, &incoming.content)
        {
            if prior_season != season {
                return Err(INVALID.into());
            }
            for key in [
                "id",
                "teamId",
                "coachId",
                "source",
                "createdBy",
                "createdAt",
            ] {
                if prior[key] != rule[key] {
                    return Err("ARCHIVE_CONFLICT: The original practice rule, team, coach and source must be preserved.".into());
                }
            }
        }
        super::schedule_files::check_versions(old, &incoming.content)?;
        let mut fields = Vec::new();
        let (replacement, action) = if promote {
            fields.push(json!({"field":"Schedule","before":"Previous run history","incoming":"Current game","conflict":true}));
            (None, "republish")
        } else if retire {
            fields.push(json!({"field":"Schedule","before":"Current game","incoming":"Previous run history","conflict":false}));
            (None, "archive")
        } else if removal_transition {
            let removing = matches!(
                incoming.content,
                Content::RemovedBlackout { .. }
                    | Content::RemovedFixture { .. }
                    | Content::RemovedCoach { .. }
                    | Content::RemovedFacility { .. }
            );
            let fixture = matches!(
                old,
                Some(Content::Schedule { .. } | Content::RemovedFixture { .. })
            );
            let matched = matches!((old,&incoming.content),(Some(Content::Facility{season:Some(local_season),data,..}),Content::RemovedBlackout{season,before}) if local_season==season&&data==before);
            let coach = matches!(
                old,
                Some(Content::Coach { .. } | Content::RemovedCoach { .. })
            );
            let matched = matched
                || matches!((old,&incoming.content),(Some(item),Content::RemovedFacility{season,before}) if super::operations::facilities::matched(item,season,before));
            let matched = matched
                || matches!((old,&incoming.content),(Some(Content::Coach{season:s,data}),Content::RemovedCoach{season,before}) if s==season && data==before);
            let matched = matched
                || matches!((old,&incoming.content),(Some(Content::Schedule{season:s,data}),Content::RemovedFixture{season,before,..}) if s==season && data.assignment(&incoming.lineage).as_ref()==Some(before));
            fields.push(json!({"field":if matches!(incoming.content,Content::RemovedFacility{..})||matches!(old,Some(Content::RemovedFacility{..})){"Facility"}else if fixture{"Scheduled assignment"}else if coach{"Coach"}else{"Closure"},"before":if removing{"Saved"}else{"Removed"},"incoming":if removing{"Removed"}else{"Restore"},"conflict":fixture || !matched}));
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
            // A missing optional property carries no decision to clear it. Newer files
            // encode a deliberate clear as JSON null.
            if source["kind"] == "facility" {
                for key in ["address", "effective_to", "max_age", "label"] {
                    if source["data"].get(key).is_none() {
                        if let Some(prior) = old["data"].get(key) {
                            source["data"][key] = prior.clone();
                        }
                    }
                }
            }
            if archive.schema_version < 14 && source["kind"] == "subfield" {
                source["effectiveTo"] = old["effectiveTo"].clone();
            }
            if archive.schema_version < 9 && old.get("sharing").is_some() {
                source["sharing"] = old["sharing"].clone();
            }
            if archive.schema_version < 7 && old.get("lifecycle").is_some() {
                source["lifecycle"] = old["lifecycle"].clone();
            }
            if archive.schema_version < 5 {
                for key in ["rating", "staff"] {
                    if let Some(v) = old.get(key) {
                        source[key] = v.clone();
                    }
                }
                if source["scheduleRules"].is_object() {
                    for key in ["practiceMinutes", "practicePairs"] {
                        if let Some(v) = old["scheduleRules"].get(key) {
                            source["scheduleRules"][key] = v.clone();
                        }
                    }
                }
            }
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
            merge_division_aliases(base.as_ref(), &old, &mut source);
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
        let blocked_reason = if let Some(reason) = locked.blocked(
            &incoming.lineage,
            old,
            replacement.as_ref().unwrap_or(&incoming.content),
        ) {
            Some(reason)
        } else if let Some(reason) = super::dated_practice::blocked(
            old,
            replacement.as_ref().unwrap_or(&incoming.content),
            local.is_some(),
            &current,
        ) {
            Some(reason)
        } else if let (
            Some(Content::PracticePreference { rule: prior, .. }),
            Some(Content::PracticePreference { rule, .. }),
        ) = (old, replacement.as_ref())
        {
            super::preferences::check_update(prior, rule)
                .err()
                .map(|v| {
                    v.strip_prefix("ARCHIVE_CONFLICT: ")
                        .unwrap_or(&v)
                        .to_string()
                })
        } else if matches!(
            (old, &incoming.content),
            (
                Some(Content::Facility {
                    sharing: Some(_),
                    ..
                }),
                Content::RemovedBlackout { .. }
            )
        ) {
            Some(
                "Release the shared closure from other seasons in Fields before removing it."
                    .to_string(),
            )
        } else if let (
            Some(Content::HistoricalGame {
                season: was,
                run: old,
                ..
            }),
            Content::Schedule { season, .. },
        ) = (old, &incoming.content)
        {
            (was!=season||!super::operations::historical_games::later_run(archive,&current,&incoming.lineage,old)).then(||"Only a later completed game run can return this historical fixture to the current schedule.".into())
        } else if let (
            Some(Content::Schedule {
                season: current_season,
                data: live,
            }),
            Content::HistoricalGame {
                season, run, data, ..
            },
        ) = (old, &incoming.content)
        {
            let source = super::operations::fixture_source_id(&incoming.lineage);
            let key = super::schedule_files::key_id(&incoming.lineage);
            let source_matches = matches!(current.get(source.as_str()),Some(Content::FixtureSource{run:original,..}) if original==run);
            let external_matches = match current.get(key.as_str()) {
                Some(Content::ScheduleFileKey { external_ref, .. }) => {
                    data.matches_external(external_ref.as_deref())
                }
                None => true,
                _ => false,
            };
            (current_season!=season || !source_matches || !external_matches || !data.visible_match(live,&incoming.lineage)).then(||"The receiving game has a different run, score, booking, reference or publication state. Keep the current fixture and review the source schedule.".to_owned())
        } else if matches!((old,&incoming.content),(Some(item),Content::RemovedFacility{season,before}) if !super::operations::facilities::matched(item,season,before))
        {
            Some("This facility or its season sharing changed after the import. Keep its current record.".into())
        } else if matches!(old, Some(Content::RemovedFacility { .. })) {
            Some("This facility was removed by a confirmed rollback. Create a new record to restore availability.".into())
        } else if matches!((old,&incoming.content),(Some(Content::Coach{season:s,data}),Content::RemovedCoach{season,before}) if s!=season || data!=before)
        {
            Some("This coach changed after the import. Keep their current record.".into())
        } else if matches!(
            (old, &incoming.content),
            (Some(Content::RemovedCoach { .. }), Content::Coach { .. })
        ) {
            Some("This coach was removed by a confirmed rollback. Import the coach again to create a new registration.".into())
        } else if let Some(Content::Team {
            locked: true, name, ..
        }) = old
        {
            Some(format!("Unlock the {name} roster in Teams, then preview this archive again to change its name or members."))
        } else if let (Some(Content::Schedule { data, .. }), Content::RemovedFixture { .. }) =
            (old, &incoming.content)
        {
            data.protected_removal()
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
            label: match &incoming.content {
                Content::PracticePreference { rule, .. } => {
                    let name = |k: &str| {
                        rule[k]
                            .as_str()
                            .and_then(|v| names.get(v).map(String::as_str))
                            .unwrap_or("Unrecorded")
                    };
                    format!(
                        "{} practice preference for {}",
                        name("coachId"),
                        name("teamId")
                    )
                }
                row => row.label(),
            },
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
    copy_name: Option<&str>,
) -> Result<Option<Value>> {
    let prior:Option<(String,String,String,String,Option<String>)>=db(db_conn.query_row("SELECT profile_id,preview_id,selection,result,copy_name FROM local_archive_receipts WHERE operation_id=?",[operation],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?))).optional())?;
    if let Some((owner, preview, selection, result, original_name)) = prior {
        if owner != profile
            || original_name.as_deref() != copy_name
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
    copy_name: Option<&str>,
) -> Result<Value> {
    confirm_from(
        conn,
        profile,
        stage,
        operation,
        overrides,
        copy_name,
        None,
        |_, _| Ok(()),
    )
}

pub(super) fn confirm_from(
    conn: &mut Connection,
    profile: &str,
    stage: &super::Staged,
    operation: &str,
    overrides: &BTreeSet<String>,
    copy_name: Option<&str>,
    connection_baseline: Option<&BTreeMap<String, Content>>,
    checkpoint: impl FnOnce(&Connection, &Value) -> Result<()>,
) -> Result<Value> {
    let mut tx = db(conn.transaction_with_behavior(TransactionBehavior::Immediate))?;
    if let Some(prior) = previous(&tx, profile, &stage.id, operation, overrides, copy_name)? {
        return Ok(prior);
    }
    if !super::model::valid_id(operation) {
        return Err(INVALID.into());
    }
    let mut target = stage
        .target
        .as_deref()
        .map(|id| store::read(&tx, profile, id))
        .transpose()?;
    if let (Some(local), Some(baseline)) = (&mut target, connection_baseline) {
        local.baseline = baseline.clone();
    }
    if target.as_ref().map(|v| v.archive.source.revision) != stage.base_revision {
        return Err(
            "ARCHIVE_STALE: The destination changed. Open a new preview before confirming.".into(),
        );
    }
    if target.is_some() && copy_name.is_some() {
        return Err(
            "ARCHIVE_NAME: A local copy name is only available when creating a separate league."
                .into(),
        );
    }
    let changes = reviewed_differences(&mut tx, &stage.archive, target.as_ref(), profile)?;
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
    let mut selected: BTreeSet<_> = changes
        .iter()
        .filter(|v| !v.conflict || overrides.contains(&v.id))
        .map(|v| v.id.as_str())
        .collect();
    let kept_players: BTreeSet<_> = changes
        .iter()
        .filter(|change| change.kind == "player" && !selected.contains(change.id.as_str()))
        .map(|change| change.id.as_str())
        .collect();
    for record in &stage.archive.records {
        if let Content::History {
            action, changes, ..
        } = &record.content
        {
            if action == "setPlayerAgeException"
                && changes["playerId"]
                    .as_str()
                    .is_some_and(|id| kept_players.contains(id))
            {
                selected.remove(record.lineage.as_str());
            }
        }
    }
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
            Content::Publication { baseline, .. } => {
                for id in baseline
                    .team_ids
                    .values()
                    .chain(baseline.field_ids.values())
                {
                    observe(id);
                }
            }
            Content::HistoricalGame {
                data,
                original_fixture,
                ..
            } => {
                data.references(&mut observe);
                if let Some(id) = original_fixture {
                    observe(id);
                }
            }
            Content::OperationReceipt { receipt, .. } => receipt.references(&mut observe),
            Content::ScheduleFileKey { fixture, .. } => observe(fixture),
            Content::ScheduleFileJob { job, .. } => job.references(&mut observe)?,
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
    let mut key_ids = Vec::new();
    for row in &stage.archive.records {
        if let Content::FixtureSource { fixture, .. } = &row.content {
            key_ids.push((
                row.lineage.clone(),
                super::operations::fixture_source_id(&local(fixture)),
            ));
        }
        if let Content::ScheduleFileKey { fixture, .. } = &row.content {
            key_ids.push((
                row.lineage.clone(),
                super::schedule_files::key_id(&local(fixture)),
            ));
        }
    }
    ids.extend(key_ids);
    let local = |id: &str| ids.get(id).cloned().unwrap_or_else(|| id.to_owned());
    let league = local(&stage.archive.league_lineage);
    // A staged schedule is tied to the revision of the league it reviewed. An independent copy
    // with archived reviews therefore starts on the source revision.
    let archived_review = stage.archive.records.iter().any(|r| {
        matches!(
            r.content.kind(),
            "scheduleRun" | "scheduleFileJob" | "rosterRun"
        )
    });
    let starting_revision = if archived_review {
        stage.archive.source.revision.max(1)
    } else {
        0
    };
    let adopted_file_job = stage.archive.records.iter().any(|row| {
        row.content.kind() == "scheduleFileJob" && selected.contains(row.lineage.as_str())
    });
    // Keep later local writes ordered after the accepted age decisions and roster runs.
    let highest_revision = stage
        .archive
        .records
        .iter()
        .filter_map(|row| match &row.content {
            Content::History {
                action, revision, ..
            } if action == "setPlayerAgeException" && selected.contains(row.lineage.as_str()) => {
                Some(*revision)
            }
            Content::RosterRun { revision, .. } if selected.contains(row.lineage.as_str()) => {
                Some(*revision)
            }
            _ => None,
        })
        .max()
        .unwrap_or(0);
    let revision = match stage.base_revision {
        None => starting_revision.max(highest_revision),
        Some(n) if selected.is_empty() => n,
        Some(n) => {
            let next = n.checked_add(1).ok_or(INVALID)?.max(highest_revision);
            if adopted_file_job {
                next.max(stage.archive.source.revision)
            } else {
                next
            }
        }
    };
    if revision == i64::MAX {
        return Err(INVALID.into());
    }
    let previous_records: BTreeMap<_, _> = target
        .as_ref()
        .into_iter()
        .flat_map(|v| v.archive.records.iter())
        .map(|v| (&v.lineage, &v.content))
        .collect();
    let mut rolled_back = false;
    if let Some(current) = &target {
        for (lineage, season, job) in super::schedule_files::rollbacks(&stage.archive, current) {
            if selected.contains(lineage) {
                crate::local_domain::rollback_portable_schedule_journal(
                    &tx,
                    &league,
                    &local(season),
                    &local(lineage),
                    job.rollback_revision()?,
                )?;
                rolled_back = true;
            }
        }
    }
    let mut result_records: BTreeMap<_, _> = if rolled_back {
        store::read_metadata(&tx, profile, &league)?
            .archive
            .records
            .into_iter()
            .map(|r| (r.lineage, r.content))
            .collect()
    } else {
        previous_records
            .iter()
            .map(|(id, data)| ((*id).clone(), (*data).clone()))
            .collect()
    };
    let changes_by_id: BTreeMap<_, _> = changes.iter().map(|c| (c.id.as_str(), c)).collect();
    for row in &stage.archive.records {
        if selected.contains(row.lineage.as_str()) {
            let result = changes_by_id[row.lineage.as_str()]
                .replacement
                .as_ref()
                .unwrap_or(&row.content);
            if matches!(result, Content::HistoricalGame { .. })
                && matches!(
                    previous_records.get(&row.lineage),
                    Some(Content::Schedule { .. })
                )
            {
                result_records.remove(&super::operations::fixture_source_id(&row.lineage));
                result_records.remove(&super::schedule_files::key_id(&row.lineage));
            }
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
    let effective = result_records
        .iter()
        .map(|(id, row)| (id.as_str(), row))
        .collect();
    super::people::validate_active_staff(&effective)?;
    // Populate parent rows first. Clear membership only for the teams selected by this exact preview.
    for row in &stage.archive.records {
        if selected.contains(row.lineage.as_str()) && matches!(row.content, Content::Team { .. }) {
            db(tx.execute(
                "DELETE FROM local_team_members WHERE team_id=?",
                [local(&row.lineage)],
            ))?;
        }
    }
    // A league can have only one live season. Release a reviewed outgoing season before inserting
    // the incoming active row, irrespective of UUID order in the portable file.
    for row in &stage.archive.records {
        if selected.contains(row.lineage.as_str())
            && matches!(&result_records[&row.lineage],Content::Season{lifecycle:Some(l),..} if l.status=="completed")
        {
            db(tx.execute("UPDATE local_seasons SET status='completed',status_inferred=0 WHERE id=? AND league_id=? AND status='active'",params![local(&row.lineage),league]))?;
        }
    }
    for kind in [
        "league",
        "season",
        "division",
        "player",
        "coach",
        "team",
        "rosterRun",
        "location",
        "field",
        "subfield",
        "practiceSlot",
        "gameSlot",
        "blackout",
        "removedBlackout",
        "removedCoach",
        "removedFacility",
        "removedFixture",
        "game",
        "practice",
        "scheduleExceptions",
        "scheduleFileKey",
        "scheduleFileJob",
        "closedScheduleRun",
        "stagedScheduleRun",
        "permit",
        "publicationBaseline",
        "operationReceipt",
        "fixtureSource",
        "historicalGame",
        "practicePreference",
        "practiceException",
        "practiceLighting",
        "history",
    ] {
        let mut rows: Vec<_> = stage
            .archive
            .records
            .iter()
            .filter(|r| {
                if !selected.contains(r.lineage.as_str()) {
                    return false;
                }
                let result = &result_records[&r.lineage];
                match result {
                    Content::Schedule {
                        data: super::schedule::Entry::Run { status, .. },
                        ..
                    } => {
                        if status == "staged" {
                            kind == "stagedScheduleRun"
                        } else {
                            kind == "closedScheduleRun"
                        }
                    }
                    _ => result.kind() == kind,
                }
            })
            .collect();
        if kind == "removedFacility" {
            rows.sort_by_key(|row| match &row.content {
                Content::RemovedFacility { before, .. } => {
                    super::operations::facilities::order(before)
                }
                _ => 4,
            });
        }
        if kind == "publicationBaseline" {
            // A fresh copy assigns its own local versions in source publication order.
            rows.sort_by_key(|r| match &r.content {
                Content::Publication { baseline, .. } => (
                    baseline.origin_version,
                    baseline.recorded_at.as_str(),
                    r.lineage.as_str(),
                ),
                _ => unreachable!("only publication records enter this pass"),
            });
        }
        for row in rows {
            let id = local(&row.lineage);
            let result = &result_records[&row.lineage];
            match result {
                Content::League {
                    name,
                    active_season,
                } => {
                    wrote(tx.execute("INSERT INTO local_leagues(id,owner_id,name,season_id,revision) VALUES (?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,season_id=excluded.season_id WHERE local_leagues.id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=excluded.owner_id)",params![id,profile,name,local(active_season),revision]))?;
                }
                Content::Season {
                    league: family,
                    name,
                    year,
                    settings,
                    lifecycle,
                } => {
                    if let Some(Content::Season {
                        settings: prior, ..
                    }) = previous_records.get(&row.lineage)
                    {
                        if prior != settings {
                            let next=settings.as_ref().ok_or("ARCHIVE_LOCKED: Configure the destination season dates and time zone before changing saved schedule settings.")?;
                            crate::local_domain::apply_portable_season_settings(&tx, &id, next)?;
                        }
                    }
                    let settings = settings.as_ref().unwrap_or(&Value::Null);
                    wrote(tx.execute("INSERT INTO local_seasons(id,league_id,name,season_year,time_zone,start_date,end_date) VALUES (?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,season_year=excluded.season_year,time_zone=excluded.time_zone,start_date=excluded.start_date,end_date=excluded.end_date WHERE league_id=excluded.league_id",params![id,local(family),name,year,settings["timeZone"].as_str(),settings["startDate"].as_str(),settings["endDate"].as_str()]))?;
                    let inferred = super::lifecycle::Lifecycle::legacy(id == active);
                    let life = lifecycle.as_ref().unwrap_or(&inferred);
                    wrote(tx.execute("UPDATE local_seasons SET status=?,status_inferred=?,age_cutoff_mode=?,age_cutoff_month=?,age_cutoff_day=? WHERE id=? AND league_id=?",
                        params![life.status,life.inferred,life.cutoff_mode,life.cutoff_month,life.cutoff_day,id,league]))?;
                }
                Content::Division {
                    season,
                    name,
                    import_aliases,
                    roster_limits,
                    eligibility,
                    schedule_rules,
                } => {
                    let band = eligibility.as_ref().unwrap_or(&Value::Null);
                    let rules = schedule_rules.as_ref();
                    wrote(tx.execute("INSERT INTO local_divisions(id,season_id,name,roster_limits,min_age,max_age,gender_policy,birthdate_start,birthdate_end,practices_per_week,practice_only,practice_minutes,practice_pairs,import_aliases) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET import_aliases=excluded.import_aliases,name=excluded.name,roster_limits=excluded.roster_limits,min_age=excluded.min_age,max_age=excluded.max_age,gender_policy=excluded.gender_policy,birthdate_start=excluded.birthdate_start,birthdate_end=excluded.birthdate_end,practices_per_week=excluded.practices_per_week,practice_only=excluded.practice_only,practice_minutes=excluded.practice_minutes,practice_pairs=excluded.practice_pairs WHERE season_id=excluded.season_id",params![id,local(season),name,roster_limits.as_ref().map(Value::to_string),band["minAge"].as_i64(),band["maxAge"].as_i64(),band["genderPolicy"].as_str(),band["birthdateStart"].as_str(),band["birthdateEnd"].as_str(),rules.map_or(1,|v|v.practices_per_week),rules.is_some_and(|v|v.practice_only),rules.and_then(|v|v.practice_minutes),serde_json::to_string(rules.map_or(&[][..],|v|v.practice_pairs.as_slice())).map_err(|_|INVALID)?,serde_json::to_string(import_aliases).map_err(|_|INVALID)?]))?;
                }
                Content::RemovedFacility { season, before } => {
                    super::operations::facilities::retain(
                        &tx,
                        &league,
                        &local(season),
                        &id,
                        before,
                        &local,
                        matches!(
                            previous_records.get(&row.lineage),
                            Some(Content::Facility { .. } | Content::Subfield { .. })
                        ),
                    )?;
                }
                Content::RemovedCoach { season, before } => {
                    super::operations::removed_coach::retain(
                        &tx,
                        &league,
                        &local(season),
                        &id,
                        before,
                        &local,
                        matches!(
                            previous_records.get(&row.lineage),
                            Some(Content::Coach { .. })
                        ),
                    )?
                }
                Content::Coach { season, data } => {
                    super::people::write_coach(&tx, &id, &local(season), data, &local)?
                }
                Content::Player {
                    age_exception_division,
                    rating,
                    season,
                    division,
                    external_id,
                    attributes,
                    modified_by,
                    modified_at,
                } => {
                    wrote(tx.execute("INSERT INTO local_players(id,season_id,division_id,external_id,attributes,modified_by,modified_at,rating,age_exception_division) VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET age_exception_division=excluded.age_exception_division,division_id=excluded.division_id,external_id=excluded.external_id,attributes=excluded.attributes,modified_by=excluded.modified_by,modified_at=excluded.modified_at,rating=excluded.rating WHERE season_id=excluded.season_id",params![id,local(season),division.as_deref().map(&local),external_id,attributes.to_string(),modified_by,modified_at,rating,age_exception_division.as_deref().map(&local)]))?;
                }
                Content::Team {
                    external,
                    division,
                    name,
                    locked,
                    players,
                    staff,
                } => {
                    wrote(tx.execute("INSERT INTO local_teams(id,division_id,name,locked,is_external) VALUES (?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,locked=excluded.locked WHERE division_id=excluded.division_id AND is_external=excluded.is_external",params![id,local(division),name,locked,external]))?;
                    super::people::write_staff(&tx, &id, staff.as_ref(), &local)?;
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
                Content::Facility {
                    season,
                    data,
                    sharing,
                } => {
                    let original = previous_records.get(&row.lineage);
                    let mut adjusted = data.clone();
                    history::remap(&mut adjusted, &local);
                    let season = season
                        .as_deref()
                        .map(&local)
                        .unwrap_or_else(|| active.clone());
                    let was_shared = matches!(
                        original,
                        Some(Content::Facility {
                            sharing: Some(_),
                            ..
                        })
                    );
                    let existed = matches!(original, Some(Content::Facility { .. }));
                    if existed && (was_shared || sharing.is_some()) {
                        let changed =
                            matches!(original,Some(Content::Facility {data:old,..}) if old!=data);
                        super::shared::restore(
                            &tx,
                            profile,
                            &league,
                            &season,
                            &id,
                            &adjusted,
                            sharing.as_ref(),
                            &local,
                            changed,
                            false,
                        )?;
                    } else {
                        crate::local_domain::restore_portable_facility(
                            &tx,
                            &league,
                            &season,
                            adjusted.clone(),
                            existed,
                        )?;
                        if sharing.is_some() {
                            super::shared::restore(
                                &tx,
                                profile,
                                &league,
                                &season,
                                &id,
                                &adjusted,
                                sharing.as_ref(),
                                &local,
                                false,
                                target.is_none(),
                            )?;
                        }
                    }
                }
                Content::Subfield {
                    field,
                    label,
                    active,
                    effective_to,
                } => {
                    wrote(tx.execute("INSERT INTO local_field_subunits(id,field_id,label,active,effective_to) VALUES (?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET label=excluded.label,active=excluded.active,effective_to=excluded.effective_to WHERE field_id=excluded.field_id",params![id,local(field),label,active,effective_to]))?;
                }
                Content::RemovedFixture {
                    season,
                    schedule_kind,
                    ..
                } => {
                    if let Some(Content::Schedule { data, .. }) = previous_records.get(&row.lineage)
                    {
                        if let Some(reason) = data.protected_removal() {
                            return Err(format!("ARCHIVE_LOCKED: {reason}"));
                        }
                        let query=match (schedule_kind.as_str(),data.kind()){
                            ("games","game")=>"DELETE FROM local_games WHERE id=? AND season_id=? AND published=0 AND NOT EXISTS(SELECT 1 FROM local_scores WHERE game_id=local_games.id)",
                            ("practices","practice")=>"DELETE FROM local_practices WHERE id=? AND season_id=? AND locked=0",
                            _=>return Err(INVALID.into()),
                        };
                        wrote(tx.execute(query, params![id, local(season)]))?;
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
                Content::Permit { metadata, file } => {
                    let mut data = metadata.clone();
                    super::permits::remap(&mut data, &local);
                    if let Some(f) = file {
                        let bytes = super::permits::checked_bytes(f, &stage.archive.attachments)?;
                        crate::local_permits::store_blob(&tx, &league, f, &bytes)?;
                    }
                    crate::local_permits::put(
                        &tx,
                        &league,
                        &data,
                        file.as_ref(),
                        previous_records.contains_key(&row.lineage),
                    )?;
                }
                Content::PracticeException { season, data }
                | Content::PracticeLighting { season, data } => super::dated_practice::write(
                    &tx,
                    &league,
                    &local(season),
                    data,
                    matches!(result, Content::PracticeLighting { .. }),
                    &local,
                )?,
                Content::PracticePreference { season, rule } => {
                    super::preferences::write(&tx, &local(season), rule, &local)?
                }
                Content::HistoricalGame {
                    season,
                    run,
                    data,
                    original_fixture,
                } => super::operations::historical_games::write(
                    &tx,
                    &id,
                    &league,
                    &local(season),
                    &local(run),
                    data,
                    original_fixture.as_deref(),
                    &local,
                    matches!(
                        previous_records.get(&row.lineage),
                        Some(Content::Schedule { .. })
                    ),
                )?,
                Content::FixtureSource {
                    season,
                    fixture,
                    run,
                } => super::operations::write_fixture_source(
                    &tx,
                    &league,
                    &local(season),
                    &local(fixture),
                    &local(run),
                )?,
                Content::OperationReceipt { season, receipt } => super::operations::write(
                    &tx,
                    &id,
                    &league,
                    season.as_deref().map(&local).as_deref(),
                    receipt,
                    &local,
                )?,
                Content::Publication { season, baseline } => {
                    super::publication::import(
                        &tx,
                        &id,
                        &league,
                        season.as_deref().map(&local).as_deref(),
                        baseline,
                        &local,
                    )?;
                }
                Content::ScheduleFileKey {
                    season,
                    fixture,
                    external_ref,
                } => {
                    wrote(tx.execute("INSERT INTO local_schedule_file_keys(season_id,fixture_id,external_ref) VALUES(?,?,?) ON CONFLICT(season_id,fixture_id) DO UPDATE SET external_ref=excluded.external_ref",
                        params![local(season),local(fixture),external_ref]))?;
                }
                Content::ScheduleFileJob { season, job } => {
                    super::schedule_files::write_job(
                        &tx,
                        &league,
                        &local(season),
                        &id,
                        job,
                        &local,
                    )?;
                }
                Content::Schedule { season, data } => {
                    if let Some(Content::HistoricalGame {
                        run,
                        original_fixture: None,
                        ..
                    }) = previous_records.get(&row.lineage)
                    {
                        super::operations::historical_games::promote(
                            &tx,
                            &league,
                            &row.lineage,
                            run,
                            &id,
                            ids.get(&super::operations::historical_games::version_id(
                                &row.lineage,
                                run,
                            )),
                        )?;
                    }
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
            if connection_baseline.is_some() {
                db(tx.execute("INSERT INTO local_archive_records(league_id,local_id,lineage,baseline) VALUES (?,?,?,NULL) ON CONFLICT(league_id,local_id) DO NOTHING",params![league,id,row.lineage]))?;
            } else {
                db(tx.execute("INSERT INTO local_archive_records(league_id,local_id,lineage,baseline) VALUES (?,?,?,?) ON CONFLICT(league_id,local_id) DO UPDATE SET baseline=excluded.baseline",params![league,id,row.lineage,baseline]))?;
            }
            db(tx.execute("INSERT INTO local_archive_versions(league_id,operation_id,lineage,before_content,after_content) VALUES (?,?,?,?,?)",params![league,operation,row.lineage,previous_records.get(&row.lineage).map(|v|serde_json::to_string(v)).transpose().map_err(|_|INVALID)?,data]))?;
        }
    }
    let seasons: BTreeSet<_> = result_records
        .values()
        .filter_map(|c| match c {
            Content::Schedule { season, .. } => Some(season),
            _ => None,
        })
        .collect();
    for season in seasons {
        let imported = crate::local_domain::retained_file_bookings(&tx, &league, &local(season))?;
        let touched=stage.archive.records.iter().filter_map(|r| {
            matches!(&r.content,Content::Schedule{season:s,data:super::schedule::Entry::Game{..}|super::schedule::Entry::Practice{..}} if s==season)
                .then(||local(&r.lineage)).filter(|id|selected.contains(r.lineage.as_str())&&!imported.contains(id))
        }).collect();
        crate::local_domain::validate_restored_schedule(
            &tx,
            &league,
            &local(season),
            &touched,
            target.is_none(),
        )?;
    }
    let affected: BTreeSet<_> = stage
        .archive
        .records
        .iter()
        .filter(|row| selected.contains(row.lineage.as_str()))
        .filter_map(|row| match &row.content {
            Content::PracticeException { season, data } => data["practiceId"]
                .as_str()
                .map(|id| (local(season), local(id))),
            _ => None,
        })
        .collect();
    super::dated_practice::validate_bookings(&tx, &league, &affected)?;
    let completed: BTreeMap<&str, &Content> = result_records
        .iter()
        .map(|(k, v)| (k.as_str(), v))
        .collect();
    for key in &selected {
        if let Some(Content::Subfield {
            effective_to: Some(end),
            ..
        }) = completed.get(key)
        {
            crate::local_domain::check_portable_subfield_end(&tx, &league, &local(key), end)?;
        }
        if let Some(Content::Facility { data, .. }) = completed.get(key) {
            for (venue, end) in ground_end_dates(data, &completed) {
                crate::local_domain::check_portable_ground_end(
                    &tx,
                    &league,
                    &local(key),
                    venue,
                    end,
                )?;
            }
        }
    }
    crate::local_domain::validate_portable_shared_bookings(&tx, &league)?;
    // A historical replacement keeps earlier facility documents even if the current permit row
    // was retained on a conflict. Only digests referenced by accepted histories are imported.
    let imported: Vec<_> = stage
        .archive
        .records
        .iter()
        .filter(|r| {
            selected.contains(r.lineage.as_str()) && matches!(r.content, Content::History { .. })
        })
        .cloned()
        .collect();
    for file in super::permits::references(&imported)?.values() {
        let bytes = super::permits::checked_bytes(file, &stage.archive.attachments)?;
        crate::local_permits::store_blob(&tx, &league, file, &bytes)?;
    }
    for lineage in historical_ids {
        db(tx.execute("INSERT INTO local_archive_records(league_id,local_id,lineage,baseline) VALUES (?,?,?,NULL) ON CONFLICT(league_id,lineage) DO NOTHING",params![league,local(&lineage),lineage]))?;
    }
    for (actor, name) in &stage.archive.source.actors {
        if actor != profile {
            db(tx.execute("INSERT INTO local_archive_actors(league_id,actor,name) VALUES (?,?,?) ON CONFLICT(league_id,actor) DO NOTHING",params![league,actor,name]))?;
        }
    }
    let mut result = json!({"leagueId":league,"seasonId":active,"revision":revision,"applied":selected.len(),"kept":changes.len()-selected.len()});
    if target.is_none() {
        result["leagueName"] = json!(super::alias::create(
            &tx,
            profile,
            &league,
            league_name,
            copy_name
        )?);
    }
    if !selected.is_empty() {
        db(tx.execute(
            "UPDATE local_leagues SET revision=? WHERE id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND id=?",
            params![revision, profile, league],
        ))?;
        let summary = json!({"sourceArchive":stage.archive.archive_id,"sourceRevision":stage.archive.source.revision,"mode":if target.is_some(){"update"}else{"copy"},"applied":selected.len(),"kept":changes.len()-selected.len()});
        db(tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES (?,?,?,?,?,?,?)",params![operation,league,profile,revision,json!({"type":"importLeagueArchive","operationId":operation}).to_string(),result.to_string(),summary.to_string()]))?;
    }
    db(tx.execute("INSERT INTO local_archive_receipts(operation_id,league_id,profile_id,preview_id,selection,result,copy_name) VALUES (?,?,?,?,?,?,?)",params![operation,league,profile,stage.id,serde_json::to_string(overrides).map_err(|_|INVALID)?,result.to_string(),copy_name]))?;
    checkpoint(&tx, &result)?;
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
