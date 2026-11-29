use super::*;
use chrono::{Datelike, NaiveDate};

pub(super) fn text<'a>(row: &'a Value, field: &str) -> Result<&'a str> {
    row[field].as_str().ok_or_else(|| {
        invalid("The season or availability is missing a required scheduling value.")
    })
}
fn list<'a>(value: &'a Value, key: &str) -> Result<&'a Vec<Value>> {
    value[key]
        .as_array()
        .ok_or_else(|| invalid("The saved season's availability could not be read."))
}
pub(super) fn find_slot<'a>(data: &'a Value, collection: &str, key: &str) -> Result<&'a Value> {
    list(data, collection)?
        .iter()
        .find(|row| row["id"] == key)
        .ok_or_else(|| invalid("This slot is outside the selected league or season."))
}
fn team_in(teams: &HashMap<String, (String, u8, bool)>, key: &str, division: &str) -> Result<()> {
    if !teams.get(id(key)?).is_some_and(|t| t.0 == division) {
        return Err(invalid(
            "A scheduled team is outside this division or season.",
        ));
    }
    Ok(())
}
fn pair<'a>(a: &'a str, b: &'a str) -> (&'a str, &'a str) {
    if a < b {
        (a, b)
    } else {
        (b, a)
    }
}

pub(super) fn review(db: &Connection, league: &str, season: &str, review: &Review) -> Result<()> {
    let settings = seasons::settings(db, season)?
        .ok_or_else(|| invalid("Save the season dates and time zone before scheduling."))?;
    let facility = facilities::read(db, league, season, 0)?;
    let mut stmt=db.prepare("SELECT t.id,d.id,d.practices_per_week,d.practice_only FROM local_teams t JOIN local_divisions d ON t.division_id=d.id WHERE d.season_id=?")?;
    let teams = stmt
        .query_map([season], |r| {
            Ok((r.get(0)?, (r.get(1)?, r.get(2)?, r.get(3)?)))
        })?
        .collect::<rusqlite::Result<HashMap<String, (String, u8, bool)>>>()?;
    if teams.is_empty() {
        return Err(invalid(
            "Save rosters before generating the season schedule.",
        ));
    }
    let mut identities = HashSet::new();
    for absence in &review.unplaced {
        if !identities.insert(id(&absence.id)?.to_owned()) {
            return Err(invalid("The same schedule record appears more than once."));
        }
        let foreign = db.query_row("SELECT EXISTS(SELECT id FROM local_games WHERE id=?1 AND season_id<>?2 UNION ALL SELECT id FROM local_practices WHERE id=?1 AND season_id<>?2 UNION ALL SELECT j.value FROM local_schedule_exceptions e JOIN json_each(e.unplaced) j WHERE e.season_id<>?2 AND json_extract(j.value,'$.id')=?1)",params![absence.id,season],|r|r.get::<_,bool>(0))?;
        if foreign {
            return Err(invalid("This TIME TBD record belongs to another season."));
        }
        let why = label(&absence.reason, 80)?;
        if !why
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b == b'-' || b.is_ascii_digit())
        {
            return Err(invalid("A TIME TBD entry needs a recognized reason code."));
        }
        if let Some(unit) = &absence.unit_id {
            label(unit, 96)?;
        }
    }
    for finding in &review.findings {
        let code = label(&finding.code, 80)?;
        if !code.bytes().all(|b| b.is_ascii_lowercase() || b == b'-') {
            return Err(invalid("A schedule finding has an invalid reason."));
        }
        if let Some(slot) = &finding.slot_id {
            find_slot(
                &facility,
                if review.kind == Kind::Games {
                    "gameSlots"
                } else {
                    "practiceSlots"
                },
                id(slot)?,
            )?;
        }
        if let Some(team) = &finding.team_id {
            if !teams.contains_key(id(team)?) {
                return Err(invalid("A finding names a team outside the season."));
            }
        }
        if let Some(record) = &finding.record_id {
            id(record)?;
        }
    }
    match review.kind {
        Kind::Games => {
            let games: Vec<Game> = review
                .assignments
                .iter()
                .cloned()
                .map(serde_json::from_value)
                .collect::<serde_json::Result<_>>()?;
            let saved = records::saved_games(db, season)?;
            let prior: HashMap<_, _> = saved.iter().map(|g| (&g.id, g)).collect();
            let mut pairs = HashSet::new();
            let mut include =
                |home: &str, away: &str, division: &str, week: u16, held: bool| -> Result<()> {
                    team_in(&teams, home, division)?;
                    team_in(&teams, away, division)?;
                    if teams[home].2 && !held {
                        return Err(invalid(
                            "An unheld game cannot be scheduled for a practice-only division.",
                        ));
                    }
                    let (a, b) = pair(home, away);
                    if home == away || week == 0 || !pairs.insert((a.to_owned(), b.to_owned())) {
                        return Err(invalid("A matchup is duplicated or has an invalid week."));
                    }
                    Ok(())
                };
            for game in &games {
                id(&game.id)?;
                if !identities.insert(game.id.clone()) {
                    return Err(invalid("A game identifier is repeated."));
                }
                include(
                    &game.home_team_id,
                    &game.away_team_id,
                    &game.division_id,
                    game.week_index,
                    game.published || game.scored,
                )?;
                let foreign: bool = db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM local_games WHERE id=? AND season_id<>?)",
                    params![game.id, season],
                    |r| r.get(0),
                )?;
                if foreign {
                    return Err(invalid("This game belongs to a different season."));
                }
                if let Some(old) = prior.get(&game.id) {
                    if game.home_team_id != old.home_team_id
                        || game.away_team_id != old.away_team_id
                        || game.division_id != old.division_id
                        || game.scored != old.scored
                        || game.published != old.published
                    {
                        return Err(invalid(
                            "The review changes the saved matchup identity or publication state.",
                        ));
                    }
                    if (old.published || old.scored)
                        && serde_json::to_value(*old)? != serde_json::to_value(game)?
                    {
                        return Err(Error(
                            "LOCKED: A Published or scored game must keep its original fixture."
                                .into(),
                        ));
                    }
                } else if game.scored
                    || game.published
                    || saved.iter().any(|g| {
                        pair(&g.home_team_id, &g.away_team_id)
                            == pair(&game.home_team_id, &game.away_team_id)
                    })
                {
                    return Err(invalid(
                        "A new matchup cannot claim an existing game's identity or status.",
                    ));
                }
            }
            for short in &review.unplaced {
                if short.team_id.is_some() {
                    return Err(invalid("An unplaced game needs both participants."));
                }
                include(
                    short.home_team_id.as_deref().unwrap_or(""),
                    short.away_team_id.as_deref().unwrap_or(""),
                    &short.division_id,
                    short.week_index.unwrap_or(0),
                    false,
                )?;
            }
            for g in &saved {
                if (g.published || g.scored) && !games.iter().any(|n| n.id == g.id) {
                    return Err(Error(
                        "LOCKED: The review omitted a Published or scored game.".into(),
                    ));
                }
            }
            // A dropped club/team must not vanish from the universe being checked.
            // Each playing division's ordinary single round robin covers every unordered pair.
            let mut divisions = HashMap::<&str, Vec<&str>>::new();
            for (id, (division, _, practice_only)) in &teams {
                if !practice_only {
                    divisions.entry(division).or_default().push(id)
                }
            }
            for members in divisions.values() {
                for (i, a) in members.iter().enumerate() {
                    for b in members.iter().skip(i + 1) {
                        let (left, right) = pair(a, b);
                        if !pairs.contains(&(left.to_owned(), right.to_owned())) {
                            return Err(invalid("The review omits a matchup. Include it on the schedule or as TIME TBD."));
                        }
                    }
                }
            }
            let mut bye_teams = HashSet::new();
            let mut bye_weeks = HashSet::new();
            for bye in &review.byes {
                team_in(&teams, &bye.team_id, &bye.division_id)?;
                let members = divisions
                    .get(bye.division_id.as_str())
                    .map_or(0, |v| v.len());
                if members < 3
                    || members % 2 == 0
                    || bye.week_index == 0
                    || usize::from(bye.week_index) > members
                    || !bye_teams.insert(bye.team_id.as_str())
                    || !bye_weeks.insert((&bye.division_id, bye.week_index))
                {
                    return Err(invalid(
                        "A round-robin bye is repeated or is outside the division's rounds.",
                    ));
                }
            }
            if divisions
                .values()
                .filter(|m| m.len() >= 3 && m.len() % 2 == 1)
                .flatten()
                .any(|team| !bye_teams.contains(team))
            {
                return Err(invalid("The round-robin review omits a team's bye."));
            }
            game_placements(&facility, &games)
        }
        Kind::Practices => {
            if !review.byes.is_empty() {
                return Err(invalid("Practice schedules do not contain game byes."));
            }
            let practices: Vec<Practice> = review
                .assignments
                .iter()
                .cloned()
                .map(serde_json::from_value)
                .collect::<serde_json::Result<_>>()?;
            let old = records::saved_practices(db, season)?;
            let mut counts = HashMap::<&str, usize>::new();
            for p in &practices {
                if !settings.contains_range(&p.first_date, &p.last_date) {
                    return Err(invalid("The practice falls outside the season dates."));
                }
                team_in(&teams, &p.team_id, &p.division_id)?;
                if !identities.insert(id(&p.id)?.to_owned()) {
                    return Err(invalid("A practice identifier is repeated."));
                }
                if db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM local_practices WHERE id=? AND season_id<>?)",
                    params![p.id, season],
                    |r| r.get::<_, bool>(0),
                )? {
                    return Err(invalid("This practice belongs to a different season."));
                }
                if let Some(prior) = old.iter().find(|o| o.id == p.id) {
                    if prior.team_id != p.team_id || prior.locked != p.locked {
                        return Err(invalid(
                            "A practice cannot change team or lock state during generation.",
                        ));
                    }
                    if serde_json::to_value(prior)? != serde_json::to_value(p)? {
                        return Err(Error(
                            "LOCKED: Generation must preserve every applied practice. Edit the named series to change it.".into(),
                        ));
                    }
                } else {
                    if p.locked {
                        return Err(invalid(
                            "A newly generated practice cannot claim a prior lock.",
                        ));
                    }
                    require_active_practice_field(&facility, &p.slot_id)?;
                }
                *counts.entry(&p.team_id).or_default() += 1;
            }
            for p in &old {
                if !practices.iter().any(|n| n.id == p.id) {
                    return Err(Error("LOCKED: The review omits a saved practice.".into()));
                }
            }
            for short in &review.unplaced {
                if short.home_team_id.is_some()
                    || short.away_team_id.is_some()
                    || short.week_index.is_some()
                {
                    return Err(invalid("Practice TIME TBD rows must name one team."));
                }
                let team = short.team_id.as_deref().unwrap_or("");
                team_in(&teams, team, &short.division_id)?;
                *counts.entry(team).or_default() += 1;
            }
            for (id, (_, needed, _)) in &teams {
                let held = old.iter().filter(|p| p.team_id == *id).count();
                if counts.get(id.as_str()).copied().unwrap_or(0) != usize::from(*needed).max(held) {
                    return Err(invalid("Each team's required practices must be accounted for as placements or TIME TBD."));
                }
            }
            practice_placements(&facility, &practices)
        }
    }
}

