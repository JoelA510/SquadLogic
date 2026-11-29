use super::{
    history,
    model::{valid_id, Content, Record, Result, INVALID},
    store::db,
};
use chrono::NaiveDate;
use rusqlite::{params, Connection};
use serde_json::Value;
use std::collections::BTreeMap;

fn allowed(v: &Value, keys: &[&str]) -> bool {
    v.as_object()
        .is_some_and(|o| o.len() == keys.len() && keys.iter().all(|k| o.contains_key(*k)))
}
fn ident(v: &Value) -> bool {
    v.as_str().is_some_and(valid_id)
}
fn stamp(v: &Value) -> bool {
    v.as_str()
        .is_some_and(|d| d.len() <= 64 && chrono::DateTime::parse_from_rfc3339(d).is_ok())
}
fn ordered(row: &Value, start: &str, end: &str) -> bool {
    let parsed = |key: &str| {
        row[key]
            .as_str()
            .and_then(|t| chrono::DateTime::parse_from_rfc3339(t).ok())
    };
    row[end].is_null() || parsed(start).zip(parsed(end)).is_some_and(|(a, b)| a <= b)
}
fn event(row: &Value, person: &str, time: &str) -> bool {
    (row[person].is_null() && row[time].is_null()) || (ident(&row[person]) && stamp(&row[time]))
}
fn date(v: &Value) -> Option<NaiveDate> {
    v.as_str().and_then(|s| {
        NaiveDate::parse_from_str(s, "%Y-%m-%d")
            .ok()
            .filter(|d| d.to_string() == s)
    })
}
pub fn validate(row: &Value, lighting: bool) -> Result<()> {
    let dates = date(&row["firstDate"]).is_some_and(|s| {
        row["lastDate"].is_null() && !lighting || date(&row["lastDate"]).is_some_and(|e| s <= e)
    });
    let ok = dates
        && ident(&row["id"])
        && event(row, "withdrawnBy", "withdrawnAt")
        && if lighting {
            allowed(
                row,
                &[
                    "id",
                    "originSeasonId",
                    "slotId",
                    "firstDate",
                    "lastDate",
                    "kind",
                    "status",
                    "requestedBy",
                    "requestedAt",
                    "decidedBy",
                    "decidedAt",
                    "withdrawnBy",
                    "withdrawnAt",
                ],
            ) && ident(&row["originSeasonId"])
                && ident(&row["slotId"])
                && row["kind"] == "portable-lighting"
                && ident(&row["requestedBy"])
                && stamp(&row["requestedAt"])
                && event(row, "decidedBy", "decidedAt")
                && ordered(row, "requestedAt", "decidedAt")
                && ordered(
                    row,
                    if row["decidedAt"].is_null() {
                        "requestedAt"
                    } else {
                        "decidedAt"
                    },
                    "withdrawnAt",
                )
                && (row["decidedBy"].is_null() || row["requestedBy"] != row["decidedBy"])
                && (row["status"] == "withdrawn") == !row["withdrawnAt"].is_null()
                && match row["status"].as_str() {
                    Some("requested") => row["decidedBy"].is_null(),
                    Some("approved" | "rejected") => !row["decidedBy"].is_null(),
                    Some("withdrawn") => true,
                    _ => false,
                }
        } else {
            allowed(
                row,
                &[
                    "id",
                    "practiceId",
                    "teamId",
                    "firstDate",
                    "lastDate",
                    "kind",
                    "slotId",
                    "reason",
                    "causeKind",
                    "causeId",
                    "createdBy",
                    "createdAt",
                    "withdrawnBy",
                    "withdrawnAt",
                ],
            ) && ident(&row["practiceId"])
                && ident(&row["teamId"])
                && ident(&row["createdBy"])
                && stamp(&row["createdAt"])
                && ordered(row, "createdAt", "withdrawnAt")
                && match row["kind"].as_str() {
                    Some("relocated") => {
                        ident(&row["slotId"])
                            && !row["lastDate"].is_null()
                            && row["reason"].is_null()
                    }
                    Some("time_tbd") => {
                        row["slotId"].is_null()
                            && matches!(
                                row["reason"].as_str(),
                                Some(
                                    "no-legal-slot-at-venue"
                                        | "contended"
                                        | "change-budget"
                                        | "objective-preferred-tbd"
                                        | "coach-preference"
                                        | "declined"
                                        | "past-sunset"
                                        | "sunset-unknown"
                                )
                            )
                    }
                    _ => false,
                }
                && match row["causeKind"].as_str() {
                    None => row["causeKind"].is_null() && row["causeId"].is_null(),
                    Some("daylight") => {
                        row["causeId"].is_null()
                            && matches!(
                                row["reason"].as_str(),
                                Some("past-sunset" | "sunset-unknown")
                            )
                    }
                    Some("blackout" | "retirement") => ident(&row["causeId"]),
                    _ => false,
                }
        };
    if ok {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}
pub fn graph(
    id: &str,
    season: &str,
    data: &Value,
    lighting: bool,
    rows: &BTreeMap<&str, &Content>,
) -> Result<bool> {
    validate(data, lighting)?;
    let slot = |key: &str| matches!(rows.get(key),Some(Content::Facility{season:Some(scope),data,sharing}) if data["kind"]=="practiceSlot"&&(scope==season||sharing.as_ref().is_some_and(|x|x.contains(season))));
    if data["id"] != id {
        return Ok(false);
    }
    if lighting {
        return Ok(
            data["originSeasonId"] == season && slot(data["slotId"].as_str().ok_or(INVALID)?)
        );
    }
    let practice = matches!(rows.get(data["practiceId"].as_str().ok_or(INVALID)?),Some(Content::Schedule{season:owner,data:super::schedule::Entry::Practice{team,..}}) if owner==season&&Some(team.as_str())==data["teamId"].as_str());
    let cause = match (data["causeKind"].as_str(), data["causeId"].as_str()) {
        (Some("blackout"), Some(k)) => {
            matches!(rows.get(k),Some(Content::Facility{season:Some(scope),data:record,sharing}) if record["kind"]=="blackout" && (scope==season || sharing.as_ref().is_some_and(|s|s.contains(season)) || !data["withdrawnAt"].is_null()))
                || matches!(rows.get(k), Some(Content::RemovedBlackout { season:owner,.. }) if owner==season || !data["withdrawnAt"].is_null())
        }
        (Some("retirement"), Some(k)) => rows
            .get(k)
            .is_some_and(|r| matches!(r.kind(), "location" | "field" | "subfield")),
        _ => true,
    };
    Ok(practice && cause && data["slotId"].as_str().is_none_or(slot))
}
pub fn read(conn: &Connection, league: &str, map: &impl Fn(&str) -> String) -> Result<Vec<Record>> {
    let mut q = db(conn.prepare("SELECT id FROM local_seasons WHERE league_id=? ORDER BY id"))?;
    let seasons = db(q.query_map([league], |r| r.get::<_, String>(0)))?;
    let mut out = vec![];
    for season in seasons {
        let season = db(season)?;
        let (exceptions, lighting) =
            crate::local_domain::portable_practice_overrides(conn, league, &season)?;
        for (list, light) in [(exceptions, false), (lighting, true)] {
            for mut data in list {
                if light && data["originSeasonId"] != season {
                    continue;
                }
                let id = data["id"].as_str().ok_or(INVALID)?.to_string();
                history::remap(&mut data, map);
                let season = map(&season);
                let content = if light {
                    Content::PracticeLighting { season, data }
                } else {
                    Content::PracticeException { season, data }
                };
                out.push(Record {
                    lineage: id,
                    content,
                });
            }
        }
    }
    Ok(out)
}
pub fn blocked(
    before: Option<&Content>,
    next: &Content,
    existing_league: bool,
    scoped: &BTreeMap<&str, &Content>,
) -> Option<String> {
    let (data, lighting) = match next {
        Content::PracticeException { data, .. } => (data, false),
        Content::PracticeLighting { data, .. } => (data, true),
        _ => return None,
    };
    if !existing_league {
        return None;
    }
    if !lighting
        && matches!(
            scoped.get(data["practiceId"].as_str().unwrap_or("")),
            Some(Content::Schedule {
                data: super::schedule::Entry::Practice { locked: true, .. },
                ..
            })
        )
    {
        return Some("Unlock the affected practice before changing its dated exceptions.".into());
    }
    let old = match before {
        Some(Content::PracticeLighting { data, .. } | Content::PracticeException { data, .. }) => {
            Some(data)
        }
        _ => None,
    };
    if let Some(old) = old {
        let mutable = if lighting {
            &[
                "status",
                "decidedBy",
                "decidedAt",
                "withdrawnBy",
                "withdrawnAt",
            ][..]
        } else {
            &["withdrawnBy", "withdrawnAt"][..]
        };
        if old
            .as_object()?
            .iter()
            .any(|(k, v)| !mutable.contains(&k.as_str()) && data[k] != *v)
            || !old["withdrawnAt"].is_null() && old != data
        {
            return Some(
                "This dated record is historical. Record a new practice change in its season."
                    .into(),
            );
        }
    }
    if lighting
        && data["status"] == "approved"
        && old.is_none_or(|v| {
            v["status"] != "approved"
                || v["decidedBy"] != data["decidedBy"]
                || v["decidedAt"] != data["decidedAt"]
        })
    {
        return Some("A different authorized administrator must approve this lighting request in the destination workspace.".into());
    }
    if lighting
        && old.is_some_and(|r| {
            r["status"] != "requested"
                && r["status"] != data["status"]
                && data["status"] != "withdrawn"
        })
    {
        return Some(
            "A previous lighting decision cannot be overwritten. Review the request in its season."
                .into(),
        );
    }
    None
}
pub fn write(
    conn: &Connection,
    league: &str,
    season: &str,
    data: &Value,
    lighting: bool,
    map: &impl Fn(&str) -> String,
) -> Result<()> {
    let mut row = data.clone();
    history::remap(&mut row, map);
    let key = |k: &str| row[k].as_str();
    if row["withdrawnAt"].is_null() && (!lighting || row["status"] != "rejected") {
        crate::local_domain::check_portable_override_window(conn, league, season, &row, lighting)?;
    }
    let n = if lighting {
        db(conn.execute("INSERT INTO local_practice_lighting(id,league_id,origin_season_id,slot_id,first_date,last_date,status,requested_by,requested_at,decided_by,decided_at,withdrawn_by,withdrawn_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET status=excluded.status,decided_by=excluded.decided_by,decided_at=excluded.decided_at,withdrawn_by=excluded.withdrawn_by,withdrawn_at=excluded.withdrawn_at WHERE league_id=excluded.league_id AND origin_season_id=excluded.origin_season_id",params![key("id"),league,season,key("slotId"),key("firstDate"),key("lastDate"),key("status"),key("requestedBy"),key("requestedAt"),key("decidedBy"),key("decidedAt"),key("withdrawnBy"),key("withdrawnAt")]))?
    } else {
        db(conn.execute("INSERT INTO local_practice_exceptions(id,season_id,practice_id,first_date,last_date,kind,slot_id,reason,cause_kind,cause_id,created_by,created_at,withdrawn_by,withdrawn_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET withdrawn_by=excluded.withdrawn_by,withdrawn_at=excluded.withdrawn_at WHERE season_id=excluded.season_id AND practice_id=excluded.practice_id",params![key("id"),season,key("practiceId"),key("firstDate"),key("lastDate"),key("kind"),key("slotId"),key("reason"),key("causeKind"),key("causeId"),key("createdBy"),key("createdAt"),key("withdrawnBy"),key("withdrawnAt")]))?
    };
    if n == 1 {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}

/// Validate the final transaction, after both exception withdrawals and replacements are present.
pub fn validate_bookings(
    conn: &Connection,
    league: &str,
    touched: &std::collections::BTreeSet<(String, String)>,
) -> Result<()> {
    let lighting:bool=db(conn.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_lighting a JOIN local_practice_lighting b ON a.slot_id=b.slot_id AND a.id<b.id AND a.first_date<=b.last_date AND b.first_date<=a.last_date WHERE a.league_id=? AND a.status='approved' AND b.status='approved')",[league],|r|r.get(0)))?;
    if lighting {
        return Err(
            "ARCHIVE_CONFLICT: Another lighting approval already covers this slot and date range."
                .into(),
        );
    }
    for (season, practice) in touched {
        let overlapping:bool=db(conn.query_row("SELECT EXISTS(SELECT 1 FROM local_practice_exceptions a JOIN local_practice_exceptions b ON a.practice_id=b.practice_id AND a.id<b.id AND a.first_date<=COALESCE(b.last_date,'9999-12-31') AND b.first_date<=COALESCE(a.last_date,'9999-12-31') WHERE a.season_id=? AND a.practice_id=? AND a.withdrawn_at IS NULL AND b.withdrawn_at IS NULL)",params![season,practice],|r|r.get(0)))?;
        if overlapping {
            return Err("ARCHIVE_CONFLICT: Two dated changes cover the same occurrence. Review the practice dates.".into());
        }
        crate::local_domain::check_portable_override_bookings(conn, league, season, practice)?;
    }
    Ok(())
}
