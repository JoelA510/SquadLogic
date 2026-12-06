use super::{id, invalid, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Diagnostics {
    unplaced: Vec<Unplaced>,
    play_up: Vec<Placement>,
    player_facts: Option<Vec<PlayerFact>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Unplaced {
    player_ids: Vec<String>,
    reason: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PlayerFact {
    player_id: String,
    placement: String,
    waitlisted: bool,
    natural_age: Option<u8>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct BuddyFacts {
    player_id: Option<String>,
    division_id: Option<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Placement {
    player_id: String,
    kind: String,
    requested: bool,
    natural_age: Option<u8>,
    registered_division: Option<String>,
    played_division: Option<String>,
    held_seat: bool,
    #[serde(default)]
    age_exception_applied: bool,
    buddy_facts: Option<BuddyFacts>,
    rule_division: Option<String>,
}

fn person(db: &Connection, season: &str, player: &str) -> Result<Value> {
    db.query_row("SELECT json_extract(attributes,'$.first_name') || ' ' || json_extract(attributes,'$.last_name') FROM local_players WHERE id=? AND season_id=?",
        params![id(player)?,season],|r|Ok(json!({"id":player,"name":r.get::<_,String>(0)?})))
        .optional()?.ok_or_else(||invalid("A roster review reason names a player outside this season."))
}

pub(super) fn capture(
    db: &Connection,
    season: &str,
    division: &str,
    details: Diagnostics,
    placed: &HashSet<&String>,
) -> Result<Value> {
    let mut unplaced = Vec::new();
    let mut identified = HashSet::new();
    for entry in details.unplaced {
        if entry.player_ids.is_empty()
            || !matches!(
                entry.reason.as_str(),
                "insufficient-capacity"
                    | "coach assignment"
                    | "coach-capacity"
                    | "balancing assignment"
                    | "buddy-target-capacity"
                    | "buddy-target-locked"
                    | "eligibility-blocked"
                    | "waitlisted"
                    | "exhausted retries"
                    | "unknown"
            )
        {
            return Err(invalid(
                "A roster review has an unrecognized placement result.",
            ));
        }
        let mut players = Vec::new();
        for player in entry.player_ids {
            if placed.contains(&player) || !identified.insert(player.clone()) {
                return Err(invalid("A roster review lists a player more than once."));
            }
            players.push(person(db, season, &player)?);
        }
        unplaced.push(json!({"reason":entry.reason,"players":players}));
    }
    let mut stmt = db.prepare("SELECT id,name FROM local_divisions WHERE season_id=?")?;
    let divisions: HashMap<String, String> = stmt
        .query_map([season], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    let mut entries = Vec::new();
    let mut seen = HashSet::new();
    for entry in details.play_up {
        if !seen.insert(entry.player_id.clone())
            || !matches!(
                entry.kind.as_str(),
                "play-up"
                    | "play-down"
                    | "no-division"
                    | "requested-own-division"
                    | "requested-age-unknown"
            )
            || entry
                .natural_age
                .is_some_and(|age| !(1..=25).contains(&age))
            || ![
                entry.registered_division.as_deref(),
                entry.played_division.as_deref(),
            ]
            .contains(&Some(division))
            || [
                entry.registered_division.as_ref(),
                entry.played_division.as_ref(),
            ]
            .into_iter()
            .flatten()
            .any(|d| !divisions.contains_key(d))
        {
            return Err(invalid(
                "A roster placement explanation is invalid for this division.",
            ));
        }
        let player = person(db, season, &entry.player_id)?;
        let mut row = json!({"playerId":entry.player_id,"name":player["name"],"kind":entry.kind,"requested":entry.requested,
           "naturalAge":entry.natural_age,"registeredDivision":entry.registered_division,
           "registeredDivisionName":entry.registered_division.as_ref().and_then(|d|divisions.get(d)),
           "playedDivision":entry.played_division,"playedDivisionName":entry.played_division.as_ref().and_then(|d|divisions.get(d)),
           "heldSeat":entry.held_seat});
        if entry.age_exception_applied {
            row["ageExceptionApplied"] = json!(true);
        }
        if let Some(rule) = entry.rule_division {
            row["ruleDivisionName"] = json!(divisions
                .get(&rule)
                .ok_or_else(|| invalid("A placement rule names a division outside the season."))?);
            row["ruleDivision"] = json!(rule);
        }
        if let Some(buddy) = entry.buddy_facts {
            if buddy.player_id == Some(entry.player_id.clone())
                || buddy.player_id.is_none() && buddy.division_id.is_some()
            {
                return Err(invalid(
                    "The saved buddy must be another player in this season.",
                ));
            }
            let person = buddy
                .player_id
                .as_deref()
                .map(|key| person(db, season, key))
                .transpose()?;
            let name = buddy
                .division_id
                .as_ref()
                .map(|d| {
                    divisions
                        .get(d)
                        .ok_or_else(|| invalid("The buddy's division is outside the season."))
                })
                .transpose()?;
            row["buddyName"] = person
                .as_ref()
                .map(|p| p["name"].clone())
                .unwrap_or(Value::Null);
            row["buddyInPlayedDivision"] =
                json!(buddy
                    .player_id
                    .as_ref()
                    .map(|_| buddy.division_id.is_some()
                        && buddy.division_id == entry.played_division));
            row["buddyId"] = json!(buddy.player_id);
            row["buddyDivision"] = json!(buddy.division_id);
            row["buddyDivisionName"] = json!(name);
        }
        entries.push(row);
    }
    let mut result = json!({"unplaced":unplaced,"playUp":entries});
    if let Some(facts) = details.player_facts {
        let expected: HashSet<&str> = placed
            .iter()
            .map(|p| p.as_str())
            .chain(identified.iter().map(String::as_str))
            .collect();
        let mut seen = HashSet::new();
        let mut records = Vec::with_capacity(facts.len());
        for fact in facts {
            if !expected.contains(fact.player_id.as_str())
                || !seen.insert(fact.player_id.clone())
                || !matches!(
                    fact.placement.as_str(),
                    "in_band" | "play_up" | "play_down" | "no_division" | "unknown"
                )
                || fact.natural_age.is_some_and(|a| !(1..=25).contains(&a))
            {
                return Err(invalid(
                    "The saved placement facts must identify each reviewed player exactly once.",
                ));
            }
            let player = person(db, season, &fact.player_id)?;
            records.push(json!({"playerId":fact.player_id,"name":player["name"],"placement":fact.placement,"waitlisted":fact.waitlisted,"naturalAge":fact.natural_age}));
        }
        if seen.len() != expected.len() {
            return Err(invalid(
                "A reviewed player is missing their saved eligibility facts.",
            ));
        }
        result["playerFacts"] = json!(records);
    }
    Ok(result)
}
