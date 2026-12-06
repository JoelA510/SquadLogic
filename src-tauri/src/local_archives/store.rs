use super::{
    history,
    model::{Archive, Content, Record, Result, Source, INVALID},
};
use rusqlite::{params, Connection, OptionalExtension, Row};
use serde_json::Value;
use std::collections::BTreeMap;

pub(super) const DATABASE: &str =
    "ARCHIVE_DATABASE: The local database could not finish this archive operation.";
pub(super) fn db<T>(value: rusqlite::Result<T>) -> Result<T> {
    value.map_err(|error| if error.sqlite_error_code()==Some(rusqlite::ErrorCode::ConstraintViolation) {
        "ARCHIVE_CONFLICT: This update would duplicate or disconnect a local record. Your league was preserved.".into()
    } else { DATABASE.into() })
}
fn json(raw: String) -> rusqlite::Result<Value> {
    serde_json::from_str(&raw).map_err(|e| {
        rusqlite::Error::FromSqlConversionFailure(0, rusqlite::types::Type::Text, Box::new(e))
    })
}

pub(crate) fn migrate(conn: &mut Connection) -> Result<()> {
    let tx = db(conn.transaction())?;
    db(tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS local_archive_migrations(version INTEGER PRIMARY KEY);",
    ))?;
    let version: i64 = db(tx.query_row(
        "SELECT COALESCE(MAX(version),0) FROM local_archive_migrations",
        [],
        |r| r.get(0),
    ))?;
    match version {
       0=>db(tx.execute_batch("CREATE TABLE local_archive_records(league_id TEXT NOT NULL REFERENCES local_leagues(id), local_id TEXT NOT NULL, lineage TEXT NOT NULL, baseline TEXT, PRIMARY KEY (league_id,local_id), UNIQUE(league_id,lineage));
        CREATE TABLE local_archive_history(league_id TEXT NOT NULL REFERENCES local_leagues(id), lineage TEXT NOT NULL, content TEXT NOT NULL, PRIMARY KEY(league_id,lineage));
        CREATE TABLE local_archive_versions(league_id TEXT NOT NULL REFERENCES local_leagues(id), operation_id TEXT NOT NULL, lineage TEXT NOT NULL, before_content TEXT, after_content TEXT NOT NULL, PRIMARY KEY(operation_id,lineage));
        CREATE TABLE local_archive_receipts(operation_id TEXT PRIMARY KEY, league_id TEXT NOT NULL REFERENCES local_leagues(id), profile_id TEXT NOT NULL, preview_id TEXT NOT NULL, selection TEXT NOT NULL, result TEXT NOT NULL);
        INSERT INTO local_archive_migrations(version) VALUES(1);"))?,
       1|2|3|4|5|6|7|8=>(),
       _=>return Err("ARCHIVE_VERSION: A newer desktop application is required for the archive history.".into()),
    }
    if version < 2 {
        db(tx.execute_batch("CREATE TABLE local_archive_actors(league_id TEXT NOT NULL REFERENCES local_leagues(id), actor TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(league_id,actor)); INSERT INTO local_archive_migrations(version) VALUES(2);"))?;
    }
    if version < 3 {
        db(tx.execute_batch("CREATE TABLE local_archive_aliases(league_id TEXT PRIMARY KEY REFERENCES local_leagues(id),display_name TEXT NOT NULL);
            ALTER TABLE local_archive_receipts ADD COLUMN copy_name TEXT;
            INSERT INTO local_archive_migrations(version) VALUES(3)"))?;
    }
    if version < 4 {
        super::publication::install(&tx)?;
        db(tx.execute(
            "INSERT INTO local_archive_migrations(version) VALUES(4)",
            [],
        ))?;
    }
    if version < 5 {
        super::operations::install(&tx)?;
        db(tx.execute(
            "INSERT INTO local_archive_migrations(version) VALUES(5)",
            [],
        ))?;
    }
    if version < 6 {
        db(tx.execute_batch("CREATE TABLE local_removed_facilities(id TEXT PRIMARY KEY,league_id TEXT NOT NULL REFERENCES local_leagues(id),season_id TEXT NOT NULL REFERENCES local_seasons(id),before TEXT NOT NULL); INSERT INTO local_archive_migrations(version) VALUES(6);"))?;
    }
    if version < 7 {
        db(tx.execute_batch("CREATE TABLE local_historical_game_assignments(id TEXT PRIMARY KEY,original_fixture_id TEXT,league_id TEXT NOT NULL REFERENCES local_leagues(id),season_id TEXT NOT NULL REFERENCES local_seasons(id),run_id TEXT NOT NULL REFERENCES local_operation_receipts(id),game TEXT NOT NULL); CREATE INDEX historical_game_run ON local_historical_game_assignments(league_id,season_id,run_id); INSERT INTO local_archive_migrations(version) VALUES(7);"))?;
    }
    if version < 8 {
        // Pre-naming imports recorded no display name. An earlier private build gave
        // these copies an automatic alias on upgrade. Keep the original visible name.
        db(tx.execute_batch(
            "UPDATE local_archive_aliases AS a
                SET display_name=(SELECT l.name FROM local_leagues l WHERE l.id=a.league_id)
              WHERE EXISTS (
                SELECT 1 FROM local_archive_receipts r
                JOIN local_league_changes c ON c.operation_id=r.operation_id AND c.league_id=r.league_id
                WHERE r.league_id=a.league_id AND r.copy_name IS NULL
                  AND json_extract(c.request,'$.type')='importLeagueArchive'
                  AND json_extract(c.changes,'$.mode')='copy'
                  AND json_type(r.result,'$.leagueName') IS NULL);
             INSERT INTO local_archive_migrations(version) VALUES(8);",
        ))?;
    }
    db(tx.commit())
}

pub(super) struct LocalRecords {
    pub archive: Archive,
    pub ids: BTreeMap<String, String>,
    pub baseline: BTreeMap<String, Content>,
}

/// A returned copy can update its original league. Establish a local common version only where
/// none was recorded. Later exports must keep independent edits visible to an older recipient.
pub(super) fn remember_export(
    conn: &Connection,
    league: &str,
    records: &LocalRecords,
) -> Result<()> {
    let mut write=db(conn.prepare("INSERT INTO local_archive_records(league_id,local_id,lineage,baseline) VALUES (?,?,?,?) ON CONFLICT(league_id,local_id) DO NOTHING"))?;
    for row in &records.archive.records {
        if matches!(
            row.content,
            Content::History { .. } | Content::RosterRun { .. }
        ) {
            continue;
        }
        let local = records.ids.get(&row.lineage).ok_or(INVALID)?;
        let baseline = serde_json::to_string(&row.content).map_err(|_| INVALID)?;
        db(write.execute(params![league, local, row.lineage, baseline]))?;
    }
    Ok(())
}

pub(super) fn read_rows(
    conn: &Connection,
    sql: &str,
    scope: &str,
    mut parse: impl FnMut(&Row<'_>) -> rusqlite::Result<Record>,
) -> Result<Vec<Record>> {
    let mut query = db(conn.prepare(sql))?;
    let mut rows = db(query.query([scope]))?;
    let mut result = Vec::new();
    while let Some(row) = db(rows.next())? {
        if result.len() >= super::model::MAX_RECORDS {
            return Err("ARCHIVE_SIZE: The league has too many records for one archive.".into());
        }
        result.push(db(parse(row))?);
    }
    Ok(result)
}

pub(super) fn read(conn: &Connection, profile: &str, league: &str) -> Result<LocalRecords> {
    snapshot(conn, profile, league, true)
}
pub(super) fn read_metadata(
    conn: &Connection,
    profile: &str,
    league: &str,
) -> Result<LocalRecords> {
    snapshot(conn, profile, league, false)
}
fn snapshot(
    conn: &Connection,
    profile: &str,
    league: &str,
    include_files: bool,
) -> Result<LocalRecords> {
    let version: i64 = db(conn.query_row(
        "SELECT MAX(version) FROM local_domain_migrations",
        [],
        |r| r.get(0),
    ))?;
    // Version 16 adds a device-local retry receipt. Facility records and their history carry the imported changes.
    if version != 18 {
        return Err("ARCHIVE_VERSION: This local league has records this archive format cannot yet represent.".into());
    }
    let (name,active,revision,now):(String,String,i64,String)=db(conn.query_row(
        "SELECT name,season_id,revision,strftime('%Y-%m-%dT%H:%M:%fZ','now') FROM local_leagues WHERE id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND id=?",
        params![profile,league],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional())?.ok_or("ARCHIVE_SCOPE: This league is unavailable in the unlocked profile.")?;
    let count:i64=db(conn.query_row("WITH seasons AS (SELECT id FROM local_seasons WHERE league_id=?1), divisions AS (SELECT id FROM local_divisions WHERE season_id IN seasons), fields AS (SELECT id FROM local_fields WHERE league_id=?1)
        SELECT 1+(SELECT COUNT(*) FROM seasons)+(SELECT COUNT(*) FROM divisions)
        +(SELECT COUNT(*) FROM local_players WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_teams WHERE division_id IN divisions)
        +(SELECT COUNT(*) FROM local_roster_runs WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_locations WHERE league_id=?1)+(SELECT COUNT(*) FROM fields)
        +(SELECT COUNT(*) FROM local_field_subunits WHERE field_id IN fields)+(SELECT COUNT(*) FROM local_practice_slots WHERE league_id=?1)+(SELECT COUNT(*) FROM local_game_slots WHERE league_id=?1)
        +(SELECT COUNT(*) FROM local_blackouts WHERE league_id=?1)+(SELECT COUNT(*) FROM local_league_changes WHERE league_id=?1)+(SELECT COUNT(*) FROM local_archive_history WHERE league_id=?1)
        +(SELECT COUNT(*) FROM local_removed_coaches WHERE league_id=?1)+(SELECT COUNT(*) FROM local_fixture_sources WHERE league_id=?1)+(SELECT COUNT(*) FROM local_operation_receipts WHERE league_id=?1)+(SELECT COUNT(*) FROM local_league_changes WHERE league_id=?1 AND json_extract(request,'$.type') IN ('applyPeople','applyRegistrations','applyScheduleFile'))+(SELECT COUNT(*) FROM local_publication_baselines WHERE league_id=?1)+(SELECT COUNT(*) FROM local_schedule_file_jobs WHERE league_id=?1)+(SELECT COUNT(*) FROM local_schedule_file_keys WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_coaches WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_practice_preferences WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_practice_exceptions WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_practice_lighting WHERE league_id=?1)+(SELECT COUNT(*) FROM local_permits WHERE league_id=?1)+(SELECT COUNT(*) FROM local_games WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_practices WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_schedule_runs WHERE league_id=?1)+(SELECT COUNT(*) FROM local_schedule_exceptions WHERE season_id IN seasons)",[league],|r|r.get(0)))?;
    if count > super::model::MAX_RECORDS as i64 {
        return Err("ARCHIVE_SIZE: The league has too many records for one archive.".into());
    }
    let mut mapped = BTreeMap::new();
    let mut baseline = BTreeMap::new();
    let mut q = db(conn
        .prepare("SELECT local_id,lineage,baseline FROM local_archive_records WHERE league_id=?"))?;
    let mut rows = db(q.query([league]))?;
    while let Some(row) = db(rows.next())? {
        let local: String = db(row.get(0))?;
        let mut lineage: String = db(row.get(1))?;
        if let Some(raw) = db(row.get::<_, Option<String>>(2))? {
            let mut content: Content = serde_json::from_str(&raw).map_err(|_| INVALID)?;
            super::model::normalize_exception_history(&mut content)?;
            lineage = content.exception_lineage().unwrap_or(lineage);
            baseline.insert(lineage.clone(), content);
        }
        mapped.insert(local, lineage);
    }
    let map = |id: &str| mapped.get(id).cloned().unwrap_or_else(|| id.to_owned());
    let mut records = vec![Record {
        lineage: league.to_owned(),
        content: Content::League {
            name: name.clone(),
            active_season: map(&active),
        },
    }];
    records.extend(read_rows(
        conn,
        "SELECT id,name,season_year,time_zone,start_date,end_date,status,status_inferred,age_cutoff_mode,age_cutoff_month,age_cutoff_day FROM local_seasons WHERE league_id=?",
        league,
        |r| {
            Ok(Record {
                lineage: r.get(0)?,
                content: Content::Season {
                    lifecycle:Some(super::lifecycle::Lifecycle{status:r.get(6)?,inferred:r.get(7)?,cutoff_mode:r.get(8)?,cutoff_month:r.get(9)?,cutoff_day:r.get(10)?}),
                    league: map(league),
                    name: r.get(1)?,
                    year: r.get(2)?,
                    settings: match (r.get::<_,Option<String>>(3)?,r.get::<_,Option<String>>(4)?,r.get::<_,Option<String>>(5)?) {
                        (None,None,None)=>None,(zone,start,end)=>Some(serde_json::json!({"timeZone":zone,"startDate":start,"endDate":end})),
                    },
                },
            })
        },
    )?);
    records.extend(read_rows(conn,"SELECT d.id,d.season_id,d.name,d.roster_limits,d.min_age,d.max_age,d.gender_policy,d.birthdate_start,d.birthdate_end,d.practices_per_week,d.practice_only,d.practice_minutes,d.practice_pairs,d.import_aliases FROM local_divisions d JOIN local_seasons s ON s.id=d.season_id WHERE s.league_id=?",league,|r|{
        let band=serde_json::json!({"minAge":r.get::<_,Option<u8>>(4)?,"maxAge":r.get::<_,Option<u8>>(5)?,"genderPolicy":r.get::<_,Option<String>>(6)?,"birthdateStart":r.get::<_,Option<String>>(7)?,"birthdateEnd":r.get::<_,Option<String>>(8)?});
        let configured=band.as_object().is_some_and(|fields|fields.values().any(|value|!value.is_null()));
        Ok(Record{lineage:r.get(0)?,content:Content::Division{season:map(&r.get::<_,String>(1)?),name:r.get(2)?,import_aliases:serde_json::from_value(json(r.get(13)?)?).map_err(|e|rusqlite::Error::FromSqlConversionFailure(13,rusqlite::types::Type::Text,Box::new(e)))?,roster_limits:r.get::<_,Option<String>>(3)?.map(json).transpose()?,eligibility:configured.then_some(band),schedule_rules:Some(super::model::ScheduleRules{practices_per_week:r.get(9)?,practice_only:r.get(10)?,practice_minutes:r.get(11)?,practice_pairs:serde_json::from_value(json(r.get(12)?)?).map_err(|e|rusqlite::Error::FromSqlConversionFailure(12,rusqlite::types::Type::Text,Box::new(e)))?})}})
    })?);
    records.extend(read_rows(conn,"SELECT p.id,p.season_id,p.division_id,p.external_id,p.attributes,p.modified_by,p.modified_at,p.rating,p.age_exception_division FROM local_players p JOIN local_seasons s ON s.id=p.season_id WHERE s.league_id=?",league,|r|Ok(Record{lineage:r.get(0)?,content:Content::Player{age_exception_division:r.get::<_,Option<String>>(8)?.map(|v|map(&v)),season:map(&r.get::<_,String>(1)?),division:r.get::<_,Option<String>>(2)?.map(|v|map(&v)),external_id:r.get(3)?,attributes:json(r.get(4)?)?,modified_by:r.get(5)?,modified_at:r.get(6)?,rating:r.get(7)?}}))?);
    records.extend(super::people::read(conn, league, &map)?);
    records.extend(super::dated_practice::read(conn, league, &map)?);
    records.extend(super::operations::read(conn, league, &map)?);
    records.extend(super::operations::historical_games::read(
        conn, league, &map,
    )?);
    records.extend(super::operations::facilities::read(conn, league, &map)?);
    records.extend(super::operations::removed_coach::read(conn, league, &map)?);
    records.extend(super::operations::read_fixture_sources(conn, league, &map)?);
    records.extend(super::preferences::read(conn, league, &map)?);
    let mut members = db(
        conn.prepare("SELECT player_id FROM local_team_members WHERE team_id=? ORDER BY position")
    )?;
    records.extend(read_rows(conn,"SELECT t.id,t.division_id,t.name,t.locked,t.is_external FROM local_teams t JOIN local_divisions d ON d.id=t.division_id JOIN local_seasons s ON s.id=d.season_id WHERE s.league_id=?",league,|r|{
        let id:String=r.get(0)?;
        let players=members.query_map([&id],|m|Ok(map(&m.get::<_,String>(0)?)))?.collect::<rusqlite::Result<_>>()?;
        let staff=super::people::staff(conn,&id,&map)?;
        Ok(Record{lineage:id,content:Content::Team{external:r.get(4)?,staff,division:map(&r.get::<_,String>(1)?),name:r.get(2)?,locked:r.get(3)?,players}})
    })?);
    records.extend(read_rows(conn,"SELECT rr.id,rr.season_id,rr.division_id,rr.revision,rr.snapshot,rr.diagnostics FROM local_roster_runs rr JOIN local_seasons s ON s.id=rr.season_id WHERE s.league_id=?",league,|r|{
        let mut snap=json(r.get(4)?)?;let mut details=r.get::<_,Option<String>>(5)?.map(json).transpose()?;
        history::remap(&mut snap,&map);
        if let Some(ref mut v)=details{history::remap(v,&map);}
        Ok(Record{lineage:r.get(0)?,content:Content::RosterRun{season:map(&r.get::<_,String>(1)?),division:map(&r.get::<_,String>(2)?),revision:r.get(3)?,snapshot:snap,diagnostics:details}})
    })?);
    let shared = super::shared::read(conn, league, &map)?;
    for (table, registry) in [
        ("local_locations", true),
        ("local_fields", true),
        ("local_practice_slots", false),
        ("local_game_slots", false),
        ("local_blackouts", false),
    ] {
        let season_column = if registry { "NULL" } else { "season_id" };
        let sql = format!("SELECT id,{season_column},data FROM {table} WHERE league_id=?");
        records.extend(read_rows(conn, &sql, league, |r| {
            let mut data = json(r.get(2)?)?;
            history::remap(&mut data, &map);
            Ok(Record {
                lineage: r.get(0)?,
                content: Content::Facility {
                    sharing: shared.get(&r.get::<_, String>(0)?).cloned(),
                    season: r.get::<_, Option<String>>(1)?.map(|id| map(&id)),
                    data,
                },
            })
        })?);
    }
    records.extend(read_rows(conn,"SELECT u.id,u.field_id,u.label,u.active,u.effective_to FROM local_field_subunits u JOIN local_fields f ON f.id=u.field_id WHERE f.league_id=?",league,|r|Ok(Record{lineage:r.get(0)?,content:Content::Subfield{field:map(&r.get::<_,String>(1)?),label:r.get(2)?,active:r.get(3)?,effective_to:r.get(4)?}}))?);
    super::permits::read(conn, league, &map, &mut records)?;
    super::publication::archive_read(conn, league, &map, &mut records)?;
    super::schedule_files::read(conn, league, &map, &mut records)?;
    super::schedule::read(conn, league, revision, &map, &baseline, &mut records)?;
    let mut versions=db(conn.prepare("SELECT lineage,before_content,after_content FROM local_archive_versions WHERE league_id=? AND operation_id=? AND json_extract(after_content,'$.kind') NOT IN ('history','rosterRun','publication','operationReceipt') ORDER BY lineage"))?;
    records.extend(read_rows(conn,"SELECT operation_id,profile_id,revision,created_at,CASE WHEN json_extract(request,'$.type')='changeSchedule' THEN 'changeSchedule.' || json_extract(request,'$.edit.type') ELSE json_extract(request,'$.type') END,changes FROM local_league_changes WHERE league_id=?",league,|r|{
        let mut changes=json(r.get(5)?)?;
        if r.get::<_,String>(4)?=="importLeagueArchive" {
            let list=versions.query_map(params![league,r.get::<_,String>(0)?],|row|Ok(serde_json::json!({"lineage":row.get::<_,String>(0)?,"before":row.get::<_,Option<String>>(1)?.map(json).transpose()?,"after":json(row.get(2)?)?})))?.collect::<rusqlite::Result<Vec<Value>>>()?;
            changes["versions"]=Value::Array(list);
        } else {history::remap_change(&r.get::<_,String>(4)?,&mut changes,&map);}
        Ok(Record{lineage:r.get(0)?,content:Content::History{league:map(league),actor:r.get(1)?,revision:r.get(2)?,occurred:r.get(3)?,action:r.get(4)?,changes}})
    })?);
    let mut ids = BTreeMap::new();
    for record in &mut records {
        let local = record.lineage.clone();
        record.lineage = record
            .content
            .exception_lineage()
            .unwrap_or_else(|| map(&local));
        ids.insert(record.lineage.clone(), local);
    }
    let mut q =
        db(conn.prepare("SELECT lineage,content FROM local_archive_history WHERE league_id=?"))?;
    let mut rows = db(q.query([league]))?;
    while let Some(r) = db(rows.next())? {
        records.push(Record {
            lineage: db(r.get(0))?,
            content: serde_json::from_str(&db(r.get::<_, String>(1))?).map_err(|_| INVALID)?,
        });
    }
    for row in &mut records {
        super::model::normalize_exception_history(&mut row.content)?;
    }
    // Absence on its own never deletes a receiving copy's data. Keep only explicit changes to
    // previously saved placements or closures, including a reviewed native restore or file import.
    let mut tombstones = BTreeMap::new();
    for record in &records {
        let Content::History {
            action,
            occurred,
            revision,
            changes,
            ..
        } = &record.content
        else {
            continue;
        };
        let when = chrono::DateTime::parse_from_rfc3339(occurred).map_err(|_| INVALID)?;
        let order = (when, *revision, record.lineage.clone());
        let mut remember = |lineage: &str, content: Content| {
            if !ids.contains_key(lineage) {
                let retained = tombstones
                    .entry(lineage.to_owned())
                    .or_insert_with(|| (order.clone(), content.clone()));
                if order > retained.0 {
                    *retained = (order.clone(), content);
                }
            }
        };
        match action.as_str() {
            "changeSchedule.apply" => {
                let booked = changes["after"]["assignments"]
                    .as_array()
                    .ok_or(INVALID)?
                    .iter()
                    .filter_map(|v| v["id"].as_str())
                    .collect::<std::collections::HashSet<_>>();
                for assignment in changes["before"]["assignments"].as_array().ok_or(INVALID)? {
                    let id = assignment["id"].as_str().ok_or(INVALID)?;
                    if !booked.contains(id) {
                        remember(
                            id,
                            Content::RemovedFixture {
                                season: changes["seasonId"].as_str().ok_or(INVALID)?.into(),
                                schedule_kind: changes["kind"].as_str().ok_or(INVALID)?.into(),
                                before: assignment.clone(),
                            },
                        );
                    }
                }
            }
            "removeBlackout" => {
                let id = changes["before"]["id"].as_str().ok_or(INVALID)?;
                remember(
                    id,
                    Content::RemovedBlackout {
                        season: changes["seasonId"].as_str().ok_or(INVALID)?.into(),
                        before: changes["before"].clone(),
                    },
                );
            }
            "restoreLocalVersion" | "importLeagueArchive" => {
                for version in changes["versions"].as_array().ok_or(INVALID)? {
                    if matches!(
                        version["after"]["kind"].as_str(),
                        Some("removedFixture" | "removedBlackout")
                    ) {
                        remember(
                            version["lineage"].as_str().ok_or(INVALID)?,
                            serde_json::from_value(version["after"].clone())
                                .map_err(|_| INVALID)?,
                        );
                    }
                }
            }
            _ => (),
        }
    }
    for (local, lineage) in &mapped {
        ids.entry(lineage.clone()).or_insert_with(|| local.clone());
    }
    if records.len() + tombstones.len() > super::model::MAX_RECORDS {
        return Err("ARCHIVE_SIZE: The league has too many records for one archive.".into());
    }
    records.extend(tombstones.into_iter().map(|(lineage, (_, content))| {
        ids.entry(lineage.clone())
            .or_insert_with(|| lineage.clone());
        Record { lineage, content }
    }));
    let mut q = db(conn.prepare("SELECT actor,name FROM local_archive_actors WHERE league_id=?"))?;
    let actors = db(db(q.query_map([league], |r| Ok((r.get(0)?, r.get(1)?))))?
        .collect::<rusqlite::Result<BTreeMap<String, String>>>())?;
    let blobs = if include_files {
        super::permits::load_blobs(conn, league, &records)?
    } else {
        BTreeMap::new()
    };
    let archive = Archive::build(
        map(league),
        Source {
            league_name: name,
            revision,
            exported_at: now,
            application_version: env!("CARGO_PKG_VERSION").to_owned(),
            actors,
        },
        records,
        blobs,
        include_files,
    )?;
    Ok(LocalRecords {
        archive,
        ids,
        baseline,
    })
}
