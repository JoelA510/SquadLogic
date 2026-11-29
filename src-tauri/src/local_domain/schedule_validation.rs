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
    let mut stmt=db.prepare("SELECT t.id,d.id,d.practices_per_week,d.practice_only FROM local_teams t JOIN local_divisions d ON t.division_id=d.id WHERE d.season_id=? AND t.is_external=0")?;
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
    if let Some(date) = &review.as_of {
        if review.kind != Kind::Practices {
            return Err(invalid(
                "Only practice planning uses a date for coach preferences.",
            ));
        }
        facilities::date_range(Some(date), Some(date))?;
    }
    for absence in &review.unplaced {
        if let Some(origin) = &absence.origin {
            origin.validate(review.kind)?;
            if let Some(run) = &origin.run_id {
                let scope = if review.kind == Kind::Games {
                    "game"
                } else {
                    "practice"
                };
                let exists: bool = db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM local_operation_receipts WHERE id=?1 AND league_id=?2 AND season_id=?3 AND json_extract(receipt,'$.outcome.kind')='schedulerRun' AND json_extract(receipt,'$.outcome.scope')=?4)",
                    params![run, league, season, scope], |row| row.get(0),
                )?;
                if !exists {
                    return Err(invalid(
                        "The original scheduling run is unavailable in this season.",
                    ));
                }
            }
        }
        if !absence.rules.is_empty() || !absence.dimensions.is_empty() {
            if review.kind != Kind::Practices || absence.reason != "coach-preference" {
                return Err(invalid("Only a practice awaiting an accepted coach preference carries rule references."));
            }
            preference_checks::check_details(
                db,
                season,
                absence.team_id.as_deref(),
                &absence.rules,
                &absence.dimensions,
            )?;
        }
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
        if !finding.rules.is_empty() || !finding.dimensions.is_empty() || finding.level.is_some() {
            if review.kind != Kind::Practices
                || !matches!(
                    finding.code.as_str(),
                    "practice-coach-preference-conflict" | "practice-coach-preference-no-reference"
                )
                || !matches!(finding.level.as_deref(), Some("prefer" | "must"))
            {
                return Err(invalid(
                    "Only a named practice preference finding carries this rule information.",
                ));
            }
            preference_checks::check_details(
                db,
                season,
                finding.team_id.as_deref(),
                &finding.rules,
                &finding.dimensions,
            )?;
        }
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
            let mut refs =
                db.prepare("SELECT fixture_id FROM local_schedule_file_keys WHERE season_id=?")?;
            let imported = refs
                .query_map([season], |r| r.get::<_, String>(0))?
                .collect::<rusqlite::Result<HashSet<_>>>()?;
            let raw:Option<String>=db.query_row("SELECT unplaced FROM local_schedule_exceptions WHERE season_id=? AND kind='games'",[season],|r|r.get(0)).optional()?;
            let saved_short: Vec<Shortage> = serde_json::from_str(raw.as_deref().unwrap_or("[]"))?;
            for expected in saved_short.iter().filter(|x| imported.contains(&x.id)) {
                if !review
                    .unplaced
                    .iter()
                    .any(|r| serde_json::to_value(r).ok() == serde_json::to_value(expected).ok())
                {
                    return Err(Error("LOCKED: Preserve the original imported TIME TBD fixture or move it explicitly.".into()));
                }
            }
            let mut pairs = HashSet::new();
            let mut weeks = HashSet::new();
            for g in saved.iter().filter(|g| imported.contains(&g.id)) {
                if !games
                    .iter()
                    .any(|new| serde_json::to_value(new).ok() == serde_json::to_value(g).ok())
                {
                    return Err(Error("LOCKED: Ordinary generation must keep each imported game at its saved time.".into()));
                }
                let (a, b) = pair(&g.home_team_id, &g.away_team_id);
                pairs.insert((a.to_owned(), b.to_owned()));
                weeks.insert((g.home_team_id.clone(), g.week_index));
                weeks.insert((g.away_team_id.clone(), g.week_index));
            }
            for g in saved_short.iter().filter(|g| imported.contains(&g.id)) {
                let (a, b) = pair(
                    g.home_team_id.as_deref().unwrap_or(""),
                    g.away_team_id.as_deref().unwrap_or(""),
                );
                pairs.insert((a.to_owned(), b.to_owned()));
            }
            let mut include = |home: &str,
                               away: &str,
                               division: &str,
                               week: u16,
                               placed: bool,
                               held: bool|
             -> Result<()> {
                team_in(&teams, home, division)?;
                team_in(&teams, away, division)?;
                if teams[home].2 && !held {
                    return Err(invalid(
                        "An unheld game cannot be scheduled for a practice-only division.",
                    ));
                }
                let (a, b) = pair(home, away);
                if home == away
                    || week == 0
                    || !pairs.insert((a.to_owned(), b.to_owned()))
                    || (placed
                        && (!weeks.insert((home.to_owned(), week))
                            || !weeks.insert((away.to_owned(), week))))
                {
                    return Err(invalid(
                        "A matchup is duplicated or a team plays twice in the same week.",
                    ));
                }
                Ok(())
            };
            for game in &games {
                id(&game.id)?;
                if !identities.insert(game.id.clone()) {
                    return Err(invalid("A game identifier is repeated."));
                }
                if !imported.contains(&game.id) {
                    include(
                        &game.home_team_id,
                        &game.away_team_id,
                        &game.division_id,
                        game.week_index,
                        true,
                        game.published || game.scored,
                    )?;
                }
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
                if imported.contains(&short.id) {
                    continue;
                }
                if short.date.is_some() || short.external_ref.is_some() {
                    return Err(invalid(
                        "Only a saved imported shortage carries file dates or references.",
                    ));
                }
                include(
                    short.home_team_id.as_deref().unwrap_or(""),
                    short.away_team_id.as_deref().unwrap_or(""),
                    &short.division_id,
                    short.week_index.unwrap_or(0),
                    false,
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
            let changed: HashSet<_> = games
                .iter()
                .filter(|g| {
                    !saved
                        .iter()
                        .any(|original| original.id == g.id && original.slot_id == g.slot_id)
                })
                .map(|g| g.id.as_str())
                .collect();
            game_people(db, season, &games, &changed)?;
            game_placements(&facility, &games, &changed, false)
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
                if !old.iter().any(|x| x.id == p.id)
                    && !settings.contains_range(&p.first_date, &p.last_date)
                {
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
            let changed: HashSet<_> = practices
                .iter()
                .filter(|p| !old.iter().any(|o| o.id == p.id))
                .map(|p| p.id.as_str())
                .collect();
            let booked = booked_practices(db, season, &facility, &practices)?;
            practice_people(db, season, &facility, &booked, &changed)?;
            preference_checks::check(
                db,
                season,
                &facility,
                &old,
                &practices,
                &changed,
                review.as_of.as_deref(),
            )?;
            practice_placements(&facility, &booked, &changed)
        }
    }
}

