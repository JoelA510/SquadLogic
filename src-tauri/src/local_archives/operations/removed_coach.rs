use super::{
    super::{
        model::{Content, Record, Result, INVALID},
        people::Coach,
        store::{db, read_rows},
    },
    types::CoachEffect,
};
use rusqlite::{params, Connection, OptionalExtension};

pub fn read(conn: &Connection, league: &str, map: &impl Fn(&str) -> String) -> Result<Vec<Record>> {
    read_rows(
        conn,
        "SELECT id,season_id,before FROM local_removed_coaches WHERE league_id=?",
        league,
        |r| {
            let value: String = r.get(2)?;
            let mut coach: Coach = serde_json::from_str(&value).map_err(|e| {
                rusqlite::Error::FromSqlConversionFailure(
                    2,
                    rusqlite::types::Type::Text,
                    Box::new(e),
                )
            })?;
            for id in &mut coach.child_player_ids {
                *id = map(id);
            }
            Ok(Record {
                lineage: r.get(0)?,
                content: Content::RemovedCoach {
                    season: map(&r.get::<_, String>(1)?),
                    before: coach,
                },
            })
        },
    )
}
pub fn dependencies(conn: &Connection, id: &str) -> Result<Option<&'static str>> {
    let linked: bool = db(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_team_coaches WHERE coach_id=?1)",
        [id],
        |r| r.get(0),
    ))?;
    if linked {
        return Ok(Some(
            "Remove the coach's current team assignment before undoing this addition.",
        ));
    }
    let rule: bool = db(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM local_practice_preferences WHERE coach_id=?1)",
        [id],
        |r| r.get(0),
    ))?;
    Ok(rule.then_some(
        "A retained practice preference refers to this coach. Keep their historical record.",
    ))
}
pub fn retain(
    conn: &Connection,
    league: &str,
    season: &str,
    id: &str,
    coach: &Coach,
    map: &impl Fn(&str) -> String,
    existing: bool,
) -> Result<()> {
    let mut coach = coach.clone();
    for child in &mut coach.child_player_ids {
        *child = map(child);
    }
    coach.validate()?;
    if existing {
        if let Some(why) = dependencies(conn, id)? {
            return Err(format!("ARCHIVE_LOCKED: {why}"));
        }
        db(conn.execute("DELETE FROM local_coach_children WHERE coach_id=?", [id]))?;
        super::super::apply::wrote(conn.execute(
            "DELETE FROM local_coaches WHERE id=? AND season_id=?",
            params![id, season],
        ))?;
    }
    let serialized = serde_json::to_string(&coach).map_err(|_| INVALID)?;
    let n=db(conn.execute("INSERT INTO local_removed_coaches(id,league_id,season_id,before) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET before=excluded.before WHERE league_id=excluded.league_id AND season_id=excluded.season_id AND before=excluded.before",params![id,league,season,serialized]))?;
    if n == 1 {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}
pub fn record_deleted(
    conn: &Connection,
    league: &str,
    season: &str,
    entry: &CoachEffect,
) -> Result<()> {
    let who: Option<(String, String)> = db(conn
        .query_row(
            "SELECT modified_by,modified_at FROM local_coaches WHERE id=? AND season_id=?",
            params![entry.entity_id, season],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional())?;
    let (actor, when) = who.ok_or(INVALID)?;
    let value = &entry.after;
    let row = Coach {
        email: entry.email.clone(),
        full_name: value.full_name.clone(),
        status: value.status.clone(),
        can_coach_multiple_teams: value.can_coach_multiple_teams,
        certifications: value.certifications.clone(),
        child_player_ids: value.child_player_ids.clone(),
        modified_by: actor,
        modified_at: when,
    };
    retain(
        conn,
        league,
        season,
        &entry.entity_id,
        &row,
        &str::to_owned,
        true,
    )
}
