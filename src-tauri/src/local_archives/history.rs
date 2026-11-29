use super::model::{valid_id, Result, INVALID};
use serde_json::Value;

fn fields(value: &Value, names: &[&str]) -> Result<()> {
    if !value
        .as_object()
        .is_some_and(|o| o.keys().all(|k| names.contains(&k.as_str())))
    {
        return Err(INVALID.into());
    }
    Ok(())
}
fn id(value: &Value) -> bool {
    value.as_str().is_some_and(valid_id)
}
fn label(value: &Value) -> bool {
    value.as_str().is_some_and(|s| {
        !s.trim().is_empty() && s.chars().count() <= 500 && !s.chars().any(char::is_control)
    })
}
fn array(value: &Value) -> Result<&Vec<Value>> {
    value
        .as_array()
        .filter(|v| v.len() <= 100_000)
        .ok_or_else(|| INVALID.into())
}
fn check(ok: bool) -> Result<()> {
    if ok {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}

fn teams(value: &Value) -> Result<()> {
    for team in array(value)? {
        fields(team, &["id", "divisionId", "name", "locked", "playerIds"])?;
        check(
            id(&team["id"])
                && team.get("divisionId").is_none_or(id)
                && label(&team["name"])
                && team["locked"].is_boolean()
                && array(&team["playerIds"])?.iter().all(id),
        )?;
    }
    Ok(())
}

pub(super) fn validate_run(snapshot: &Value, diagnostics: Option<&Value>) -> Result<()> {
    teams(snapshot)?;
    let Some(detail) = diagnostics else {
        return Ok(());
    };
    fields(detail, &["unplaced", "playUp", "playerFacts"])?;
    let mut expected = std::collections::BTreeSet::new();
    for team in array(snapshot)? {
        for player in array(&team["playerIds"])? {
            expected.insert(player.as_str().ok_or(INVALID)?);
        }
    }
    for entry in array(&detail["unplaced"])? {
        fields(entry, &["reason", "players"])?;
        check(label(&entry["reason"]))?;
        for person in array(&entry["players"])? {
            fields(person, &["id", "name"])?;
            check(id(&person["id"]) && label(&person["name"]))?;
            expected.insert(person["id"].as_str().ok_or(INVALID)?);
        }
    }
    if let Some(facts) = detail.get("playerFacts") {
        let mut seen = std::collections::BTreeSet::new();
        for fact in array(facts)? {
            fields(
                fact,
                &["playerId", "name", "placement", "waitlisted", "naturalAge"],
            )?;
            check(
                id(&fact["playerId"])
                    && seen.insert(fact["playerId"].as_str().ok_or(INVALID)?)
                    && label(&fact["name"])
                    && matches!(
                        fact["placement"].as_str(),
                        Some("in_band" | "play_up" | "play_down" | "no_division" | "unknown")
                    )
                    && fact["waitlisted"].is_boolean()
                    && (fact["naturalAge"].is_null()
                        || fact["naturalAge"]
                            .as_u64()
                            .is_some_and(|a| (1..=25).contains(&a))),
            )?;
        }
        check(expected == seen)?;
    }
    for item in array(&detail["playUp"])? {
        fields(
            item,
            &[
                "playerId",
                "name",
                "kind",
                "requested",
                "naturalAge",
                "registeredDivision",
                "registeredDivisionName",
                "playedDivision",
                "playedDivisionName",
                "heldSeat",
                "buddyId",
                "buddyName",
                "buddyDivision",
                "buddyDivisionName",
                "buddyInPlayedDivision",
                "ruleDivision",
                "ruleDivisionName",
            ],
        )?;
        for key in ["buddyId", "buddyDivision", "ruleDivision"] {
            check(item[key].is_null() || id(&item[key]))?;
        }
        for key in ["buddyName", "buddyDivisionName", "ruleDivisionName"] {
            check(item[key].is_null() || label(&item[key]))?;
        }
        check(
            item["buddyInPlayedDivision"].is_null() || item["buddyInPlayedDivision"].is_boolean(),
        )?;
        check(
            id(&item["playerId"])
                && label(&item["name"])
                && item["requested"].is_boolean()
                && item["heldSeat"].is_boolean()
                && matches!(
                    item["kind"].as_str(),
                    Some(
                        "play-up"
                            | "play-down"
                            | "no-division"
                            | "requested-own-division"
                            | "requested-age-unknown"
                    )
                )
                && (item["naturalAge"].is_null()
                    || item["naturalAge"]
                        .as_u64()
                        .is_some_and(|n| (1..=25).contains(&n)))
                && ["registeredDivision", "playedDivision"]
                    .iter()
                    .all(|k| item[k].is_null() || id(&item[k]))
                && ["registeredDivisionName", "playedDivisionName"]
                    .iter()
                    .all(|k| item[k].is_null() || label(&item[k])),
        )?;
    }
    Ok(())
}

pub(super) fn validate_change(action: &str, changes: &Value) -> Result<()> {
    match action {
        "importLeagueArchive" => {
            fields(
                changes,
                &[
                    "sourceArchive",
                    "sourceRevision",
                    "mode",
                    "applied",
                    "kept",
                    "versions",
                ],
            )?;
            check(
                id(&changes["sourceArchive"])
                    && changes["sourceRevision"].as_u64().is_some()
                    && matches!(changes["mode"].as_str(), Some("copy" | "update"))
                    && changes["applied"].as_u64().is_some()
                    && changes["kept"].as_u64().is_some(),
            )?;
            if let Some(versions) = changes.get("versions") {
                for row in array(versions)? {
                    fields(row, &["lineage", "before", "after"])?;
                    check(id(&row["lineage"]) && row["after"].is_object())?;
                    for state in [&row["before"], &row["after"]] {
                        if !state.is_null() {
                            let content: super::model::Content =
                                serde_json::from_value(state.clone()).map_err(|_| INVALID)?;
                            match content {
                                super::model::Content::Player { attributes, .. } => {
                                    crate::local_domain::validate_portable_player(&attributes)?
                                }
                                super::model::Content::Division {
                                    roster_limits,
                                    eligibility,
                                    ..
                                } => {
                                    if let Some(v) = roster_limits {
                                        crate::local_domain::validate_portable_limits(&v)?;
                                    }
                                    if let Some(v) = eligibility {
                                        crate::local_domain::validate_portable_band(&v)?;
                                    }
                                }
                                super::model::Content::Season {
                                    settings: Some(v), ..
                                } => crate::local_domain::validate_portable_season(&v)?,
                                super::model::Content::Facility { data, .. } => {
                                    crate::local_domain::validate_portable_facility(&data)?
                                }
                                super::model::Content::Schedule { season, data } => {
                                    check(super::model::valid_id(&season))?;
                                    data.validate_history(row["lineage"].as_str().ok_or(INVALID)?)?;
                                }
                                super::model::Content::RemovedFixture { season, before } => {
                                    check(
                                        super::model::valid_id(&season)
                                            && matches!(before.kind(), "game" | "practice"),
                                    )?;
                                    before.validate_history(
                                        row["lineage"].as_str().ok_or(INVALID)?,
                                    )?;
                                }
                                super::model::Content::RemovedBlackout { before, .. } => {
                                    crate::local_domain::validate_portable_facility(&before)?
                                }
                                super::model::Content::History { .. }
                                | super::model::Content::RosterRun { .. } => {
                                    return Err(INVALID.into())
                                }
                                _ => (),
                            }
                        }
                    }
                }
            }
            Ok(())
        }
        "createLeague" => {
            fields(changes, &["before", "after"])?;
            let after = &changes["after"];
            fields(
                after,
                &[
                    "id",
                    "name",
                    "seasonId",
                    "seasonName",
                    "seasonYear",
                    "revision",
                    "ageCutoffMode",
                    "timeZone",
                    "startDate",
                    "endDate",
                ],
            )?;
            if ["timeZone", "startDate", "endDate"]
                .iter()
                .any(|k| !after[k].is_null())
            {
                crate::local_domain::validate_portable_season(
                    &serde_json::json!({"timeZone":after["timeZone"],"startDate":after["startDate"],"endDate":after["endDate"]}),
                )?;
            }
            check(
                changes["before"].is_null()
                    && id(&after["id"])
                    && id(&after["seasonId"])
                    && label(&after["name"])
                    && label(&after["seasonName"])
                    && after["seasonYear"]
                        .as_i64()
                        .is_some_and(|v| (1900..=2200).contains(&v))
                    && after["revision"].as_u64().is_some()
                    && after["ageCutoffMode"] == "school_year_aug_jul",
            )
        }
        "applyRegistrations" => {
            for row in array(changes)? {
                fields(row, &["id", "before", "after"])?;
                check(id(&row["id"]) && !row["after"].is_null())?;
                for state in [&row["before"], &row["after"]] {
                    if state.is_null() {
                        continue;
                    }
                    fields(state, &["divisionId", "attributes"])?;
                    check(state["divisionId"].is_null() || id(&state["divisionId"]))?;
                    crate::local_domain::validate_portable_player(&state["attributes"])?;
                }
            }
            Ok(())
        }
        "saveRoster" => {
            fields(changes, &["before", "after"])?;
            teams(&changes["before"])?;
            teams(&changes["after"])
        }
        "saveDivisionRosterLimits" => {
            fields(changes, &["divisionId", "before", "after"])?;
            check(id(&changes["divisionId"]))?;
            crate::local_domain::validate_portable_limits(&changes["before"])?;
            crate::local_domain::validate_portable_limits(&changes["after"])
        }
        "changeTeam" => {
            fields(
                changes,
                &[
                    "action",
                    "seasonId",
                    "divisionId",
                    "entityId",
                    "before",
                    "after",
                ],
            )?;
            check(
                matches!(
                    changes["action"].as_str(),
                    Some("team.renamed" | "team.locked" | "team.unlocked")
                ) && id(&changes["seasonId"])
                    && id(&changes["divisionId"])
                    && id(&changes["entityId"]),
            )?;
            for team in [&changes["before"], &changes["after"]] {
                fields(team, &["name", "locked"])?;
                check(label(&team["name"]) && team["locked"].is_boolean())?;
            }
            Ok(())
        }
        action if action.starts_with("changeSchedule.") => {
            validate_schedule_change(&action["changeSchedule.".len()..], changes)
        }
        "createSeason" => {
            fields(changes, &["before", "after"])?;
            let after = &changes["after"];
            fields(after, &["id", "name", "seasonYear"])?;
            check(
                changes["before"].is_null()
                    && id(&after["id"])
                    && label(&after["name"])
                    && after["seasonYear"]
                        .as_i64()
                        .is_some_and(|y| (1900..=2200).contains(&y)),
            )
        }
        "setActiveSeason" => {
            fields(changes, &["before", "after"])?;
            check(id(&changes["before"]) && id(&changes["after"]))
        }
        "saveSeasonSettings" | "saveDivisionAgeBand" => {
            let division = action == "saveDivisionAgeBand";
            fields(
                changes,
                if division {
                    &["seasonId", "divisionId", "before", "after"]
                } else {
                    &["seasonId", "before", "after"]
                },
            )?;
            check(
                id(&changes["seasonId"])
                    && (!division || id(&changes["divisionId"]))
                    && changes["after"].is_object(),
            )?;
            for state in [&changes["before"], &changes["after"]] {
                if !state.is_null() {
                    if division {
                        crate::local_domain::validate_portable_band(state)?;
                    } else {
                        crate::local_domain::validate_portable_season(state)?;
                    }
                }
            }
            Ok(())
        }
        "saveFacility" | "removeBlackout" => {
            fields(changes, &["seasonId", "source", "before", "after"])?;
            check(
                id(&changes["seasonId"])
                    && changes["source"] == "admin"
                    && if action == "removeBlackout" {
                        changes["before"]["kind"] == "blackout" && changes["after"].is_null()
                    } else {
                        changes["after"].is_object()
                    },
            )?;
            for state in [&changes["before"], &changes["after"]] {
                if !state.is_null() {
                    crate::local_domain::validate_portable_facility(state)?;
                }
            }
            Ok(())
        }
        _ => Err(
            "ARCHIVE_VERSION: This archive includes an unsupported type of league history.".into(),
        ),
    }
}

fn validate_schedule_change(edit: &str, changes: &Value) -> Result<()> {
    check(id(&changes["seasonId"]))?;
    if edit == "stage" {
        fields(changes, &["seasonId", "kind", "after"])?;
        fields(&changes["after"], &["runId", "status"])?;
        return check(
            matches!(changes["kind"].as_str(), Some("games" | "practices"))
                && id(&changes["after"]["runId"])
                && changes["after"]["status"] == "staged",
        );
    }
    if edit == "apply" {
        fields(changes, &["seasonId", "kind", "runId", "before", "after"])?;
        let kind = changes["kind"].as_str().ok_or(INVALID)?;
        check(id(&changes["runId"]) && matches!(kind, "games" | "practices"))?;
        for snap in [&changes["before"], &changes["after"]] {
            fields(snap, &["assignments", "unplaced", "byes"])?;
            for row in array(&snap["assignments"])? {
                crate::local_domain::validate_portable_fixture(kind, row, true)?;
            }
            crate::local_domain::validate_portable_schedule_review(
                &serde_json::json!({"kind":kind,"assignments":[],"unplaced":snap["unplaced"],"byes":snap["byes"],"findings":[]}),
            )?;
        }
        return Ok(());
    }
    fields(changes, &["seasonId", "id", "before", "after"])?;
    check(id(&changes["id"]))?;
    for state in [&changes["before"], &changes["after"]] {
        match edit {
            "scoreGame" => {
                if !state.is_null() {
                    fields(state, &["homeScore", "awayScore"])?;
                    check(
                        ["homeScore", "awayScore"]
                            .iter()
                            .all(|k| state[k].as_u64().is_some_and(|n| n <= 32767)),
                    )?;
                }
            }
            "publishGame" => {
                fields(state, &["published"])?;
                check(state["published"].is_boolean())?;
            }
            "divisionRules" => {
                fields(state, &["practicesPerWeek", "practiceOnly"])?;
                check(
                    state["practicesPerWeek"].as_u64().is_some_and(|v| v <= 7)
                        && state["practiceOnly"].is_boolean(),
                )?;
            }
            "moveGame" | "movePractice" => {
                let kind = if edit == "moveGame" {
                    "games"
                } else {
                    "practices"
                };
                if state.get("reason").is_some() {
                    crate::local_domain::validate_portable_schedule_review(
                        &serde_json::json!({"kind":kind,"assignments":[],"unplaced":[state],"byes":[],"findings":[]}),
                    )?;
                } else {
                    crate::local_domain::validate_portable_fixture(kind, state, false)?;
                }
            }
            _ => return Err(INVALID.into()),
        }
    }
    Ok(())
}

/// These keys are domain references in the validated snapshots. Registration attributes and display
/// strings may legitimately resemble a UUID and keep their original spelling.
fn reference_key(key: &str) -> bool {
    matches!(
        key,
        "id" | "playerId"
            | "seasonId"
            | "divisionId"
            | "buddyId"
            | "buddyDivision"
            | "ruleDivision"
            | "registeredDivision"
            | "playedDivision"
            | "location_id"
            | "field_id"
            | "field_subunit_id"
            | "division_id"
            | "scopeId"
            | "teamId"
            | "homeTeamId"
            | "awayTeamId"
            | "slotId"
            | "recordId"
            | "runId"
            | "entityId"
    )
}

pub(super) fn references(value: &Value, visitor: &mut impl FnMut(&str)) {
    match value {
        Value::Array(rows) => {
            for row in rows {
                references(row, visitor);
            }
        }
        Value::Object(fields) => {
            for (key, item) in fields {
                if key == "attributes" {
                    continue;
                }
                if reference_key(key) {
                    if let Some(id) = item.as_str() {
                        if valid_id(id) {
                            visitor(id);
                        }
                    }
                } else if key == "playerIds" {
                    for id in item
                        .as_array()
                        .into_iter()
                        .flatten()
                        .filter_map(Value::as_str)
                        .filter(|id| valid_id(id))
                    {
                        visitor(id);
                    }
                } else {
                    references(item, visitor);
                }
            }
        }
        _ => (),
    }
}

pub(super) fn remap(value: &mut Value, map: &impl Fn(&str) -> String) {
    match value {
        Value::Array(a) => {
            for item in a {
                remap(item, map);
            }
        }
        Value::Object(o) => {
            for (key, child) in o {
                match key.as_str() {
                    "attributes" => (),
                    _ if reference_key(key) => {
                        if let Some(s) = child.as_str() {
                            *child = Value::String(map(s));
                        }
                    }
                    "playerIds" => {
                        if let Some(ids) = child.as_array_mut() {
                            for item in ids {
                                if let Some(s) = item.as_str() {
                                    *item = Value::String(map(s))
                                }
                            }
                        }
                    }
                    _ => remap(child, map),
                }
            }
        }
        _ => (),
    }
}

pub(super) fn remap_change(action: &str, change: &mut Value, map: &impl Fn(&str) -> String) {
    if action == "setActiveSeason" {
        for key in ["before", "after"] {
            if let Some(id) = change[key].as_str() {
                change[key] = Value::String(map(id));
            }
        }
    } else {
        remap(change, map);
    }
}
