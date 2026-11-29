//! Operations on the current unlocked profile's league database.
mod blackout_note;
mod diagnostics;
mod division_rules;
mod facilities;
mod registrations;
mod roster;
mod scheduling;
mod seasons;
pub(crate) use division_rules::validate_portable_band;
pub(crate) use division_rules::validate_portable_limits;
pub(crate) use facilities::{restore_portable_facility, validate_portable_facility};
pub(crate) use registrations::validate_portable_player;
pub(crate) use scheduling::{
    validate_portable_fixture, validate_portable_schedule_review, validate_restored_schedule,
};
pub(crate) use seasons::validate_portable_season;
#[cfg(test)]
mod tests;

use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

type Result<T> = std::result::Result<T, Error>;

struct Error(String);

impl From<rusqlite::Error> for Error {
    fn from(error: rusqlite::Error) -> Self {
        Self(format!(
            "DATABASE: The local database could not finish the operation ({error})."
        ))
    }
}

impl From<serde_json::Error> for Error {
    fn from(_: serde_json::Error) -> Self {
        Self("INVALID: The local league data has invalid fields or values.".into())
    }
}

fn invalid(message: &str) -> Error {
    Error(format!("INVALID: {message}"))
}

fn label(value: &str, maximum: usize) -> Result<&str> {
    let value = value.trim();
    if value.is_empty() || value.chars().count() > maximum || value.chars().any(char::is_control) {
        return Err(invalid(
            "A name or identifier is blank, too long, or contains a control character.",
        ));
    }
    Ok(value)
}

fn id(value: &str) -> Result<&str> {
    if Uuid::parse_str(value).is_err() {
        return Err(invalid("A record identifier is invalid."));
    }
    Ok(value)
}

pub(crate) fn migrate(connection: &mut Connection) -> std::result::Result<(), String> {
    let run = || -> Result<()> {
        connection.pragma_update(None, "foreign_keys", true)?;
        let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS local_domain_migrations(version INTEGER PRIMARY KEY);",
        )?;
        let version: i64 = tx.query_row(
            "SELECT COALESCE(MAX(version),0) FROM local_domain_migrations",
            [],
            |row| row.get(0),
        )?;
        if version > 5 {
            return Err(Error(
                "VERSION: This league database needs a newer desktop application.".into(),
            ));
        }
        if version == 0 {
            tx.execute_batch(include_str!("schema.sql"))?;
            tx.execute(
                "INSERT INTO local_domain_migrations(version) VALUES (1)",
                [],
            )?;
        }
        if version < 2 {
            tx.execute_batch("ALTER TABLE local_roster_runs ADD COLUMN diagnostics TEXT; INSERT INTO local_domain_migrations(version) VALUES (2);")?;
        }
        if version < 3 {
            tx.execute_batch("ALTER TABLE local_divisions ADD COLUMN roster_limits TEXT; INSERT INTO local_domain_migrations(version) VALUES (3);")?;
        }
        if version < 4 {
            tx.execute_batch(include_str!("facilities.sql"))?;
            tx.execute(
                "INSERT INTO local_domain_migrations(version) VALUES (4)",
                [],
            )?;
        }
        if version < 5 {
            tx.execute_batch(include_str!("scheduling.sql"))?;
            tx.execute(
                "INSERT INTO local_domain_migrations(version) VALUES (5)",
                [],
            )?;
        }
        tx.commit()?;
        Ok(())
    };
    let mut run = run;
    run().map_err(|err| err.0)
}

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum Action {
    ListLeagues,
    CreateLeague {
        operation_id: String,
        name: String,
        season_name: String,
        season_year: i32,
    },
    ReadLeague {
        league_id: String,
        season_id: Option<String>,
    },
    ListSeasons {
        league_id: String,
    },
    ReadSchedule {
        league_id: String,
        season_id: String,
    },
    ChangeTeam {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        team_id: String,
        edit: roster::Edit,
    },
    ChangeSchedule {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        edit: scheduling::Edit,
    },
    SaveSeasonSettings {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        settings: seasons::Settings,
    },
    SaveDivisionAgeBand {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        division_id: String,
        band: division_rules::AgeBand,
    },
    CreateSeason {
        league_id: String,
        expected_revision: i64,
        operation_id: String,
        season_name: String,
        season_year: i32,
    },
    SetActiveSeason {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
    },
    ReadFacilities {
        league_id: String,
        season_id: String,
    },
    SaveFacility {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        record: facilities::Record,
    },
    RemoveBlackout {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        blackout_id: String,
    },
    SaveDivisionRosterLimits {
        league_id: String,
        season_id: Option<String>,
        expected_revision: i64,
        operation_id: String,
        division_id: String,
        roster_limits: division_rules::RosterLimits,
    },
    PreviewRegistrations {
        league_id: String,
        season_id: Option<String>,
        expected_revision: i64,
        rows: Vec<registrations::Player>,
    },
    ApplyRegistrations {
        operation_id: String,
        league_id: String,
        season_id: Option<String>,
        expected_revision: i64,
        rows: Vec<registrations::Player>,
        preview_token: String,
    },
    SaveRoster {
        operation_id: String,
        league_id: String,
        season_id: Option<String>,
        expected_revision: i64,
        division_id: String,
        teams: Vec<roster::Team>,
        #[serde(default)]
        diagnostics: diagnostics::Diagnostics,
    },
}

