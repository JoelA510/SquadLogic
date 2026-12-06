//! Operations on the current unlocked profile's league database.
mod availability;
pub(crate) use availability::{restore_portable_sharing, validate_portable_shared_bookings};
mod availability_bookings;
mod blackout_note;
mod buddy_pair;
mod diagnostics;
mod division_rules;
mod facilities;
mod facility_limits;
mod field_template;
mod file_import;
mod people;
mod practice_overrides;
pub(crate) fn check_portable_override_window(
    db: &Connection,
    league: &str,
    season: &str,
    data: &Value,
    lighting: bool,
) -> std::result::Result<(), String> {
    let text = |key: &str| {
        data[key]
            .as_str()
            .ok_or_else(|| "ARCHIVE_INVALID: The dated record is incomplete.".to_string())
    };
    if lighting {
        practice_overrides::lighting_window(
            db,
            league,
            season,
            text("slotId")?,
            text("firstDate")?,
            text("lastDate")?,
        )
    } else {
        practice_overrides::exception_window(
            db,
            league,
            season,
            text("practiceId")?,
            text("firstDate")?,
            data["lastDate"].as_str(),
            text("kind")?,
            data["slotId"].as_str(),
            data["reason"].as_str(),
        )
    }
    .map_err(|e| e.0)
}
pub(crate) fn check_portable_override_bookings(
    db: &Connection,
    league: &str,
    season: &str,
    practice: &str,
) -> std::result::Result<(), String> {
    scheduling::check_exception_bookings(db, league, season, practice).map_err(|e| e.0)
}
pub(crate) fn portable_practice_overrides(
    db: &Connection,
    league: &str,
    season: &str,
) -> std::result::Result<(Vec<Value>, Vec<Value>), String> {
    Ok((
        practice_overrides::exceptions(db, season).map_err(|e| e.0)?,
        practice_overrides::lighting(db, league, season).map_err(|e| e.0)?,
    ))
}

mod preferences;
pub(crate) fn validate_portable_practice_conditions(
    value: &Value,
) -> std::result::Result<(), String> {
    preferences::validate_portable(value).map_err(|e| e.0)
}
pub(crate) fn portable_practice_preferences(
    db: &Connection,
    season: &str,
) -> std::result::Result<Vec<Value>, String> {
    preferences::read(db, season).map_err(|e| e.0)
}

pub(crate) use people::portable_coach_email;
mod registrations;
mod roster;
mod scheduling;
mod season_lifecycle;
mod seasons;
pub(crate) use division_rules::validate_portable_band;
pub(crate) use division_rules::{valid_division_aliases, validate_portable_limits};
pub(crate) fn check_portable_ground_end(
    db: &Connection,
    league: &str,
    ground: &str,
    venue: bool,
    end: &str,
) -> std::result::Result<(), String> {
    facility_limits::check_retirement(db, league, ground, venue, end).map_err(|e| e.0)
}
pub(crate) use facilities::{restore_portable_facility, validate_portable_facility};
pub(crate) use registrations::validate_portable_player;
pub(crate) use scheduling::{
    validate_portable_fixture, validate_portable_schedule_review, validate_restored_schedule,
};
pub(crate) use seasons::apply_portable_season_settings;
pub(crate) use seasons::validate_portable_season;
#[cfg(test)]
mod tests;

use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

type Result<T> = std::result::Result<T, Error>;

pub(crate) fn check_portable_subfield_end(
    db: &Connection,
    league: &str,
    subfield: &str,
    end: &str,
) -> std::result::Result<(), String> {
    facilities::date_range(Some(end), None)
        .and_then(|_| facility_limits::check_subfield_end(db, league, subfield, end))
        .map_err(|e| e.0)
}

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