fn reserved(slot: &Value, division: &str) -> Result<()> {
    if slot["division_id"].as_str().is_some_and(|v| v != division) {
        return Err(invalid("The slot is reserved for a different division."));
    }
    Ok(())
}
pub(super) fn game_placements(facility: &Value, games: &[Game]) -> Result<()> {
    let mut usage = HashMap::<&str, usize>::new();
    let mut team_weeks = HashSet::new();
    for (i, g) in games.iter().enumerate() {
        if !team_weeks.insert((&g.home_team_id, g.week_index))
            || !team_weeks.insert((&g.away_team_id, g.week_index))
        {
            return Err(invalid(
                "A team plays twice in the same week. Choose a different week.",
            ));
        }
        let slot = find_slot(facility, "gameSlots", &g.slot_id)?;
        // A held game's own stored clock remains authoritative if later availability changes.
        if !(g.published || g.scored) {
            reserved(slot, &g.division_id)?;
            if slot["start"] != g.start
                || slot["end"] != g.end
                || slot["week_index"]
                    .as_u64()
                    .is_some_and(|week| week != u64::from(g.week_index))
            {
                return Err(invalid(
                    "A game's kickoff, end or week does not match its saved slot.",
                ));
            }
            let field = find_slot(facility, "fields", text(slot, "field_id")?)?;
            if field["active"] != true {
                return Err(invalid("Choose an active field for the game."));
            }
            if list(facility, "closures")?
                .iter()
                .any(|c| closed_game(c, field, slot))
            {
                return Err(invalid(
                    "A venue or field blackout covers this game's kickoff.",
                ));
            }
        }
        let used = usage.entry(&g.slot_id).or_default();
        *used += 1;
        if *used > slot["capacity"].as_u64().unwrap_or(0) as usize {
            return Err(invalid("This game's slot is full."));
        }
        for other in &games[..i] {
            if g.start >= other.end || other.start >= g.end {
                continue;
            }
            if [&g.home_team_id, &g.away_team_id]
                .iter()
                .any(|t| *t == &other.home_team_id || *t == &other.away_team_id)
            {
                return Err(invalid("A team would play overlapping games."));
            }
            if g.slot_id != other.slot_id {
                let other_slot = find_slot(facility, "gameSlots", &other.slot_id)?;
                if same_ground(facility, slot, other_slot)? {
                    return Err(invalid("Two game slots overlap on the same field."));
                }
            }
        }
    }
    Ok(())
}
pub(super) fn same_ground(facility: &Value, a: &Value, b: &Value) -> Result<bool> {
    if a["field_id"] != b["field_id"] {
        return Ok(false);
    }
    let full = |v: &Value| -> Result<bool> {
        match v["field_subunit_id"].as_str() {
            None => Ok(true),
            Some(id) => Ok(find_slot(facility, "fieldSubunits", id)?["label"] == "Full"),
        }
    };
    Ok(a["field_subunit_id"] == b["field_subunit_id"] || full(a)? || full(b)?)
}
fn closed_game(c: &Value, field: &Value, slot: &Value) -> bool {
    let scope = (c["scope"] == "field" && c["scopeId"] == field["id"])
        || (c["scope"] == "location" && c["scopeId"] == field["location_id"]);
    let day = slot["slot_date"].as_str().unwrap_or("");
    let start = slot["start_time"]
        .as_str()
        .and_then(|t| facilities::minutes(t).ok());
    let end = slot["end_time"]
        .as_str()
        .and_then(|t| facilities::minutes(t).ok());
    scope
        && day >= c["blackoutFrom"].as_str().unwrap_or("")
        && day <= c["blackoutUntil"].as_str().unwrap_or("")
        && (c["allDay"] == true
            || matches!((start,end,c["startMinutes"].as_u64(),c["endMinutes"].as_u64()),(Some(s),Some(e),Some(cs),Some(ce)) if u64::from(s)<ce && cs<u64::from(e)))
}
fn weekly_span(start: &str, end: &str, weekday: &str) -> Result<Option<(i32, i32)>> {
    let day_number = |date: &str| {
        NaiveDate::parse_from_str(date, "%Y-%m-%d")
            .map_err(|_| invalid("Choose valid practice dates."))
    };
    let first = day_number(start)?;
    let last = day_number(end)?;
    let target = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        .iter()
        .position(|x| *x == weekday)
        .ok_or_else(|| invalid("Unknown practice weekday."))? as i32;
    let low = first.num_days_from_ce()
        + (target - first.weekday().num_days_from_monday() as i32).rem_euclid(7);
    let high = last.num_days_from_ce()
        - (last.weekday().num_days_from_monday() as i32 - target).rem_euclid(7);
    Ok((low <= high).then_some((low, high)))
}
pub(super) fn require_active_practice_field(facility: &Value, slot_id: &str) -> Result<()> {
    let slot = find_slot(facility, "practiceSlots", slot_id)?;
    let field = find_slot(facility, "fields", text(slot, "field_id")?)?;
    if field["active"] != true {
        return Err(invalid(
            "Choose an active field for a new or extended practice placement.",
        ));
    }
    Ok(())
}
pub(super) fn practice_placements(facility: &Value, practices: &[Practice]) -> Result<()> {
    let mut occupancy = HashMap::<&str, Vec<(i32, i32)>>::new();
    let mut spans = Vec::with_capacity(practices.len());
    for (i, p) in practices.iter().enumerate() {
        facilities::date_range(Some(&p.first_date), Some(&p.last_date))?;
        let slot = find_slot(facility, "practiceSlots", &p.slot_id)?;
        reserved(slot, &p.division_id)?;
        if slot["valid_from"]
            .as_str()
            .is_some_and(|a| p.first_date.as_str() < a)
            || slot["valid_until"]
                .as_str()
                .is_some_and(|b| p.last_date.as_str() > b)
        {
            return Err(invalid(
                "This practice falls outside its slot's valid dates.",
            ));
        }
        let day = text(slot, "day_of_week")?;
        let (low, high) = weekly_span(&p.first_date, &p.last_date, day)?
            .ok_or_else(|| invalid("This practice range contains no occurrence of its weekday."))?;
        let marks = occupancy.entry(&p.slot_id).or_default();
        marks.push((low, 1));
        marks.push((high + 7, -1));
        for (j, other) in practices[..i].iter().enumerate() {
            let (other_low, other_high) = spans[j];
            if low > other_high || other_low > high {
                continue;
            }
            let other_slot = find_slot(facility, "practiceSlots", &other.slot_id)?;
            if other_slot["day_of_week"] != slot["day_of_week"] {
                continue;
            }
            if p.team_id == other.team_id {
                return Err(invalid(
                    "A team cannot have two weekly practices on the same day.",
                ));
            }
            if other.slot_id != p.slot_id
                && same_ground(facility, slot, other_slot)?
                && text(slot, "start_time")? < text(other_slot, "end_time")?
                && text(other_slot, "start_time")? < text(slot, "end_time")?
            {
                return Err(invalid("Practice slots overlap on the same field."));
            }
        }
        spans.push((low, high));
    }
    for (slot_id, mut marks) in occupancy {
        marks.sort_unstable();
        let capacity = find_slot(facility, "practiceSlots", slot_id)?["capacity"]
            .as_i64()
            .ok_or_else(|| invalid("This practice slot has no capacity."))?;
        let mut count = 0i64;
        for (_, delta) in marks {
            count += i64::from(delta);
            if count > capacity {
                return Err(invalid(
                    "This practice slot exceeds capacity on a shared date.",
                ));
            }
        }
    }
    Ok(())
}
