use super::*;

fn known_ground(data: &Value, field: &str) -> Result<()> {
    if !data["fields"]
        .as_array()
        .unwrap()
        .iter()
        .any(|x| x["id"] == field)
    {
        return Err(invalid("The mapped ground is outside this league."));
    }
    Ok(())
}
fn surface_overlap(data: &Value, a: &Value, b: &Value) -> bool {
    let full = |s: &Value| {
        s.is_null()
            || data["fieldSubunits"]
                .as_array()
                .unwrap()
                .iter()
                .any(|u| u["id"] == *s && u["label"] == "Full")
    };
    a == b || full(a) || full(b)
}
fn store_slot(
    db: &Connection,
    l: &str,
    s: &str,
    rev: i64,
    data: &mut Value,
    list: &str,
    mut rec: Value,
    report: &mut Report,
) -> Result<String> {
    let key = facility(db, l, s, rec.clone(), rev)?;
    rec["id"] = json!(key);
    // A new file-supplied slot may share ground with an existing booking in another season.
    let mut one = json!({"fieldSubunits":data["fieldSubunits"],"practiceSlots":[],"gameSlots":[]});
    one[list] = json!([rec]);
    let bookings = availability_bookings::read(db, l, s, seasons::settings(db, s)?.as_ref(), &one)?;
    data["otherSeasonBookings"]
        .as_array_mut()
        .unwrap()
        .extend(bookings);
    data[list].as_array_mut().unwrap().push(rec);
    report.slots += 1;
    Ok(key)
}
pub(super) fn save_game(
    db: &Connection,
    l: &str,
    s: &str,
    rev: i64,
    g: &GameRow,
    refs: &HashMap<String, String>,
    data: &mut Value,
    report: &mut Report,
    used_games: &mut HashSet<String>,
) -> Result<()> {
    let division = ref_id(&g.division, refs)?;
    let home = ref_id(&g.home, refs)?;
    let away = ref_id(&g.away, refs)?;
    let home_external = team(db, s, division, home)?;
    let away_external = team(db, s, division, away)?;
    if home == away || home_external && away_external {
        return Err(invalid(
            "A game needs two distinct sides and at least one club team.",
        ));
    }
    if g.week == 0 || g.week > 255 {
        return Err(invalid("A game needs a week from 1 to 255."));
    }
    let season = seasons::settings(db, s)?
        .ok_or_else(|| invalid("Save the season clock and dates before importing games."))?;
    facilities::date_range(Some(&g.date), Some(&g.date))?;
    if !season.contains_range(&g.date, &g.date) {
        report
            .warnings
            .push(json!({"row":g.row,"code":"outside-season-dates"}));
    }
    let ext = g
        .external_ref
        .as_deref()
        .map(|v| label(v, 160))
        .transpose()?;
    let external = if let Some(x) = ext {
        db.query_row(
            "SELECT fixture_id FROM local_schedule_file_keys WHERE season_id=? AND external_ref=?",
            params![s, x],
            |r| r.get::<_, String>(0),
        )
        .optional()?
    } else {
        None
    };
    let slot = match (&g.start_time, &g.end_time, &g.field) {
        (None, None, _) => None,
        (Some(start), Some(end), Some(f)) => {
            let field = ref_id(f, refs)?;
            known_ground(data, field)?;
            if facilities::minutes(start)? >= facilities::minutes(end)? {
                return Err(invalid("A game's end must follow kickoff."));
            }
            let (clock, finish) = season.game_instants(&g.date, start, end)?;
            let existing: Vec<_> = data["gameSlots"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|r| {
                    r["field_id"] == field
                        && r["slot_date"] == g.date
                        && r["start_time"] == *start
                        && r["end_time"] == *end
                        && (r["division_id"].is_null() || r["division_id"] == division)
                        && (r["week_index"].is_null() || r["week_index"] == g.week)
                })
                .collect();
            if existing.len() > 1 {
                return Err(invalid("Two saved game slots match this field and clock. Resolve the duplicate availability before importing."));
            }
            let key = if let Some(p) = existing.first() {
                p["id"].as_str().unwrap().into()
            } else {
                store_slot(
                    db,
                    l,
                    s,
                    rev,
                    data,
                    "gameSlots",
                    json!({"kind":"gameSlot","field_id":field,"slot_date":g.date,"start_time":start,"end_time":end,"week_index":g.week,"capacity":1}),
                    report,
                )?
            };
            Some((key, clock, finish))
        }
        _ => {
            return Err(invalid(
                "A timed game needs a ground, kickoff and end. Clear both times for TIME TBD.",
            ))
        }
    };
    let mut matching=db.prepare("SELECT g.id FROM local_games g WHERE g.season_id=? AND g.division_id=? AND g.home_team_id=? AND g.away_team_id=? AND g.week=?")?;
    let placed = matching
        .query_map(params![s, division, home, away, g.week], |r| {
            r.get::<_, String>(0)
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let raw: Option<String> = db
        .query_row(
            "SELECT unplaced FROM local_schedule_exceptions WHERE season_id=? AND kind='games'",
            [s],
            |r| r.get(0),
        )
        .optional()?;
    let short: Vec<Value> = serde_json::from_str(raw.as_deref().unwrap_or("[]"))?;
    let mut candidates = placed.clone();
    for x in &short {
        if x["homeTeamId"] == home
            && x["awayTeamId"] == away
            && x["weekIndex"] == g.week
            && x["divisionId"] == division
        {
            candidates.push(
                x["id"]
                    .as_str()
                    .ok_or_else(|| invalid("A stored TIME TBD identifier is unreadable."))?
                    .into(),
            )
        }
    }
    candidates.retain(|k| !used_games.contains(k));
    let same_slot = if let Some((slot, _, _)) = &slot {
        let mut q=db.prepare("SELECT id FROM local_games WHERE season_id=? AND slot_id=? AND division_id=? AND home_team_id=? AND away_team_id=?")?;
        let matches = q
            .query_map(params![s, slot, division, home, away], |r| {
                r.get::<_, String>(0)
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        matches
    } else {
        short
            .iter()
            .filter(|r| {
                r["divisionId"] == division
                    && r["homeTeamId"] == home
                    && r["awayTeamId"] == away
                    && r["date"] == g.date
            })
            .filter_map(|r| r["id"].as_str().map(str::to_owned))
            .collect()
    };
    let exact: Vec<_> = candidates
        .iter()
        .filter(|k| same_slot.contains(k))
        .collect();
    let key = if let Some(key) = external {
        key
    } else {
        let matched = if exact.len() == 1 {
            exact.first().copied()
        } else if candidates.len() <= 1 {
            candidates.first()
        } else {
            return Err(invalid("Several saved games match these sides and week. Supply the original external Game ID or map the original time."));
        };
        if let Some(candidate) = matched {
            let from_file:Option<String>=db.query_row("SELECT external_ref FROM local_schedule_file_keys WHERE season_id=? AND fixture_id=?",params![s,candidate],|r|r.get(0)).optional()?.flatten();
            if ext.is_some() && from_file.as_deref().is_some_and(|x| Some(x) != ext) {
                Uuid::new_v4().to_string()
            } else {
                candidate.clone()
            }
        } else {
            Uuid::new_v4().to_string()
        }
    };
    if !used_games.insert(key.clone()) {
        return Err(invalid(
            "Two rows target the same saved game. Resolve the duplicate external Game ID.",
        ));
    }
    let old=db.query_row("SELECT g.division_id,g.home_team_id,g.away_team_id,g.slot_id,g.week,g.kickoff,g.end_time,g.published,EXISTS(SELECT 1 FROM local_scores s WHERE s.game_id=g.id) FROM local_games g WHERE g.id=? AND g.season_id=?",params![key,s],|r|Ok(json!({"divisionId":r.get::<_,String>(0)?,"homeTeamId":r.get::<_,String>(1)?,"awayTeamId":r.get::<_,String>(2)?,"slotId":r.get::<_,String>(3)?,"weekIndex":r.get::<_,u16>(4)?,"start":r.get::<_,String>(5)?,"end":r.get::<_,String>(6)?,"published":r.get::<_,bool>(7)?,"scored":r.get::<_,bool>(8)?}))).optional()?;
    let previous_tbd = short.iter().find(|x| x["id"] == key);
    let previous = old.as_ref().or(previous_tbd);
    let after = if let Some((slot, clock, end)) = &slot {
        json!({"divisionId":division,"homeTeamId":home,"awayTeamId":away,"slotId":slot,"weekIndex":g.week,"start":clock,"end":end,"published":old.as_ref().is_some_and(|x|x["published"]==true),"scored":old.as_ref().is_some_and(|x|x["scored"]==true)})
    } else {
        json!({"id":key,"divisionId":division,"homeTeamId":home,"awayTeamId":away,"weekIndex":g.week,"reason":"imported-without-time","date":g.date,"externalRef":ext})
    };
    if previous == Some(&after) {
        report.unchanged += 1;
    } else {
        if old
            .as_ref()
            .is_some_and(|x| x["published"] == true || x["scored"] == true)
        {
            return Err(Error(format!("LOCKED: File row {} would change a Published or scored game. Keep the saved game or exclude the row.",g.row)));
        }
        if previous.is_some() {
            let editor = history::previous_editor(db, l, s, &key)?;
            report.updated += 1;
            report.changes.push(json!({"row":g.row,"kind":"game","id":key,"before":previous,"after":after,"previousActor":editor.as_ref().map(|x|&x.0),"previousAt":editor.as_ref().map(|x|&x.1)}));
        } else {
            report.created += 1;
        }
        if let Some((slot, clock, end)) = &slot {
            let field = ref_id(
                g.field
                    .as_deref()
                    .ok_or_else(|| invalid("Choose a field for this timed game."))?,
                refs,
            )?;
            facility_limits::check_placement(data, field, Some(division), &g.date)?;
            let placed = data["gameSlots"]
                .as_array()
                .into_iter()
                .flatten()
                .find(|candidate| candidate["id"] == *slot)
                .ok_or_else(|| invalid("The mapped slot is no longer available."))?;
            facility_limits::subfield_placement(
                data,
                placed["field_subunit_id"].as_str(),
                &g.date,
            )?;
            let (active, closed) = scheduling::game_slot_availability(data, placed)?;
            if !active {
                report
                    .warnings
                    .push(json!({"row":g.row,"code":"inactive-field"}));
            }
            if closed {
                report
                    .warnings
                    .push(json!({"row":g.row,"code":"game-during-field-closure"}));
            }
            let outside = availability::external_load(data, slot, &g.date, &g.date, None)?;
            let capacity = data["gameSlots"]
                .as_array()
                .unwrap()
                .iter()
                .find(|v| v["id"] == *slot)
                .and_then(|r| r["capacity"].as_u64())
                .ok_or_else(|| invalid("The mapped game slot has no capacity."))?;
            let local: u32 = db.query_row(
                "SELECT count(*) FROM local_games WHERE season_id=? AND slot_id=? AND id<>?",
                params![s, slot, key],
                |r| r.get(0),
            )?;
            if outside > 0 && outside + local as usize >= capacity as usize {
                return Err(Error(format!("CONFLICT: File row {} uses game availability already booked by another season. Change its time or field, or exclude the row.",g.row)));
            }
            let mut concurrent = db.prepare(
                "SELECT slot_id, home_team_id IN (?5,?6) OR away_team_id IN (?5,?6)
                 FROM local_games WHERE season_id=?1 AND id<>?2 AND kickoff<?3 AND ?4<end_time",
            )?;
            let bookings = concurrent.query_map(params![s, key, end, clock, home, away], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, bool>(1)?))
            })?;
            for booking in bookings {
                let (other_slot, same_team) = booking?;
                if same_team || scheduling::game_slots_share_ground(data, placed, &other_slot)? {
                    report
                        .warnings
                        .push(json!({"row":g.row,"code":"game-overlap"}));
                    break;
                }
            }
            db.execute("INSERT INTO local_games(id,season_id,division_id,home_team_id,away_team_id,slot_id,week,kickoff,end_time,published) VALUES(?,?,?,?,?,?,?,?,?,0) ON CONFLICT(id) DO UPDATE SET division_id=excluded.division_id,home_team_id=excluded.home_team_id,away_team_id=excluded.away_team_id,slot_id=excluded.slot_id,week=excluded.week,kickoff=excluded.kickoff,end_time=excluded.end_time WHERE local_games.season_id=excluded.season_id",params![key,s,division,home,away,slot,g.week,clock,end])?;
            if previous_tbd.is_some() {
                history::set_tbd(db, s, &key, None)?;
            }
        } else {
            if old.is_some() {
                db.execute(
                    "DELETE FROM local_games WHERE season_id=? AND id=?",
                    params![s, key],
                )?;
            }
            history::set_tbd(db, s, &key, Some(&after))?;
        }
    }
    if slot.is_none() {
        report.unplaced += 1;
    }
    db.execute("INSERT INTO local_schedule_file_keys(season_id,fixture_id,external_ref) VALUES(?,?,?) ON CONFLICT(season_id,fixture_id) DO UPDATE SET external_ref=COALESCE(excluded.external_ref,local_schedule_file_keys.external_ref)",params![s,key,ext])?;
    Ok(())
}
pub(super) fn save_practice(
    db: &Connection,
    l: &str,
    s: &str,
    rev: i64,
    p: &PracticeRow,
    refs: &HashMap<String, String>,
    data: &mut Value,
    report: &mut Report,
) -> Result<()> {
    let field = ref_id(&p.field, refs)?;
    known_ground(data, field)?;
    let sub = p.subunit.as_deref().map(|v| ref_id(v, refs)).transpose()?;
    if let Some(k) = sub {
        if !data["fieldSubunits"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v["id"] == k && v["field_id"] == field)
        {
            return Err(invalid("The subfield belongs to another ground."));
        }
    }
    let div = p.division.as_deref().map(|v| ref_id(v, refs)).transpose()?;
    if let Some(d) = div {
        ensure_division(db, s, d)?;
    }
    let team_id = p.team.as_deref().map(|v| ref_id(v, refs)).transpose()?;
    if let Some(t) = team_id {
        if team(
            db,
            s,
            div.ok_or_else(|| invalid("A practice team needs its division."))?,
            t,
        )? {
            return Err(invalid("Outside clubs cannot be assigned a club practice."));
        }
    }
    facilities::date_range(Some(&p.first_date), Some(&p.last_date))?;
    if facilities::minutes(&p.start_time)? >= facilities::minutes(&p.end_time)?
        || p.capacity == 0
        || !matches!(
            p.day.as_str(),
            "mon" | "tue" | "wed" | "thu" | "fri" | "sat" | "sun"
        )
    {
        return Err(invalid("Choose a valid weekday, time window and capacity."));
    }
    let settings = seasons::settings(db, s)?
        .ok_or_else(|| invalid("Save the season dates before importing practices."))?;
    if !settings.contains_range(&p.first_date, &p.last_date) {
        report
            .warnings
            .push(json!({"row":p.row,"code":"outside-season-dates"}));
    }
    if scheduling::practice_has_occurrence(&p.first_date, &p.last_date, &p.day)? == false {
        report.refused += 1;
        report
            .warnings
            .push(json!({"row":p.row,"code":"no-practice-weekday-in-date-range"}));
        return Ok(());
    }
    let ground = json!(sub);
    let existing: Vec<_> = data["practiceSlots"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| {
            r["field_id"] == field
                && r["day_of_week"] == p.day
                && surface_overlap(data, &r["field_subunit_id"], &ground)
                && r["valid_until"]
                    .as_str()
                    .is_none_or(|d| d >= p.first_date.as_str())
                && r["valid_from"]
                    .as_str()
                    .is_none_or(|d| d <= p.last_date.as_str())
                && r["start_time"]
                    .as_str()
                    .is_some_and(|t| t < p.end_time.as_str())
                && r["end_time"]
                    .as_str()
                    .is_some_and(|t| t > p.start_time.as_str())
        })
        .collect();
    let slot = match existing.as_slice() {
        [] => store_slot(
            db,
            l,
            s,
            rev,
            data,
            "practiceSlots",
            json!({"kind":"practiceSlot","field_id":field,"field_subunit_id":sub,"day_of_week":p.day,"start_time":p.start_time,"end_time":p.end_time,"capacity":p.capacity,"valid_from":p.first_date,"valid_until":p.last_date}),
            report,
        )?,
        [r] if r["field_subunit_id"] == ground
            && r["start_time"] == p.start_time
            && r["end_time"] == p.end_time
            && r["valid_from"].as_str().is_none_or(|d| d == p.first_date)
            && r["valid_until"].as_str().is_none_or(|d| d == p.last_date) =>
        {
            if r["capacity"].as_u64() != Some(u64::from(p.capacity)) {
                report
                    .warnings
                    .push(json!({"row":p.row,"code":"saved-slot-capacity-retained"}));
            }
            r["id"].as_str().unwrap().into()
        }
        _ => {
            report.refused += 1;
            report
                .warnings
                .push(json!({"row":p.row,"code":"slot-overlaps-another"}));
            return Ok(());
        }
    };
    let Some(t) = team_id else {
        report.open += 1;
        return Ok(());
    };
    if db.query_row("SELECT EXISTS(SELECT 1 FROM local_practices WHERE season_id=? AND team_id=? AND slot_id=? AND first_date=? AND last_date=?)",params![s,t,slot,p.first_date,p.last_date],|r|r.get::<_,bool>(0))?{report.unchanged+=1;return Ok(());}
    let last = facility_limits::last_occurrence(&p.first_date, &p.last_date, &p.day)?
        .ok_or_else(|| invalid("The file row contains no practice weekday."))?;
    facility_limits::check_placement(data, field, div, &last)?;
    facility_limits::subfield_placement(data, sub, &last)?;
    if scheduling::imported_practice_breaks_preference(db, s, data, t, &slot, &p.first_date)? {
        report
            .warnings
            .push(json!({"row":p.row,"code":"accepted-coach-preference-conflict"}));
    }
    let mut q=db.prepare("SELECT id,team_id,slot_id,first_date,last_date FROM local_practices WHERE season_id=? AND first_date<=? AND last_date>=?")?;
    let exceptions = practice_overrides::exceptions(db, s)?;
    let mut local_intervals = Vec::new();
    let mut same_day = false;
    for item in q.query_map(params![s, p.last_date, p.first_date], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
            r.get::<_, String>(4)?,
        ))
    })? {
        let (practice, other, source, first, last) = item?;
        for (key, from, until) in
            practice_overrides::spans(&practice, &source, &first, &last, &exceptions)?
        {
            let lower = from.as_str().max(&p.first_date);
            let upper = until.as_str().min(&p.last_date);
            if lower > upper || !scheduling::practice_has_occurrence(lower, upper, &p.day)? {
                continue;
            }
            if key == slot {
                local_intervals.push((from, until));
            }
            if other == t
                && data["practiceSlots"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|v| v["id"] == key && v["day_of_week"] == p.day)
            {
                same_day = true;
            }
        }
    }
    if same_day {
        report
            .warnings
            .push(json!({"row":p.row,"code":"team-practices-same-day"}));
    }
    let cap = data["practiceSlots"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["id"] == slot)
        .and_then(|v| v["capacity"].as_u64())
        .unwrap_or(u64::from(p.capacity));
    let (occupancy, combined) = availability::booking_load(
        data,
        &slot,
        &p.first_date,
        &p.last_date,
        Some(&p.day),
        &local_intervals,
    )?;
    if combined >= cap as usize {
        return Err(Error(format!("CONFLICT: File row {} uses practice availability already booked by another season. Change its time or field, or exclude the row.",p.row)));
    }
    if occupancy as u64 >= cap {
        report
            .warnings
            .push(json!({"row":p.row,"code":"practice-over-capacity"}));
    }
    db.execute("INSERT INTO local_practices(id,season_id,division_id,team_id,slot_id,first_date,last_date,locked) VALUES(?,?,?,?,?,?,?,0)",params![Uuid::new_v4().to_string(),s,div,t,slot,p.first_date,p.last_date])?;
    report.created += 1;
    Ok(())
}
