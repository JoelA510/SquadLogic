use super::model::{Archive, Content, Record};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

pub(super) struct Attribution<'a> {
    pub actor: &'a str,
    pub at: &'a str,
}

/// Index recorded changes once. A missing historical actor stays unknown. An exporter's profile
/// cannot stand in for the person who last edited a facility, roster or registration.
pub(super) fn by_record(archive: &Archive) -> BTreeMap<String, Attribution<'_>> {
    recorded(archive, None)
}

/// Only unseen edits can distinguish a deliberate return to a former value from a repeated file.
/// Opening an independent copy adds its initial import receipt, which does not edit the source values.
pub(super) fn recorded<'a>(
    archive: &'a Archive,
    seen: Option<&BTreeSet<&str>>,
) -> BTreeMap<String, Attribution<'a>> {
    let mut entries = BTreeMap::new();
    let mut roster_revisions = BTreeMap::new();
    for Record { lineage, content } in &archive.records {
        if let Content::RosterRun {
            division, revision, ..
        } = content
        {
            roster_revisions.insert((division.as_str(), *revision), lineage.as_str());
        }
    }
    for row in &archive.records {
        if seen.is_some_and(|ids| ids.contains(row.lineage.as_str())) {
            continue;
        }
        let Content::History {
            actor,
            occurred,
            action,
            changes,
            revision,
            ..
        } = &row.content
        else {
            continue;
        };
        let mut record = |id: Option<&str>| {
            if let Some(id) = id {
                let existing = entries.get(id);
                if existing.is_none_or(|v: &Attribution<'_>| {
                    chrono::DateTime::parse_from_rfc3339(v.at).ok()
                        < chrono::DateTime::parse_from_rfc3339(occurred).ok()
                }) {
                    entries.insert(
                        id.to_owned(),
                        Attribution {
                            actor,
                            at: occurred,
                        },
                    );
                }
            }
        };
        record(Some(&row.lineage));
        match action.as_str() {
            "createLeague" => {
                record(changes["after"]["id"].as_str());
                record(changes["after"]["seasonId"].as_str());
            }
            "recordPublicationBaseline" => record(changes["entityId"].as_str()),
            "createDivision" => record(changes["entityId"].as_str()),
            "createSeasonFrom" | "saveSeasonCutoff" => record(changes["seasonId"].as_str()),
            "activateSeason" => {
                record(changes["seasonId"].as_str());
                record(changes["before"]["id"].as_str());
            }
            "createSeason" => record(changes["after"]["id"].as_str()),
            "setActiveSeason" => record(Some(&archive.league_lineage)),
            "saveSeasonSettings" => record(changes["seasonId"].as_str()),
            "renameDivision" | "saveDivisionRosterLimits" | "saveDivisionAgeBand" => {
                record(changes["divisionId"].as_str())
            }
            "setTeamCoaches" | "saveFacilityPermit" | "setFacilityPermitFile" | "changeTeam" => {
                record(changes["entityId"].as_str())
            }
            "changeSchedule.stage" => record(changes["after"]["runId"].as_str()),
            "changeSchedule.apply" => {
                record(changes["runId"].as_str());
                for fixture in changes["after"]["assignments"]
                    .as_array()
                    .into_iter()
                    .flatten()
                {
                    record(fixture["id"].as_str());
                }
            }
            action if action.starts_with("changeSchedule.") => record(changes["id"].as_str()),
            "saveFacility" | "removeBlackout" => record(
                changes["after"]["id"]
                    .as_str()
                    .or_else(|| changes["before"]["id"].as_str()),
            ),
            "applyPeople" => {
                for row in changes["records"].as_array().into_iter().flatten() {
                    record(row["id"].as_str());
                }
            }
            "applyPracticeOverride" => record(changes["entityId"].as_str()),
            "applyPracticePreferences" => {
                for change in changes["rules"].as_array().into_iter().flatten() {
                    record(change["id"].as_str());
                }
            }
            "applyAvailabilitySharing" => record(changes["record"]["id"].as_str()),
            "setPlayerStatus" | "setPlayerDivision" | "setPlayerAgeException" => {
                record(changes["playerId"].as_str())
            }
            "applyRegistrations" => {
                for change in changes.as_array().into_iter().flatten() {
                    record(change["id"].as_str());
                }
            }
            "saveRoster" => {
                for player in changes["waitlistPromotions"]
                    .as_array()
                    .into_iter()
                    .flatten()
                {
                    record(player["playerId"].as_str());
                }
                for team in changes["after"].as_array().into_iter().flatten() {
                    record(team["id"].as_str());
                    if let Some(division) = team["divisionId"].as_str() {
                        record(roster_revisions.get(&(division, *revision)).copied());
                    }
                }
            }
            "applyScheduleFile" | "rollbackScheduleFile" => {
                let id = changes["after"]["jobId"]
                    .as_str()
                    .or_else(|| changes["jobId"].as_str());
                record(id);
            }
            "restoreLocalVersion" | "importLeagueArchive" => {
                for version in changes["versions"].as_array().into_iter().flatten() {
                    if seen.is_none() || !version["before"].is_null() {
                        record(version["lineage"].as_str());
                    }
                }
            }
            _ => (),
        }
    }
    if seen.is_some() {
        return entries;
    }
    for Record { lineage, content } in &archive.records {
        if let Content::PracticePreference { rule, .. } = content {
            if let Some((actor, at)) = rule["modifiedBy"].as_str().zip(rule["modifiedAt"].as_str())
            {
                entries.insert(lineage.clone(), Attribution { actor, at });
            }
        }
        if let Content::Player {
            modified_by,
            modified_at,
            ..
        } = content
        {
            entries.insert(
                lineage.clone(),
                Attribution {
                    actor: modified_by,
                    at: modified_at,
                },
            );
        }
    }
    entries
}

