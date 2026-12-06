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
        fields(
            team,
            &[
                "id",
                "divisionId",
                "name",
                "locked",
                "playerIds",
                "leadCoachId",
                "assistantCoachIds",
            ],
        )?;
        check(
            team.get("leadCoachId").is_none_or(id)
                && team
                    .get("assistantCoachIds")
                    .is_none_or(|v| v.as_array().is_some_and(|ids| ids.iter().all(id))),
        )?;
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
    fields(
        detail,
        &["unplaced", "playUp", "playerFacts", "waitlistExceptions"],
    )?;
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
    if let Some(exceptions) = detail.get("waitlistExceptions") {
        for e in array(exceptions)? {
            fields(
                e,
                &[
                    "division",
                    "playerId",
                    "name",
                    "childId",
                    "childName",
                    "coachId",
                ],
            )?;
            check(
                ["division", "playerId", "childId", "coachId"]
                    .iter()
                    .all(|k| id(&e[k]))
                    && e["playerId"] != e["childId"]
                    && label(&e["name"])
                    && label(&e["childName"]),
            )?;
        }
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
                "ageExceptionApplied",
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
                && item
                    .get("ageExceptionApplied")
                    .is_none_or(Value::is_boolean)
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

fn sharing_history(change: &Value) -> Result<()> {
    fields(
        change,
        &[
            "action",
            "seasonId",
            "before",
            "after",
            "previousRecord",
            "record",
            "affectedSeasons",
        ],
    )?;
    check(change["action"] == "facility.sharing_changed" && id(&change["seasonId"]))?;
    for item in [&change["before"], &change["after"]] {
        fields(item, &["mode", "seasons"])?;
        check(matches!(
            item["mode"].as_str(),
            Some("selected" | "organization")
        ))?;
        for s in array(&item["seasons"])? {
            fields(s, &["id", "name", "status"])?;
            check(
                id(&s["id"])
                    && label(&s["name"])
                    && matches!(s["status"].as_str(), Some("active" | "draft" | "completed")),
            )?;
        }
    }
    for record in [&change["previousRecord"], &change["record"]] {
        crate::local_domain::validate_portable_facility(record)?;
    }
    for s in array(&change["affectedSeasons"])? {
        fields(
            s,
            &[
                "id",
                "name",
                "status",
                "wasShared",
                "willBeShared",
                "unavailableReason",
            ],
        )?;
        check(
            id(&s["id"])
                && label(&s["name"])
                && matches!(s["status"].as_str(), Some("active" | "draft" | "completed"))
                && s["wasShared"].is_boolean()
                && s["willBeShared"].is_boolean()
                && (s["unavailableReason"].is_null()
                    || matches!(
                        s["unavailableReason"].as_str(),
                        Some(
                            "reserved-division"
                                | "missing-season-settings"
                                | "different-time-zone"
                                | "outside-season-dates"
                        )
                    )),
        )?;
    }
    Ok(())
}

pub(super) fn validate_change(action: &str, changes: &Value) -> Result<()> {
    match action {
        "changeLocalAccess" => {
            // Device membership is historical attribution in a portable file. Applying a
            // portable copy can never restore a Windows profile's local access.
            fields(changes, &["profileId", "change", "source"])?;
            check(
                changes["profileId"].as_str().is_some_and(valid_id)
                    && changes["source"] == "admin"
                    && matches!(changes["change"].as_str(), Some("grant" | "revoke")),
            )
        }
        "restoreLocalVersion" => {
            fields(
                changes,
                &[
                    "seasonId",
                    "entityId",
                    "kind",
                    "sourceVersion",
                    "side",
                    "versions",
                ],
            )?;
            check(
                id(&changes["seasonId"])
                    && id(&changes["entityId"])
                    && id(&changes["sourceVersion"])
                    && matches!(changes["side"].as_str(), Some("before" | "after"))
                    && matches!(
                        changes["kind"].as_str(),
                        Some("game" | "practice" | "roster" | "playerAssignment")
                    ),
            )?;
            for row in array(&changes["versions"])? {
                for state in [&row["before"], &row["after"]] {
                    check(
                        state.is_null()
                            || matches!(
                                state["kind"].as_str(),
                                Some("team" | "schedule" | "removedFixture")
                            ),
                    )?;
                }
            }
            validate_change(
                "importLeagueArchive",
                &serde_json::json!({"sourceArchive":changes["sourceVersion"],"sourceRevision":0,"mode":"update","applied":0,"kept":0,"versions":changes["versions"]}),
            )
        }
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
                                super::model::Content::PracticeException { data, .. } => {
                                    super::dated_practice::validate(&data, false)?
                                }
                                super::model::Content::PracticeLighting { data, .. } => {
                                    super::dated_practice::validate(&data, true)?
                                }
                                super::model::Content::PracticePreference { rule, .. } => {
                                    super::preferences::validate(&rule)?
                                }
                                super::model::Content::Coach { data, .. }
                                | super::model::Content::RemovedCoach { before: data, .. } => {
                                    data.validate()?
                                }
                                super::model::Content::Team {
                                    staff: Some(staff), ..
                                } => staff.validate()?,
                                super::model::Content::Player {
                                    attributes, rating, ..
                                } => {
                                    check(rating.is_none_or(|r| (1..=5).contains(&r)))?;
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
                                super::model::Content::RemovedFixture {
                                    schedule_kind,
                                    before,
                                    ..
                                } => crate::local_domain::validate_portable_fixture(
                                    &schedule_kind,
                                    &before,
                                    true,
                                )?,
                                super::model::Content::RemovedFacility { ref before, .. } => {
                                    super::operations::facilities::check(
                                        before,
                                        before["id"].as_str().ok_or(INVALID)?,
                                    )?;
                                }
                                super::model::Content::RemovedBlackout { before, .. } => {
                                    crate::local_domain::validate_portable_facility(&before)?
                                }
                                super::model::Content::Permit { metadata, file } => {
                                    metadata.validate()?;
                                    if let Some(f) = file {
                                        f.validate()?;
                                    }
                                }
                                super::model::Content::Schedule { data, .. } => {
                                    data.validate_history()?;
                                }
                                super::model::Content::OperationReceipt { .. }
                                | super::model::Content::Publication { .. }
                                | super::model::Content::History { .. }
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
        "applyScheduleFile" | "rollbackScheduleFile" => {
            super::schedule_files::check_history(action, changes)
        }
        "createDivision" | "activateSeason" | "saveSeasonCutoff" | "createSeasonFrom" => {
            super::lifecycle::check_history(action, changes)
        }
        "saveReportExport" => {
            fields(changes, &["seasonId", "entityId"])?;
            check(id(&changes["seasonId"]) && id(&changes["entityId"]))
        }
        "recordPublicationBaseline" => {
            fields(changes, &["entityId", "seasonId", "after"])?;
            let value = &changes["after"];
            fields(value, &["label", "version", "digest", "rowCount"])?;
            check(
                id(&changes["entityId"])
                    && id(&changes["seasonId"])
                    && label(&value["label"])
                    && value["version"].as_u64().is_some_and(|v| v > 0)
                    && value["rowCount"].as_u64().is_some_and(|v| v > 0)
                    && value["digest"].as_str().is_some_and(|s| {
                        s.len() == 16
                            && s.bytes()
                                .all(|c| c.is_ascii_digit() || matches!(c, b'a'..=b'f'))
                    }),
            )
        }
        "applyPeople" => super::people::import_change(changes),
        "setTeamCoaches" => {
            fields(
                changes,
                &["action", "seasonId", "entityId", "before", "after"],
            )?;
            check(
                changes["action"] == "team.coaches_changed"
                    && id(&changes["entityId"])
                    && id(&changes["seasonId"]),
            )?;
            for item in [&changes["before"], &changes["after"]] {
                let staff: super::people::Staff =
                    serde_json::from_value(item.clone()).map_err(|_| INVALID)?;
                staff.validate()?;
            }
            Ok(())
        }
        "saveFacilityPermit" | "setFacilityPermitFile" => {
            fields(changes, &["entityId", "before", "after"])?;
            let id = changes["entityId"]
                .as_str()
                .filter(|s| valid_id(s))
                .ok_or(INVALID)?;
            for key in ["before", "after"] {
                if key == "before" && changes[key].is_null() {
                    if action == "setFacilityPermitFile" {
                        return Err(INVALID.into());
                    }
                    continue;
                }
                let (meta, _) = super::permits::parse_row(&changes[key])?;
                if meta.id.as_deref() != Some(id) {
                    return Err(INVALID.into());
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
                    "ageCutoffMonth",
                    "ageCutoffDay",
                    "status",
                    "statusInferred",
                    "timeZone",
                    "startDate",
                    "endDate",
                ],
            )?;
            if after.get("status").is_some() {
                check(
                    matches!(
                        after["status"].as_str(),
                        Some("draft" | "active" | "completed")
                    ) && after["statusInferred"].is_boolean(),
                )?;
                crate::local_domain::validate_portable_cutoff(
                    &serde_json::json!({"mode":after["ageCutoffMode"],"month":after["ageCutoffMonth"],"day":after["ageCutoffDay"]}),
                )?;
            }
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
        "setPlayerAgeException" => {
            fields(
                changes,
                &["seasonId", "playerId", "divisionId", "before", "after"],
            )?;
            check(
                id(&changes["seasonId"])
                    && id(&changes["playerId"])
                    && id(&changes["divisionId"])
                    && changes["before"].is_boolean()
                    && changes["after"].is_boolean()
                    && changes["before"] != changes["after"],
            )
        }
        "setPlayerDivision" => {
            fields(
                changes,
                &["action", "seasonId", "playerId", "before", "after"],
            )?;
            fields(&changes["after"], &["divisionId"])?;
            check(
                changes["action"] == "player.division_assigned"
                    && id(&changes["seasonId"])
                    && id(&changes["playerId"])
                    && changes.get("before") == Some(&Value::Null)
                    && id(&changes["after"]["divisionId"]),
            )
        }
        "setPlayerStatus" => {
            fields(
                changes,
                &["action", "seasonId", "playerId", "before", "after"],
            )?;
            check(
                changes["action"] == "player.status_changed"
                    && id(&changes["seasonId"])
                    && id(&changes["playerId"])
                    && [&changes["before"], &changes["after"]].iter().all(|v| {
                        matches!(
                            v.as_str(),
                            Some("active" | "inactive" | "pending" | "waitlist")
                        )
                    }),
            )
        }
        "applyPracticeOverride" => {
            fields(
                changes,
                &["action", "seasonId", "entityId", "before", "after"],
            )?;
            check(id(&changes["seasonId"]) && id(&changes["entityId"]))?;
            let event = changes["action"].as_str().ok_or(INVALID)?;
            let light = match event {
                "practice.exception_created" | "practice.exception_withdrawn" => false,
                "practice.lighting_requested"
                | "practice.lighting_approved"
                | "practice.lighting_rejected"
                | "practice.lighting_withdrawn" => true,
                _ => return Err(INVALID.into()),
            };
            for row in [&changes["before"], &changes["after"]] {
                if !row.is_null() {
                    check(row["id"] == changes["entityId"])?;
                    super::dated_practice::validate(row, light)?;
                }
            }
            check(!changes["after"].is_null())
        }
        "undoTerminalOperation" => {
            fields(changes, &["seasonId", "jobId", "entityId", "results"])?;
            check(
                ["seasonId", "jobId", "entityId"]
                    .iter()
                    .all(|k| id(&changes[k])),
            )?;
            let results: Vec<super::operations::UndoRow> =
                serde_json::from_value(changes["results"].clone()).map_err(|_| INVALID)?;
            check(results.len() <= 50000 && results.iter().all(super::operations::UndoRow::valid))
        }
        "applyPracticePreferences" => {
            fields(changes, &["action", "seasonId", "rules"])?;
            check(changes["action"] == "practice.preferences_changed" && id(&changes["seasonId"]))?;
            for row in array(&changes["rules"])? {
                fields(row, &["id", "before", "after"])?;
                check(id(&row["id"]) && row["id"] == row["after"]["id"])?;
                super::preferences::validate(&row["after"])?;
                if !row["before"].is_null() {
                    check(row["id"] == row["before"]["id"])?;
                    super::preferences::validate(&row["before"])?;
                }
            }
            Ok(())
        }
        "applyAvailabilitySharing" => sharing_history(changes),
        "saveRoster" => {
            fields(changes, &["before", "after", "waitlistPromotions"])?;
            if let Some(promotions) = changes.get("waitlistPromotions") {
                for p in array(promotions)? {
                    fields(
                        p,
                        &[
                            "playerId", "childId", "coachId", "teamId", "before", "after",
                        ],
                    )?;
                    check(
                        ["playerId", "childId", "coachId", "teamId"]
                            .iter()
                            .all(|k| id(&p[k]))
                            && p["playerId"] != p["childId"]
                            && p["before"] == "waitlist"
                            && p["after"] == "active",
                    )?;
                }
            }
            teams(&changes["before"])?;
            teams(&changes["after"])
        }
        "renameDivision" => {
            fields(changes, &["seasonId", "divisionId", "before", "after"])?;
            check(id(&changes["seasonId"]) && id(&changes["divisionId"]))?;
            for key in ["before", "after"] {
                let image = &changes[key];
                fields(image, &["name", "genderPolicy", "importAliases"])?;
                let name = image["name"].as_str().ok_or(INVALID)?;
                check(
                    super::model::text_ok(name, 160)
                        && ((key == "before"
                            && image.get("genderPolicy").is_some_and(Value::is_null))
                            || matches!(
                                image["genderPolicy"].as_str(),
                                Some("boys" | "girls" | "coed")
                            )),
                )?;
                let aliases: Vec<String> =
                    serde_json::from_value(image["importAliases"].clone()).map_err(|_| INVALID)?;
                check(crate::local_domain::valid_division_aliases(name, &aliases))?;
            }
            Ok(())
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
        "setSubfieldEnd" => {
            fields(changes, &["seasonId", "source", "before", "after"])?;
            let before = &changes["before"];
            let after = &changes["after"];
            for v in [before, after] {
                fields(v, &["id", "field_id", "label", "active", "effective_to"])?;
                check(
                    id(&v["id"])
                        && id(&v["field_id"])
                        && v["label"]
                            .as_str()
                            .is_some_and(|s| super::model::text_ok(s, 160))
                        && v["active"].is_boolean()
                        && (v["effective_to"].is_null()
                            || v["effective_to"].as_str().is_some_and(|s| {
                                s.len() == 10
                                    && chrono::NaiveDate::parse_from_str(s, "%Y-%m-%d").is_ok()
                            })),
                )?;
            }
            check(
                id(&changes["seasonId"])
                    && changes["source"] == "admin"
                    && ["id", "field_id", "label", "active"]
                        .iter()
                        .all(|k| before[k] == after[k]),
            )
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
            "practiceTiming" => {
                fields(state, &["practiceMinutes", "practicePairs"])?;
                let rules = super::model::ScheduleRules {
                    practices_per_week: 2,
                    practice_only: false,
                    practice_minutes: serde_json::from_value(state["practiceMinutes"].clone())
                        .map_err(|_| INVALID)?,
                    practice_pairs: serde_json::from_value(state["practicePairs"].clone())
                        .map_err(|_| INVALID)?,
                };
                check(rules.valid_preferences())?;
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
            | "childId"
            | "buddyId"
            | "buddyDivision"
            | "ruleDivision"
            | "originSeasonId"
            | "practiceId"
            | "causeId"
            | "coachId"
            | "division"
            | "seasonId"
            | "sourceSeasonId"
            | "divisionId"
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
            | "jobId"
            | "recordId"
            | "runId"
            | "leadCoachId"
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
                } else if matches!(
                    key.as_str(),
                    "playerIds"
                        | "locationIds"
                        | "venueIds"
                        | "rules"
                        | "fieldIds"
                        | "assistantCoachIds"
                        | "childPlayerIds"
                ) {
                    if key == "rules"
                        && item
                            .as_array()
                            .is_some_and(|a| a.iter().any(Value::is_object))
                    {
                        references(item, visitor);
                        continue;
                    }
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
                    "playerIds" | "locationIds" | "venueIds" | "rules" | "fieldIds"
                    | "assistantCoachIds" | "childPlayerIds" => {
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
    if action == "createSeasonFrom" {
        if let Some(values) = change["after"].as_object_mut() {
            values.remove("previewToken");
        }
    }
    if action == "restoreLocalVersion" {
        // Selective restore receipts already store the common record lineages.
        return;
    }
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
