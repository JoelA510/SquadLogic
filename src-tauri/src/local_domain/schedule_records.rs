use super::*;

const GAME_SELECT:&str="SELECT g.id,g.division_id,g.home_team_id,g.away_team_id,g.slot_id,g.week,g.kickoff,g.end_time,g.published,s.home_score,s.away_score FROM local_games g LEFT JOIN local_scores s ON s.game_id=g.id";
fn game_row(r: &rusqlite::Row) -> rusqlite::Result<(Game, Value)> {
    let h: Option<u16> = r.get(9)?;
    let a: Option<u16> = r.get(10)?;
    Ok((
        Game {
            id: r.get(0)?,
            division_id: r.get(1)?,
            home_team_id: r.get(2)?,
            away_team_id: r.get(3)?,
            slot_id: r.get(4)?,
            week_index: r.get(5)?,
            start: r.get(6)?,
            end: r.get(7)?,
            published: r.get(8)?,
            scored: h.is_some(),
        },
        match (h, a) {
            (Some(h), Some(a)) => json!({"homeScore":h,"awayScore":a}),
            _ => Value::Null,
        },
    ))
}
pub(super) fn game(db: &Connection, season: &str, key: &str) -> Result<(Game, Value)> {
    db.query_row(
        &format!("{GAME_SELECT} WHERE g.season_id=? AND g.id=?"),
        params![season, id(key)?],
        game_row,
    )
    .optional()?
    .ok_or_else(|| Error("NOT_FOUND: This game is outside the selected season.".into()))
}
pub(super) fn games(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut stmt = db.prepare(&format!(
        "{GAME_SELECT} WHERE g.season_id=? ORDER BY g.kickoff,g.id"
    ))?;
    let mut rows = Vec::new();
    for r in stmt.query_map([season], game_row)? {
        let (g, score) = r?;
        let mut data = serde_json::to_value(g)?;
        data["score"] = score;
        rows.push(data);
    }
    Ok(rows)
}
pub(super) fn practices(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut stmt=db.prepare("SELECT id,division_id,team_id,slot_id,first_date,last_date,locked FROM local_practices WHERE season_id=? ORDER BY first_date,id")?;
    let items=stmt.query_map([season],|r|Ok(json!({"id":r.get::<_,String>(0)?,"divisionId":r.get::<_,String>(1)?,"teamId":r.get::<_,String>(2)?,"slotId":r.get::<_,String>(3)?,"firstDate":r.get::<_,String>(4)?,"lastDate":r.get::<_,String>(5)?,"locked":r.get::<_,bool>(6)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(items)
}
fn checked_game(mut value: Value) -> Result<Game> {
    if let Some(row) = value.as_object_mut() {
        row.remove("score");
    }
    Ok(serde_json::from_value(value)?)
}
pub(super) fn saved_games(db: &Connection, season: &str) -> Result<Vec<Game>> {
    games(db, season)?.into_iter().map(checked_game).collect()
}
pub(super) fn saved_practices(db: &Connection, season: &str) -> Result<Vec<Practice>> {
    practices(db, season)?
        .into_iter()
        .map(|r| serde_json::from_value(r).map_err(Into::into))
        .collect()
}

pub(super) fn applied(db: &Connection, season: &str, kind: Kind) -> Result<Value> {
    let assignments = match kind {
        Kind::Games => games(db, season)?,
        Kind::Practices => practices(db, season)?,
    };
    let pair: Option<(String, String)> = db
        .query_row(
            "SELECT unplaced,byes FROM local_schedule_exceptions WHERE season_id=? AND kind=?",
            params![season, kind.name()],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let (unplaced, byes): (Value, Value) = match pair {
        Some((a, b)) => (serde_json::from_str(&a)?, serde_json::from_str(&b)?),
        None => (json!([]), json!([])),
    };
    Ok(json!({"assignments":assignments,"unplaced":unplaced,"byes":byes}))
}

pub(super) fn apply(db: &Connection, season: &str, review: &Review) -> Result<()> {
    match review.kind {
        Kind::Games => {
            let mut keep = HashSet::new();
            for row in &review.assignments {
                let g: Game = serde_json::from_value(row.clone())?;
                keep.insert(g.id.clone());
                db.execute("INSERT INTO local_games(id,season_id,division_id,home_team_id,away_team_id,slot_id,week,kickoff,end_time,published) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET slot_id=excluded.slot_id,week=excluded.week,kickoff=excluded.kickoff,end_time=excluded.end_time WHERE local_games.season_id=excluded.season_id",params![g.id,season,g.division_id,g.home_team_id,g.away_team_id,g.slot_id,g.week_index,g.start,g.end,g.published])?;
            }
            for g in saved_games(db, season)? {
                if !keep.contains(&g.id) {
                    if g.published || g.scored {
                        return Err(Error(
                            "LOCKED: A Published or scored game must stay on the schedule.".into(),
                        ));
                    }
                    db.execute(
                        "DELETE FROM local_games WHERE id=? AND season_id=?",
                        params![g.id, season],
                    )?;
                }
            }
        }
        Kind::Practices => {
            let mut keep = HashSet::new();
            for row in &review.assignments {
                let p: Practice = serde_json::from_value(row.clone())?;
                keep.insert(p.id.clone());
                db.execute("INSERT INTO local_practices(id,season_id,division_id,team_id,slot_id,first_date,last_date,locked) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET slot_id=excluded.slot_id,first_date=excluded.first_date,last_date=excluded.last_date WHERE local_practices.season_id=excluded.season_id",params![p.id,season,p.division_id,p.team_id,p.slot_id,p.first_date,p.last_date,p.locked])?;
            }
            for p in saved_practices(db, season)? {
                if !keep.contains(&p.id) {
                    if p.locked {
                        return Err(Error(
                            "LOCKED: A locked practice must stay on the schedule.".into(),
                        ));
                    }
                    db.execute(
                        "DELETE FROM local_practices WHERE id=? AND season_id=?",
                        params![p.id, season],
                    )?;
                }
            }
        }
    }
    db.execute("INSERT INTO local_schedule_exceptions(season_id,kind,unplaced,byes) VALUES(?,?,?,?) ON CONFLICT(season_id,kind) DO UPDATE SET unplaced=excluded.unplaced,byes=excluded.byes",
    params![season,review.kind.name(),serde_json::to_string(&review.unplaced)?,serde_json::to_string(&review.byes)?])?;
    Ok(())
}

fn take_shortage(db: &Connection, season: &str, kind: Kind, key: &str) -> Result<Shortage> {
    let raw: Option<String> = db
        .query_row(
            "SELECT unplaced FROM local_schedule_exceptions WHERE season_id=? AND kind=?",
            params![season, kind.name()],
            |r| r.get(0),
        )
        .optional()?;
    let mut rows: Vec<Shortage> = raw
        .map(|s| serde_json::from_str(&s))
        .transpose()?
        .unwrap_or_default();
    let index = rows
        .iter()
        .position(|p| p.id == key)
        .ok_or_else(|| Error("NOT_FOUND: This fixture is outside the selected season.".into()))?;
    let record = rows.remove(index);
    db.execute(
        "UPDATE local_schedule_exceptions SET unplaced=? WHERE season_id=? AND kind=?",
        params![serde_json::to_string(&rows)?, season, kind.name()],
    )?;
    Ok(record)
}

pub(super) fn move_game(
    db: &Connection,
    league: &str,
    season: &str,
    key: &str,
    slot_id: &str,
    next: i64,
) -> Result<(Value, Value)> {
    id(key)?;
    let mut matches = saved_games(db, season)?;
    let old = matches.iter().find(|g| g.id == key).cloned();
    if old.as_ref().is_some_and(|g| g.published || g.scored) {
        return Err(Error(
            "LOCKED: A Published or scored game cannot move.".into(),
        ));
    }
    let current = facilities::read(db, league, season, next - 1)?;
    let slot = validation::find_slot(&current, "gameSlots", id(slot_id)?)?;
    let (mut edited, before) = if let Some(existing) = old {
        let before = serde_json::to_value(&existing)?;
        (existing, before)
    } else {
        let short = take_shortage(db, season, Kind::Games, key)?;
        let game = Game {
            id: key.into(),
            division_id: short.division_id.clone(),
            home_team_id: short
                .home_team_id
                .clone()
                .ok_or_else(|| invalid("Missing home team on the saved TIME TBD game."))?,
            away_team_id: short
                .away_team_id
                .clone()
                .ok_or_else(|| invalid("Missing away team on the saved TIME TBD game."))?,
            week_index: short
                .week_index
                .ok_or_else(|| invalid("A TIME TBD game has no week."))?,
            slot_id: String::new(),
            start: String::new(),
            end: String::new(),
            published: false,
            scored: false,
        };
        (game, serde_json::to_value(short)?)
    };
    edited.slot_id = slot_id.into();
    edited.start = validation::text(slot, "start")?.into();
    edited.end = validation::text(slot, "end")?.into();
    if let Some(week) = slot["week_index"].as_u64() {
        edited.week_index = week as u16;
    }
    matches.retain(|g| g.id != key);
    matches.push(edited.clone());
    validation::game_people(db, season, &matches, &HashSet::from([key]))?;
    validation::game_placements(&current, &matches, &HashSet::from([key]), false)?;
    let affected = db.execute("INSERT INTO local_games(id,season_id,division_id,home_team_id,away_team_id,slot_id,week,kickoff,end_time,published) VALUES(?,?,?,?,?,?,?,?,?,0) ON CONFLICT(id) DO UPDATE SET slot_id=excluded.slot_id,week=excluded.week,kickoff=excluded.kickoff,end_time=excluded.end_time WHERE local_games.season_id=excluded.season_id",
    params![key,season,edited.division_id,edited.home_team_id,edited.away_team_id,edited.slot_id,edited.week_index,edited.start,edited.end])?;
    if affected != 1 {
        return Err(invalid("This game belongs to another season."));
    }
    changed(next, season, key, before, serde_json::to_value(edited)?)
}

pub(super) fn move_practice(
    db: &Connection,
    league: &str,
    season: &str,
    key: &str,
    slot_id: &str,
    locked: bool,
    first_date: Option<String>,
    last_date: Option<String>,
    next: i64,
) -> Result<(Value, Value)> {
    id(key)?;
    id(slot_id)?;
    let mut matches = saved_practices(db, season)?;
    let current = matches
        .iter()
        .position(|p| p.id == key)
        .map(|index| matches.remove(index));
    if current.as_ref().is_some_and(|p| {
        p.locked
            && (p.slot_id != slot_id
                || first_date.as_ref().is_some_and(|v| v != &p.first_date)
                || last_date.as_ref().is_some_and(|v| v != &p.last_date))
    }) {
        return Err(Error(
            "LOCKED: Unlock this practice before moving it.".into(),
        ));
    }
    let (mut edited, before) = if let Some(existing) = current {
        let before = serde_json::to_value(&existing)?;
        (existing, before)
    } else {
        let short = take_shortage(db, season, Kind::Practices, key)?;
        let p = Practice {
            id: key.into(),
            division_id: short.division_id.clone(),
            team_id: short
                .team_id
                .clone()
                .ok_or_else(|| invalid("A saved TIME TBD practice has no team."))?,
            slot_id: slot_id.into(),
            first_date: first_date
                .clone()
                .ok_or_else(|| invalid("Choose a first date for this TIME TBD practice."))?,
            last_date: last_date
                .clone()
                .ok_or_else(|| invalid("Choose a last date for this TIME TBD practice."))?,
            locked,
        };
        (p, serde_json::to_value(short)?)
    };
    if let Some(first) = first_date {
        edited.first_date = first;
    }
    if let Some(last) = last_date {
        edited.last_date = last;
    }
    edited.slot_id = slot_id.into();
    edited.locked = locked;
    if !seasons::settings(db, season)?
        .is_some_and(|s| s.contains_range(&edited.first_date, &edited.last_date))
    {
        return Err(invalid("The practice falls outside the season dates."));
    }
    let facility = facilities::read(db, league, season, next - 1)?;
    let within_saved_placement = before["slotId"].as_str() == Some(slot_id)
        && before["firstDate"]
            .as_str()
            .is_some_and(|start| start <= edited.first_date.as_str())
        && before["lastDate"]
            .as_str()
            .is_some_and(|end| end >= edited.last_date.as_str());
    if !within_saved_placement {
        validation::require_active_practice_field(&facility, slot_id)?;
    }
    matches.push(edited.clone());
    let booked = booked_practices(db, season, &facility, &matches)?;
    validation::practice_people(db, season, &facility, &booked, &HashSet::from([key]))?;
    if before["slotId"] != edited.slot_id
        || before["firstDate"] != edited.first_date
        || before["lastDate"] != edited.last_date
    {
        if db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_exceptions WHERE practice_id=? AND withdrawn_at IS NULL)",[key],|r|r.get::<_,bool>(0))? {
            return Err(Error("CONFLICT: This practice has dated changes. Review and withdraw them before moving the series.".into()));
        }
        preference_checks::check(
            db,
            season,
            &facility,
            &saved_practices(db, season)?,
            &matches,
            &HashSet::from([key]),
            Some(&edited.first_date),
        )?;
    }
    validation::practice_placements(&facility, &booked, &HashSet::from([key]))?;
    let affected = db.execute("INSERT INTO local_practices(id,season_id,division_id,team_id,slot_id,first_date,last_date,locked) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET slot_id=excluded.slot_id,locked=excluded.locked,first_date=excluded.first_date,last_date=excluded.last_date WHERE local_practices.season_id=excluded.season_id",
    params![key,season,edited.division_id,edited.team_id,slot_id,edited.first_date,edited.last_date,locked])?;
    if affected != 1 {
        return Err(invalid("This practice belongs to another season."));
    }
    changed(next, season, key, before, serde_json::to_value(edited)?)
}
