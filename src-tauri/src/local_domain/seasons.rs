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
    db.query_row("SELECT l.id,l.name,s.id,s.name,s.season_year,l.revision,s.time_zone,s.start_date,s.end_date FROM local_leagues l JOIN local_seasons s ON s.league_id=l.id WHERE l.owner_id=? AND l.id=? AND s.id=?",
      params![profile,league_id,id(season)?],summary).optional()?.ok_or_else(||Error("NOT_FOUND: This season does not belong to the selected league.".into()))
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Settings {
    time_zone: String,
    start_date: String,
    end_date: String,
}

impl Settings {
    pub(super) fn contains_range(&self, first: &str, last: &str) -> bool {
        first >= self.start_date.as_str() && last <= self.end_date.as_str()
    }
    fn zone(&self) -> Result<chrono_tz::Tz> {
        self.time_zone.parse().map_err(|_| {
            invalid("Choose a recognized IANA time zone, such as America/Los_Angeles.")
        })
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

pub(crate) fn validate_portable_season(value: &Value) -> std::result::Result<(), String> {
    let settings: Settings = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: The season settings are incomplete.")?;
    settings.validate().map_err(|error| error.0)
}

pub(super) fn settings(db: &Connection, season: &str) -> Result<Option<Settings>> {
    let data: (Option<String>, Option<String>, Option<String>) = db.query_row(
        "SELECT time_zone,start_date,end_date FROM local_seasons WHERE id=?",
        [season],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    match data {
        (None, None, None) => Ok(None),
        (Some(time_zone), Some(start_date), Some(end_date)) => {
            let s = Settings {
                time_zone,
                start_date,
                end_date,
            };
            s.validate()?;
            Ok(Some(s))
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
    if let Some(old) = &previous {
        if old.time_zone!=next.time_zone && db.query_row("SELECT EXISTS(SELECT 1 FROM local_games WHERE season_id=?1 UNION ALL SELECT 1 FROM local_practices WHERE season_id=?1)",[season],|r|r.get::<_,bool>(0))?{
            return Err(Error("CONFLICT: A saved fixture uses the current season clock. Keep that time zone or create a separate season.".into()))
        }
    }
    validate_fixture_dates(db, season, &next)?;
    db.execute(
        "UPDATE local_seasons SET time_zone=?,start_date=?,end_date=? WHERE id=?",
        params![next.time_zone, next.start_date, next.end_date, season],
    )?;
    Ok((
        json!({"seasonId":season,"revision":revision,"settings":next}),
        json!({"seasonId":season,"before":previous,"after":next}),
    ))
}

pub(super) fn validate_fixture_dates(db: &Connection, season: &str, next: &Settings) -> Result<()> {
    if db.query_row("SELECT EXISTS(SELECT 1 FROM local_practices WHERE season_id=? AND (first_date<? OR last_date>?))",params![season,next.start_date,next.end_date],|r|r.get::<_,bool>(0))?{
        return Err(Error("CONFLICT: The new season dates would exclude a saved practice series.".into()))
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
    Ok(())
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
    Ok(active)
}

pub(super) fn list(db: &Connection, profile: &str, league_id: &str) -> Result<Value> {
    let selected = league(db, profile, league_id)?;
    let mut stmt=db.prepare("SELECT id,name,season_year FROM local_seasons WHERE league_id=? ORDER BY season_year DESC,name COLLATE NOCASE,id")?;
    let rows=stmt.query_map([league_id],|r|Ok(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?,"seasonYear":r.get::<_,i32>(2)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(
        json!({"leagueId":league_id,"activeSeasonId":selected["seasonId"],"revision":selected["revision"],"seasons":rows}),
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
