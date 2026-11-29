use super::{
    model::{self, Content, Record, Result, INVALID},
    store::{db, read_rows},
};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Coach {
    pub full_name: String,
    pub email: String,
    pub status: String,
    pub can_coach_multiple_teams: bool,
    pub certifications: Vec<String>,
    pub child_player_ids: Vec<String>,
    pub modified_by: String,
    pub modified_at: String,
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Staff {
    pub lead_coach_id: Option<String>,
    pub assistant_coach_ids: Vec<String>,
}
impl Staff {
    pub fn validate(&self) -> Result<()> {
        let mut unique = BTreeSet::new();
        if self
            .lead_coach_id
            .iter()
            .chain(&self.assistant_coach_ids)
            .all(|id| model::valid_id(id) && unique.insert(id))
        {
            Ok(())
        } else {
            Err(INVALID.into())
        }
    }
}
impl Coach {
    pub fn validate(&self) -> Result<()> {
        let distinct = self.child_player_ids.iter().collect::<BTreeSet<_>>();
        if !model::text_ok(&self.full_name, 160)
            || !crate::local_domain::portable_coach_email(&self.email)
            || !matches!(
                self.status.as_str(),
                "active" | "inactive" | "pending-confirmation"
            )
            || !self.certifications.iter().all(|s| model::text_ok(s, 120))
            || self.child_player_ids.len() != distinct.len()
            || !self.child_player_ids.iter().all(|id| model::valid_id(id))
            || !model::valid_id(&self.modified_by)
            || chrono::DateTime::parse_from_rfc3339(&self.modified_at).is_err()
        {
            return Err(INVALID.into());
        }
        Ok(())
    }
}
pub(super) fn staff(
    conn: &Connection,
    team: &str,
    map: &impl Fn(&str) -> String,
) -> rusqlite::Result<Option<Staff>> {
    let mut stmt = conn.prepare(
        "SELECT coach_id,role FROM local_team_coaches WHERE team_id=? ORDER BY role DESC,position",
    )?;
    let mut rows = stmt.query([team])?;
    let mut lead = None;
    let mut assistants = vec![];
    while let Some(row) = rows.next()? {
        let id = map(&row.get::<_, String>(0)?);
        if row.get::<_, String>(1)? == "lead" {
            lead = Some(id)
        } else {
            assistants.push(id);
        }
    }
    Ok((lead.is_some() || !assistants.is_empty()).then_some(Staff {
        lead_coach_id: lead,
        assistant_coach_ids: assistants,
    }))
}
pub(super) fn read(
    conn: &Connection,
    league: &str,
    map: &impl Fn(&str) -> String,
) -> Result<Vec<Record>> {
    let mut children = db(conn
        .prepare("SELECT player_id FROM local_coach_children WHERE coach_id=? ORDER BY position"))?;
    read_rows(conn,"SELECT c.id,c.season_id,c.full_name,c.email,c.status,c.can_coach_multiple_teams,c.certifications,c.modified_by,c.modified_at FROM local_coaches c JOIN local_seasons s ON s.id=c.season_id WHERE s.league_id=?",league,|r|{
        let id:String=r.get(0)?;
        let linked=children.query_map([&id],|row|Ok(map(&row.get::<_,String>(0)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
        let certs=serde_json::from_str(&r.get::<_,String>(6)?).map_err(|e|rusqlite::Error::FromSqlConversionFailure(6,rusqlite::types::Type::Text,Box::new(e)))?;
        Ok(Record{lineage:id,content:Content::Coach{season:map(&r.get::<_,String>(1)?),data:Coach{
            full_name:r.get(2)?,email:r.get(3)?,status:r.get(4)?,can_coach_multiple_teams:r.get(5)?,certifications:certs,child_player_ids:linked,modified_by:r.get(7)?,modified_at:r.get(8)?
        }}})
    })
}
pub(super) fn write_coach(
    conn: &Connection,
    id: &str,
    season: &str,
    c: &Coach,
    map: &impl Fn(&str) -> String,
) -> Result<()> {
    c.validate()?;
    super::apply::wrote(conn.execute("INSERT INTO local_coaches(id,season_id,email,full_name,status,can_coach_multiple_teams,certifications,modified_by,modified_at) VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET email=excluded.email,full_name=excluded.full_name,status=excluded.status,can_coach_multiple_teams=excluded.can_coach_multiple_teams,certifications=excluded.certifications,modified_by=excluded.modified_by,modified_at=excluded.modified_at WHERE season_id=excluded.season_id",
        params![id,season,c.email,c.full_name,c.status,c.can_coach_multiple_teams,serde_json::to_string(&c.certifications).map_err(|_|INVALID)?,c.modified_by,c.modified_at]))?;
    db(conn.execute("DELETE FROM local_coach_children WHERE coach_id=?", [id]))?;
    for (pos, child) in c.child_player_ids.iter().enumerate() {
        db(conn.execute(
            "INSERT INTO local_coach_children(coach_id,player_id,position) VALUES (?,?,?)",
            params![id, map(child), pos as i64],
        ))?;
    }
    Ok(())
}
pub(super) fn write_staff(
    conn: &Connection,
    id: &str,
    staff: Option<&Staff>,
    map: &impl Fn(&str) -> String,
) -> Result<()> {
    db(conn.execute("DELETE FROM local_team_coaches WHERE team_id=?", [id]))?;
    let Some(personnel) = staff else {
        return Ok(());
    };
    for (role, coaches) in [
        ("lead", personnel.lead_coach_id.as_slice()),
        ("assistant", personnel.assistant_coach_ids.as_slice()),
    ] {
        for (position, coach) in coaches.iter().enumerate() {
            db(conn.execute(
                "INSERT INTO local_team_coaches(team_id,coach_id,role,position) VALUES (?,?,?,?)",
                params![id, map(coach), role, position as i64],
            ))?;
        }
    }
    Ok(())
}
pub(super) fn optional_fields(value: &Value, keys: &[&str]) -> bool {
    value
        .as_object()
        .is_some_and(|v| v.keys().all(|k| keys.contains(&k.as_str())))
}
pub(super) fn import_change(value: &Value) -> Result<()> {
    if !optional_fields(value, &["seasonId", "records"])
        || !value["seasonId"].as_str().is_some_and(model::valid_id)
    {
        return Err(INVALID.into());
    }
    for row in value["records"]
        .as_array()
        .filter(|v| v.len() <= 10000)
        .ok_or(INVALID)?
    {
        if !optional_fields(row, &["id", "before", "after", "email"])
            || row.get("email").is_some_and(|v| {
                !v.as_str()
                    .is_some_and(crate::local_domain::portable_coach_email)
                    || row["after"].get("fullName").is_none()
            })
            || !row["id"].as_str().is_some_and(model::valid_id)
            || row["after"].is_null()
        {
            return Err(INVALID.into());
        }
        for data in [&row["before"], &row["after"]] {
            if data.is_null() {
                continue;
            }
            let ok = if data.get("fullName").is_some() {
                optional_fields(
                    data,
                    &[
                        "fullName",
                        "status",
                        "canCoachMultipleTeams",
                        "certifications",
                        "childPlayerIds",
                    ],
                ) && data["fullName"]
                    .as_str()
                    .is_some_and(|s| model::text_ok(s, 160))
                    && matches!(
                        data["status"].as_str(),
                        Some("active" | "inactive" | "pending-confirmation")
                    )
                    && data["canCoachMultipleTeams"].is_boolean()
                    && data["certifications"].as_array().is_some_and(|v| {
                        v.iter()
                            .all(|s| s.as_str().is_some_and(|t| model::text_ok(t, 120)))
                    })
                    && data["childPlayerIds"]
                        .as_array()
                        .is_some_and(|v| v.iter().all(|s| s.as_str().is_some_and(model::valid_id)))
            } else {
                optional_fields(data, &["yearsPlayed", "skillTier", "rating"])
                    && (data["yearsPlayed"].is_null()
                        || data["yearsPlayed"].as_u64().is_some_and(|v| v <= 30))
                    && (data["skillTier"].is_null()
                        || matches!(
                            data["skillTier"].as_str(),
                            Some("novice" | "developing" | "advanced")
                        ))
                    && (data["rating"].is_null()
                        || data["rating"]
                            .as_u64()
                            .is_some_and(|v| (1..=5).contains(&v)))
            };
            if !ok {
                return Err(INVALID.into());
            }
        }
    }
    Ok(())
}

pub(super) fn validate_active_staff(records: &BTreeMap<&str, &Content>) -> Result<()> {
    let mut occupied = BTreeSet::new();
    for value in records.values() {
        let Content::Team {
            staff: Some(staff),
            name,
            ..
        } = value
        else {
            continue;
        };
        for id in staff.lead_coach_id.iter().chain(&staff.assistant_coach_ids) {
            let Some(Content::Coach { data, .. }) = records.get(id.as_str()) else {
                return Err(INVALID.into());
            };
            if data.status == "inactive" || (!occupied.insert(id) && !data.can_coach_multiple_teams)
            {
                return Err(format!("COACH_ASSIGNMENT: Review {}'s active status and team assignments for {} before confirming.",data.full_name,name));
            }
        }
    }
    Ok(())
}
