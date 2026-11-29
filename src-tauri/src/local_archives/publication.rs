use super::{
    model::{text_ok, valid_id, Content, Record, Result, INVALID},
    store::db,
};
use crate::local_vault::LocalVault;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

const SCOPE: &str =
    "PUBLICATION_SCOPE: This baseline is unavailable in the selected league and season.";
const CURRENT_HEADERS: &[&str] = &[
    "Team ID",
    "Team Name",
    "Division",
    "Coaches",
    "Coach Emails",
    "Event Type",
    "Opponent",
    "Role",
    "Start",
    "End",
    "Field",
    "Slot",
    "Notes",
];
const LEGACY_HEADERS: &[&str] = &["Coach Name", "Coach Email", "Assistant Coaches"];

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Document {
    version: u8,
    snapshot_id: String,
    label: String,
    channel: String,
    published_at: String,
    published_by: String,
    notes: Option<String>,
    columns: Vec<String>,
    rows: Vec<BTreeMap<String, String>>,
    digest: String,
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Baseline {
    pub origin_version: i64,
    pub recorded_by: Option<String>,
    pub recorded_at: String,
    pub document: Document,
    pub team_ids: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub field_ids: BTreeMap<String, String>,
}
#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(crate) enum Action {
    List {
        league_id: String,
        season_id: String,
        offset: Option<usize>,
    },
    Read {
        league_id: String,
        season_id: String,
        id: String,
    },
    Record {
        league_id: String,
        season_id: String,
        expected_revision: i64,
        operation_id: String,
        document: Document,
    },
}
impl Document {
    pub(super) fn digest(&self) -> Result<String> {
        let ordered = self
            .rows
            .iter()
            .map(|r| {
                self.columns
                    .iter()
                    .map(|k| r.get(k).map(String::as_str).unwrap_or(""))
                    .collect::<Vec<_>>()
            })
            .collect::<Vec<_>>();
        // publicationDigest in @squadlogic/core hashes JSON.stringify over UTF-16 code units,
        // using the two original FNV-1a seeds. This is a format-compatibility drift check.
        let canonical = serde_json::to_string(&ordered).map_err(|_| INVALID)?;
        let (mut high, mut low) = (2166136261u32, 2166136261u32 ^ 0x5bf03635);
        for unit in canonical.encode_utf16() {
            high = (high ^ u32::from(unit)).wrapping_mul(16777619);
            low = (low ^ u32::from(unit)).wrapping_mul(16777619);
        }
        Ok(format!("{high:08x}{low:08x}"))
    }
    fn validate(&self) -> Result<()> {
        let allowed = |c: &str| CURRENT_HEADERS.contains(&c) || LEGACY_HEADERS.contains(&c);
        if self.version != 1
            || !text_ok(&self.label, 300)
            || !text_ok(&self.snapshot_id, 300)
            || !text_ok(&self.channel, 160)
            || !text_ok(&self.published_by, 160)
            || self.notes.as_deref().is_some_and(|v| !text_ok(v, 1000))
            || self.published_at.len() != 19
            || chrono::NaiveDateTime::parse_from_str(&self.published_at, "%Y-%m-%dT%H:%M:%S")
                .is_err()
            || self.columns.is_empty()
            || self.columns.iter().any(|c| !allowed(c))
            || self.columns.iter().collect::<BTreeSet<_>>().len() != self.columns.len()
        {
            return Err("PUBLICATION_INVALID: Check the publication details, date and supported schedule export columns.".into());
        }
        if self.rows.is_empty() || self.rows.len() > 100_000 {
            return Err(
                "PUBLICATION_SIZE: A baseline must contain between 1 and 100,000 schedule rows."
                    .into(),
            );
        }
        let mut bytes = 0usize;
        for row in &self.rows {
            if row.len() != self.columns.len() || self.columns.iter().any(|c| !row.contains_key(c))
            {
                return Err(
                    "PUBLICATION_INVALID: A published row has missing or unsupported columns."
                        .into(),
                );
            }
            for value in row.values() {
                if value.len() > 8192
                    || value
                        .chars()
                        .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
                {
                    return Err(INVALID.into());
                }
                bytes = bytes.checked_add(value.len()).ok_or(INVALID)?;
            }
            if bytes > 32 * 1024 * 1024 {
                return Err("PUBLICATION_SIZE: Published schedule text exceeds 32 MiB.".into());
            }
        }
        if self.digest != self.digest()? {
            return Err(
                "PUBLICATION_DIGEST: The published rows differ from their recorded digest.".into(),
            );
        }
        Ok(())
    }
}
impl Baseline {
    pub(super) fn label(&self) -> String {
        self.document.label.clone()
    }
    pub(super) fn validate(&self) -> Result<()> {
        self.document.validate()?;
        if self.origin_version < 1
            || self.recorded_by.as_deref().is_some_and(|id| !valid_id(id))
            || chrono::DateTime::parse_from_rfc3339(&self.recorded_at).is_err()
        {
            return Err(INVALID.into());
        }
        for (column, references) in [("Team ID", &self.team_ids), ("Field", &self.field_ids)] {
            let published: BTreeSet<_> = self
                .document
                .rows
                .iter()
                .filter_map(|row| row.get(column))
                .collect();
            let unique: BTreeSet<_> = references.values().collect();
            if unique.len() != references.len()
                || references
                    .iter()
                    .any(|(k, v)| !valid_id(k) || !published.contains(k) || !valid_id(v))
            {
                return Err(INVALID.into());
            }
        }
        Ok(())
    }
    pub(super) fn mapped(&self, map: &impl Fn(&str) -> String) -> Self {
        let mut result = self.clone();
        for id in result
            .team_ids
            .values_mut()
            .chain(result.field_ids.values_mut())
        {
            *id = map(id);
        }
        result
    }
}

