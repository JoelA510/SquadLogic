//! Only these named, scoped domain records can be changed by a schedule file.
//! Its private undo journal contains touched rows alone; later independent edits survive.
use super::*;
use rusqlite::types::{Value as Sql, ValueRef};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

struct Table {
    name: &'static str,
    scope: &'static str,
    keys: &'static [&'static str],
}
const TABLES: &[Table] = &[
    Table {
        name: "local_divisions",
        scope: "season_id=?2",
        keys: &["id"],
    },
    Table {
        name: "local_locations",
        scope: "league_id=?1",
        keys: &["id"],
    },
    Table {
        name: "local_fields",
        scope: "league_id=?1",
        keys: &["id"],
    },
    Table {
        name: "local_field_subunits",
        scope: "field_id IN (SELECT id FROM local_fields WHERE league_id=?1)",
        keys: &["id"],
    },
    Table {
        name: "local_teams",
        scope: "division_id IN (SELECT id FROM local_divisions WHERE season_id=?2)",
        keys: &["id"],
    },
    Table {
        name: "local_game_slots",
        scope: "league_id=?1 AND season_id=?2",
        keys: &["id"],
    },
    Table {
        name: "local_practice_slots",
        scope: "league_id=?1 AND season_id=?2",
        keys: &["id"],
    },
    Table {
        name: "local_games",
        scope: "season_id=?2",
        keys: &["id"],
    },
    Table {
        name: "local_practices",
        scope: "season_id=?2",
        keys: &["id"],
    },
    Table {
        name: "local_schedule_file_keys",
        scope: "season_id=?2",
        keys: &["season_id", "fixture_id"],
    },
    Table {
        name: "local_scores",
        scope: "game_id IN (SELECT id FROM local_games WHERE season_id=?2)",
        keys: &["game_id"],
    },
];
type Key = (String, String);
pub(super) type Snapshot = BTreeMap<Key, Value>;
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Entry {
    table: String,
    key: String,
    before: Option<Value>,
    after: Option<Value>,
}
pub(super) fn decode(raw: Value) -> Result<Vec<Entry>> {
    let mut entries: Vec<Entry> = serde_json::from_value(raw)?;
    for entry in entries
        .iter_mut()
        .filter(|e| e.table == "local_field_subunits")
    {
        for image in [&mut entry.before, &mut entry.after].into_iter().flatten() {
            let image = image
                .as_object_mut()
                .ok_or_else(|| invalid("A saved subfield must be an object."))?;
            let date = image.entry("effective_to").or_insert(Value::Null);
            if !date.is_null() {
                facilities::date_range(
                    Some(
                        date.as_str()
                            .ok_or_else(|| invalid("A saved subfield date must be text."))?,
                    ),
                    None,
                )?;
            }
        }
    }
    Ok(entries)
}
fn sql(value: &Value) -> Result<Sql> {
    match value {
        Value::Null => Ok(Sql::Null),
        Value::Number(n) if n.is_i64() => Ok(Sql::Integer(n.as_i64().unwrap())),
        Value::Number(n) => n
            .as_f64()
            .map(Sql::Real)
            .ok_or_else(|| invalid("A saved undo value is unreadable.")),
        Value::String(s) => Ok(Sql::Text(s.clone())),
        _ => Err(invalid("A saved undo value has the wrong type.")),
    }
}
pub(super) fn capture(db: &Connection, league: &str, season: &str) -> Result<Snapshot> {
    let mut snapshot = Snapshot::new();
    for t in TABLES {
        let mut stmt = db.prepare(&format!(
            "SELECT * FROM {} WHERE ?1 IS NOT NULL AND ?2 IS NOT NULL AND ({})",
            t.name, t.scope
        ))?;
        let cols: Vec<_> = stmt.column_names().map(|n| n.to_string()).collect();
        let mut q = stmt.query(params![league, season])?;
        while let Some(row) = q.next()? {
            let mut values = serde_json::Map::new();
            for (i, col) in cols.iter().enumerate() {
                let value = match row.get_ref(i)? {
                    ValueRef::Null => Value::Null,
                    ValueRef::Integer(i) => json!(i),
                    ValueRef::Real(v) => json!(v),
                    ValueRef::Text(_) => json!(row.get::<_, String>(i)?),
                    ValueRef::Blob(_) => {
                        return Err(invalid(
                            "An unsupported value appeared in a schedule record.",
                        ))
                    }
                };
                values.insert(col.clone(), value);
            }
            let key =
                serde_json::to_string(&t.keys.iter().map(|k| values.get(*k)).collect::<Vec<_>>())?;
            snapshot.insert((t.name.into(), key), Value::Object(values));
        }
    }
    let raw: Option<String> = db
        .query_row(
            "SELECT unplaced FROM local_schedule_exceptions WHERE season_id=? AND kind='games'",
            [season],
            |r| r.get(0),
        )
        .optional()?;
    for row in serde_json::from_str::<Vec<Value>>(raw.as_deref().unwrap_or("[]"))? {
        let key = row["id"]
            .as_str()
            .ok_or_else(|| invalid("A saved TIME TBD record is unreadable."))?
            .to_owned();
        snapshot.insert(("game_tbd".into(), key), row);
    }
    Ok(snapshot)
}
pub(super) fn delta(prior: &Snapshot, latest: &Snapshot) -> Vec<Entry> {
    prior
        .keys()
        .chain(latest.keys())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .filter(|k| prior.get(*k) != latest.get(*k))
        .map(|k| Entry {
            table: k.0.clone(),
            key: k.1.clone(),
            before: prior.get(k).cloned(),
            after: latest.get(k).cloned(),
        })
        .collect()
}
pub(super) fn set_tbd(
    db: &Connection,
    season: &str,
    id: &str,
    value: Option<&Value>,
) -> Result<()> {
    let raw: Option<String> = db
        .query_row(
            "SELECT unplaced FROM local_schedule_exceptions WHERE season_id=? AND kind='games'",
            [season],
            |r| r.get(0),
        )
        .optional()?;
    let mut list: Vec<Value> = serde_json::from_str(raw.as_deref().unwrap_or("[]"))?;
    list.retain(|v| v["id"] != id);
    if let Some(v) = value {
        list.push(v.clone());
    }
    db.execute("INSERT INTO local_schedule_exceptions(season_id,kind,unplaced,byes) VALUES(?,'games',?,'[]') ON CONFLICT(season_id,kind) DO UPDATE SET unplaced=excluded.unplaced",params![season,serde_json::to_string(&list)?])?;
    Ok(())
}
fn restore(db: &Connection, t: &Table, e: &Entry) -> Result<()> {
    let record = e
        .after
        .as_ref()
        .or(e.before.as_ref())
        .ok_or_else(|| invalid("A schedule undo entry is empty."))?;
    let keys = t
        .keys
        .iter()
        .map(|key| sql(&record[*key]))
        .collect::<Result<Vec<_>>>()?;
    let where_keys = t
        .keys
        .iter()
        .map(|key| format!("{key}=?"))
        .collect::<Vec<_>>()
        .join(" AND ");
    if e.before.is_none() {
        db.execute(
            &format!("DELETE FROM {} WHERE {where_keys}", t.name),
            rusqlite::params_from_iter(keys),
        )?;
        return Ok(());
    }
    let saved = e
        .before
        .as_ref()
        .unwrap()
        .as_object()
        .ok_or_else(|| invalid("A schedule undo record is unreadable."))?;
    // Column names are taken from the installed schema. Historical package data cannot name SQL identifiers.
    let stmt = db.prepare(&format!("SELECT * FROM {} LIMIT 0", t.name))?;
    let columns: Vec<_> = stmt
        .column_names()
        .filter(|n| saved.contains_key(*n))
        .map(|n| n.to_string())
        .collect();
    if columns.len() != saved.len() {
        return Err(invalid(
            "This application cannot restore some fields in the schedule history.",
        ));
    }
    let mut values: Vec<_> = columns
        .iter()
        .map(|k| sql(&saved[k]))
        .collect::<Result<_>>()?;
    if e.after.is_none() {
        let placeholders = vec!["?"; columns.len()].join(",");
        db.execute(
            &format!(
                "INSERT INTO {} ({}) VALUES ({placeholders})",
                t.name,
                columns.join(",")
            ),
            rusqlite::params_from_iter(values),
        )?;
    } else {
        let assign = columns
            .iter()
            .map(|c| format!("{c}=?"))
            .collect::<Vec<_>>()
            .join(",");
        values.extend(keys);
        db.execute(
            &format!("UPDATE {} SET {assign} WHERE {where_keys}", t.name),
            rusqlite::params_from_iter(values),
        )?;
    }
    Ok(())
}
pub(super) fn previous_editor(
    db: &Connection,
    league: &str,
    season: &str,
    fixture: &str,
) -> Result<Option<(String, String)>> {
    // Attribute this specific fixture, never the most recent unrelated league edit.
    Ok(db.query_row("SELECT actor,at FROM (
      SELECT profile_id AS actor,created_at AS at,revision AS rev FROM local_league_changes WHERE league_id=?1 AND json_extract(request,'$.seasonId')=?2 AND json_extract(request,'$.edit.gameId')=?3
      UNION ALL SELECT j.created_by,j.created_at,j.applied_revision FROM local_schedule_file_jobs j WHERE j.league_id=?1 AND j.season_id=?2 AND j.status='applied' AND EXISTS(
        SELECT 1 FROM json_each(j.journal) e WHERE (json_extract(e.value,'$.table')='game_tbd' AND json_extract(e.value,'$.key')=?3)
        OR (json_extract(e.value,'$.table')='local_games' AND json_extract(e.value,'$.key')=json_array(?3)))) ORDER BY rev DESC LIMIT 1",params![league,season,fixture],|r|Ok((r.get(0)?,r.get(1)?))).optional()?)
}
pub(super) fn validate(
    db: &Connection,
    league: &str,
    season: &str,
    journal: &[Entry],
) -> Result<()> {
    if journal.len() > 100_000 {
        return Err(invalid("Too many records in one schedule undo journal."));
    }
    let mut unique = HashSet::new();
    for e in journal {
        if !unique.insert((&e.table, &e.key)) || e.before.is_none() && e.after.is_none() {
            return Err(invalid("An undo record is repeated or empty."));
        }
        for record in [e.before.as_ref(), e.after.as_ref()].into_iter().flatten() {
            if e.table == "game_tbd" {
                let checked = scheduling::validate_file_shortage(record)?;
                if checked["id"] != e.key {
                    return Err(invalid("A TIME TBD undo identity changed."));
                }
            } else {
                let table = TABLES
                    .iter()
                    .find(|t| t.name == e.table)
                    .ok_or_else(|| invalid("Unsupported record in schedule history."))?;
                if table.name == "local_scores" {
                    return Err(invalid("A schedule-file journal cannot write game scores."));
                }
                let image = record
                    .as_object()
                    .ok_or_else(|| invalid("The undo record must be an object."))?;
                let schema = db.prepare(&format!("SELECT * FROM {} LIMIT 0", table.name))?;
                if schema.column_count() != image.len()
                    || schema.column_names().any(|col| !image.contains_key(col))
                {
                    return Err(invalid(
                        "A schedule-file journal contains unsupported or missing stored columns.",
                    ));
                }
                for (field, value) in image {
                    sql(value)?;
                    if (field == "id" || field.ends_with("_id")) && !value.is_null() {
                        id(value
                            .as_str()
                            .ok_or_else(|| invalid("Invalid identifier in schedule history."))?)?;
                    }
                }
                if let Some(payload) = record["data"].as_str() {
                    let parsed: Value = serde_json::from_str(payload)?;
                    let _typed: facilities::Record = serde_json::from_value(parsed.clone())?;
                    for (column, val) in image {
                        if column == "id" || column.ends_with("_id") || column == "name" {
                            if parsed.get(column).is_some_and(|p| p != val) {
                                return Err(invalid("A schedule facility image disagrees with its stored identity or parent."));
                            }
                        }
                    }
                }
                let key = serde_json::to_string(
                    &table
                        .keys
                        .iter()
                        .map(|k| record.get(*k))
                        .collect::<Vec<_>>(),
                )?;
                if key != e.key
                    || record.get("season_id").is_some_and(|s| s != season)
                    || record.get("league_id").is_some_and(|l| l != league)
                {
                    return Err(invalid(
                        "A schedule undo record is outside its original scope.",
                    ));
                }
            }
        }
    }
    Ok(())
}
pub(super) fn undo(db: &Connection, league: &str, season: &str, journal: &[Entry]) -> Result<()> {
    let current = capture(db, league, season)?;
    db.pragma_update(None, "defer_foreign_keys", true)?;
    validate(db, league, season, journal)?;
    for e in journal {
        let record_id = e.after.as_ref().and_then(|v| v["id"].as_str());
        if e.table=="local_practices" && db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_exceptions WHERE practice_id=? AND season_id=?)",params![record_id,season],|r|r.get::<_,bool>(0))?{
            return Err(Error("CONFLICT: A practice from this import has recorded dated changes. Its fixture and change history must be preserved.".into()));
        }
        if e.table=="local_practice_slots" && db.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_exceptions WHERE slot_id=?1 UNION ALL SELECT 1 FROM local_practice_lighting WHERE slot_id=?1)",[record_id],|r|r.get::<_,bool>(0))?{
            return Err(Error("CONFLICT: A slot from this import has a dated practice change or lighting history. Its records must be preserved.".into()));
        }
        if current.get(&(e.table.clone(), e.key.clone())) != e.after.as_ref() {
            return Err(Error("CONFLICT: A record touched by this import changed later. Review its history before undoing the import.".into()));
        }
        if e.table == "local_games" && current.contains_key(&("local_scores".into(), e.key.clone()))
        {
            return Err(Error(
                "CONFLICT: A game changed by this import has since been scored.".into(),
            ));
        }
    }
    for e in journal.iter().filter(|e| e.table == "game_tbd") {
        set_tbd(db, season, &e.key, e.before.as_ref())?;
    }
    for t in TABLES.iter().rev() {
        for entry in journal
            .iter()
            .filter(|e| e.table == t.name && e.before.is_none())
        {
            restore(db, t, entry)?;
        }
    }
    for t in TABLES {
        for entry in journal
            .iter()
            .filter(|e| e.table == t.name && e.before.is_some())
        {
            restore(db, t, entry)?;
        }
    }
    let restored = capture(db, league, season)?;
    if journal
        .iter()
        .any(|e| restored.get(&(e.table.clone(), e.key.clone())) != e.before.as_ref())
    {
        return Err(invalid(
            "An undo record could not be restored inside its original league and season.",
        ));
    }
    if db.prepare("PRAGMA foreign_key_check")?.exists([])? {
        return Err(Error("CONFLICT: Other saved records now use something created by this import. The rollback made no changes.".into()));
    }
    Ok(())
}

