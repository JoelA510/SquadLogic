//! Confirm saved hard coach rules at the write boundary. Candidate scoring and optimization
//! stay in the regular practice engine. A restrictive rule never dislodges a held practice.
use super::*;
use validation::find_slot;

fn attributes(facilities: &Value, slot_id: &str) -> Result<Value> {
    let slot = find_slot(facilities, "practiceSlots", slot_id)?;
    let field = find_slot(
        facilities,
        "fields",
        slot["field_id"].as_str().unwrap_or(""),
    )?;
    let day = slot["day_of_week"]
        .as_str()
        .ok_or_else(|| invalid("A practice slot has no weekday."))?;
    let start = facilities::minutes(slot["start_time"].as_str().unwrap_or(""))?;
    let venue = id(field["location_id"].as_str().unwrap_or(""))?;
    Ok(json!({"weekdays":day.to_ascii_uppercase(),"startMinutes":start,"venueIds":venue}))
}

pub(super) fn check_reference_shape(
    team: Option<&str>,
    rules: &[String],
    dims: &[String],
) -> Result<()> {
    if rules.is_empty() && dims.is_empty() {
        return Ok(());
    }
    id(team.unwrap_or(""))?;
    if rules.is_empty()
        || dims.is_empty()
        || dims.len() > 3
        || dims
            .iter()
            .any(|d| !matches!(d.as_str(), "weekday" | "start_time" | "venue"))
        || rules.iter().collect::<HashSet<_>>().len() != rules.len()
        || dims.iter().collect::<HashSet<_>>().len() != dims.len()
    {
        return Err(invalid(
            "A coach preference finding needs distinct rules and their affected conditions.",
        ));
    }
    for key in rules {
        id(key)?;
    }
    Ok(())
}
pub(super) fn check_details(
    db: &Connection,
    season: &str,
    team: Option<&str>,
    rules: &[String],
    dims: &[String],
) -> Result<()> {
    check_reference_shape(team, rules, dims)?;
    for key in rules {
        if !db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_preferences WHERE id=? AND season_id=? AND team_id=?)",params![id(key)?,season,team],|r|r.get::<_,bool>(0))?{
            return Err(invalid("A coach preference finding names a rule outside this team or season."));
        }
    }
    Ok(())
}

pub(super) fn first_conflict(
    db: &Connection,
    season: &str,
    facilities: &Value,
    saved: &[Practice],
    placements: &[(&str, &str)],
    as_of: Option<&str>,
) -> Result<Option<&'static str>> {
    if placements.is_empty() {
        return Ok(None);
    }
    let rows = super::super::preferences::read(db, season)?;
    let rules: Vec<_> = rows
        .iter()
        .filter(|r| r["status"] == "in_force" && r["level"] == "must")
        .collect();
    if rules.is_empty() {
        return Ok(None);
    }
    let mut staff=db.prepare("SELECT a.team_id,a.coach_id FROM local_team_coaches a JOIN local_coaches c ON c.id=a.coach_id WHERE c.season_id=? AND c.status<>'inactive'")?;
    let assignments: HashSet<(String, String)> = staff
        .query_map([season], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    for &(team, slot) in placements {
        for rule in rules.iter().filter(|r| {
            r["teamId"] == team
                && assignments
                    .contains(&(team.to_owned(), r["coachId"].as_str().unwrap().to_owned()))
        }) {
            let date=as_of.ok_or_else(||invalid("Reopen the practice review to choose a date for the team's accepted must rules."))?;
            facilities::date_range(Some(date), Some(date))?;
            if rule["effectiveFrom"]
                .as_str()
                .is_some_and(|from| date < from)
                || rule["effectiveTo"].as_str().is_some_and(|end| date > end)
            {
                continue;
            }
            let current = attributes(facilities, slot)?;
            for (axis, keep) in [
                ("weekdays", "keepWeekday"),
                ("startMinutes", "keepStart"),
                ("venueIds", "keepVenue"),
            ] {
                let met = if let Some(values) = rule[axis].as_array() {
                    values.contains(&current[axis])
                } else if rule[keep] == true {
                    let mut refs = Vec::new();
                    for held in saved
                        .iter()
                        .filter(|s| s.team_id == team && s.last_date.as_str() >= date)
                    {
                        refs.push(attributes(facilities, &held.slot_id)?[axis].clone());
                    }
                    refs.is_empty() || refs.contains(&current[axis])
                } else {
                    true
                };
                if !met {
                    return Ok(Some(match axis {
                        "weekdays" => "weekday",
                        "startMinutes" => "start time",
                        _ => "venue",
                    }));
                }
            }
        }
    }
    Ok(None)
}

pub(super) fn check(
    db: &Connection,
    season: &str,
    facilities: &Value,
    saved: &[Practice],
    proposed: &[Practice],
    changed: &HashSet<&str>,
    as_of: Option<&str>,
) -> Result<()> {
    let placements: Vec<_> = proposed
        .iter()
        .filter(|p| changed.contains(p.id.as_str()))
        .map(|p| (p.team_id.as_str(), p.slot_id.as_str()))
        .collect();
    if let Some(axis) = first_conflict(db, season, facilities, saved, &placements, as_of)? {
        return Err(Error(format!("CONFLICT: This practice placement does not meet the team's accepted coach preference for {axis}. Review the rule or choose a different slot.")));
    }
    Ok(())
}