pub(super) fn install(db_conn: &Connection) -> Result<()> {
    db(db_conn.execute_batch("CREATE TABLE IF NOT EXISTS local_publication_baselines(
       id TEXT PRIMARY KEY,league_id TEXT NOT NULL REFERENCES local_leagues(id),season_id TEXT,
       local_version INTEGER NOT NULL CHECK(local_version>=1),source TEXT NOT NULL CHECK(source IN('local','archive')),
       baseline TEXT NOT NULL,UNIQUE(league_id,local_version),
       FOREIGN KEY(league_id,season_id) REFERENCES local_seasons(league_id,id));
       CREATE INDEX IF NOT EXISTS local_baselines_season ON local_publication_baselines(league_id,season_id,local_version);"))
}
fn scope(conn: &Connection, actor: &str, league: &str, season: &str) -> Result<i64> {
    if !valid_id(league) || !valid_id(season) {
        return Err(SCOPE.into());
    }
    db(conn.query_row("SELECT l.revision FROM local_leagues l JOIN local_seasons s ON s.league_id=l.id WHERE l.id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?) AND l.id=? AND s.id=?",params![actor,league,season],|r|r.get(0)).optional())?.ok_or_else(||SCOPE.into())
}
pub(super) fn archive_read(
    conn: &Connection,
    league: &str,
    map: &impl Fn(&str) -> String,
    records: &mut Vec<Record>,
) -> Result<()> {
    let mut q = db(conn.prepare(
        "SELECT id,season_id,baseline FROM local_publication_baselines WHERE league_id=?",
    ))?;
    let mut rows = db(q.query([league]))?;
    while let Some(r) = db(rows.next())? {
        let entry: Baseline =
            serde_json::from_str(&db(r.get::<_, String>(2))?).map_err(|_| INVALID)?;
        records.push(Record {
            lineage: db(r.get(0))?,
            content: Content::Publication {
                season: db(r.get::<_, Option<String>>(1))?.as_deref().map(map),
                baseline: entry.mapped(map),
            },
        });
    }
    Ok(())
}
fn next_version(conn: &Connection, league: &str) -> Result<i64> {
    db(conn.query_row(
        "SELECT COALESCE(MAX(local_version),0)+1 FROM local_publication_baselines WHERE league_id=?",
        [league], |row| row.get(0)
    ))
}

fn write(
    conn: &Connection,
    id: &str,
    league: &str,
    season: Option<&str>,
    baseline: &Baseline,
    source: &str,
    version: i64,
) -> Result<()> {
    db(conn.execute("INSERT INTO local_publication_baselines(id,league_id,season_id,local_version,source,baseline) VALUES (?,?,?,?,?,?)",
        params![id,league,season,version,source,serde_json::to_string(baseline).map_err(|_|INVALID)?]))?;
    Ok(())
}
pub(super) fn import(
    conn: &Connection,
    id: &str,
    league: &str,
    season: Option<&str>,
    baseline: &Baseline,
    map: &impl Fn(&str) -> String,
) -> Result<()> {
    let entry = baseline.mapped(map);
    entry.validate()?;
    write(
        conn,
        id,
        league,
        season,
        &entry,
        "archive",
        next_version(conn, league)?,
    )
}
fn previous(
    conn: &Connection,
    op: &str,
    league: &str,
    actor: &str,
    request: &Value,
) -> Result<Option<Value>> {
    let stored:Option<(String,String,String,String)>=db(conn.query_row("SELECT league_id,profile_id,request,result FROM local_league_changes WHERE operation_id=?",[op],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional())?;
    if let Some((l, a, req, receipt)) = stored {
        let req: Value = serde_json::from_str(&req).map_err(|_| INVALID)?;
        if l != league || a != actor || req != *request {
            return Err("CONFLICT: This operation already identifies another publication.".into());
        }
        return serde_json::from_str(&receipt)
            .map(Some)
            .map_err(|_| INVALID.into());
    }
    Ok(None)
}
fn list(
    conn: &Connection,
    league: &str,
    season: &str,
    revision: i64,
    offset: usize,
) -> Result<Value> {
    let mut query = db(conn.prepare(
        "SELECT id, local_version, season_id, source, json_extract(baseline,'$.document.label'),
                json_extract(baseline,'$.document.channel'), json_extract(baseline,'$.document.publishedAt'),
                json_array_length(baseline,'$.document.rows'), json_extract(baseline,'$.document.digest'),
                json_extract(baseline,'$.originVersion')
         FROM local_publication_baselines WHERE league_id=? AND (season_id=? OR season_id IS NULL)
         ORDER BY local_version DESC LIMIT 26 OFFSET ?",
    ))?;
    let mut rows = Vec::new();
    let mut cursor = db(query.query(params![
        league,
        season,
        i64::try_from(offset).map_err(|_| INVALID)?
    ]))?;
    while let Some(row) = db(cursor.next())? {
        rows.push(json!({
            "id": db(row.get::<_,String>(0))?, "version": db(row.get::<_,i64>(1))?,
            "seasonId": db(row.get::<_,Option<String>>(2))?, "source": db(row.get::<_,String>(3))?,
            "label": db(row.get::<_,String>(4))?, "channel": db(row.get::<_,String>(5))?,
            "publishedAt": db(row.get::<_,String>(6))?, "rowCount": db(row.get::<_,i64>(7))?,
            "digest": db(row.get::<_,String>(8))?, "sourceVersion": db(row.get::<_,i64>(9))?
        }));
    }
    let has_more = rows.len() > 25;
    rows.truncate(25);
    Ok(json!({"revision":revision,"baselines":rows,"hasMore":has_more}))
}

fn read(conn: &Connection, league: &str, season: &str, revision: i64, id: &str) -> Result<Value> {
    let (version, source, text): (i64, String, String) = db(conn
        .query_row(
            "SELECT local_version,source,baseline FROM local_publication_baselines
         WHERE league_id=? AND (season_id=? OR season_id IS NULL) AND id=?",
            params![league, season, id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional())?
    .ok_or(SCOPE)?;
    let entry: Baseline = serde_json::from_str(&text).map_err(|_| INVALID)?;
    entry.validate()?;
    Ok(json!({
        "id":id, "revision":revision, "version":version, "sourceVersion":entry.origin_version,
        "document":entry.document, "teamIdMap":entry.team_ids, "fieldIdMap":entry.field_ids,
        "source":source, "recordedAt":entry.recorded_at, "recordedBy":entry.recorded_by
    }))
}

// Preserve published cells. A typed side map lets comparisons follow records rekeyed by an
// independent copy; a literal field name or a removed team needs no fabricated destination.
fn published_references(
    tx: &Connection,
    document: &Document,
    column: &str,
    query: &str,
    scope: &str,
) -> Result<BTreeMap<String, String>> {
    let mut references = BTreeMap::new();
    let mut find = db(tx.prepare(query))?;
    for id in document
        .rows
        .iter()
        .filter_map(|row| row.get(column))
        .collect::<BTreeSet<_>>()
    {
        if valid_id(id) && db(find.exists(params![id, scope]))? {
            references.insert(id.clone(), id.clone());
        }
    }
    Ok(references)
}

fn record(
    conn: &mut Connection,
    actor: &str,
    league: &str,
    season: &str,
    revision: i64,
    operation: &str,
    mut document: Document,
) -> Result<Value> {
    if !valid_id(operation) {
        return Err(INVALID.into());
    }
    document.published_by = actor.to_owned();
    document.validate()?;
    let hash = Sha256::digest(serde_json::to_vec(&document).map_err(|_| INVALID)?);
    let request = json!({"type":"recordPublicationBaseline","seasonId":season,"documentHash":format!("{hash:x}")});
    let tx = db(conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate))?;
    if let Some(receipt) = previous(&tx, operation, league, actor, &request)? {
        return Ok(receipt);
    }
    crate::local_domain::editable_profile_season(&tx, actor, league, revision, Some(season))?;
    let duplicate = db(tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_publication_baselines
          WHERE league_id=? AND json_extract(baseline,'$.document.snapshotId')=?)",
        params![league, document.snapshot_id],
        |r| r.get::<_, bool>(0),
    ))?;
    if duplicate {
        return Err("PUBLICATION_CONFLICT: A publication already uses this snapshot name. Choose a different name.".into());
    }
    let team_ids=published_references(&tx,&document,"Team ID",
        "SELECT 1 FROM local_teams t JOIN local_divisions d ON d.id=t.division_id WHERE t.id=? AND d.season_id=?", season)?;
    let field_ids = published_references(
        &tx,
        &document,
        "Field",
        "SELECT 1 FROM local_fields WHERE id=? AND league_id=?",
        league,
    )?;
    let at: String = db(
        tx.query_row("SELECT strftime('%Y-%m-%dT%H:%M:%fZ','now')", [], |r| {
            r.get(0)
        }),
    )?;
    let version = next_version(&tx, league)?;
    let entry = Baseline {
        origin_version: version,
        recorded_by: Some(actor.to_owned()),
        recorded_at: at,
        document,
        team_ids,
        field_ids,
    };
    let id = Uuid::new_v4().to_string();
    write(&tx, &id, league, Some(season), &entry, "local", version)?;
    let revision = revision.checked_add(1).ok_or(INVALID)?;
    let result = json!({"id":id,"version":version,"revision":revision,"digest":entry.document.digest,"rowCount":entry.document.rows.len()});
    let changes = json!({"entityId":id,"seasonId":season,"after":{"label":entry.document.label,"version":version,"digest":entry.document.digest,"rowCount":entry.document.rows.len()}});
    db(tx.execute(
        "UPDATE local_leagues SET revision=? WHERE id=? AND id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?)",
        params![revision, league, actor],
    ))?;
    db(tx.execute(
        "INSERT INTO local_league_changes(operation_id,league_id,profile_id,revision,request,result,changes)
         VALUES(?,?,?,?,?,?,?)",
        params![operation,league,actor,revision,request.to_string(),result.to_string(),changes.to_string()]
    ))?;
    db(tx.commit())?;
    Ok(result)
}

pub(crate) fn run(vault: &LocalVault, session: &str, request: Action) -> Result<Value> {
    let league = match &request {
        Action::List { league_id, .. }
        | Action::Read { league_id, .. }
        | Action::Record { league_id, .. } => league_id.clone(),
    };
    vault.with_league(session, &league, |conn, actor| match request {
        Action::List {
            league_id,
            season_id,
            offset,
        } => {
            let tx = db(conn.transaction())?;
            let revision = scope(&tx, actor, &league_id, &season_id)?;
            list(&tx, &league_id, &season_id, revision, offset.unwrap_or(0))
        }
        Action::Read {
            league_id,
            season_id,
            id,
        } => {
            let tx = db(conn.transaction())?;
            let revision = scope(&tx, actor, &league_id, &season_id)?;
            read(&tx, &league_id, &season_id, revision, &id)
        }
        Action::Record {
            league_id,
            season_id,
            expected_revision,
            operation_id,
            document,
        } => record(
            conn,
            actor,
            &league_id,
            &season_id,
            expected_revision,
            &operation_id,
            document,
        ),
    })
}