/// An explicitly reviewed file can carry real-life capacity/overlap exceptions. Recognize only
/// bookings that still equal a stored after-image from an applied job in this same season.
pub(super) fn retained_bookings(
    db: &Connection,
    league: &str,
    season: &str,
) -> Result<HashSet<String>> {
    if !db.query_row("SELECT EXISTS(SELECT 1 FROM local_schedule_file_jobs WHERE league_id=? AND season_id=? AND status='applied')",params![league,season],|r|r.get::<_,bool>(0))?{return Ok(HashSet::new());}
    let current = capture(db, league, season)?;
    let mut q=db.prepare("SELECT journal FROM local_schedule_file_jobs WHERE league_id=? AND season_id=? AND status='applied'")?;
    let mut booked = HashSet::new();
    let mut jobs = q.query(params![league, season])?;
    while let Some(row) = jobs.next()? {
        let journal: Vec<Entry> = serde_json::from_str(&row.get::<_, String>(0)?)?;
        for e in journal {
            if matches!(e.table.as_str(), "local_games" | "local_practices")
                && e.after.is_some()
                && current.get(&(e.table, e.key)) == e.after.as_ref()
            {
                if let Some(id) = e.after.as_ref().and_then(|v| v["id"].as_str()) {
                    booked.insert(id.to_owned());
                }
            }
        }
    }
    Ok(booked)
}