const SUMMARY: &str =
    "SELECT l.id,l.name,s.id,s.name,s.season_year,l.revision,s.time_zone,s.start_date,s.end_date
    FROM local_leagues l JOIN local_seasons s ON s.id=l.season_id AND s.league_id=l.id";

fn summary(row: &rusqlite::Row) -> rusqlite::Result<Value> {
    Ok(json!({
        "id": row.get::<_,String>(0)?, "name": row.get::<_,String>(1)?,
        "seasonId": row.get::<_,String>(2)?, "seasonName": row.get::<_,String>(3)?,
        "seasonYear": row.get::<_,i32>(4)?, "revision": row.get::<_,i64>(5)?,
        "ageCutoffMode": "school_year_aug_jul", "timeZone":row.get::<_,Option<String>>(6)?,
        "startDate":row.get::<_,Option<String>>(7)?,"endDate":row.get::<_,Option<String>>(8)?
    }))
}

fn league(db: &Connection, profile: &str, league_id: &str) -> Result<Value> {
    db.query_row(
        &format!("{SUMMARY} WHERE l.owner_id=? AND l.id=?"),
        params![profile, id(league_id)?],
        summary,
    )
    .optional()?
    .ok_or_else(|| Error("NOT_FOUND: This local profile cannot open the selected league.".into()))
}

fn scope(db: &Connection, profile: &str, league_id: &str, expected: i64) -> Result<String> {
    let current = league(db, profile, league_id)?;
    if current["revision"].as_i64() != Some(expected) {
        return Err(Error(
            "STALE: The league has changed. Reopen its current records and review again.".into(),
        ));
    }
    Ok(current["seasonId"].as_str().unwrap().to_owned())
}

fn snapshot(
    db: &Connection,
    profile: &str,
    league_id: &str,
    select: Option<&str>,
) -> Result<Value> {
    let league = seasons::for_read(db, profile, league_id, select)?;
    let season = league["seasonId"].as_str().unwrap();
    let divisions = division_rules::read(db, season)?;
    let players = registrations::read(db, season)?;
    let teams = roster::read(db, season)?;
    let mut stmt = db.prepare("SELECT id,division_id,revision,snapshot,diagnostics FROM local_roster_runs WHERE season_id=? ORDER BY revision DESC")?;
    let mut runs = Vec::new();
    let mut query = stmt.query([season])?;
    while let Some(row) = query.next()? {
        let teams: Value = serde_json::from_str(&row.get::<_, String>(3)?)?;
        let details: Option<Value> = row
            .get::<_, Option<String>>(4)?
            .map(|v| serde_json::from_str(&v))
            .transpose()?;
        runs.push(json!({"id":row.get::<_,String>(0)?,"divisionId":row.get::<_,String>(1)?,"revision":row.get::<_,i64>(2)?,"teams":teams,"diagnostics":details}));
    }
    Ok(json!({ "league":league,"divisions":divisions,"players":players,"teams":teams,"runs":runs }))
}

pub(crate) fn dispatch(
    db: &mut Connection,
    profile: &str,
    request: Value,
) -> std::result::Result<Value, String> {
    perform(db, profile, request).map_err(|err| err.0)
}

