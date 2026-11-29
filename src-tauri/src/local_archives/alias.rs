use super::{
    model::{text_ok, Result},
    store::db,
};
use rusqlite::{params, Connection};
use serde_json::Value;
use std::collections::{BTreeMap, HashSet};

const NAME: &str =
    "ARCHIVE_NAME: Choose a different local name of up to 160 characters for this copy.";

pub(super) fn normalize(request: Option<&str>) -> Result<Option<&str>> {
    let chosen = request.map(str::trim).filter(|name| !name.is_empty());
    if chosen.is_some_and(|name| !text_ok(name, 160)) {
        return Err(NAME.into());
    }
    Ok(chosen)
}
pub(super) fn create(
    conn: &Connection,
    profile: &str,
    league: &str,
    canonical: &str,
    requested: Option<&str>,
) -> Result<String> {
    let mut names=db(conn.prepare("SELECT name FROM local_leagues WHERE id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?1) UNION ALL SELECT a.display_name FROM local_archive_aliases a JOIN local_leagues l ON l.id=a.league_id WHERE l.id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?1)"))?;
    let occupied = db(db(
        names.query_map([profile], |r| Ok(r.get::<_, String>(0)?.to_lowercase()))
    )?
    .collect::<rusqlite::Result<HashSet<_>>>())?;
    let name = if let Some(custom) = requested {
        if occupied.contains(&custom.to_lowercase()) {
            return Err(NAME.into());
        }
        custom.to_owned()
    } else {
        let mut candidate = None;
        for n in 1..=occupied.len() + 1 {
            let suffix = if n == 1 {
                " (copy)".into()
            } else {
                format!(" (copy {n})")
            };
            let base: String = canonical
                .chars()
                .take(160 - suffix.chars().count())
                .collect();
            let name = format!("{}{suffix}", base.trim_end());
            if !occupied.contains(&name.to_lowercase()) {
                candidate = Some(name);
                break;
            }
        }
        candidate.ok_or(NAME)?
    };
    db(conn.execute(
        "INSERT INTO local_archive_aliases(league_id,display_name) VALUES (?,?)",
        params![league, name],
    ))?;
    Ok(name)
}
/// Only the local picker presents aliases. Canonical names remain in receipts and archives used
/// for exchange with other operators.
pub(crate) fn decorate(
    conn: &Connection,
    profile: &str,
    action: &str,
    out: &mut Value,
) -> Result<()> {
    if !matches!(action, "listLeagues" | "readLeague") {
        return Ok(());
    }
    let mut stmt=db(conn.prepare("SELECT a.league_id,a.display_name FROM local_archive_aliases a JOIN local_leagues l ON l.id=a.league_id WHERE l.id IN (SELECT league_id FROM temp.session_league_access WHERE profile_id=?)"))?;
    let aliases = db(db(stmt.query_map([profile], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    }))?
    .collect::<rusqlite::Result<BTreeMap<_, _>>>())?;
    let annotate = |league: &mut Value| {
        if let Some(alias) = league["id"].as_str().and_then(|id| aliases.get(id)) {
            league["displayName"] = Value::String(alias.clone());
        }
    };
    if action == "listLeagues" {
        if let Some(list) = out.as_array_mut() {
            for league in list {
                annotate(league)
            }
        }
    } else {
        annotate(&mut out["league"])
    }
    Ok(())
}
