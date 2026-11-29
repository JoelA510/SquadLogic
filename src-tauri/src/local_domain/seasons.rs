use super::*;
use chrono::{NaiveDate, NaiveTime, SecondsFormat, TimeZone};
use serde::Serialize;

pub(super) fn for_read(
    db: &Connection,
    profile: &str,
    league_id: &str,
    season: Option<&str>,
) -> Result<Value> {
    let selected = league(db, profile, league_id)?;
    let Some(season) = season else {
        return Ok(selected);
    };
    if selected["seasonId"] == season {
        return Ok(selected);
    }
    db.query_row("SELECT l.id,l.name,s.id,s.name,s.season_year,l.revision,s.time_zone,s.start_date,s.end_date,s.status,s.age_cutoff_mode,s.age_cutoff_month,s.age_cutoff_day,s.status_inferred FROM local_leagues l JOIN local_seasons s ON s.league_id=l.id WHERE l.id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND l.id=? AND s.id=?",
      params![profile,league_id,id(season)?],summary).optional()?.ok_or_else(||Error("NOT_FOUND: This season does not belong to the selected league.".into()))
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Settings {
    pub(super) time_zone: String,
    pub(super) start_date: String,
    pub(super) end_date: String,
}

fn time_zone(value: &str) -> Result<chrono_tz::Tz> {
    value
        .parse()
        .map_err(|_| invalid("Choose a recognized IANA time zone, such as America/Los_Angeles."))
}
impl Settings {
    pub(super) fn contains_range(&self, first: &str, last: &str) -> bool {
        first >= self.start_date.as_str() && last <= self.end_date.as_str()
    }
    fn zone(&self) -> Result<chrono_tz::Tz> {
        time_zone(&self.time_zone)
    }
    fn validate(&self) -> Result<()> {
        self.zone()?;
        facilities::date_range(Some(&self.start_date), Some(&self.end_date))
    }
    pub(super) fn game_instants(
        &self,
        day: &str,
        start: &str,
        end: &str,
    ) -> Result<(String, String)> {
        if day < self.start_date.as_str() || day > self.end_date.as_str() {
            return Err(invalid(
                "The game slot date is outside the saved season dates.",
            ));
        }
        let zone = self.zone()?;
        let date = NaiveDate::parse_from_str(day, "%Y-%m-%d")
            .map_err(|_| invalid("Choose a valid game date."))?;
        let convert = |time: &str| -> Result<String> {
            let clock = NaiveTime::parse_from_str(time, "%H:%M")
                .map_err(|_| invalid("Enter the local time in HH:MM format."))?;
            let instant=zone.from_local_datetime(&date.and_time(clock)).single().ok_or_else(||invalid("This local time is repeated or skipped during a clock change. Choose an unambiguous time."))?;
            Ok(instant.to_utc().to_rfc3339_opts(SecondsFormat::Secs, true))
        };
        Ok((convert(start)?, convert(end)?))
    }
}

enum PortableClock {
    Undated(String),
    Dated(Settings),
}

fn portable_clock(value: &Value) -> std::result::Result<PortableClock, String> {
    if value.as_object().is_some_and(|o| o.len() == 3)
        && value.get("startDate") == Some(&Value::Null)
        && value.get("endDate") == Some(&Value::Null)
    {
        let zone = value["timeZone"]
            .as_str()
            .ok_or("ARCHIVE_INVALID: Choose a season time zone.")?;
        time_zone(zone).map_err(|error| error.0)?;
        return Ok(PortableClock::Undated(zone.to_owned()));
    }
    let settings: Settings = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: The season settings are incomplete.")?;
    settings.validate().map_err(|error| error.0)?;
    Ok(PortableClock::Dated(settings))
}

pub(crate) fn validate_portable_season(value: &Value) -> std::result::Result<(), String> {
    portable_clock(value).map(|_| ())
}
pub(crate) fn apply_portable_season_settings(
    db: &Connection,
    season: &str,
    value: &Value,
) -> std::result::Result<(), String> {
    let change = match portable_clock(value)? {
        PortableClock::Dated(next) => save_settings(db, season, next, 0).map(|_| ()),
        PortableClock::Undated(zone) => save_undated_clock(db, season, &zone),
    };
    change.map_err(|error| error.0)
}

fn save_undated_clock(db: &Connection, season: &str, zone: &str) -> Result<()> {
    let booked: bool = db.query_row(
        "SELECT EXISTS (
            SELECT 1 FROM local_games g JOIN local_game_slots s ON s.id=g.slot_id
             WHERE g.season_id=?1 OR s.season_id=?1
            UNION ALL
            SELECT 1 FROM local_practices p JOIN local_practice_slots s ON s.id=p.slot_id
             WHERE p.season_id=?1 OR s.season_id=?1
        )",
        [season],
        |row| row.get(0),
    )?;
    if booked {
        return Err(Error("CONFLICT: A saved fixture uses this season's dates and time zone. Keep its schedule settings.".into()));
    }
    db.execute(
        "UPDATE local_seasons SET time_zone=?1,start_date=NULL,end_date=NULL WHERE id=?2",
        params![zone, season],
    )?;
    Ok(())
}