pub(super) fn display(
    archive: &Archive,
    attribution: Option<&Attribution<'_>>,
) -> (Option<String>, Option<String>) {
    let Some(value) = attribution else {
        return (None, None);
    };
    let name = archive
        .source
        .actors
        .get(value.actor)
        .cloned()
        .unwrap_or_else(|| format!("Profile {}", &value.actor[..8]));
    (Some(name), Some(value.at.to_owned()))
}

pub(super) fn roster_members(
    fields: &mut Vec<Value>,
    before: Option<&Content>,
    after: Option<&Content>,
    names: &BTreeMap<&str, String>,
) {
    let (Some(Content::Team { players: old, .. }), Some(Content::Team { players: new, .. })) =
        (before, after)
    else {
        return;
    };
    let Some(index) = fields.iter().position(|v| v["field"] == "players") else {
        return;
    };
    let conflict = fields.remove(index)["conflict"].as_bool().unwrap_or(false);
    let prior: BTreeMap<_, _> = old.iter().enumerate().map(|(i, id)| (id, i + 1)).collect();
    let next: BTreeMap<_, _> = new.iter().enumerate().map(|(i, id)| (id, i + 1)).collect();
    let common_before: Vec<_> = old.iter().filter(|id| next.contains_key(id)).collect();
    let common_after: Vec<_> = new.iter().filter(|id| prior.contains_key(id)).collect();
    let moved: std::collections::BTreeSet<_> = common_before
        .iter()
        .zip(&common_after)
        .filter(|(a, b)| a != b)
        .flat_map(|(a, b)| [*a, *b])
        .collect();
    for id in prior
        .keys()
        .chain(next.keys())
        .copied()
        .collect::<std::collections::BTreeSet<_>>()
    {
        let previous = prior.get(id);
        let incoming = next.get(id);
        if previous.is_some() && incoming.is_some() && !moved.contains(id) {
            continue;
        }
        let name = names
            .get(id.as_str())
            .cloned()
            .unwrap_or_else(|| "Player".to_owned());
        fields.push(serde_json::json!({"field":format!("Roster position · {name} ({})",&id[..8]),"before":previous,"incoming":incoming,"conflict":conflict}));
    }
}
