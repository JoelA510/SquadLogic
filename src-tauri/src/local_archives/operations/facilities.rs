use super::super::{
    history,
    model::{text_ok, valid_id, Content, Record, Result, INVALID},
    store::{db, read_rows},
};
use super::types::UndoRow;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Effect {
    pub entity_id: String,
    pub before: Option<Value>,
    pub after: Value,
}

fn kind(value: &Value) -> Result<&str> {
    match value["kind"].as_str() {
        Some(k @ ("location" | "field" | "subfield" | "practiceSlot" | "gameSlot")) => Ok(k),
        _ => Err(INVALID.into()),
    }
}
pub fn check(value: &Value, id: &str) -> Result<()> {
    if !valid_id(id) || value["id"] != id {
        return Err(INVALID.into());
    }
    if kind(value)? == "subfield" {
        let keys = ["id", "kind", "field_id", "label", "active", "effective_to"];
        let date = &value["effective_to"];
        let ok = value
            .as_object()
            .is_some_and(|o| o.keys().all(|k| keys.contains(&k.as_str())))
            && value["field_id"].as_str().is_some_and(valid_id)
            && value["label"].as_str().is_some_and(|v| text_ok(v, 160))
            && value["active"].is_boolean()
            && (date.is_null()
                || date.as_str().is_some_and(|s| {
                    s.len() == 10 && chrono::NaiveDate::parse_from_str(s, "%Y-%m-%d").is_ok()
                }));
        if ok {
            Ok(())
        } else {
            Err(INVALID.into())
        }
    } else {
        crate::local_domain::validate_portable_facility(value)
    }
}
impl Effect {
    pub fn valid(&self) -> bool {
        check(&self.after, &self.entity_id).is_ok()
            && self.before.as_ref().is_none_or(|b| {
                check(b, &self.entity_id).is_ok()
                    && b["kind"] == self.after["kind"]
                    && b != &self.after
            })
    }
    pub fn label(&self) -> String {
        self.after["name"]
            .as_str()
            .or_else(|| self.after["label"].as_str())
            .map(str::to_owned)
            .unwrap_or_else(|| {
                format!(
                    "{} {} {}",
                    self.after["kind"].as_str().unwrap_or("Availability"),
                    self.after["slot_date"]
                        .as_str()
                        .or(self.after["day_of_week"].as_str())
                        .unwrap_or(""),
                    self.after["start_time"].as_str().unwrap_or("")
                )
            })
    }
    pub fn order(&self) -> u8 {
        order(&self.after)
    }
    pub fn map(&mut self, f: &impl Fn(&str) -> String) {
        self.entity_id = f(&self.entity_id);
        for v in self
            .before
            .iter_mut()
            .chain(std::iter::once(&mut self.after))
        {
            history::remap(v, f);
        }
    }
    pub fn references(&self, visitor: &mut impl FnMut(&str)) {
        visitor(&self.entity_id);
        for v in self.before.iter().chain(std::iter::once(&self.after)) {
            history::references(v, visitor);
        }
    }
}
pub fn order(data: &Value) -> u8 {
    match data["kind"].as_str() {
        Some("gameSlot" | "practiceSlot") => 0,
        Some("subfield") => 1,
        Some("field") => 2,
        _ => 3,
    }
}
pub fn matched(old: &Content, season: &str, before: &Value) -> bool {
    match old {
        Content::Facility {
            data,
            season: owner,
            sharing,
        } => data == before && owner.as_deref().is_none_or(|s| s == season) && sharing.is_none(),
        Content::Subfield {
            field,
            label,
            active,
            effective_to,
        } => {
            before["kind"] == "subfield"
                && before["field_id"] == field.as_str()
                && before["label"] == label.as_str()
                && before["active"] == *active
                && before["effective_to"].as_str() == effective_to.as_deref()
        }
        _ => false,
    }
}
fn row(
    conn: &Connection,
    league: &str,
    season: &str,
    id: &str,
    kind: &str,
) -> Result<Option<Value>> {
    let sql=match kind{
        "location"=>"SELECT data FROM local_locations WHERE id=?1 AND league_id=?2 AND ?3 IS NOT NULL",
        "field"=>"SELECT data FROM local_fields WHERE id=?1 AND league_id=?2 AND ?3 IS NOT NULL",
        "practiceSlot"=>"SELECT data FROM local_practice_slots WHERE id=?1 AND league_id=?2 AND season_id=?3",
        "gameSlot"=>"SELECT data FROM local_game_slots WHERE id=?1 AND league_id=?2 AND season_id=?3",
        "subfield"=>return db(conn.query_row("SELECT u.field_id,u.label,u.active,u.effective_to FROM local_field_subunits u JOIN local_fields f ON f.id=u.field_id WHERE u.id=? AND f.league_id=?",params![id,league],|r|Ok(json!({"kind":"subfield","id":id,"field_id":r.get::<_,String>(0)?,"label":r.get::<_,String>(1)?,"active":r.get::<_,bool>(2)?,"effective_to":r.get::<_,Option<String>>(3)?}))).optional()),
        _=>return Err(INVALID.into()),
    };
    let raw: Option<String> = db(conn
        .query_row(sql, params![id, league, season], |r| r.get(0))
        .optional())?;
    raw.map(|v| serde_json::from_str(&v).map_err(|_| INVALID.to_owned()))
        .transpose()
}
fn delete(
    conn: &Connection,
    league: &str,
    season: &str,
    id: &str,
    data: &Value,
) -> Result<Option<&'static str>> {
    if data["kind"]=="location"&&db(conn.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_preferences p JOIN local_seasons s ON s.id=p.season_id JOIN json_each(p.conditions,'$.venueIds') j WHERE s.league_id=? AND j.value=?)",params![league,id],|r|r.get::<_,bool>(0)))?{
        return Ok(Some("relatedRecords"));
    }
    let sql=match kind(data)?{
        "location"=>"DELETE FROM local_locations WHERE id=?1 AND league_id=?2",
        "field"=>"DELETE FROM local_fields WHERE id=?1 AND league_id=?2",
        "subfield"=>"DELETE FROM local_field_subunits WHERE id=?1 AND field_id IN(SELECT id FROM local_fields WHERE league_id=?2)",
        "gameSlot"=>"DELETE FROM local_game_slots WHERE id=?1 AND league_id=?2 AND season_id=?3",
        "practiceSlot"=>"DELETE FROM local_practice_slots WHERE id=?1 AND league_id=?2 AND season_id=?3",
        _=>return Err(INVALID.into()),
    };
    let mut q = db(conn.prepare(sql))?;
    let args = [id, league, season];
    match q.execute(rusqlite::params_from_iter(&args[..q.parameter_count()])) {
        Ok(1) => (),
        Ok(_) => return Err(INVALID.into()),
        Err(rusqlite::Error::SqliteFailure(e, _))
            if e.extended_code == rusqlite::ffi::SQLITE_CONSTRAINT_FOREIGNKEY =>
        {
            return Ok(Some("relatedRecords"))
        }
        Err(e) => return db(Err(e)),
    }
    Ok(None)
}
pub fn retain(
    conn: &Connection,
    league: &str,
    season: &str,
    id: &str,
    before: &Value,
    map: &impl Fn(&str) -> String,
    existing: bool,
) -> Result<()> {
    let mut data = before.clone();
    history::remap(&mut data, map);
    check(&data, id)?;
    if existing {
        if row(conn, league, season, id, kind(&data)?)?.as_ref() != Some(&data) {
            return Err(
                "ARCHIVE_LOCKED: This facility changed after the import. Keep its current record."
                    .into(),
            );
        }
        if delete(conn, league, season, id, &data)?.is_some() {
            return Err("ARCHIVE_LOCKED: A booking, permit, shared season or another retained record still uses this facility.".into());
        }
    }
    let n=db(conn.execute("INSERT INTO local_removed_facilities(id,league_id,season_id,before) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET before=excluded.before WHERE league_id=excluded.league_id AND season_id=excluded.season_id AND before=excluded.before",params![id,league,season,data.to_string()]))?;
    if n != 1 {
        return Err(INVALID.into());
    }
    Ok(())
}
pub fn read(conn: &Connection, league: &str, map: &impl Fn(&str) -> String) -> Result<Vec<Record>> {
    read_rows(
        conn,
        "SELECT id,season_id,before FROM local_removed_facilities WHERE league_id=?",
        league,
        |r| {
            let raw: String = r.get(2)?;
            let mut before: Value = serde_json::from_str(&raw).map_err(|e| {
                rusqlite::Error::FromSqlConversionFailure(
                    2,
                    rusqlite::types::Type::Text,
                    Box::new(e),
                )
            })?;
            history::remap(&mut before, map);
            Ok(Record {
                lineage: r.get(0)?,
                content: Content::RemovedFacility {
                    season: map(&r.get::<_, String>(1)?),
                    before,
                },
            })
        },
    )
}
fn restore(
    conn: &Connection,
    league: &str,
    season: &str,
    e: &Effect,
    desired: &Value,
) -> Result<Option<&'static str>> {
    let k = kind(desired)?;
    if db(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_availability_scope WHERE resource_id=? AND league_id=?)",
        params![e.entity_id, league],
        |r| r.get::<_, bool>(0),
    ))? {
        return Ok(Some("relatedRecords"));
    }
    if k == "subfield" {
        if e.after["field_id"] != desired["field_id"]
            || e.after["label"] != desired["label"]
            || e.after["active"] != desired["active"]
        {
            return Ok(Some("relatedRecords"));
        }
        if let Some(end) = desired["effective_to"].as_str() {
            crate::local_domain::check_portable_subfield_end(conn, league, &e.entity_id, end)?;
        }
        db(conn.execute("UPDATE local_field_subunits SET effective_to=? WHERE id=? AND field_id IN(SELECT id FROM local_fields WHERE league_id=?)",params![desired["effective_to"].as_str(),e.entity_id,league]))?;
    } else {
        if k == "field"
            && (e.after["location_id"] != desired["location_id"]
                || e.after["supports_halves"] != desired["supports_halves"])
        {
            return Ok(Some("relatedRecords"));
        }
        if let Some(end) = desired["effective_to"].as_str() {
            if matches!(k, "field" | "location") {
                crate::local_domain::check_portable_ground_end(
                    conn,
                    league,
                    &e.entity_id,
                    k == "location",
                    end,
                )?;
            }
        }
        crate::local_domain::restore_portable_facility(
            conn,
            league,
            season,
            desired.clone(),
            true,
        )?;
        crate::local_domain::validate_portable_shared_bookings(conn, league)?;
    }
    Ok(None)
}
pub fn process(
    tx: &mut rusqlite::Savepoint,
    league: &str,
    season: &str,
    records: &[Effect],
    earlier: &BTreeMap<String, bool>,
) -> Result<(Vec<UndoRow>, usize)> {
    let mut sorted: Vec<_> = records.iter().collect();
    sorted.sort_by_key(|e| (e.order(), &e.entity_id));
    let mut results = vec![];
    let mut done = 0;
    for effect in sorted {
        let current = row(tx, league, season, &effect.entity_id, kind(&effect.after)?)?;
        if earlier.get(&effect.entity_id) == Some(&true)
            || (earlier.contains_key(&effect.entity_id) && current == effect.before)
        {
            done += 1;
            continue;
        }
        let mut saved = db(tx.savepoint())?;
        let why = if current.as_ref() != Some(&effect.after) {
            Some(if current.is_some() {
                "changedRecord"
            } else {
                "missingRecord"
            })
        } else if let Some(before) = &effect.before {
            match restore(&saved, league, season, effect, before) {
                Ok(why) => why,
                Err(e) if e.starts_with("CONFLICT:") || e.starts_with("INVALID:") => {
                    Some("relatedRecords")
                }
                Err(e) => return Err(e),
            }
        } else {
            let why = delete(&saved, league, season, &effect.entity_id, &effect.after)?;
            if why.is_none() {
                retain(
                    &saved,
                    league,
                    season,
                    &effect.entity_id,
                    &effect.after,
                    &str::to_owned,
                    false,
                )?;
            }
            why
        };
        if why.is_some() {
            db(saved.rollback())?;
        } else {
            db(saved.commit())?;
        }
        results.push(UndoRow {
            id: effect.entity_id.clone(),
            result: if why.is_some() {
                "blocked"
            } else if effect.before.is_some() {
                "restored"
            } else {
                "deleted"
            }
            .into(),
            reason: why.map(str::to_owned),
        });
    }
    Ok((results, done))
}
