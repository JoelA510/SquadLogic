use super::model::{Result, INVALID};
use super::store::db;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Sharing {
    pub mode: String,
    pub season_ids: Vec<String>,
}
impl Sharing {
    pub fn valid(&self, origin: Option<&str>, season: impl Fn(&str) -> bool) -> bool {
        let ids: BTreeSet<_> = self.season_ids.iter().map(String::as_str).collect();
        origin.is_some()
            && ids.len() == self.season_ids.len()
            && ids.iter().all(|id| season(id))
            && match self.mode.as_str() {
                "selected" => ids.len() > 1 && origin.is_some_and(|s| ids.contains(s)),
                "organization" => ids.is_empty(),
                _ => false,
            }
    }
    pub fn contains(&self, season: &str) -> bool {
        self.mode == "organization" || self.season_ids.iter().any(|id| id == season)
    }
}
pub fn read(
    conn: &Connection,
    league: &str,
    map: &impl Fn(&str) -> String,
) -> Result<BTreeMap<String, Sharing>> {
    let mut query=db(conn.prepare("SELECT a.resource_id,a.mode,coalesce(p.season_id,g.season_id,b.season_id),m.season_id
        FROM local_availability_scope a LEFT JOIN local_practice_slots p ON p.id=a.practice_slot_id
        LEFT JOIN local_game_slots g ON g.id=a.game_slot_id LEFT JOIN local_blackouts b ON b.id=a.blackout_id
        LEFT JOIN local_availability_seasons m ON m.resource_id=a.resource_id AND m.league_id=a.league_id
        WHERE a.league_id=? ORDER BY a.resource_id,m.season_id"))?;
    let mut cursor = db(query.query([league]))?;
    let mut result = BTreeMap::<String, Sharing>::new();
    while let Some(row) = db(cursor.next())? {
        let id: String = db(row.get(0))?;
        let mode: String = db(row.get(1))?;
        let origin: String = db(row.get(2))?;
        let extra: Option<String> = db(row.get(3))?;
        let sharing = result.entry(id).or_insert_with(|| Sharing {
            mode: mode.clone(),
            season_ids: if mode == "selected" {
                vec![map(&origin)]
            } else {
                vec![]
            },
        });
        if let Some(extra) = extra {
            sharing.season_ids.push(map(&extra));
        }
    }
    for sharing in result.values_mut() {
        sharing.season_ids.sort();
    }
    Ok(result)
}
pub fn restore(
    conn: &Connection,
    profile: &str,
    league: &str,
    origin: &str,
    id: &str,
    data: &Value,
    sharing: Option<&Sharing>,
    map: &impl Fn(&str) -> String,
    change_record: bool,
    new_copy: bool,
) -> Result<()> {
    let kind = data["kind"].as_str().ok_or(INVALID)?;
    let (mode, seasons) = sharing.map_or_else(
        || ("selected", vec![origin.to_string()]),
        |s| {
            (
                s.mode.as_str(),
                s.season_ids.iter().map(|id| map(id)).collect(),
            )
        },
    );
    let change = json!({"kind":kind,"recordId":id,"mode":mode,"seasonIds":seasons,"record":change_record.then_some(data)});
    crate::local_domain::restore_portable_sharing(conn, profile, league, origin, change, new_copy)
}