pub(crate) fn valid_source_label(value: &str) -> bool {
    !value.is_empty()
        && value.trim() == value
        && value.chars().count() <= 200
        && !value.chars().any(char::is_control)
        && value != "."
        && value != ".."
        && !value.contains(['/', char::from(92), ':', '*', '?', '"', '<', '>', '|'])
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
    // Private connections receive no extra grants. Only the authenticated vault can add
    // one entry after opening the corresponding single-league file with this profile's key.
    connection.execute_batch("CREATE TEMP TABLE IF NOT EXISTS session_league_grants(league_id TEXT NOT NULL,profile_id TEXT NOT NULL,PRIMARY KEY(league_id,profile_id));
        CREATE TEMP VIEW IF NOT EXISTS session_league_access AS SELECT id AS league_id,owner_id AS profile_id FROM main.local_leagues UNION SELECT league_id,profile_id FROM session_league_grants;").map_err(|_|"LOCAL_UNAVAILABLE: Could not open the local league access registry.".to_owned())?;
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
        if version > 18 {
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
        if version < 6 {
            tx.execute_batch(include_str!("people.sql"))?;
            tx.execute("INSERT INTO local_domain_migrations(version) VALUES(6)", [])?;
        }
        if version < 7 {
            tx.execute_batch(include_str!("schedule_file.sql"))?;
            tx.execute("INSERT INTO local_domain_migrations(version) VALUES(7)", [])?;
        }
        if version < 8 {
            tx.execute_batch(include_str!("season_lifecycle.sql"))?;
            tx.execute("INSERT INTO local_domain_migrations(version) VALUES(8)", [])?;
        }
        if version < 9 {
            tx.execute_batch(include_str!("availability.sql"))?;
            tx.execute("INSERT INTO local_domain_migrations(version) VALUES(9)", [])?;
        }
        if version < 10 {
            // Inactive and pending are durable registration states. Earlier clients cannot
            // render them or preserve their roster histories on an offline round trip.
            tx.execute(
                "INSERT INTO local_domain_migrations(version) VALUES(10)",
                [],
            )?;
        }
        if version < 11 {
            tx.execute_batch(include_str!("practice_preferences.sql"))?;
            tx.execute(
                "INSERT INTO local_domain_migrations(version) VALUES(11)",
                [],
            )?;
        }
        if version < 12 {
            tx.execute_batch(include_str!("practice_overrides.sql"))?;
            tx.execute(
                "INSERT INTO local_domain_migrations(version) VALUES(12)",
                [],
            )?;
        }
        if version < 13 {
            // Facility metadata lives inside the typed JSON record and its existing history.
            tx.execute(
                "INSERT INTO local_domain_migrations(version) VALUES(13)",
                [],
            )?;
        }
        if version < 15 {
            tx.execute_batch("ALTER TABLE local_field_subunits ADD COLUMN effective_to TEXT; INSERT INTO local_domain_migrations(version) VALUES(15);")?;
        }
        if version < 16 {
            tx.execute_batch(
                "CREATE TABLE local_field_template_receipts (
                operation_id TEXT PRIMARY KEY, league_id TEXT NOT NULL REFERENCES local_leagues(id),
                season_id TEXT NOT NULL REFERENCES local_seasons(id), profile_id TEXT NOT NULL,
                digest TEXT NOT NULL, result TEXT NOT NULL);
                INSERT INTO local_domain_migrations(version) VALUES(16);",
            )?;
        }
        if version < 17 {
            tx.execute_batch(
                "ALTER TABLE local_divisions ADD COLUMN import_aliases TEXT NOT NULL DEFAULT '[]';
            INSERT INTO local_domain_migrations(version) VALUES(17);",
            )?;
        }
        if version < 18 {
            tx.execute_batch(
                "ALTER TABLE local_players ADD COLUMN age_exception_division TEXT REFERENCES local_divisions(id);
                 CREATE TRIGGER clear_moved_player_age_exception AFTER UPDATE OF division_id ON local_players
                 WHEN NEW.age_exception_division IS NOT NULL AND NEW.age_exception_division IS NOT NEW.division_id
                 BEGIN UPDATE local_players SET age_exception_division=NULL WHERE id=NEW.id; END;
                 INSERT INTO local_domain_migrations(version) VALUES(18);",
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
    PreviewRollover {
        league_id: String,
        source_season_id: String,
        expected_revision: i64,
        settings: season_lifecycle::Rollover,
    },
    CreateSeasonFrom {
        league_id: String,
        source_season_id: String,
        expected_revision: i64,
        operation_id: String,
        settings: season_lifecycle::Rollover,
        preview_token: String,
    },
    PreviewAvailabilitySharing {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        change: availability::Change,
    },
    ApplyAvailabilitySharing {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        change: availability::Change,
        preview_token: String,
    },
    PreviewActivation {
        league_id: String,
        season_id: String,
        expected_revision: i64,
    },
    ActivateSeason {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        preview_token: String,
    },
    SaveSeasonCutoff {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        cutoff: season_lifecycle::Cutoff,
    },
    RenameDivision {
        operation_id: String,
        league_id: String,
        season_id: String,
        expected_revision: i64,
        division_id: String,
        name: String,
        gender_policy: String,
    },
    CreateDivision {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        name: String,
    },
    ListSeasons {
        league_id: String,
    },
    ReadSchedule {
        league_id: String,
        season_id: String,
    },
    ReadScheduleFiles {
        league_id: String,
        season_id: String,
    },
    PreviewScheduleFile {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        plan: file_import::Plan,
    },
    ApplyScheduleFile {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        source_label: Option<String>,
        plan: file_import::Plan,
        preview_token: String,
        confirm_changes: bool,
    },
    RollbackScheduleFile {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        job_id: String,
    },
    ReadPracticeOverrides {
        league_id: String,
        season_id: String,
    },
    PreviewPracticeOverride {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        change: practice_overrides::Change,
    },
    ApplyPracticeOverride {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        change: practice_overrides::Change,
        preview_token: String,
    },
    ReadPracticePreferences {
        league_id: String,
        season_id: String,
    },
    PreviewPracticePreferences {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        change: preferences::Change,
    },
    ApplyPracticePreferences {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        change: preferences::Change,
        preview_token: String,
    },
    ReadPeople {
        league_id: String,
        season_id: String,
    },
    PreviewPeople {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        import: people::Import,
    },
    ApplyPeople {
        source_label: Option<String>,
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        import: people::Import,
        preview_token: String,
    },
    SetTeamCoaches {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        assignment: people::Assignment,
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
    PreviewFieldTemplate {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        edits: Vec<field_template::Edit>,
    },
    ApplyFieldTemplate {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        edits: Vec<field_template::Edit>,
        operation_id: String,
        preview_token: String,
    },
    SaveFacility {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        record: facilities::Record,
    },
    SetSubfieldEnd {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        subfield_id: String,
        #[serde(deserialize_with = "Option::<String>::deserialize")]
        effective_to: Option<String>,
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
        #[serde(default)]
        clear_play_format: bool,
        #[serde(default)]
        format_only: bool,
    },
    PreviewRegistrations {
        league_id: String,
        season_id: Option<String>,
        expected_revision: i64,
        rows: Vec<registrations::Player>,
    },
    ApplyRegistrations {
        source_label: Option<String>,
        operation_id: String,
        league_id: String,
        season_id: Option<String>,
        expected_revision: i64,
        rows: Vec<registrations::Player>,
        preview_token: String,
    },
    SetPlayerAgeException {
        operation_id: String,
        league_id: String,
        season_id: String,
        expected_revision: i64,
        player_id: String,
        division_id: String,
        enabled: bool,
    },
    SetPlayerDivision {
        operation_id: String,
        league_id: String,
        season_id: String,
        expected_revision: i64,
        player_id: String,
        division_id: String,
    },
    SetPlayerStatus {
        operation_id: String,
        league_id: String,
        season_id: String,
        expected_revision: i64,
        player_id: String,
        status: String,
    },
    SaveRoster {
        operation_id: String,
        league_id: String,
        season_id: Option<String>,
        expected_revision: i64,
        division_id: String,
        teams: Vec<roster::Team>,
        #[serde(default)]
        waitlist_promotions: Vec<roster::Promotion>,
        #[serde(default)]
        diagnostics: diagnostics::Diagnostics,
    },
}

const SUMMARY: &str =
    "SELECT l.id,l.name,s.id,s.name,s.season_year,l.revision,s.time_zone,s.start_date,s.end_date,s.status,s.age_cutoff_mode,s.age_cutoff_month,s.age_cutoff_day,s.status_inferred
    FROM local_leagues l JOIN local_seasons s ON s.id=l.season_id AND s.league_id=l.id";

fn summary(row: &rusqlite::Row) -> rusqlite::Result<Value> {
    Ok(json!({
        "id": row.get::<_,String>(0)?, "name": row.get::<_,String>(1)?,
        "seasonId": row.get::<_,String>(2)?, "seasonName": row.get::<_,String>(3)?,
        "seasonYear": row.get::<_,i32>(4)?, "revision": row.get::<_,i64>(5)?,
        "ageCutoffMode": row.get::<_,String>(10)?, "ageCutoffMonth":row.get::<_,Option<u8>>(11)?, "ageCutoffDay":row.get::<_,Option<u8>>(12)?,"status":row.get::<_,String>(9)?,"statusInferred":row.get::<_,bool>(13)?, "timeZone":row.get::<_,Option<String>>(6)?,
        "startDate":row.get::<_,Option<String>>(7)?,"endDate":row.get::<_,Option<String>>(8)?
    }))
}

fn league(db: &Connection, profile: &str, league_id: &str) -> Result<Value> {
    db.query_row(
        &format!("{SUMMARY} WHERE l.id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND l.id=?"),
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
    let coaches:Vec<_>=people::read(db,season)?.into_iter().map(|c|json!({"id":c["id"],"status":c["status"],"canCoachMultipleTeams":c["canCoachMultipleTeams"],"childPlayerIds":c["childPlayerIds"]})).collect();
    Ok(
        json!({ "league":league,"divisions":divisions,"players":players,"teams":teams,"externalTeams":roster::outside(db,season)?,"runs":runs,"coaches":coaches }),
    )
}

pub(crate) fn validate_portable_cutoff(value: &Value) -> std::result::Result<(), String> {
    let cutoff: season_lifecycle::Cutoff = serde_json::from_value(value.clone())
        .map_err(|_| "ARCHIVE_INVALID: Invalid season cutoff.".to_owned())?;
    cutoff.validate().map_err(|e| e.0)
}

pub(crate) fn editable_profile_season(
    db: &Connection,
    actor: &str,
    league: &str,
    revision: i64,
    season: Option<&str>,
) -> std::result::Result<String, String> {
    seasons::write_scope(db, actor, league, revision, season).map_err(|e| e.0)
}

pub(crate) fn retained_file_bookings(
    db: &Connection,
    league: &str,
    season: &str,
) -> std::result::Result<std::collections::HashSet<String>, String> {
    file_import::retained_file_bookings(db, league, season).map_err(|e| e.0)
}
pub(crate) fn rollback_portable_schedule_journal(
    db: &Connection,
    league: &str,
    season: &str,
    job: &str,
    revision: i64,
) -> std::result::Result<(), String> {
    file_import::rollback(db, league, season, revision, job)
        .map(|_| ())
        .map_err(|e| e.0)
}

pub(crate) fn validate_portable_schedule_journal(
    connection: &Connection,
    league: &str,
    season: &str,
    journal: &Value,
) -> std::result::Result<(), String> {
    file_import::validate_journal(connection, league, season, journal).map_err(|error| error.0)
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
    if let Action::ApplyPeople {
        source_label: Some(label),
        ..
    }
    | Action::ApplyScheduleFile {
        source_label: Some(label),
        ..
    }
    | Action::ApplyRegistrations {
        source_label: Some(label),
        ..
    } = &action
    {
        if !valid_source_label(label) {
            return Err(invalid("Choose a source filename without a path."));
        }
    }
    let operation_id = match &action {
        Action::PreviewFieldTemplate {
            league_id,
            season_id,
            expected_revision,
            edits,
        } => {
            return field_template::run(
                db,
                profile,
                league_id,
                season_id,
                *expected_revision,
                edits,
                None,
            )
        }
        Action::ApplyFieldTemplate {
            league_id,
            season_id,
            expected_revision,
            edits,
            operation_id,
            preview_token,
        } => {
            return field_template::run(
                db,
                profile,
                league_id,
                season_id,
                *expected_revision,
                edits,
                Some((operation_id, preview_token)),
            )
        }
        Action::ListLeagues => {
            let mut stmt = db.prepare(&format!(
                "{SUMMARY} WHERE l.id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) ORDER BY l.name COLLATE NOCASE,l.id"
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
        Action::ReadScheduleFiles {
            league_id,
            season_id,
        } => {
            let tx = db.transaction()?;
            let ctx = seasons::for_read(&tx, profile, league_id, Some(season_id))?;
            let data =
                file_import::list(&tx, league_id, season_id, ctx["revision"].as_i64().unwrap())?;
            tx.commit()?;
            return Ok(data);
        }
        Action::PreviewScheduleFile {
            league_id,
            season_id,
            expected_revision,
            plan,
        } => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            seasons::write_scope(&tx, profile, league_id, *expected_revision, Some(season_id))?;
            let mut receipt = file_import::run(
                &tx,
                profile,
                league_id,
                season_id,
                *expected_revision,
                plan,
                false,
            )?;
            tx.rollback()?;
            receipt["previewToken"] = json!(file_import::token(
                plan,
                profile,
                league_id,
                season_id,
                *expected_revision
            )?);
            return Ok(receipt);
        }
        Action::ReadPracticeOverrides {
            league_id,
            season_id,
        } => {
            let tx = db.transaction()?;
            let context = seasons::for_read(&tx, profile, league_id, Some(season_id))?;
            let out = json!({"leagueId":league_id,"seasonId":season_id,"revision":context["revision"],"practiceExceptions":practice_overrides::exceptions(&tx,season_id)?,"lightingOverrides":practice_overrides::lighting(&tx,league_id,season_id)?});
            tx.commit()?;
            return Ok(out);
        }
        Action::PreviewPracticeOverride {
            league_id,
            season_id,
            expected_revision,
            change,
        } => {
            let tx = db.transaction()?;
            seasons::write_scope(&tx, profile, league_id, *expected_revision, Some(season_id))?;
            let (mut out, _) = practice_overrides::apply(
                &tx,
                profile,
                league_id,
                season_id,
                change,
                *expected_revision,
            )?;
            tx.rollback()?;
            out["previewToken"] =
                json!(change.token(profile, league_id, season_id, *expected_revision)?);
            return Ok(out);
        }
        Action::ReadPracticePreferences {
            league_id,
            season_id,
        } => {
            let tx = db.transaction()?;
            let current = seasons::for_read(&tx, profile, league_id, Some(season_id))?;
            let out = json!({"leagueId":league_id,"seasonId":season_id,"revision":current["revision"],"rules":preferences::read(&tx,season_id)?});
            tx.commit()?;
            return Ok(out);
        }
        Action::PreviewPracticePreferences {
            league_id,
            season_id,
            expected_revision,
            change,
        } => {
            let tx = db.transaction()?;
            seasons::write_scope(&tx, profile, league_id, *expected_revision, Some(season_id))?;
            let (mut receipt, _) = preferences::apply(
                &tx,
                profile,
                league_id,
                season_id,
                change,
                *expected_revision,
            )?;
            tx.rollback()?;
            receipt["previewToken"] =
                json!(change.token(profile, league_id, season_id, *expected_revision)?);
            return Ok(receipt);
        }
        Action::ReadPeople {
            league_id,
            season_id,
        } => {
            let tx = db.transaction()?;
            let current = seasons::for_read(&tx, profile, league_id, Some(season_id))?;
            let out = json!({"leagueId":league_id,"seasonId":season_id,"revision":current["revision"],"coaches":people::read(&tx,season_id)?});
            tx.commit()?;
            return Ok(out);
        }
        Action::PreviewPeople {
            league_id,
            season_id,
            expected_revision,
            import,
        } => {
            let tx = db.transaction()?;
            seasons::write_scope(&tx, profile, league_id, *expected_revision, Some(season_id))?;
            let (mut receipt, _) =
                people::apply(&tx, profile, season_id, import, *expected_revision)?;
            tx.rollback()?;
            receipt["previewToken"] =
                json!(import.token(profile, league_id, season_id, *expected_revision)?);
            return Ok(receipt);
        }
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
            let token =
                registrations::review_token(profile, league_id, &season, *expected_revision, rows)?;
            let (mut receipt, _) =
                registrations::apply(&tx, profile, &season, rows, *expected_revision)?;
            tx.rollback()?;
            receipt["previewToken"] = json!(token);
            return Ok(receipt);
        }
        Action::PreviewRollover {
            league_id,
            source_season_id,
            expected_revision,
            settings,
        } => {
            let tx = db.transaction()?;
            let receipt = season_lifecycle::preview_rollover(
                &tx,
                profile,
                league_id,
                source_season_id,
                *expected_revision,
                settings,
            )?;
            tx.commit()?;
            return Ok(receipt);
        }
        Action::PreviewAvailabilitySharing {
            league_id,
            season_id,
            expected_revision,
            change,
        } => {
            let tx = db.transaction()?;
            let (receipt, _) = availability::apply(
                &tx,
                profile,
                league_id,
                season_id,
                *expected_revision,
                change,
                None,
            )?;
            tx.rollback()?;
            return Ok(receipt);
        }
        Action::PreviewActivation {
            league_id,
            season_id,
            expected_revision,
        } => {
            let tx = db.transaction()?;
            let receipt = season_lifecycle::preview_activation(
                &tx,
                profile,
                league_id,
                season_id,
                *expected_revision,
            )?;
            tx.commit()?;
            return Ok(receipt);
        }
        Action::RenameDivision { operation_id, .. }
        | Action::CreateDivision { operation_id, .. }
        | Action::ActivateSeason { operation_id, .. }
        | Action::CreateSeasonFrom { operation_id, .. }
        | Action::SaveSeasonCutoff { operation_id, .. }
        | Action::CreateLeague { operation_id, .. }
        | Action::CreateSeason { operation_id, .. }
        | Action::SaveSeasonSettings { operation_id, .. }
        | Action::ChangeSchedule { operation_id, .. }
        | Action::ChangeTeam { operation_id, .. }
        | Action::SetTeamCoaches { operation_id, .. }
        | Action::ApplyPracticePreferences { operation_id, .. }
        | Action::ApplyPracticeOverride { operation_id, .. }
        | Action::ApplyPeople { operation_id, .. }
        | Action::ApplyScheduleFile { operation_id, .. }
        | Action::RollbackScheduleFile { operation_id, .. }
        | Action::SaveDivisionAgeBand { operation_id, .. }
        | Action::SetActiveSeason { operation_id, .. }
        | Action::ApplyAvailabilitySharing { operation_id, .. }
        | Action::SaveFacility { operation_id, .. }
        | Action::RemoveBlackout { operation_id, .. }
        | Action::SetSubfieldEnd { operation_id, .. }
        | Action::SaveDivisionRosterLimits { operation_id, .. }
        | Action::ApplyRegistrations { operation_id, .. }
        | Action::SetPlayerAgeException { operation_id, .. }
        | Action::SetPlayerDivision { operation_id, .. }
        | Action::SetPlayerStatus { operation_id, .. }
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
            clear_play_format,
            format_only,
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
                clear_play_format,
                format_only,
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
                != registrations::review_token(
                    profile,
                    &league_id,
                    &season,
                    expected_revision,
                    &rows,
                )?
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
        Action::SetPlayerAgeException {
            league_id,
            season_id,
            expected_revision,
            player_id,
            division_id,
            enabled,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (result, changes) = registrations::set_age_exception(
                &tx,
                profile,
                &season_id,
                &player_id,
                &division_id,
                enabled,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::SetPlayerDivision {
            league_id,
            season_id,
            expected_revision,
            player_id,
            division_id,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (result, changes) = registrations::assign_division(
                &tx,
                profile,
                &season_id,
                &player_id,
                &division_id,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::SetPlayerStatus {
            league_id,
            season_id,
            expected_revision,
            player_id,
            status,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (result, changes) = registrations::set_status(
                &tx,
                profile,
                &season_id,
                &player_id,
                &status,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::SaveRoster {
            league_id,
            season_id,
            expected_revision,
            division_id,
            teams,
            waitlist_promotions,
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
                profile,
                waitlist_promotions,
                teams,
                diagnostics,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::ApplyScheduleFile {
            league_id,
            season_id,
            expected_revision,
            plan,
            preview_token,
            confirm_changes,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            if file_import::token(&plan, profile, &league_id, &season_id, expected_revision)?
                != preview_token
            {
                return Err(Error(
                    "STALE: Preview the current schedule import before applying it.".into(),
                ));
            }
            let receipt = file_import::run(
                &tx,
                profile,
                &league_id,
                &season_id,
                expected_revision + 1,
                &plan,
                true,
            )?;
            if !confirm_changes
                && (receipt["updated"].as_u64().unwrap_or(0) > 0
                    || receipt["warnings"]
                        .as_array()
                        .is_some_and(|w| !w.is_empty()))
            {
                return Err(Error("CONFIRM: Review existing fixtures and conflicts, then explicitly confirm these changes.".into()));
            }
            (
                league_id,
                expected_revision + 1,
                receipt.clone(),
                json!({"action":"schedule.file_applied","seasonId":season_id,"after":receipt}),
            )
        }
        Action::RollbackScheduleFile {
            league_id,
            season_id,
            expected_revision,
            job_id,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let receipt =
                file_import::rollback(&tx, &league_id, &season_id, expected_revision + 1, &job_id)?;
            (
                league_id,
                expected_revision + 1,
                receipt,
                json!({"action":"schedule.file_rolled_back","seasonId":season_id,"jobId":job_id}),
            )
        }
        Action::ApplyPracticeOverride {
            league_id,
            season_id,
            expected_revision,
            change,
            preview_token,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            if change.token(profile, &league_id, &season_id, expected_revision)? != preview_token {
                return Err(Error(
                    "STALE: Preview this practice change again before saving.".into(),
                ));
            }
            let (out, details) = practice_overrides::apply(
                &tx,
                profile,
                &league_id,
                &season_id,
                &change,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, out, details)
        }
        Action::ApplyPracticePreferences {
            league_id,
            season_id,
            expected_revision,
            change,
            preview_token,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            if change.token(profile, &league_id, &season_id, expected_revision)? != preview_token {
                return Err(Error(
                    "STALE: Preview the current practice preferences before applying this change."
                        .into(),
                ));
            }
            let (receipt, details) = preferences::apply(
                &tx,
                profile,
                &league_id,
                &season_id,
                &change,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, receipt, details)
        }
        Action::ApplyPeople {
            league_id,
            season_id,
            expected_revision,
            import,
            preview_token,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            if import.token(profile, &league_id, &season_id, expected_revision)? != preview_token {
                return Err(Error(
                    "STALE: Preview these people records again before applying.".into(),
                ));
            }
            let (result, changes) =
                people::apply(&tx, profile, &season_id, &import, expected_revision + 1)?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::SetTeamCoaches {
            league_id,
            season_id,
            expected_revision,
            assignment,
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
                people::assign(&tx, &season_id, assignment, expected_revision + 1)?;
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
        Action::SaveSeasonCutoff {
            league_id,
            season_id,
            expected_revision,
            cutoff,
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
                season_lifecycle::cutoff(&tx, &season_id, cutoff, expected_revision + 1)?;
            (league_id, expected_revision + 1, receipt, changes)
        }
        Action::RenameDivision {
            league_id,
            season_id,
            expected_revision,
            division_id,
            name,
            gender_policy,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (result, changes) = division_rules::rename(
                &tx,
                &season_id,
                &division_id,
                &name,
                &gender_policy,
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, result, changes)
        }
        Action::CreateDivision {
            league_id,
            season_id,
            expected_revision,
            name,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let name = label(&name, 160)?;
            let key = Uuid::new_v4().to_string();
            if tx.query_row("SELECT EXISTS(SELECT 1 FROM local_divisions WHERE season_id=? AND name=? COLLATE NOCASE)",params![season_id,name],|r|r.get::<_,bool>(0))?{return Err(Error("CONFLICT: This division already belongs to the season.".into()));}
            tx.execute(
                "INSERT INTO local_divisions(id,season_id,name) VALUES(?,?,?)",
                params![key, season_id, name],
            )?;
            (
                league_id,
                expected_revision + 1,
                json!({"divisionId":key,"revision":expected_revision+1}),
                json!({"action":"division.created","seasonId":season_id,"entityId":key,"after":{"name":name}}),
            )
        }
        Action::CreateSeasonFrom {
            league_id,
            source_season_id,
            expected_revision,
            settings,
            preview_token,
            ..
        } => {
            let (receipt, changes) = season_lifecycle::rollover(
                &tx,
                profile,
                &league_id,
                &source_season_id,
                expected_revision,
                settings,
                &preview_token,
            )?;
            (league_id, expected_revision + 1, receipt, changes)
        }
        Action::ActivateSeason {
            league_id,
            season_id,
            expected_revision,
            preview_token,
            ..
        } => {
            let (receipt, changes) = season_lifecycle::activate(
                &tx,
                profile,
                &league_id,
                &season_id,
                expected_revision,
                &preview_token,
            )?;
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
                "UPDATE local_leagues SET season_id=? WHERE id=? AND id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?)",
                params![season_id, league_id, profile],
            )?;
            (
                league_id,
                expected_revision + 1,
                json!({"seasonId":season_id,"revision":expected_revision+1}),
                json!({"before":previous,"after":selected["seasonId"]}),
            )
        }
        Action::ApplyAvailabilitySharing {
            league_id,
            season_id,
            expected_revision,
            change,
            preview_token,
            ..
        } => {
            let (receipt, details) = availability::apply(
                &tx,
                profile,
                &league_id,
                &season_id,
                expected_revision,
                &change,
                Some(&preview_token),
            )?;
            (league_id, expected_revision + 1, receipt, details)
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
        Action::SetSubfieldEnd {
            league_id,
            season_id,
            expected_revision,
            subfield_id,
            effective_to,
            ..
        } => {
            seasons::write_scope(
                &tx,
                profile,
                &league_id,
                expected_revision,
                Some(&season_id),
            )?;
            let (receipt, change) = facilities::set_subfield_end(
                &tx,
                &league_id,
                &season_id,
                &subfield_id,
                effective_to.as_deref(),
                expected_revision + 1,
            )?;
            (league_id, expected_revision + 1, receipt, change)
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
        "UPDATE local_leagues SET revision=? WHERE id=? AND id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?)",
        params![revision, league_id, profile],
    )?;
    tx.execute("INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes) VALUES (?,?,?,?,?,?,?)",
        params![operation_id,league_id,profile,revision,request.to_string(),result.to_string(),changes.to_string()])?;
    tx.commit()?;
    Ok(result)
}
