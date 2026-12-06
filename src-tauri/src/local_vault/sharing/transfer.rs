//! Copy only the selected league into a fresh encrypted database, retaining identities and audit rows.
use super::*;
use rusqlite::{params_from_iter, types::Value as Cell};

const SEASONS: &str = "season_id IN (SELECT id FROM local_seasons WHERE league_id=?1)";
const TEAMS:&str="team_id IN (SELECT t.id FROM local_teams t JOIN local_divisions d ON d.id=t.division_id JOIN local_seasons s ON s.id=d.season_id WHERE s.league_id=?1)";
fn scope(table: &str) -> Option<&'static str> {
    match table {
        "local_leagues" => Some("id=?1"),
        "local_seasons"
        | "local_locations"
        | "local_fields"
        | "local_practice_slots"
        | "local_game_slots"
        | "local_blackouts"
        | "local_schedule_runs"
        | "local_schedule_file_jobs"
        | "local_availability_seasons"
        | "local_availability_scope"
        | "local_league_changes"
        | "local_permit_blobs"
        | "local_permits"
        | "local_permit_locations"
        | "local_permit_fields"
        | "local_archive_records"
        | "local_archive_history"
        | "local_archive_versions"
        | "local_archive_receipts"
        | "local_archive_actors"
        | "local_archive_aliases"
        | "local_publication_baselines"
        | "local_practice_lighting"
        | "local_sync_bindings"
        | "local_sync_confirmation_times"
        | "local_sync_baseline"
        | "local_sync_intents"
        | "local_sync_pulls"
        | "local_sync_audits"
        | "local_field_template_receipts"
        | "local_operation_receipts"
        | "local_removed_coaches"
        | "local_removed_facilities"
        | "local_historical_game_assignments"
        | "local_fixture_sources" => Some("league_id=?1"),
        "local_divisions"
        | "local_players"
        | "local_coaches"
        | "local_roster_runs"
        | "local_games"
        | "local_practices"
        | "local_schedule_exceptions"
        | "local_schedule_file_keys"
        | "local_practice_preferences"
        | "local_practice_exceptions" => Some(SEASONS),
        "local_team_members"
        | "local_team_coaches" => Some(TEAMS),
        "local_field_subunits" => Some("field_id IN (SELECT id FROM local_fields WHERE league_id=?1)"),
        "local_teams" => Some("division_id IN (SELECT d.id FROM local_divisions d JOIN local_seasons s ON s.id=d.season_id WHERE s.league_id=?1)"),
        "local_scores" => Some("game_id IN (SELECT g.id FROM local_games g JOIN local_seasons s ON s.id=g.season_id WHERE s.league_id=?1)"),
        "local_coach_children" => Some("coach_id IN (SELECT c.id FROM local_coaches c JOIN local_seasons s ON s.id=c.season_id WHERE s.league_id=?1)"),
        _ => None,
    }
}

pub(super) fn copy(
    source: &Connection,
    target: &mut Connection,
    league: &str,
) -> Result<(), String> {
    let tx = sql(target.transaction())?;
    sql(tx.execute_batch("PRAGMA defer_foreign_keys=ON;"))?;
    let mut tables =
        sql(source.prepare("SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name"))?;
    let names =
        sql(sql(tables.query_map([], |r| r.get::<_, String>(0)))?
            .collect::<rusqlite::Result<Vec<_>>>())?;
    for table in names {
        let Some(predicate) = scope(&table) else {
            if matches!(
                table.as_str(),
                "vault_identity"
                    | "vault_sharing_identity"
                    | "vault_shared_origins"
                    | "vault_preview_destinations"
                    | "vault_share_preparations"
                    | "workspace_members"
                    | "workspace_authority"
                    | "local_domain_migrations"
                    | "local_archive_migrations"
                    | "local_permit_migrations"
                    | "local_deployment_connections"
                    | "sqlite_sequence"
            ) {
                continue;
            }
            return Err("SHARING_VERSION: This league database contains a record type this version cannot share. Update SquadLogic before sharing.".into());
        };
        let mut input = sql(source.prepare(&format!("SELECT * FROM {table} WHERE {predicate}")))?;
        let count = input.column_count();
        let columns: Vec<_> = input.column_names().collect();
        if columns
            .iter()
            .any(|c| !c.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_'))
        {
            return Err(UNAVAILABLE.into());
        }
        let args = vec!["?"; count].join(",");
        let mut insert = sql(tx.prepare(&format!(
            "INSERT INTO {table}({}) VALUES({args})",
            columns.join(",")
        )))?;
        let mut cursor = sql(input.query([league]))?;
        while let Some(row) = sql(cursor.next())? {
            let values = (0..count)
                .map(|i| row.get::<_, Cell>(i))
                .collect::<rusqlite::Result<Vec<_>>>();
            sql(insert.execute(params_from_iter(sql(values)?)))?;
        }
    }
    if sql(tx.query_row(
        "SELECT count(*) FROM local_leagues WHERE id=?",
        [league],
        |r| r.get::<_, i64>(0),
    ))? != 1
    {
        return Err(SCOPE.into());
    }
    sql(tx.commit())
}
