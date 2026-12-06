use super::*;
use serde::Serialize;

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Event {
    pub version_id: String,
    pub actor: String,
    pub revision: i64,
    pub at: String,
    pub source: &'static str,
    pub action: String,
    pub before: Value,
    pub after: Value,
}
pub(super) fn roster(id: &str, content: &Content) -> Option<Value> {
    let Content::Team {
        division,
        name,
        locked,
        players,
        staff,
        ..
    } = content
    else {
        return None;
    };
    let mut out =
        json!({"id":id,"divisionId":division,"name":name,"locked":locked,"playerIds":players});
    if let Some(s) = staff {
        out["leadCoachId"] = json!(s.lead_coach_id);
        out["assistantCoachIds"] = json!(s.assistant_coach_ids);
    }
    Some(out)
}
pub(super) fn assignment(teams: &[Value], player: &str) -> Value {
    for team in teams {
        if let Some(index) = team["playerIds"]
            .as_array()
            .and_then(|ids| ids.iter().position(|p| p == player))
        {
            return json!({"teamId":team["id"],"position":index+1});
        }
    }
    json!({"teamId":null,"position":null})
}
pub(super) fn located(array: &Value, id: &str) -> Value {
    array
        .as_array()
        .into_iter()
        .flatten()
        .find(|r| r["id"] == id)
        .cloned()
        .unwrap_or(Value::Null)
}
fn from_version(kind: Kind, id: &str, content: &Value) -> Option<Value> {
    let state: Content = serde_json::from_value(content.clone()).ok()?;
    match (kind, state) {
        (Kind::Roster, state @ Content::Team { .. }) => roster(id, &state),
        (Kind::Game | Kind::Practice, Content::Schedule { data, .. }) => data.assignment(id),
        (Kind::Game | Kind::Practice, Content::RemovedFixture { .. }) => Some(Value::Null),
        _ => None,
    }
}
fn project(kind: Kind, id: &str, season: &str, action: &str, c: &Value) -> Option<(Value, Value)> {
    if c.get("seasonId").is_some_and(|s| s != season) {
        return None;
    }
    let pair = |project: &dyn Fn(&Value) -> Value| (project(&c["before"]), project(&c["after"]));
    let result = match action {
        "setPlayerAgeException" if kind == Kind::PlayerAssignment && c["playerId"] == id => {
            pair(&|enabled| json!({"divisionId":c["divisionId"],"ageException":enabled}))
        }
        "setPlayerDivision" if kind == Kind::PlayerAssignment && c["playerId"] == id => {
            (Value::Null, c["after"].clone())
        }
        "saveRoster" if kind == Kind::Roster => pair(&|side| located(side, id)),
        "saveRoster" if kind == Kind::PlayerAssignment => {
            pair(&|side| assignment(side.as_array().map(Vec::as_slice).unwrap_or(&[]), id))
        }
        "changeTeam" | "setTeamCoaches" if kind == Kind::Roster && c["entityId"] == id => {
            (c["before"].clone(), c["after"].clone())
        }
        "changeSchedule.apply"
            if matches!(
                (kind, c["kind"].as_str()),
                (Kind::Game, Some("games")) | (Kind::Practice, Some("practices"))
            ) =>
        {
            pair(&|side| {
                let booked = located(&side["assignments"], id);
                if !booked.is_null() {
                    booked
                } else {
                    let shortage = located(&side["unplaced"], id);
                    if shortage.is_null() {
                        Value::Null
                    } else {
                        json!({"unplaced":shortage})
                    }
                }
            })
        }
        "changeSchedule.scoreGame" if kind == Kind::Game && c["id"] == id => {
            pair(&|v| json!({"score":v}))
        }
        "changeSchedule.publishGame" | "changeSchedule.moveGame"
            if kind == Kind::Game && c["id"] == id =>
        {
            pair(&|v| {
                if v.get("reason").is_some() && v.get("slotId").is_none() {
                    json!({"unplaced":v})
                } else {
                    v.clone()
                }
            })
        }
        "changeSchedule.movePractice" if kind == Kind::Practice && c["id"] == id => pair(&|v| {
            if v.get("reason").is_some() && v.get("slotId").is_none() {
                json!({"unplaced":v})
            } else {
                v.clone()
            }
        }),
        "restoreLocalVersion" | "importLeagueArchive" => {
            let all = c["versions"].as_array()?;
            if kind == Kind::PlayerAssignment {
                let side = |key: &str| {
                    let teams: Vec<_> = all
                        .iter()
                        .filter_map(|r| from_version(Kind::Roster, r["lineage"].as_str()?, &r[key]))
                        .collect();
                    assignment(&teams, id)
                };
                (side("before"), side("after"))
            } else {
                let side = |key: &str| {
                    if let Some(value) = all
                        .iter()
                        .find(|r| r["lineage"] == id)
                        .and_then(|r| from_version(kind, id, &r[key]))
                        .filter(|v| !v.is_null())
                    {
                        return value;
                    }
                    if matches!(kind, Kind::Game | Kind::Practice) {
                        for row in all {
                            if let Ok(Content::Schedule {
                                season: within,
                                data:
                                    super::super::schedule::Entry::Exceptions {
                                        schedule_kind,
                                        unplaced,
                                        ..
                                    },
                            }) = serde_json::from_value(row[key].clone())
                            {
                                if within == season
                                    && (kind == Kind::Game) == (schedule_kind == "games")
                                {
                                    let record = located(&unplaced, id);
                                    if !record.is_null() {
                                        return json!({"unplaced":record});
                                    }
                                }
                            }
                        }
                    }
                    Value::Null
                };
                (side("before"), side("after"))
            }
        }
        _ => return None,
    };
    (result.0 != result.1).then_some(result)
}
pub(super) fn list(
    input: &LocalRecords,
    conn: &Connection,
    actor: &crate::local_vault::Profile,
    scope: &Scope,
) -> Result<Vec<Event>> {
    let id = scope.entity_lineage.as_str();
    let mut stmt =
        db(conn.prepare("SELECT operation_id FROM local_league_changes WHERE league_id=?"))?;
    let own = db(
        db(stmt.query_map([&scope.league], |r| r.get::<_, String>(0)))?
            .collect::<rusqlite::Result<BTreeSet<_>>>(),
    )?;
    let jobs = input
        .archive
        .records
        .iter()
        .filter_map(|r| match &r.content {
            Content::ScheduleFileJob { season, job } if season == &scope.season_lineage => {
                Some((r.lineage.as_str(), job))
            }
            _ => None,
        })
        .collect::<BTreeMap<_, _>>();
    let mut events = vec![];
    for record in &input.archive.records {
        let Content::History {
            actor: by,
            occurred,
            revision,
            action,
            changes,
            ..
        } = &record.content
        else {
            continue;
        };
        let pair = if matches!(
            action.as_str(),
            "applyScheduleFile" | "rollbackScheduleFile"
        ) && matches!(scope.kind, Kind::Game | Kind::Practice)
        {
            let apply = action == "applyScheduleFile";
            let key = if apply {
                changes["after"]["jobId"].as_str()
            } else {
                changes["jobId"].as_str()
            };
            key.and_then(|key| jobs.get(key))
                .and_then(|job| job.assignment(scope.kind == Kind::Game, id))
                .map(|(before, after)| {
                    if apply {
                        (before, after)
                    } else {
                        (after, before)
                    }
                })
        } else {
            project(scope.kind, id, &scope.season_lineage, action, changes)
        };
        let Some((before, after)) = pair else {
            continue;
        };
        let local_id = input
            .ids
            .get(&record.lineage)
            .map(String::as_str)
            .unwrap_or(&record.lineage);
        let local = own.contains(local_id);
        let name = if local && by == &actor.id {
            actor.name.clone()
        } else {
            input
                .archive
                .source
                .actors
                .get(by)
                .cloned()
                .unwrap_or_else(|| format!("Profile {}", &by[..8]))
        };
        let source = if !local {
            "Archive-reported activity"
        } else if action == "importLeagueArchive" {
            "Archive import"
        } else if action == "restoreLocalVersion" {
            "Version restore"
        } else if action == "rollbackScheduleFile" {
            "Import rollback"
        } else if matches!(
            action.as_str(),
            "applyPeople" | "applyRegistrations" | "applyScheduleFile"
        ) {
            "Local import"
        } else {
            "Local edit"
        };
        events.push(Event {
            version_id: record.lineage.clone(),
            actor: name,
            revision: *revision,
            at: occurred.clone(),
            source,
            action: action.clone(),
            before,
            after,
        });
    }
    events.sort_by(|a, b| {
        chrono::DateTime::parse_from_rfc3339(&b.at)
            .ok()
            .cmp(&chrono::DateTime::parse_from_rfc3339(&a.at).ok())
            .then_with(|| b.revision.cmp(&a.revision))
            .then_with(|| b.version_id.cmp(&a.version_id))
    });
    Ok(events)
}