fn perform(db: &mut Connection, profile: &str, request: Value) -> Result<Value> {
    let action: Action = serde_json::from_value(request.clone())?;
    let operation_id = match &action {
        Action::ListLeagues => {
            let mut stmt = db.prepare(&format!(
                "{SUMMARY} WHERE l.owner_id=? ORDER BY l.name COLLATE NOCASE,l.id"
            ))?;
            let rows = stmt
                .query_map([profile], summary)?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            return Ok(Value::Array(rows));
        }
        Action::ReadLeague {
            league_id,
            season_id,
        } => {
            let tx = db.transaction()?;
            let result = snapshot(&tx, profile, league_id, season_id.as_deref())?;
            tx.commit()?;
            return Ok(result);
        }
        Action::ListSeasons { league_id } => return seasons::list(db, profile, league_id),
        Action::ReadSchedule {
            league_id,
            season_id,
        } => {
            let tx = db.transaction()?;
            let context = seasons::for_read(&tx, profile, league_id, Some(season_id))?;
            let result = scheduling::read(
                &tx,
                league_id,
                season_id,
                context["revision"].as_i64().unwrap(),
            )?;
            tx.commit()?;
            return Ok(result);
        }
        Action::ReadFacilities {
            league_id,
            season_id,
        } => {
            let tx = db.transaction()?;
            let context = seasons::for_read(&tx, profile, league_id, Some(season_id))?;
            let result = facilities::read(
                &tx,
                league_id,
                season_id,
                context["revision"].as_i64().unwrap(),
            )?;
            tx.commit()?;
            return Ok(result);
        }
        Action::PreviewRegistrations {
            league_id,
            season_id,
            expected_revision,
            rows,
        } => {
            let tx = db.transaction()?;
            let season = seasons::write_scope(
                &tx,
                profile,
                league_id,
                *expected_revision,
                season_id.as_deref(),
            )?;
            let token = registrations::review_token(profile, league_id, *expected_revision, rows)?;
            let (mut receipt, _) =
                registrations::apply(&tx, profile, &season, rows, *expected_revision)?;
            tx.rollback()?;
            receipt["previewToken"] = json!(token);
            return Ok(receipt);
        }
        Action::CreateLeague { operation_id, .. }
        | Action::CreateSeason { operation_id, .. }
        | Action::SaveSeasonSettings { operation_id, .. }
        | Action::ChangeSchedule { operation_id, .. }
        | Action::ChangeTeam { operation_id, .. }
        | Action::SaveDivisionAgeBand { operation_id, .. }
        | Action::SetActiveSeason { operation_id, .. }
        | Action::SaveFacility { operation_id, .. }
        | Action::RemoveBlackout { operation_id, .. }
        | Action::SaveDivisionRosterLimits { operation_id, .. }
        | Action::ApplyRegistrations { operation_id, .. }
        | Action::SaveRoster { operation_id, .. } => id(operation_id)?.to_owned(),
    };
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let prior = tx
        .query_row(
            "SELECT profile_id,request,result FROM local_league_changes WHERE operation_id=?",
            [&operation_id],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                ))
            },
        )
        .optional()?;
    if let Some((owner, previous, receipt)) = prior {
        if owner != profile || serde_json::from_str::<Value>(&previous)? != request {
            return Err(Error(
                "CONFLICT: This operation identifier already belongs to a different change.".into(),
            ));
        }
        return Ok(serde_json::from_str(&receipt)?);
    }
    let (league_id, revision, result, changes) = match action {
        Action::CreateLeague {
            name,
            season_name,
            season_year,
            ..
        } => {
            let league_id = Uuid::new_v4().to_string();
            let season = Uuid::new_v4().to_string();
            if !(1900..=2200).contains(&season_year) {
                return Err(invalid("Choose a valid season year."));
            }
            tx.execute(
                "INSERT INTO local_leagues(id, owner_id, name, season_id) VALUES (?,?,?,?)",
                params![league_id, profile, label(&name, 160)?, season],
            )?;
            tx.execute(
                "INSERT INTO local_seasons(id,league_id,name,season_year) VALUES (?,?,?,?)",
                params![season, league_id, label(&season_name, 160)?, season_year],
            )?;
            let result = league(&tx, profile, &league_id)?;
            (
                league_id,
                0,
                result.clone(),
                json!({"before":null,"after":result}),
            )
        }
        Action::SaveDivisionRosterLimits {
            league_id,
            season_id,
            expected_revision,
            division_id,
            roster_limits,
            ..
        } => {
            let season = seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                season_id.as_deref(),
            )?;
            let (result, change) = division_rules::save(
                &tx,
                &season,
                &division_id,
                roster_limits,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, result, change)
        }
        Action::ApplyRegistrations {
            league_id,
            season_id,
            expected_revision,
            rows,
            preview_token,
            ..
        } => {
            let season = seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                season_id.as_deref(),
            )?;
            if preview_token
                != registrations::review_token(profile, &league_id, expected_revision, &rows)?
            {
                return Err(Error(
                    "STALE: Reopen the registration preview before applying these rows.".into(),
                ));
            }
            let (mut result, changes) =
                registrations::apply(&tx, profile, &season, &rows, expected_revision + 1)?;
            result.as_object_mut().unwrap().remove("changes");
            (league_id, expected_revision + 1, result, changes)
        }
        Action::SaveRoster {
            league_id,
            season_id,
            expected_revision,
            division_id,
            teams,
            diagnostics,
            ..
        } => {
            let season = seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                season_id.as_deref(),
            )?;
            let (result, changes) = roster::save(
                &tx,
                &season,
                &division_id,
                teams,
                diagnostics,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::ChangeTeam {
            league_id,
            season_id,
            expected_revision,
            team_id,
            edit,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (result, changes) =
                roster::edit(&tx, &season_id, &team_id, edit, expected_revision + 1)?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::ChangeSchedule {
            league_id,
            season_id,
            expected_revision,
            edit,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (receipt, change) =
                scheduling::write(&tx, &league_id, &season_id, expected_revision, edit)?;
            (league_id, expected_revision + 1, receipt, change)
        }
        Action::SaveSeasonSettings {
            league_id,
            season_id,
            expected_revision,
            settings,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (receipt, changes) =
                seasons::save_settings(&tx, &season_id, settings, expected_revision + 1)?;
            (league_id, expected_revision + 1, receipt, changes)
        }
        Action::SaveDivisionAgeBand {
            league_id,
            season_id,
            division_id,
            expected_revision,
            band,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (receipt, changes) = division_rules::save_age_band(
                &tx,
                &season_id,
                &division_id,
                band,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, receipt, changes)
        }
        Action::CreateSeason {
            league_id,
            expected_revision,
            season_name,
            season_year,
            ..
        } => {
            scope(&tx, profile, &league_id, expected_revision)?;
            let (receipt, changes) = seasons::create(
                &tx,
                &league_id,
                &season_name,
                season_year,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, receipt, changes)
        }
        Action::SetActiveSeason {
            league_id,
            season_id,
            expected_revision,
            ..
        } => {
            let previous = scope(&tx, profile, &league_id, expected_revision)?;
            let selected = seasons::for_read(&tx, profile, &league_id, Some(&season_id))?;
            tx.execute(
                "UPDATE local_leagues SET season_id=? WHERE id=? AND owner_id=?",
                params![season_id, league_id, profile],
            )?;
            (
                league_id,
                expected_revision + 1,
                json!({"seasonId":season_id,"revision":expected_revision+1}),
                json!({"before":previous,"after":selected["seasonId"]}),
            )
        }
        Action::SaveFacility {
            league_id,
            season_id,
            expected_revision,
            record,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (receipt, changes) =
                facilities::save(&tx, &league_id, &season_id, record, expected_revision + 1)?;
            (league_id, expected_revision + 1, receipt, changes)
        }
        Action::RemoveBlackout {
            league_id,
            season_id,
            expected_revision,
            blackout_id,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (receipt, changes) = facilities::remove_blackout(
                &tx,
                &league_id,
                &season_id,
                &blackout_id,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, receipt, changes)
        }
        _ => unreachable!(),
    };
    tx.execute(
        "UPDATE local_leagues SET revision=? WHERE id=? AND owner_id=?",
        params![revision, league_id, profile],
    )?;
    tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES (?,?,?,?,?,?,?)",
        params![operation_id,league_id,profile,revision,request.to_string(),result.to_string(),changes.to_string()])?;
    tx.commit()?;
    Ok(result)
}
