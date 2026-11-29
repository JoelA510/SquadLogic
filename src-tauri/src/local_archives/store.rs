use super::{
    history,
    model::{Archive, Content, Record, Result, Source, INVALID},
};
use rusqlite::{params, Connection, OptionalExtension, Row};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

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
       1|2=>(),
       _=>return Err("ARCHIVE_VERSION: A newer desktop application is required for the archive history.".into()),
    }
    if version < 2 {
        db(tx.execute_batch("CREATE TABLE local_archive_actors(league_id TEXT NOT NULL REFERENCES local_leagues(id), actor TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(league_id,actor)); INSERT INTO local_archive_migrations(version) VALUES(2);"))?;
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
    let version: i64 = db(conn.query_row(
        "SELECT MAX(version) FROM local_domain_migrations",
        [],
        |r| r.get(0),
    ))?;
    if version != 5 {
        return Err("ARCHIVE_VERSION: This local league has records this archive format cannot yet represent.".into());
    }
    let (name,active,revision,now):(String,String,i64,String)=db(conn.query_row(
        "SELECT name,season_id,revision,strftime('%Y-%m-%dT%H:%M:%fZ','now') FROM local_leagues WHERE owner_id=? AND id=?",
        params![profile,league],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional())?.ok_or("ARCHIVE_SCOPE: This league is unavailable in the unlocked profile.")?;
    let count:i64=db(conn.query_row("WITH seasons AS (SELECT id FROM local_seasons WHERE league_id=?1), divisions AS (SELECT id FROM local_divisions WHERE season_id IN seasons), fields AS (SELECT id FROM local_fields WHERE league_id=?1)
        SELECT 1+(SELECT COUNT(*) FROM seasons)+(SELECT COUNT(*) FROM divisions)
        +(SELECT COUNT(*) FROM local_players WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_teams WHERE division_id IN divisions)
        +(SELECT COUNT(*) FROM local_roster_runs WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_locations WHERE league_id=?1)+(SELECT COUNT(*) FROM fields)
        +(SELECT COUNT(*) FROM local_field_subunits WHERE field_id IN fields)+(SELECT COUNT(*) FROM local_practice_slots WHERE league_id=?1)+(SELECT COUNT(*) FROM local_game_slots WHERE league_id=?1)
        +(SELECT COUNT(*) FROM local_blackouts WHERE league_id=?1)+(SELECT COUNT(*) FROM local_league_changes WHERE league_id=?1)+(SELECT COUNT(*) FROM local_archive_history WHERE league_id=?1)
        +(SELECT COUNT(*) FROM local_games WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_practices WHERE season_id IN seasons)+(SELECT COUNT(*) FROM local_schedule_runs WHERE league_id=?1)+(SELECT COUNT(*) FROM local_schedule_exceptions WHERE season_id IN seasons)",[league],|r|r.get(0)))?;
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
            let content: Content = serde_json::from_str(&raw).map_err(|_| INVALID)?;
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
        "SELECT id,name,season_year,time_zone,start_date,end_date FROM local_seasons WHERE league_id=?",
        league,
        |r| {
            Ok(Record {
                lineage: r.get(0)?,
                content: Content::Season {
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
    records.extend(read_rows(conn,"SELECT d.id,d.season_id,d.name,d.roster_limits,d.min_age,d.max_age,d.gender_policy,d.birthdate_start,d.birthdate_end,d.practices_per_week,d.practice_only FROM local_divisions d JOIN local_seasons s ON s.id=d.season_id WHERE s.league_id=?",league,|r|{
        let band=serde_json::json!({"minAge":r.get::<_,Option<u8>>(4)?,"maxAge":r.get::<_,Option<u8>>(5)?,"genderPolicy":r.get::<_,Option<String>>(6)?,"birthdateStart":r.get::<_,Option<String>>(7)?,"birthdateEnd":r.get::<_,Option<String>>(8)?});
        let configured=band.as_object().is_some_and(|fields|fields.values().any(|value|!value.is_null()));
        Ok(Record{lineage:r.get(0)?,content:Content::Division{season:map(&r.get::<_,String>(1)?),name:r.get(2)?,roster_limits:r.get::<_,Option<String>>(3)?.map(json).transpose()?,eligibility:configured.then_some(band),schedule_rules:Some(super::model::ScheduleRules{practices_per_week:r.get(9)?,practice_only:r.get(10)?})}})
    })?);
    records.extend(read_rows(conn,"SELECT p.id,p.season_id,p.division_id,p.external_id,p.attributes,p.modified_by,p.modified_at FROM local_players p JOIN local_seasons s ON s.id=p.season_id WHERE s.league_id=?",league,|r|Ok(Record{lineage:r.get(0)?,content:Content::Player{season:map(&r.get::<_,String>(1)?),division:r.get::<_,Option<String>>(2)?.map(|v|map(&v)),external_id:r.get(3)?,attributes:json(r.get(4)?)?,modified_by:r.get(5)?,modified_at:r.get(6)?}}))?);
    let mut members = db(
        conn.prepare("SELECT player_id FROM local_team_members WHERE team_id=? ORDER BY position")
    )?;
    records.extend(read_rows(conn,"SELECT t.id,t.division_id,t.name,t.locked FROM local_teams t JOIN local_divisions d ON d.id=t.division_id JOIN local_seasons s ON s.id=d.season_id WHERE s.league_id=?",league,|r|{
        let id:String=r.get(0)?;
        let players=members.query_map([&id],|m|Ok(map(&m.get::<_,String>(0)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(Record{lineage:id,content:Content::Team{division:map(&r.get::<_,String>(1)?),name:r.get(2)?,locked:r.get(3)?,players}})
    })?);
    records.extend(read_rows(conn,"SELECT rr.id,rr.season_id,rr.division_id,rr.revision,rr.snapshot,rr.diagnostics FROM local_roster_runs rr JOIN local_seasons s ON s.id=rr.season_id WHERE s.league_id=?",league,|r|{
        let mut snap=json(r.get(4)?)?;let mut details=r.get::<_,Option<String>>(5)?.map(json).transpose()?;
        history::remap(&mut snap,&map);
        if let Some(ref mut v)=details{history::remap(v,&map);}
        Ok(Record{lineage:r.get(0)?,content:Content::RosterRun{season:map(&r.get::<_,String>(1)?),division:map(&r.get::<_,String>(2)?),revision:r.get(3)?,snapshot:snap,diagnostics:details}})
    })?);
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
                    season: r.get::<_, Option<String>>(1)?.map(|id| map(&id)),
                    data,
                },
            })
        })?);
    }
    records.extend(read_rows(conn,"SELECT u.id,u.field_id,u.label,u.active FROM local_field_subunits u JOIN local_fields f ON f.id=u.field_id WHERE f.league_id=?",league,|r|Ok(Record{lineage:r.get(0)?,content:Content::Subfield{field:map(&r.get::<_,String>(1)?),label:r.get(2)?,active:r.get(3)?}}))?);
    super::schedule::read(conn, league, revision, &map, &baseline, &mut records)?;
    let mut versions=db(conn.prepare("SELECT lineage,before_content,after_content FROM local_archive_versions WHERE league_id=? AND operation_id=? AND json_extract(after_content,'$.kind') NOT IN ('history','rosterRun') ORDER BY lineage"))?;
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
    let mut removals = BTreeMap::new();
    for row in &records {
        if let Content::History {
            action,
            occurred,
            changes,
            ..
        } = &row.content
        {
            if action != "removeBlackout" {
                continue;
            }
            let removed = changes["before"]["id"].as_str().ok_or(INVALID)?;
            if ids.contains_key(removed) {
                continue;
            }
            if removals
                .get(removed)
                .is_none_or(|(when, _, _): &(&str, &str, &Value)| *when < occurred.as_str())
            {
                removals.insert(
                    removed,
                    (
                        occurred.as_str(),
                        changes["seasonId"].as_str().ok_or(INVALID)?,
                        &changes["before"],
                    ),
                );
            }
        }
    }
    let inverse: BTreeMap<_, _> = mapped
        .iter()
        .map(|(local, lineage)| (lineage.as_str(), local.as_str()))
        .collect();
    for (&lineage, &id) in &inverse {
        ids.entry(lineage.to_owned())
            .or_insert_with(|| id.to_owned());
    }
    let removed: Vec<_> = removals
        .into_iter()
        .map(|(id, (_, season, before))| {
            ids.insert(
                id.to_owned(),
                inverse.get(id).copied().unwrap_or(id).to_owned(),
            );
            Record {
                lineage: id.to_owned(),
                content: Content::RemovedBlackout {
                    season: season.to_owned(),
                    before: before.clone(),
                },
            }
        })
        .collect();
    if records.len() + removed.len() > super::model::MAX_RECORDS {
        return Err("ARCHIVE_SIZE: The league has too many records for one archive.".into());
    }
    records.extend(removed);
    // Absence alone cannot authorize deletion: only a fixture this copy previously shared
    // can have a portable removal. A first export never claims unrelated recipient fixtures.
    let present: BTreeSet<_> = records.iter().map(|r| r.lineage.as_str()).collect();
    let removed_fixtures: Vec<_> = baseline
        .iter()
        .filter_map(|(id, content)| {
            if present.contains(id.as_str()) {
                return None;
            }
            let removed = match content {
                Content::Schedule { season, data }
                    if matches!(data.kind(), "game" | "practice") =>
                {
                    Content::RemovedFixture {
                        season: season.clone(),
                        before: data.clone(),
                    }
                }
                Content::RemovedFixture { .. } => content.clone(),
                _ => return None,
            };
            Some(Record {
                lineage: id.clone(),
                content: removed,
            })
        })
        .collect();
    records.extend(removed_fixtures);
    let mut q = db(conn.prepare("SELECT actor,name FROM local_archive_actors WHERE league_id=?"))?;
    let actors = db(db(q.query_map([league], |r| Ok((r.get(0)?, r.get(1)?))))?
        .collect::<rusqlite::Result<BTreeMap<String, String>>>())?;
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
    )?;
    Ok(LocalRecords {
        archive,
        ids,
        baseline,
    })
}
