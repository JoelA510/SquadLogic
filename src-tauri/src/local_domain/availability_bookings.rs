//! Project other seasons' physical bookings onto the selected season's slots.
//! Clock comparisons use the stored game instants and each practice's own season clock.
use super::*;
use chrono::{DateTime, Datelike, Days, NaiveDate, NaiveTime, TimeZone, Utc};
use chrono_tz::Tz;

fn date(s: &str) -> Result<NaiveDate> {
    NaiveDate::parse_from_str(s, "%Y-%m-%d")
        .map_err(|_| invalid("A saved availability or booking date is unreadable."))
}
fn value<'a>(v: &'a Value, k: &str) -> Result<&'a str> {
    v[k].as_str()
        .ok_or_else(|| invalid("Saved field availability is incomplete."))
}
fn tz(s: &str) -> Result<Tz> {
    s.parse()
        .map_err(|_| invalid("A season with a saved booking has an unrecognized time zone."))
}
fn utc(s: &str) -> Result<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(s)
        .map(|t| t.to_utc())
        .map_err(|_| invalid("A saved game's clock is unreadable."))
}
fn clock(day: NaiveDate, s: &str, zone: Tz) -> Result<DateTime<Utc>> {
    let t = NaiveTime::parse_from_str(s, "%H:%M")
        .map_err(|_| invalid("A shared availability time is unreadable."))?;
    zone.from_local_datetime(&day.and_time(t)).single().map(|t|t.to_utc()).ok_or_else(||invalid("A shared booking falls at a repeated or skipped local time. Review the field's hours."))
}
fn weekday(v: &Value) -> Result<u32> {
    ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        .iter()
        .position(|d| Some(*d) == v["day_of_week"].as_str())
        .map(|i| i as u32)
        .ok_or_else(|| invalid("A shared practice weekday is unreadable."))
}
struct Booking {
    slot: Value,
    season: String,
    days: (NaiveDate, NaiveDate),
    instants: Option<(DateTime<Utc>, DateTime<Utc>)>,
    zone: Tz,
}

