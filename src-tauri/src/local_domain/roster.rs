use super::{id, invalid, label, Error, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Team {
    id: String,
    name: String,
    locked: bool,
    player_ids: Vec<String>,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
pub(super) enum Edit {
    Lock { locked: bool },
    Rename { name: String },
}

pub(super) fn edit(
    db: &Connection,
    season: &str,
    team: &str,
    edit: Edit,
    revision: i64,
) -> Result<(Value, Value)> {
    let (division,name,locked):(String,String,bool)=db.query_row(
        "SELECT t.division_id,t.name,t.locked FROM local_teams t JOIN local_divisions d ON d.id=t.division_id WHERE t.id=? AND d.season_id=?",
        params![id(team)?,season],|row|Ok((row.get(0)?,row.get(1)?,row.get(2)?))
    ).optional()?.ok_or_else(||Error("NOT_FOUND: This team is outside the selected season.".into()))?;
    let before = json!({"name":name,"locked":locked});
    let (action, after) = match edit {
        Edit::Lock { locked: desired } => {
            db.execute(
                "UPDATE local_teams SET locked=? WHERE id=? AND division_id=?",
                params![desired, team, division],
            )?;
            (
                if desired {
                    "team.locked"
                } else {
                    "team.unlocked"
                },
                json!({"name":name,"locked":desired}),
            )
        }
        Edit::Rename { name: requested } => {
            if locked {
                return Err(Error(
                    "LOCKED: Unlock this named team before renaming it.".into(),
                ));
            }
            let requested = label(&requested, 160)?;
            if db.query_row("SELECT EXISTS(SELECT 1 FROM local_teams WHERE division_id=? AND id<>? AND name=? COLLATE NOCASE)",params![division,team,requested],|row|row.get::<_,bool>(0))? {
                return Err(Error("CONFLICT: Another team in this division already has that name.".into()));
            }
            db.execute(
                "UPDATE local_teams SET name=? WHERE id=? AND division_id=?",
                params![requested, team, division],
            )?;
            ("team.renamed", json!({"name":requested,"locked":locked}))
        }
    };
    Ok((
        json!({"id":team,"revision":revision}),
        json!({"action":action,"seasonId":season,"divisionId":division,"entityId":team,"before":before,"after":after}),
    ))
}

pub(super) fn read(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut stmt=db.prepare("SELECT t.id,t.name,t.locked,t.division_id FROM local_teams t JOIN local_divisions d ON d.id=t.division_id WHERE d.season_id=? ORDER BY t.name COLLATE NOCASE,t.id")?;
    let rows = stmt
        .query_map([season], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, bool>(2)?,
                r.get::<_, String>(3)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut members =
        db.prepare("SELECT player_id FROM local_team_members WHERE team_id=? ORDER BY position")?;
    let mut result = Vec::new();
    for (id, name, locked, division_id) in rows {
        let players = members
            .query_map([&id], |r| r.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        result.push(json!({"id":id,"divisionId":division_id,"name":name,"locked":locked,"playerIds":players}));
    }
    Ok(result)
}

pub(super) fn save(
    db: &Connection,
    season: &str,
    division: &str,
    teams: Vec<Team>,
    diagnostics: super::diagnostics::Diagnostics,
    revision: i64,
) -> Result<(Value, Value)> {
    if teams.is_empty() || teams.len() > 1000 {
        return Err(invalid(
            "A roster review must contain between one and 1,000 teams.",
        ));
    }
    if !db.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_divisions WHERE id=? AND season_id=?)",
        params![id(division)?, season],
        |r| r.get::<_, bool>(0),
    )? {
        return Err(invalid(
            "The selected division is outside this league season.",
        ));
    }
    let before: Vec<_> = read(db, season)?
        .into_iter()
        .filter(|t| t["divisionId"] == division)
        .collect();
    let mut team_ids = HashSet::new();
    let mut player_ids = HashSet::new();
    let existing: HashMap<_, _> = before
        .iter()
        .map(|team| (team["id"].as_str().unwrap(), team))
        .collect();
    for team in &teams {
        id(&team.id)?;
        label(&team.name, 160)?;
        if !team_ids.insert(team.id.as_str()) {
            return Err(invalid("The review repeats a team."));
        }
        if let Some(saved) = existing.get(team.id.as_str()) {
            if saved["locked"] == true
                && (!team.locked
                    || saved["playerIds"] != json!(team.player_ids)
                    || saved["name"] != team.name)
            {
                return Err(Error(
                    "LOCKED: A locked roster must keep its identity, name and members.".into(),
                ));
            }
            if saved["name"] != team.name {
                return Err(Error("CONFLICT: The team's saved name differs. Reopen this roster, or use Rename team to change it deliberately.".into()));
            }
        } else if db.query_row(
            "SELECT EXISTS(SELECT 1 FROM local_teams WHERE id=?)",
            [&team.id],
            |r| r.get::<_, bool>(0),
        )? {
            return Err(invalid("A team belongs to another division."));
        }
        for player in &team.player_ids {
            id(player)?;
            if !player_ids.insert(player) {
                return Err(invalid("A player may appear on only one team."));
            }
            // The core may place a player in a different division under the play-up/down policy.
            let record=db.query_row("SELECT json_extract(attributes,'$.status') FROM local_players WHERE id=? AND season_id=? AND division_id IS NOT NULL",
                params![player,season],|r|r.get::<_,String>(0)).optional()?;
            let retained = existing
                .get(team.id.as_str())
                .and_then(|t| t["playerIds"].as_array())
                .is_some_and(|members| members.iter().any(|v| v.as_str() == Some(player.as_str())));
            if !(record.as_deref() == Some("active")
                || record.as_deref() == Some("waitlist") && retained)
            {
                return Err(invalid(
                    "A roster member is not an active registered player in this season.",
                ));
            }
            let other=db.query_row("SELECT EXISTS(SELECT 1 FROM local_team_members m JOIN local_teams t ON t.id=m.team_id WHERE m.player_id=? AND t.division_id<>?)",
                params![player,division],|r|r.get::<_,bool>(0))?;
            if other {
                return Err(invalid(
                    "A roster member already belongs to another division's team.",
                ));
            }
        }
    }
    if existing.keys().any(|key| !team_ids.contains(key)) {
        return Err(invalid("The review omits an existing team."));
    }
    let details = super::diagnostics::capture(db, season, division, diagnostics, &player_ids)?;
    db.execute("DELETE FROM local_team_members WHERE team_id IN (SELECT id FROM local_teams WHERE division_id=?)",[division])?;
    for team in &teams {
        db.execute("INSERT INTO local_teams(id,division_id,name,locked) VALUES (?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,locked=excluded.locked WHERE local_teams.division_id=excluded.division_id",
            params![team.id,division,team.name,team.locked])?;
        for (position, player) in team.player_ids.iter().enumerate() {
            db.execute(
                "INSERT INTO local_team_members(team_id,player_id,position) VALUES (?,?,?)",
                params![team.id, player, position as i64],
            )?;
        }
    }
    let run_id = Uuid::new_v4().to_string();
    let after = serde_json::to_value(&teams)?;
    db.execute("INSERT INTO local_roster_runs(id,season_id,division_id,revision,snapshot,diagnostics) VALUES (?,?,?,?,?,?)",
        params![run_id,season,division,revision,after.to_string(),details.to_string()])?;
    Ok((
        json!({"revision":revision,"runId":run_id}),
        json!({"before":before,"after":after}),
    ))
}