fn reserved(slot: &Value, division: &str) -> Result<()> {
    if slot["division_id"].as_str().is_some_and(|v| v != division) {
        return Err(invalid("The slot is reserved for a different division."));
    }
    Ok(())
}

fn staff(db: &Connection, season: &str) -> Result<HashMap<String, HashSet<String>>> {
    let mut query=db.prepare("SELECT a.team_id,a.coach_id FROM local_team_coaches a JOIN local_coaches c ON c.id=a.coach_id WHERE c.season_id=?")?;
    let mut grouped = HashMap::<String, HashSet<String>>::new();
    for pair in query.query_map([season], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    })? {
        let (t, c) = pair?;
        grouped.entry(t).or_default().insert(c);
    }
    Ok(grouped)
}
pub(super) fn game_people(
    db: &Connection,
    season: &str,
    games: &[Game],
    changed: &HashSet<&str>,
) -> Result<()> {
    let coaches = staff(db, season)?;
    let empty = HashSet::new();
    for (i, g) in games.iter().enumerate() {
        let home = coaches.get(&g.home_team_id).unwrap_or(&empty);
        let away = coaches.get(&g.away_team_id).unwrap_or(&empty);
        if changed.contains(g.id.as_str()) && !home.is_disjoint(away) {
            return Err(invalid("The same coach is assigned to both opponents."));
        }
        for other in &games[..i] {
            if !(changed.contains(g.id.as_str()) || changed.contains(other.id.as_str()))
                || g.start >= other.end
                || other.start >= g.end
            {
                continue;
            }
            if [&other.home_team_id, &other.away_team_id]
                .iter()
                .filter_map(|t| coaches.get(*t))
                .any(|other_coaches| {
                    !home.is_disjoint(other_coaches) || !away.is_disjoint(other_coaches)
                })
            {
                return Err(invalid("A coach would have two games at the same time."));
            }
        }
    }
    Ok(())
}
pub(super) fn practice_people(
    db: &Connection,
    season: &str,
    facility: &Value,
    practices: &[Practice],
    changed: &HashSet<&str>,
) -> Result<()> {
    let coaches = staff(db, season)?;
    let empty = HashSet::new();
    let mut rules = db.prepare(
        "SELECT id,practice_minutes,practice_pairs FROM local_divisions WHERE season_id=?",
    )?;
    let mut by_div = HashMap::new();
    for row in rules.query_map([season], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, Option<u16>>(1)?,
            r.get::<_, String>(2)?,
        ))
    })? {
        let (d, m, p) = row?;
        by_div.insert(d, (m, serde_json::from_str::<Vec<String>>(&p)?));
    }
    let weekday = |d: &str| {
        ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
            .iter()
            .position(|x| *x == d)
            .map(|n| n as i32)
            .ok_or_else(|| invalid("Unknown practice weekday."))
    };
    for (i, p) in practices.iter().enumerate() {
        let s = find_slot(facility, "practiceSlots", &p.slot_id)?;
        let day = text(s, "day_of_week")?;
        let Some((from, to)) = weekly_span(&p.first_date, &p.last_date, day)? else {
            continue;
        };
        let start = facilities::minutes(text(s, "start_time")?)?;
        let end = facilities::minutes(text(s, "end_time")?)?;
        let (minutes, pairs) = by_div
            .get(&p.division_id)
            .ok_or_else(|| invalid("This practice belongs to another division."))?;
        if changed.contains(p.id.as_str())
            && minutes.is_some_and(|m| Some(m) != end.checked_sub(start))
        {
            return Err(invalid(
                "This slot does not match the division's practice length.",
            ));
        }
        for other in &practices[..i] {
            if !(changed.contains(p.id.as_str()) || changed.contains(other.id.as_str())) {
                continue;
            }
            let os = find_slot(facility, "practiceSlots", &other.slot_id)?;
            let od = text(os, "day_of_week")?;
            let Some((of, ot)) = weekly_span(&other.first_date, &other.last_date, od)? else {
                continue;
            };
            if from - weekday(day)? > ot - weekday(od)? || of - weekday(od)? > to - weekday(day)? {
                continue;
            }
            if day == od
                && start < facilities::minutes(text(os, "end_time")?)?
                && facilities::minutes(text(os, "start_time")?)? < end
                && !coaches
                    .get(&p.team_id)
                    .unwrap_or(&empty)
                    .is_disjoint(coaches.get(&other.team_id).unwrap_or(&empty))
            {
                return Err(invalid(
                    "A coach would have overlapping practice series on this weekday.",
                ));
            }
            if p.team_id == other.team_id && !pairs.is_empty() {
                let pair = if weekday(day)? <= weekday(od)? {
                    format!("{day}-{od}")
                } else {
                    format!("{od}-{day}")
                };
                if !pairs.contains(&pair)
                    || s["field_id"] != os["field_id"]
                    || s["field_subunit_id"] != os["field_subunit_id"]
                    || s["start_time"] != os["start_time"]
                    || s["end_time"] != os["end_time"]
                {
                    return Err(invalid("The two practices must use an allowed pair of weekdays on the same surface and at the same time."));
                }
            }
        }
    }
    Ok(())
}
pub(super) fn game_placements(
    facility: &Value,
    games: &[Game],
    changed: &HashSet<&str>,
    independent_copy: bool,
) -> Result<()> {
    let mut usage = HashMap::<&str, usize>::new();
    // Recorded imports can contain a doubleheader. Reserve every untouched fixture
    // before validating a new or moved one, regardless of iteration order.
    let mut team_weeks = HashSet::new();
    for game in games.iter().filter(|g| !changed.contains(g.id.as_str())) {
        team_weeks.insert((&game.home_team_id, game.week_index));
        team_weeks.insert((&game.away_team_id, game.week_index));
    }
    for (i, g) in games.iter().enumerate() {
        if changed.contains(g.id.as_str())
            && (!team_weeks.insert((&g.home_team_id, g.week_index))
                || !team_weeks.insert((&g.away_team_id, g.week_index)))
        {
            return Err(invalid(
                "A team plays twice in the same week. Choose a different week.",
            ));
        }
        let slot = find_slot(facility, "gameSlots", &g.slot_id)?;
        // A held game's own stored clock remains authoritative if later availability changes.
        if changed.contains(g.id.as_str()) && !(g.published || g.scored) {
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
            facility_limits::subfield_placement(
                facility,
                slot["field_subunit_id"].as_str(),
                text(slot, "slot_date")?,
            )?;
            facility_limits::check_placement(
                facility,
                text(slot, "field_id")?,
                Some(&g.division_id),
                text(slot, "slot_date")?,
            )?;
            // A full independent copy carries bookings made before a later closure or deactivation.
            // New placements and changes to an existing league still check current ground conditions.
            if !independent_copy {
                let (active, closed) = game_slot_availability(facility, slot)?;
                if !active {
                    return Err(invalid("Choose an active field for the game."));
                }
                if closed {
                    return Err(invalid(
                        "A venue or field blackout covers this game's kickoff.",
                    ));
                }
            }
        }
        let used = usage.entry(&g.slot_id).or_default();
        *used += 1;
        let day = text(slot, "slot_date")?;
        let outside = availability::external_load(facility, &g.slot_id, day, day, None)?;
        if *used + outside > slot["capacity"].as_u64().unwrap_or(0) as usize
            && games
                .iter()
                .any(|other| other.slot_id == g.slot_id && changed.contains(other.id.as_str()))
        {
            return Err(invalid("This game's slot is full."));
        }
        for other in &games[..i] {
            if !(changed.contains(g.id.as_str()) || changed.contains(other.id.as_str()))
                || g.start >= other.end
                || other.start >= g.end
            {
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
pub(in crate::local_domain) fn game_slot_availability(
    facility: &Value,
    slot: &Value,
) -> Result<(bool, bool)> {
    let field = find_slot(facility, "fields", text(slot, "field_id")?)?;
    let closed = list(facility, "closures")?
        .iter()
        .any(|closure| closed_game(closure, field, slot));
    Ok((field["active"] == true, closed))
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
pub(in crate::local_domain) fn weekly_span(
    start: &str,
    end: &str,
    weekday: &str,
) -> Result<Option<(i32, i32)>> {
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
pub(super) fn practice_placements(
    facility: &Value,
    practices: &[Practice],
    changed: &HashSet<&str>,
) -> Result<()> {
    let mut occupancy = HashMap::<&str, std::collections::BTreeMap<i32, (i32, i32)>>::new();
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
        if changed.contains(p.id.as_str()) {
            let last = NaiveDate::from_num_days_from_ce_opt(high)
                .ok_or_else(|| invalid("Invalid final practice date."))?;
            facility_limits::subfield_placement(
                facility,
                slot["field_subunit_id"].as_str(),
                &last.to_string(),
            )?;
            facility_limits::check_placement(
                facility,
                text(slot, "field_id")?,
                Some(&p.division_id),
                &last.to_string(),
            )?;
        }
        let marks = occupancy.entry(&p.slot_id).or_default();
        let tracked = i32::from(changed.contains(p.id.as_str()));
        let entry = marks.entry(low).or_default();
        entry.0 += 1;
        entry.1 += tracked;
        let entry = marks.entry(high + 7).or_default();
        entry.0 -= 1;
        entry.1 -= tracked;
        for (j, other) in practices[..i].iter().enumerate() {
            if !(changed.contains(p.id.as_str()) || changed.contains(other.id.as_str())) {
                continue;
            }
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
    for (slot_id, marks) in occupancy {
        let capacity = find_slot(facility, "practiceSlots", slot_id)?["capacity"]
            .as_i64()
            .ok_or_else(|| invalid("This practice slot has no capacity."))?;
        let slot = find_slot(facility, "practiceSlots", slot_id)?;
        let mut marks = marks;
        for b in facility["otherSeasonBookings"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|b| b["slotId"] == slot_id)
        {
            if let Some((first, end)) = weekly_span(
                text(b, "firstDate")?,
                text(b, "lastDate")?,
                text(slot, "day_of_week")?,
            )? {
                let units = b["units"].as_i64().unwrap_or(1) as i32;
                marks.entry(first).or_default().0 += units;
                marks.entry(end + 7).or_default().0 -= units;
            }
        }
        let mut count = 0i64;
        let mut edited = 0;
        for (delta, delta_edited) in marks.into_values() {
            edited += delta_edited;
            count += i64::from(delta);
            if count > capacity && edited > 0 {
                return Err(invalid(
                    "This practice slot exceeds capacity on a shared date.",
                ));
            }
        }
    }
    Ok(())
}