fn overlap_dates(
    slot: &Value,
    season: &seasons::Settings,
    booking: &Booking,
) -> Result<Vec<(NaiveDate, NaiveDate)>> {
    let target_zone = tz(&season.time_zone)?;
    let as_date = slot["slot_date"].as_str().map(date).transpose()?;
    let day = if as_date.is_none() {
        Some(weekday(slot)?)
    } else {
        None
    };
    let first = as_date
        .unwrap_or(date(
            slot["valid_from"].as_str().unwrap_or(&season.start_date),
        )?)
        .max(date(&season.start_date)?);
    let last = as_date
        .unwrap_or(date(
            slot["valid_until"].as_str().unwrap_or(&season.end_date),
        )?)
        .min(date(&season.end_date)?);
    if first > last {
        return Ok(Vec::new());
    }
    let mut dates = std::collections::BTreeSet::new();
    let mut compare = |start: DateTime<Utc>, end: DateTime<Utc>| -> Result<()> {
        let low = start.with_timezone(&target_zone).date_naive().max(first);
        let high = end.with_timezone(&target_zone).date_naive().min(last);
        for d in low.iter_days().take_while(|d| *d <= high) {
            if day.is_some_and(|w| w != d.weekday().num_days_from_monday()) {
                continue;
            }
            let s = clock(d, value(slot, "start_time")?, target_zone)?;
            let e = clock(d, value(slot, "end_time")?, target_zone)?;
            if start < e && s < end {
                dates.insert(d);
            }
        }
        Ok(())
    };
    if let Some((s, e)) = booking.instants {
        compare(s, e)?;
    } else {
        let lower = first
            .checked_sub_days(Days::new(2))
            .unwrap_or(first)
            .max(booking.days.0);
        let upper = last
            .checked_add_days(Days::new(2))
            .unwrap_or(last)
            .min(booking.days.1);
        if lower <= upper {
            let weekday = weekday(&booking.slot)?;
            let offset = (weekday + 7 - lower.weekday().num_days_from_monday()) % 7;
            let mut current = lower.checked_add_days(Days::new(offset.into()));
            while let Some(d) = current.filter(|d| *d <= upper) {
                compare(
                    clock(d, value(&booking.slot, "start_time")?, booking.zone)?,
                    clock(d, value(&booking.slot, "end_time")?, booking.zone)?,
                )?;
                current = d.checked_add_days(Days::new(7));
            }
        }
    }
    let mut spans = Vec::<(NaiveDate, NaiveDate)>::new();
    for d in dates {
        if let Some(last) = spans.last_mut() {
            if last.1.checked_add_days(Days::new(7)) == Some(d) {
                last.1 = d;
                continue;
            }
        }
        spans.push((d, d));
    }
    Ok(spans)
}
pub(super) fn read(
    db: &Connection,
    league: &str,
    season: &str,
    settings: Option<&seasons::Settings>,
    data: &Value,
) -> Result<Vec<Value>> {
    let Some(settings) = settings else {
        return Ok(vec![]);
    };
    let mut other = Vec::new();
    let mut stmt=db.prepare("SELECT g.season_id,t.data,g.kickoff,g.end_time FROM local_games g JOIN local_game_slots t ON g.slot_id=t.id WHERE t.league_id=? AND g.season_id<>? ORDER BY g.id")?;
    let mut cursor = stmt.query(params![league, season])?;
    while let Some(r) = cursor.next()? {
        let start = utc(&r.get::<_, String>(2)?)?;
        let end = utc(&r.get::<_, String>(3)?)?;
        other.push(Booking {
            slot: serde_json::from_str(&r.get::<_, String>(1)?)?,
            season: r.get(0)?,
            days: (start.date_naive(), end.date_naive()),
            instants: Some((start, end)),
            zone: chrono_tz::UTC,
        });
    }
    let mut stmt=db.prepare("SELECT p.season_id,p.id,p.slot_id,p.first_date,p.last_date,s.time_zone FROM local_practices p JOIN local_seasons s ON s.id=p.season_id WHERE s.league_id=? AND p.season_id<>? ORDER BY p.season_id,p.id")?;
    let mut cursor = stmt.query(params![league, season])?;
    let mut last_season = String::new();
    let mut exceptions = Vec::new();
    let mut slots = std::collections::HashMap::<String, Value>::new();
    while let Some(row) = cursor.next()? {
        let owned: String = row.get(0)?;
        if owned != last_season {
            exceptions = practice_overrides::exceptions(db, &owned)?;
            last_season = owned.clone();
        }
        let (practice, source, from, until, zone): (String, String, String, String, String) = (
            row.get(1)?,
            row.get(2)?,
            row.get(3)?,
            row.get(4)?,
            row.get(5)?,
        );
        for (key, first, last) in
            practice_overrides::spans(&practice, &source, &from, &until, &exceptions)?
        {
            if !slots.contains_key(&key) {
                let encoded: String = db.query_row(
                    "SELECT data FROM local_practice_slots WHERE id=? AND league_id=?",
                    params![key, league],
                    |r| r.get(0),
                )?;
                slots.insert(key.clone(), serde_json::from_str(&encoded)?);
            }
            other.push(Booking {
                slot: slots[&key].clone(),
                season: owned.clone(),
                days: (date(&first)?, date(&last)?),
                instants: None,
                zone: tz(&zone)?,
            });
        }
    }
    let mut projected = Vec::new();
    let full = |u: &Value| {
        u.is_null()
            || data["fieldSubunits"]
                .as_array()
                .into_iter()
                .flatten()
                .any(|x| x["id"] == *u && x["label"] == "Full")
    };
    for collection in ["practiceSlots", "gameSlots"] {
        for slot in data[collection].as_array().into_iter().flatten() {
            for b in other.iter().filter(|b| {
                b.slot["field_id"] == slot["field_id"]
                    && (b.slot["field_subunit_id"] == slot["field_subunit_id"]
                        || full(&slot["field_subunit_id"])
                        || full(&b.slot["field_subunit_id"]))
            }) {
                // Another canonical slot on the same physical ground has no shared capacity contract.
                let units = if b.slot["id"] == slot["id"] {
                    1
                } else {
                    slot["capacity"]
                        .as_u64()
                        .ok_or_else(|| invalid("A shared field slot has no capacity."))?
                };
                for (first, last) in overlap_dates(slot, settings, b)? {
                    projected.push(json!({"slotId":slot["id"],"seasonId":b.season,"firstDate":first.to_string(),"lastDate":last.to_string(),"units":units}));
                }
            }
        }
    }
    Ok(projected)
}
