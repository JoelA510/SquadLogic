use super::super::{
    model::{text_ok, valid_id, Content, Record, Result, INVALID},
    store::db,
};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PreviousScore {
    home_score: u16,
    away_score: u16,
    created_at: String,
    updated_at: String,
    updated_by: Option<String>,
    score_revision: String,
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PreviousGame {
    home_team: Option<String>,
    away_team: Option<String>,
    division_label: Option<String>,
    game_slot: Option<String>,
    slot: Option<String>,
    field: Option<String>,
    week: Option<i16>,
    start: Option<String>,
    end: Option<String>,
    assignment_source: Option<String>,
    external_ref: Option<String>,
    import_job_id: Option<String>,
    published: bool,
    published_at: Option<String>,
    published_by: Option<String>,
    created_at: String,
    updated_at: String,
    score: Option<PreviousScore>,
}
fn stamp(s: &str) -> bool {
    s.len() <= 64 && chrono::DateTime::parse_from_rfc3339(s).is_ok()
}
fn same_instant(a: Option<&str>, b: Option<&str>) -> bool {
    a.zip(b).is_some_and(|(a, b)| {
        chrono::DateTime::parse_from_rfc3339(a)
            .ok()
            .zip(chrono::DateTime::parse_from_rfc3339(b).ok())
            .is_some_and(|(a, b)| a == b)
    })
}
impl PreviousGame {
    pub fn actors(&self) -> impl Iterator<Item = &str> {
        self.published_by
            .as_deref()
            .into_iter()
            .chain(self.score.as_ref().and_then(|s| s.updated_by.as_deref()))
    }
    pub fn matches_external(&self, reference: Option<&str>) -> bool {
        self.external_ref.as_deref() == reference
    }
    fn ids(&self) -> [&Option<String>; 6] {
        [
            &self.home_team,
            &self.away_team,
            &self.game_slot,
            &self.slot,
            &self.field,
            &self.import_job_id,
        ]
    }
    pub fn references(&self, f: &mut impl FnMut(&str)) {
        for v in self.ids().into_iter().filter_map(|v| v.as_deref()) {
            f(v);
        }
    }
    fn mapped(&self, f: &impl Fn(&str) -> String) -> Self {
        let mut r = self.clone();
        for v in [
            &mut r.home_team,
            &mut r.away_team,
            &mut r.game_slot,
            &mut r.slot,
            &mut r.field,
            &mut r.import_job_id,
        ]
        .into_iter()
        .flatten()
        {
            *v = f(v);
        }
        r
    }
    pub fn validate(&self) -> Result<()> {
        let ok = self.ids().iter().all(|v| v.as_deref().is_none_or(valid_id))
            && self.published_by.as_deref().is_none_or(valid_id)
            && self
                .home_team
                .as_ref()
                .zip(self.away_team.as_ref())
                .is_none_or(|(a, b)| a != b)
            && self
                .division_label
                .as_deref()
                .is_none_or(|v| text_ok(v, 160))
            && self.external_ref.as_deref().is_none_or(|v| text_ok(v, 256))
            && self
                .assignment_source
                .as_deref()
                .is_none_or(|s| matches!(s, "manual" | "auto"))
            && stamp(&self.created_at)
            && stamp(&self.updated_at)
            && [&self.start, &self.end, &self.published_at]
                .iter()
                .all(|t| t.as_deref().is_none_or(stamp))
            && self.score.as_ref().is_none_or(|s| {
                s.home_score <= i16::MAX as u16
                    && s.away_score <= i16::MAX as u16
                    && valid_id(&s.score_revision)
                    && s.updated_by.as_deref().is_none_or(valid_id)
                    && stamp(&s.created_at)
                    && stamp(&s.updated_at)
                    && self.home_team.is_some()
                    && self.away_team.is_some()
            });
        if ok {
            Ok(())
        } else {
            Err(INVALID.into())
        }
    }
    pub fn visible_match(&self, live: &super::super::schedule::Entry, id: &str) -> bool {
        let Some(v) = live.assignment(id) else {
            return false;
        };
        v["homeTeamId"].as_str() == self.home_team.as_deref()
            && v["awayTeamId"].as_str() == self.away_team.as_deref()
            && v["slotId"].as_str() == self.game_slot.as_deref().or(self.slot.as_deref())
            && v["weekIndex"].as_i64() == self.week.map(i64::from)
            && v["published"] == self.published
            && same_instant(self.start.as_deref(), v["start"].as_str())
            && same_instant(self.end.as_deref(), v["end"].as_str())
            && self
                .score
                .as_ref()
                .map(|s| json!({"homeScore":s.home_score,"awayScore":s.away_score}))
                .unwrap_or(Value::Null)
                == v["score"]
    }
    pub fn graph(&self, season: &str, run: &str, rows: &BTreeMap<&str, &Content>) -> Result<bool> {
        self.validate()?;
        let ref_ok = |id: &Option<String>, expected: &str| {
            id.as_deref().and_then(|s|rows.get(s)).is_none_or(|r|match r{
            Content::Team{division,..} if expected=="team"=>matches!(rows.get(division.as_str()),Some(Content::Division{season:owned,..}) if owned==season),
            Content::Facility{data,season:owner,sharing} if data["kind"]==expected=>owner.as_deref().is_none_or(|s|s==season)||sharing.as_ref().is_some_and(|s|s.contains(season)),
            Content::RemovedFacility{before,..}=>before["kind"]==expected,
            _=>false,
        })
        };
        Ok(
            matches!(rows.get(run),Some(Content::OperationReceipt{season:Some(s),receipt}) if s==season && super::scheduler::scope(receipt)==Some("game"))
                && ref_ok(&self.home_team, "team")
                && ref_ok(&self.away_team, "team")
                && ref_ok(&self.field, "field")
                && ref_ok(&self.game_slot, "gameSlot")
                && ref_ok(&self.slot, "gameSlot"),
        )
    }
}
pub fn version_id(fixture: &str, run: &str) -> String {
    super::super::schedule::exception_id(fixture, &format!("prior-game-version/{run}"))
}
pub fn promote(
    conn: &Connection,
    league: &str,
    fixture: &str,
    old_run: &str,
    local_fixture: &str,
    planned_alias: Option<&String>,
) -> Result<()> {
    let lineage = version_id(fixture, old_run);
    let existing: Option<String> = db(conn
        .query_row(
            "SELECT local_id FROM local_archive_records WHERE league_id=? AND lineage=?",
            params![league, lineage],
            |r| r.get(0),
        )
        .optional())?;
    let alias = existing
        .or_else(|| planned_alias.cloned())
        .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
    let moved=db(conn.execute("UPDATE local_historical_game_assignments SET id=?1,original_fixture_id=?2 WHERE id=?2 AND league_id=?3 AND original_fixture_id IS NULL",params![alias,local_fixture,league]))?;
    if moved != 1 {
        return Err(INVALID.into());
    }
    db(conn.execute("INSERT INTO local_archive_records(league_id,local_id,lineage,baseline) VALUES (?,?,?,NULL) ON CONFLICT(league_id,lineage) DO NOTHING",params![league,alias,lineage]))?;
    Ok(())
}
pub fn later_run(
    archive: &super::super::model::Archive,
    current: &BTreeMap<&str, &Content>,
    fixture: &str,
    old: &str,
) -> bool {
    let source = super::fixture_source_id(fixture);
    let Some(Content::FixtureSource { run: new, .. }) = archive
        .records
        .iter()
        .find(|r| r.lineage == source)
        .map(|r| &r.content)
    else {
        return false;
    };
    if new == old {
        return false;
    }
    let Some(Content::OperationReceipt { receipt: next, .. }) = archive
        .records
        .iter()
        .find(|r| &r.lineage == new)
        .map(|r| &r.content)
    else {
        return false;
    };
    let Some(Content::OperationReceipt {
        receipt: earlier, ..
    }) = current.get(old).copied()
    else {
        return false;
    };
    if next.status != super::Terminal::Completed || super::scheduler::scope(next) != Some("game") {
        return false;
    }
    if earlier.status != super::Terminal::Completed {
        return true;
    }
    let time = |s: &Option<String>| {
        s.as_deref()
            .and_then(|v| chrono::DateTime::parse_from_rfc3339(v).ok())
    };
    match (
        time(&next.completed_at),
        time(&earlier.completed_at),
        time(&next.created_at),
        time(&earlier.created_at),
    ) {
        (Some(n), Some(o), Some(nc), Some(oc)) => (n, nc, new.as_str()) > (o, oc, old),
        _ => false,
    }
}
pub fn read(conn: &Connection, league: &str, map: &impl Fn(&str) -> String) -> Result<Vec<Record>> {
    let mut q = db(conn.prepare(
        "SELECT id,season_id,run_id,game,original_fixture_id FROM local_historical_game_assignments WHERE league_id=?",
    ))?;
    let mut rows = db(q.query([league]))?;
    let mut result = vec![];
    while let Some(row) = db(rows.next())? {
        let data: PreviousGame =
            serde_json::from_str(&db(row.get::<_, String>(3))?).map_err(|_| INVALID)?;
        result.push(Record {
            lineage: db(row.get(0))?,
            content: Content::HistoricalGame {
                original_fixture: db(row.get::<_, Option<String>>(4))?.map(|k| map(&k)),
                season: map(&db(row.get::<_, String>(1))?),
                run: map(&db(row.get::<_, String>(2))?),
                data: data.mapped(map),
            },
        });
    }
    Ok(result)
}
pub fn write(
    conn: &Connection,
    id: &str,
    league: &str,
    season: &str,
    run: &str,
    data: &PreviousGame,
    original_fixture: Option<&str>,
    local: &impl Fn(&str) -> String,
    retire: bool,
) -> Result<()> {
    let mapped = data.mapped(local);
    if retire {
        let source:Option<String>=db(conn.query_row("SELECT run_id FROM local_fixture_sources WHERE league_id=? AND season_id=? AND fixture_id=?",params![league,season,id],|r|r.get(0)).optional())?;
        if source.as_deref() != Some(run) {
            return Err("ARCHIVE_LOCKED: The current game has a different or unrecorded original run. Keep the current schedule.".into());
        }
        let stored:Option<Option<String>>=db(conn.query_row("SELECT external_ref FROM local_schedule_file_keys WHERE season_id=? AND fixture_id=?",params![season,id],|r|r.get(0)).optional())?;
        if stored.is_some_and(|v| !mapped.matches_external(v.as_deref())) {
            return Err(
                "ARCHIVE_CONFLICT: The current external match reference has changed.".into(),
            );
        }
        db(conn.execute(
            "DELETE FROM local_schedule_file_keys WHERE season_id=? AND fixture_id=?",
            params![season, id],
        ))?;
        db(conn.execute("DELETE FROM local_scores WHERE game_id=?", [id]))?;
        super::super::apply::wrote(conn.execute(
            "DELETE FROM local_games WHERE id=? AND season_id=?",
            params![id, season],
        ))?;
        db(conn.execute(
            "DELETE FROM local_fixture_sources WHERE league_id=? AND season_id=? AND fixture_id=?",
            params![league, season, id],
        ))?;
    }
    super::super::apply::wrote(conn.execute("INSERT INTO local_historical_game_assignments(id,league_id,season_id,run_id,game,original_fixture_id) VALUES (?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET game=excluded.game WHERE league_id=excluded.league_id AND season_id=excluded.season_id AND run_id=excluded.run_id AND original_fixture_id IS excluded.original_fixture_id AND game=excluded.game",
        params![id,league,season,run,serde_json::to_string(&mapped).map_err(|_|INVALID)?,original_fixture.map(local)]))
}
pub fn page(
    conn: &Connection,
    league: &str,
    season: &str,
    run: &str,
    offset: u32,
    revision: i64,
) -> Result<Value> {
    let scope=db(conn.query_row("SELECT EXISTS(SELECT 1 FROM local_operation_receipts WHERE league_id=? AND season_id=? AND id=? AND json_extract(receipt,'$.outcome.scope')='game')",params![league,season,run],|r|r.get::<_,bool>(0)))?;
    if !scope {
        return Err("ARCHIVE_SCOPE: This game run is unavailable in the selected season.".into());
    }
    let mut q=db(conn.prepare("SELECT id,game,original_fixture_id FROM local_historical_game_assignments WHERE league_id=? AND season_id=? AND run_id=? ORDER BY json_extract(game,'$.start'),id LIMIT 26 OFFSET ?"))?;
    let mut rows = db(q.query(params![league, season, run, offset]))?;
    let mut items = vec![];
    while let Some(row) = db(rows.next())? {
        let data: PreviousGame =
            serde_json::from_str(&db(row.get::<_, String>(1))?).map_err(|_| INVALID)?;
        let label = |key: &Option<String>, sql: &str| -> Result<Option<String>> {
            let Some(key) = key else { return Ok(None) };
            db(conn
                .query_row(sql, params![key, league], |r| r.get(0))
                .optional())
        };
        const TEAM:&str="SELECT t.name FROM local_teams t JOIN local_divisions d ON d.id=t.division_id JOIN local_seasons s ON s.id=d.season_id WHERE t.id=? AND s.league_id=?";
        let home_name = label(&data.home_team, TEAM)?;
        let away_name = label(&data.away_team, TEAM)?;
        let field_name = label(
            &data.field,
            "SELECT name FROM local_fields WHERE id=? AND league_id=?",
        )?;
        items.push(json!({"id":db(row.get::<_,String>(0))?,"originalFixture":db(row.get::<_,Option<String>>(2))?,"game":data,"homeName":home_name,"awayName":away_name,"fieldName":field_name}));
    }
    let more = items.len() > 25;
    items.truncate(25);
    Ok(json!({"revision":revision,"runId":run,"seasonId":season,"games":items,"hasMore":more}))
}