pub(super) fn settings(db: &Connection, season: &str) -> Result<Option<Settings>> {
    let data: (Option<String>, Option<String>, Option<String>) = db.query_row(
        "SELECT time_zone,start_date,end_date FROM local_seasons WHERE id=?",
        [season],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    match data {
        (None, None, None) => Ok(None),
        (Some(zone), None, None) => {
            time_zone(&zone)?;
            Ok(None)
        }
        (Some(time_zone), Some(start_date), Some(end_date)) => {
            let s = Settings {
                time_zone,
                start_date,
                end_date,
            };
            s.validate()?;
            Ok(Some(s))
        }
        _ if db.query_row(
            "SELECT status='draft' FROM local_seasons WHERE id=?",
            [season],
            |r| r.get::<_, bool>(0),
        )? =>
        {
            Ok(None)
        }
        _ => Err(invalid(
            "The season has incomplete dates or time zone. Save its settings again.",
        )),
    }
}

pub(super) fn save_settings(
    db: &Connection,
    season: &str,
    next: Settings,
    revision: i64,
) -> Result<(Value, Value)> {
    next.validate()?;
    let previous = settings(db, season)?;
    let before = if previous.is_some() {
        json!(&previous)
    } else {
        let inherited_zone: Option<String> = db.query_row(
            "SELECT CASE WHEN start_date IS NULL AND end_date IS NULL THEN time_zone END FROM local_seasons WHERE id=?",
            [season], |row| row.get(0),
        )?;
        inherited_zone.map_or(
            Value::Null,
            |zone| json!({"timeZone":zone,"startDate":null,"endDate":null}),
        )
    };
    if let Some(old) = &previous {
        if old.time_zone!=next.time_zone && db.query_row("SELECT EXISTS(SELECT 1 FROM local_games WHERE season_id=?1 UNION ALL SELECT 1 FROM local_practices WHERE season_id=?1)",[season],|r|r.get::<_,bool>(0))?{
            return Err(Error("CONFLICT: A saved fixture uses the current season clock. Keep that time zone or create a separate season.".into()))
        }
    }
    if db.query_row("SELECT EXISTS(SELECT 1 FROM local_practices WHERE season_id=? AND (first_date<? OR last_date>?))",params![season,next.start_date,next.end_date],|r|r.get::<_,bool>(0))?{
        return Err(Error("CONFLICT: The new season dates would exclude a saved practice series.".into()))
    }
    if db.query_row("SELECT EXISTS(SELECT 1 FROM local_games g JOIN local_game_slots t ON t.id=g.slot_id WHERE g.season_id=?1 AND (json_extract(t.data,'$.slot_date')<?2 OR json_extract(t.data,'$.slot_date')>?3))",params![season,next.start_date,next.end_date],|r|r.get::<_,bool>(0))?{
        return Err(Error("CONFLICT: The new season dates would exclude a saved game.".into()))
    }
    if previous.as_ref().is_some_and(|s|s.time_zone!=next.time_zone) && db.query_row("SELECT EXISTS(SELECT 1 FROM local_availability_scope a JOIN local_game_slots t ON t.id=a.resource_id JOIN local_games g ON g.slot_id=t.id WHERE t.season_id=?1 UNION ALL SELECT 1 FROM local_availability_scope a JOIN local_practice_slots t ON t.id=a.resource_id JOIN local_practices p ON p.slot_id=t.id WHERE t.season_id=?1)",[season],|r|r.get::<_,bool>(0))?{
        return Err(Error("CONFLICT: A fixture in another season uses availability on this season's clock.".into()))
    }
    let mut stmt = db.prepare("SELECT data FROM local_game_slots WHERE season_id=?")?;
    let slots = stmt.query_map([season], |r| r.get::<_, String>(0))?;
    for slot in slots {
        if let facilities::Record::GameSlot {
            slot_date,
            start_time,
            end_time,
            ..
        } = serde_json::from_str(&slot?)?
        {
            next.game_instants(&slot_date, &start_time, &end_time)?;
        }
    }
    db.execute(
        "UPDATE local_seasons SET time_zone=?,start_date=?,end_date=? WHERE id=?",
        params![next.time_zone, next.start_date, next.end_date, season],
    )?;
    Ok((
        json!({"seasonId":season,"revision":revision,"settings":next}),
        json!({"seasonId":season,"before":before,"after":next}),
    ))
}

pub(super) fn write_scope(
    db: &Connection,
    profile: &str,
    league_id: &str,
    revision: i64,
    season: Option<&str>,
) -> Result<String> {
    let active = scope(db, profile, league_id, revision)?;
    if season.is_some_and(|v| v != active) {
        return Err(Error(
            "STALE: Select this season again before saving changes.".into(),
        ));
    }
    if db.query_row(
        "SELECT status='completed' FROM local_seasons WHERE id=?",
        [&active],
        |r| r.get::<_, bool>(0),
    )? {
        return Err(Error("LOCKED: This completed season is read-only. Select an editable draft or active season to make changes.".into()));
    }
    Ok(active)
}

pub(super) fn list(db: &Connection, profile: &str, league_id: &str) -> Result<Value> {
    let selected = league(db, profile, league_id)?;
    let mut stmt=db.prepare("SELECT id,name,season_year,status,status_inferred FROM local_seasons WHERE league_id=? ORDER BY season_year DESC,name COLLATE NOCASE,id")?;
    let rows=stmt.query_map([league_id],|r|Ok(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?,"seasonYear":r.get::<_,i32>(2)?,"status":r.get::<_,String>(3)?,"statusInferred":r.get::<_,bool>(4)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let live = rows
        .iter()
        .find(|s| s["status"] == "active")
        .map(|s| s["id"].clone());
    Ok(
        json!({"leagueId":league_id,"liveSeasonId":live,"selectedSeasonId":selected["seasonId"],"activeSeasonId":selected["seasonId"],"revision":selected["revision"],"seasons":rows}),
    )
}

pub(super) fn create(
    db: &Connection,
    league_id: &str,
    name: &str,
    year: i32,
    revision: i64,
) -> Result<(Value, Value)> {
    let name = label(name, 160)?;
    if !(1900..=2200).contains(&year) {
        return Err(invalid("Choose a valid season year."));
    }
    if db.query_row("SELECT EXISTS(SELECT 1 FROM local_seasons WHERE league_id=? AND name=? COLLATE NOCASE AND season_year=?)",params![league_id,name,year],|r|r.get::<_,bool>(0))? {return Err(Error("CONFLICT: A season with this name and year already belongs to the league.".into()))}
    let new = Uuid::new_v4().to_string();
    db.execute(
        "INSERT INTO local_seasons(id,league_id,name,season_year) VALUES(?,?,?,?)",
        params![new, league_id, name, year],
    )?;
    Ok((
        json!({"seasonId":new,"revision":revision}),
        json!({"before":null,"after":{"id":new,"name":name,"seasonYear":year}}),
    ))
}
