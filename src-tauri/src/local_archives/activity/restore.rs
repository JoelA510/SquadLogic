use super::*;
use crate::local_archives::{people::Staff, schedule::Entry};
pub(super) type Plan = BTreeMap<String, Content>;
fn conflict(text: &str) -> String {
    format!("HISTORY_RESTORE: {text}")
}
fn teams<'a>(input: &'a LocalRecords, season: &str) -> Vec<(&'a String, &'a Content)> {
    let divisions: BTreeSet<_> = input
        .archive
        .records
        .iter()
        .filter_map(|r| {
            matches!(&r.content,Content::Division{season:s,..} if s==season)
                .then_some(r.lineage.as_str())
        })
        .collect();
    input
        .archive
        .records
        .iter()
        .filter_map(|r| {
            matches!(&r.content,Content::Team{division,external:false,..} if divisions.contains(division.as_str()))
                .then_some((&r.lineage, &r.content))
        })
        .collect()
}
fn team_plan(input: &LocalRecords, scope: &Scope, state: &Value) -> Result<Plan> {
    let all = teams(input, &scope.season_lineage);
    let mut changed = Plan::new();
    let slots = all
        .iter()
        .map(|(id, c)| ((*id).clone(), (*c).clone()))
        .collect::<Plan>();
    let target = if scope.kind == Kind::Roster {
        Some(scope.entity_lineage.as_str())
    } else {
        state["teamId"].as_str()
    };
    if target.is_some_and(|id| !slots.contains_key(id)) {
        return Err(conflict(
            "The destination team no longer belongs to this season.",
        ));
    }
    if scope.kind == Kind::Roster && state.is_null() {
        return Err(conflict(
            "This version predates the roster. Choose a recorded team version to restore.",
        ));
    }
    let chosen = scope.entity_lineage.as_str();
    let membership = state
        .get("playerIds")
        .map(|v| serde_json::from_value::<Vec<String>>(v.clone()).map_err(|_| INVALID))
        .transpose()?;
    let desired: BTreeSet<_> = membership.iter().flatten().map(String::as_str).collect();
    for (id, prior) in &slots {
        let mut updated = prior.clone();
        let Content::Team {
            division,
            name,
            locked,
            players,
            staff,
            ..
        } = &mut updated
        else {
            return Err(INVALID.into());
        };
        let original_lock = *locked;
        if scope.kind == Kind::Roster {
            if Some(id.as_str()) == target {
                if state
                    .get("divisionId")
                    .is_some_and(|v| v != division.as_str())
                {
                    return Err(conflict("The saved roster belongs to another division."));
                }
                if let Some(n) = state["name"].as_str() {
                    *name = n.into();
                }
                if let Some(v) = state["locked"].as_bool() {
                    *locked = v;
                }
                if let Some(list) = &membership {
                    players.clone_from(list);
                }
                if state.get("leadCoachId").is_some()
                    || state.get("assistantCoachIds").is_some()
                    || membership.is_some()
                {
                    let updated:Staff=serde_json::from_value(json!({"leadCoachId":state["leadCoachId"],"assistantCoachIds":state.get("assistantCoachIds").cloned().unwrap_or(json!([]))})).map_err(|_|INVALID)?;
                    updated.validate()?;
                    *staff = (updated.lead_coach_id.is_some()
                        || !updated.assistant_coach_ids.is_empty())
                    .then_some(updated);
                }
            } else if membership.is_some() {
                players.retain(|p| !desired.contains(p.as_str()));
            }
        } else {
            players.retain(|p| p != chosen);
            if Some(id.as_str()) == target {
                let position = state["position"]
                    .as_u64()
                    .and_then(|p| p.checked_sub(1))
                    .ok_or(INVALID)?;
                let index = usize::try_from(position)
                    .map_err(|_| INVALID)?
                    .min(players.len());
                players.insert(index, chosen.into());
            }
        }
        if &updated != prior {
            if original_lock {
                return Err(conflict(&format!(
                    "Unlock the {} roster in Teams, then review the restore again.",
                    prior.label()
                )));
            }
            changed.insert(id.clone(), updated);
        }
    }
    Ok(changed)
}
fn scheduled(slot: &Value, kind: Kind) -> Result<Entry> {
    let key = |k: &str| {
        slot[k]
            .as_str()
            .map(str::to_owned)
            .ok_or_else(|| INVALID.to_owned())
    };
    crate::local_domain::validate_portable_fixture(
        if kind == Kind::Game {
            "games"
        } else {
            "practices"
        },
        slot,
        true,
    )?;
    match kind {
        Kind::Game => Ok(Entry::Game {
            division: key("divisionId")?,
            home_team: key("homeTeamId")?,
            away_team: key("awayTeamId")?,
            slot: key("slotId")?,
            week: serde_json::from_value(slot["weekIndex"].clone()).map_err(|_| INVALID)?,
            start: key("start")?,
            end: key("end")?,
            published: slot["published"].as_bool().ok_or(INVALID)?,
            score: serde_json::from_value(slot["score"].clone()).map_err(|_| INVALID)?,
        }),
        Kind::Practice => Ok(Entry::Practice {
            division: key("divisionId")?,
            team: key("teamId")?,
            slot: key("slotId")?,
            first_date: key("firstDate")?,
            last_date: key("lastDate")?,
            locked: slot["locked"].as_bool().ok_or(INVALID)?,
        }),
        _ => Err(INVALID.into()),
    }
}
fn fixture_plan(input: &LocalRecords, scope: &Scope, state: &Value) -> Result<Plan> {
    let id = &scope.entity_lineage;
    let season = &scope.season_lineage;
    let kind = if scope.kind == Kind::Game {
        "games"
    } else {
        "practices"
    };
    let current = input
        .archive
        .records
        .iter()
        .find(|r| r.lineage == *id)
        .map(|r| &r.content);
    let prior = match current {
        Some(Content::Schedule { data, .. }) => Some(data),
        _ => None,
    };
    let exceptions=input.archive.records.iter().find(|r|matches!(&r.content,Content::Schedule{season:s,data:Entry::Exceptions{schedule_kind:k,..}}if s==season&&k==kind));
    let mut changes = Plan::new();
    if state.is_null() {
        return Err(conflict(
            "This version predates the fixture. Choose a recorded placement or TIME TBD version.",
        ));
    }
    let shortage = state.get("unplaced");
    if let Some(unplaced) = shortage {
        if unplaced["id"] != id.as_str() {
            return Err(INVALID.into());
        }
        if let Some(prior) = prior {
            if let Some(msg) = prior.protected_removal() {
                return Err(conflict(&msg));
            }
            changes.insert(
                id.clone(),
                Content::RemovedFixture {
                    season: season.clone(),
                    schedule_kind: kind.into(),
                    before: prior.assignment(id).ok_or(INVALID)?,
                },
            );
        }
    } else {
        let mut effective = prior.and_then(|e| e.assignment(id)).unwrap_or(Value::Null);
        if effective.is_null() && state.get("slotId").is_none() {
            return Err(conflict(
                "This fixture needs a saved slot before that change can be restored.",
            ));
        }
        if effective.is_null() {
            effective = state.clone()
        } else {
            for (key, v) in state.as_object().ok_or(INVALID)? {
                effective[key] = v.clone();
            }
        }
        if scope.kind == Kind::Game {
            effective["scored"] = json!(!effective["score"].is_null());
        }
        if effective["id"] != id.as_str() {
            return Err(INVALID.into());
        }
        let entry = scheduled(&effective, scope.kind)?;
        if let Some(prior) = prior {
            if let Some(reason) = prior.protected_reason(&entry, &prior.label()) {
                return Err(conflict(&reason));
            }
        }
        let content = Content::Schedule {
            season: season.clone(),
            data: entry,
        };
        if current != Some(&content) {
            changes.insert(id.clone(), content);
        }
    }
    if let Some(record) = exceptions {
        let mut data = record.content.clone();
        let Content::Schedule {
            data: Entry::Exceptions { unplaced, .. },
            ..
        } = &mut data
        else {
            return Err(INVALID.into());
        };
        let rows = unplaced.as_array_mut().ok_or(INVALID)?;
        let old_position = rows.iter().position(|r| r["id"] == id.as_str());
        if let Some(index) = old_position {
            rows.remove(index);
        }
        if let Some(value) = shortage {
            rows.insert(old_position.unwrap_or(rows.len()), value.clone());
        }
        if data != record.content {
            changes.insert(record.lineage.clone(), data);
        }
    } else if shortage.is_some() {
        return Err(conflict("This season has no saved shortage list. Review its schedule before restoring a TIME TBD fixture."));
    }
    Ok(changes)
}
pub(super) fn plan(input: &LocalRecords, scope: &Scope, state: &Value) -> Result<Plan> {
    let changes = match scope.kind {
        Kind::Roster | Kind::PlayerAssignment => team_plan(input, scope, state)?,
        _ => fixture_plan(input, scope, state)?,
    };
    let mut effective: BTreeMap<_, _> = input
        .archive
        .records
        .iter()
        .map(|row| (row.lineage.as_str(), &row.content))
        .collect();
    effective.extend(changes.iter().map(|(id, row)| (id.as_str(), row)));
    super::super::model::validate_graph(
        &input.archive.league_lineage,
        &input.archive.source.league_name,
        effective.iter().map(|(&id, &row)| (id, row)),
    )?;
    super::super::people::validate_active_staff(&effective)?;
    Ok(changes)
}
pub(super) fn write(
    tx: &Connection,
    input: &LocalRecords,
    scope: &Scope,
    changes: &Plan,
) -> Result<()> {
    let local = |id: &str| input.ids.get(id).cloned().unwrap_or_else(|| id.to_owned());
    for (id, row) in changes {
        if matches!(row, Content::Team { .. }) {
            db(tx.execute(
                "DELETE FROM local_team_members WHERE team_id=?",
                [local(id)],
            ))?;
        }
    }
    for (id, row) in changes {
        let key = local(id);
        match row {
            Content::Team {
                division,
                name,
                locked,
                players,
                staff,
                ..
            } => {
                if db(tx.query_row("SELECT EXISTS(SELECT 1 FROM local_teams WHERE division_id=? AND id<>? AND name=? COLLATE NOCASE)",params![local(division),key,name],|r|r.get::<_,bool>(0)))?{return Err(conflict("Another team already has the recorded name."))}
                super::super::apply::wrote(tx.execute(
                    "UPDATE local_teams SET name=?,locked=? WHERE id=? AND division_id=?",
                    params![name, locked, key, local(division)],
                ))?;
                for (i, player) in players.iter().enumerate() {
                    db(tx.execute(
                        "INSERT INTO local_team_members(team_id,player_id,position) VALUES (?,?,?)",
                        params![key, local(player), i as i64],
                    ))?;
                }
                super::super::people::write_staff(tx, &key, staff.as_ref(), &local)?;
            }
            Content::Schedule { data, .. } => super::super::schedule::write(
                tx,
                &scope.league,
                &scope.season,
                &key,
                data,
                &local,
                input.archive.source.revision + 1,
                false,
            )?,
            Content::RemovedFixture { schedule_kind, .. } => {
                let query = if schedule_kind == "games" {
                    "DELETE FROM local_games WHERE id=? AND season_id=? AND published=0 AND NOT EXISTS(SELECT 1 FROM local_scores WHERE game_id=local_games.id)"
                } else {
                    "DELETE FROM local_practices WHERE id=? AND season_id=? AND locked=0"
                };
                super::super::apply::wrote(tx.execute(query, params![key, scope.season]))?;
            }
            _ => return Err(INVALID.into()),
        }
    }
    let touched = changes
        .iter()
        .filter_map(|(id, value)| {
            matches!(
                value,
                Content::Schedule {
                    data: Entry::Game { .. } | Entry::Practice { .. },
                    ..
                }
            )
            .then(|| local(id))
        })
        .collect();
    crate::local_domain::validate_restored_schedule(
        tx,
        &scope.league,
        &scope.season,
        &touched,
        false,
    )
}
