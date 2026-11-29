use super::*;
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::HashSet;
#[cfg(test)]
#[path = "people_tests.rs"]
mod tests;

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct CoachRow {
    full_name: String,
    email: String,
    status: Option<String>,
    can_coach_multiple_teams: Option<bool>,
    certifications: Option<Vec<String>>,
    child_registration_ids: Option<Vec<String>>,
}
#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Evaluation {
    registration_id: String,
    years_played: Option<u8>,
    skill_tier: Option<String>,
    rating: Option<u8>,
}
#[derive(Deserialize, Serialize)]
#[serde(
    tag = "kind",
    content = "rows",
    rename_all = "camelCase",
    deny_unknown_fields
)]
pub(super) enum Import {
    Coaches(Vec<CoachRow>),
    Evaluations(Vec<Evaluation>),
}
impl Import {
    pub(super) fn token(
        &self,
        profile: &str,
        league: &str,
        season: &str,
        revision: i64,
    ) -> Result<String> {
        Ok(format!(
            "{:x}",
            Sha256::digest(serde_json::to_vec(&(
                profile, league, season, revision, self
            ))?)
        ))
    }
}

fn linked_players(db: &Connection, coach: &str) -> Result<Vec<String>> {
    let mut s = db
        .prepare("SELECT player_id FROM local_coach_children WHERE coach_id=? ORDER BY position")?;
    let ids = s
        .query_map([coach], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(ids)
}
pub(super) fn read(db: &Connection, season: &str) -> Result<Vec<Value>> {
    let mut s=db.prepare("SELECT id,full_name,email,status,can_coach_multiple_teams,certifications,modified_by,modified_at FROM local_coaches WHERE season_id=? ORDER BY full_name COLLATE NOCASE,id")?;
    let mut q = s.query([season])?;
    let mut out = Vec::new();
    while let Some(r) = q.next()? {
        let key: String = r.get(0)?;
        let cert: Vec<String> = serde_json::from_str(&r.get::<_, String>(5)?)?;
        out.push(json!({"id":key,"fullName":r.get::<_,String>(1)?,"email":r.get::<_,String>(2)?,"status":r.get::<_,String>(3)?,"canCoachMultipleTeams":r.get::<_,bool>(4)?,"certifications":cert,"childPlayerIds":linked_players(db,&key)?,"modifiedBy":r.get::<_,String>(6)?,"modifiedAt":r.get::<_,String>(7)?}));
    }
    Ok(out)
}
pub(super) fn assignments(db: &Connection, team: &str) -> Result<Value> {
    let mut q = db.prepare(
        "SELECT coach_id,role FROM local_team_coaches WHERE team_id=? ORDER BY role DESC,position",
    )?;
    let rows = q
        .query_map([team], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let head = rows.iter().find(|(_, r)| r == "lead").map(|(id, _)| id);
    let assistants: Vec<_> = rows
        .iter()
        .filter(|(_, r)| r == "assistant")
        .map(|(id, _)| id)
        .collect();
    Ok(json!({"leadCoachId":head,"assistantCoachIds":assistants}))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Assignment {
    pub(super) team_id: String,
    pub(super) lead_coach_id: Option<String>,
    pub(super) assistant_coach_ids: Vec<String>,
}
pub(super) fn assign(
    db: &Connection,
    season: &str,
    a: Assignment,
    revision: i64,
) -> Result<(Value, Value)> {
    if !db.query_row("SELECT EXISTS(SELECT 1 FROM local_teams t JOIN local_divisions d ON t.division_id=d.id WHERE d.season_id=? AND t.id=? AND t.is_external=0)",params![season,id(&a.team_id)?],|r|r.get::<_,bool>(0))?{return Err(invalid("The named team is outside this season."))}
    let before = assignments(db, &a.team_id)?;
    let mut seen = HashSet::new();
    for coach in a.lead_coach_id.iter().chain(a.assistant_coach_ids.iter()) {
        if !seen.insert(id(coach)?) {
            return Err(invalid("A coach may only be listed once on the same team."));
        }
        let(status,multiple):(String,bool)=db.query_row("SELECT status,can_coach_multiple_teams FROM local_coaches WHERE id=? AND season_id=?",params![coach,season],|r|Ok((r.get(0)?,r.get(1)?))).optional()?.ok_or_else(||invalid("A selected coach is outside this season."))?;
        if status == "inactive" {
            return Err(invalid("An inactive coach cannot be assigned."));
        }
        if !multiple
            && db.query_row(
                "SELECT EXISTS(SELECT 1 FROM local_team_coaches WHERE coach_id=? AND team_id<>?)",
                params![coach, a.team_id],
                |r| r.get::<_, bool>(0),
            )?
        {
            return Err(Error(
                "CONFLICT: This coach already has a team and has not accepted multiple teams."
                    .into(),
            ));
        }
    }
    db.execute(
        "DELETE FROM local_team_coaches WHERE team_id=?",
        [&a.team_id],
    )?;
    if let Some(lead) = &a.lead_coach_id {
        db.execute(
            "INSERT INTO local_team_coaches(team_id,coach_id,role,position) VALUES(?,?,'lead',0)",
            params![a.team_id, lead],
        )?;
    }
    for (index, coach) in a.assistant_coach_ids.iter().enumerate() {
        db.execute("INSERT INTO local_team_coaches(team_id,coach_id,role,position) VALUES(?,?,'assistant',?)",params![a.team_id,coach,index as i64])?;
    }
    Ok((
        json!({"id":a.team_id,"revision":revision}),
        json!({"action":"team.coaches_changed","seasonId":season,"entityId":a.team_id,"before":before,"after":assignments(db,&a.team_id)?}),
    ))
}

#[derive(Default)]
struct Counts {
    created: usize,
    updated: usize,
    unchanged: usize,
    unmatched: usize,
    diffs: Vec<Value>,
    history: Vec<Value>,
    warnings: Vec<Value>,
}
impl Counts {
    fn record(
        &mut self,
        id: &str,
        name: &str,
        prior: Option<&Value>,
        after: &Value,
        actor: Option<&str>,
        at: Option<&str>,
    ) {
        if prior == Some(after) {
            self.unchanged += 1;
            return;
        }
        if let Some(before) = prior {
            self.updated += 1;
            let fields: Vec<_> = after
                .as_object()
                .unwrap()
                .iter()
                .filter(|(key, value)| before.get(key) != Some(*value))
                .map(|(key, value)| json!({"field":key,"before":before[key],"after":value}))
                .collect();
            self.diffs.push(
                json!({"id":id,"name":name,"previousActor":actor,"previousAt":at,"fields":fields}),
            );
        } else {
            self.created += 1;
        }
        self.history
            .push(json!({"id":id,"before":prior,"after":after}));
    }
}
pub(crate) fn portable_coach_email(email: &str) -> bool {
    norm_email(email).is_ok_and(|v| v == email)
}
fn norm_email(email: &str) -> Result<String> {
    static EMAIL: std::sync::LazyLock<regex::Regex> = std::sync::LazyLock::new(|| {
        regex::Regex::new(r"^[^\s@]+@[^\s@]+\.[^\s@]+$").expect("constant email expression")
    });
    let email = label(email, 254)?.to_lowercase();
    if !EMAIL.is_match(&email) {
        return Err(invalid("A coach needs a valid email address."));
    }
    Ok(email)
}
fn coach(
    db: &Connection,
    profile: &str,
    season: &str,
    row: &CoachRow,
    index: usize,
    counts: &mut Counts,
) -> Result<()> {
    let email = norm_email(&row.email)?;
    let name = label(&row.full_name, 160)?;
    let old=db.query_row("SELECT id,full_name,status,can_coach_multiple_teams,certifications,modified_by,modified_at FROM local_coaches WHERE season_id=? AND email=?",params![season,email],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?,r.get::<_,bool>(3)?,r.get::<_,String>(4)?,r.get::<_,String>(5)?,r.get::<_,String>(6)?))).optional()?;
    let key = old
        .as_ref()
        .map(|v| v.0.clone())
        .unwrap_or_else(|| Uuid::new_v4().to_string());
    let previous_children = linked_players(db, &key)?;
    let prior = if let Some((_, name, status, multi, cert, _, _)) = &old {
        Some(
            json!({"fullName":name,"status":status,"canCoachMultipleTeams":multi,"certifications":serde_json::from_str::<Vec<String>>(cert)?,"childPlayerIds":previous_children}),
        )
    } else {
        None
    };
    let status = row
        .status
        .as_deref()
        .or_else(|| old.as_ref().map(|v| v.2.as_str()))
        .unwrap_or("active");
    if !matches!(status, "active" | "pending-confirmation" | "inactive") {
        return Err(invalid("A coach status is not recognized."));
    }
    let multi = row
        .can_coach_multiple_teams
        .unwrap_or_else(|| old.as_ref().is_some_and(|v| v.3));
    if let Some((_, _, prior_status, prior_multiple, _, _, _)) = &old {
        let deactivating = status == "inactive" && prior_status != "inactive";
        let limiting = !multi && *prior_multiple;
        if deactivating || limiting {
            let count: i64 = db.query_row(
                "SELECT count(*) FROM local_team_coaches WHERE coach_id=?",
                [&key],
                |r| r.get(0),
            )?;
            if deactivating && count > 0 {
                return Err(Error(format!("CONFLICT: Remove this coach from {count} assigned team(s) before setting them inactive.")));
            }
            if limiting && count > 1 {
                return Err(Error(format!("CONFLICT: This coach is assigned to {count} teams. Keep one assignment before clearing the multiple-teams setting.")));
            }
        }
    }
    let certifications = match &row.certifications {
        Some(c) => {
            for v in c {
                label(v, 120)?;
            }
            c.clone()
        }
        None => old
            .as_ref()
            .map(|v| serde_json::from_str::<Vec<String>>(&v.4))
            .transpose()?
            .unwrap_or_default(),
    };
    let children = if let Some(ids) = &row.child_registration_ids {
        let mut found = Vec::new();
        let mut seen = HashSet::new();
        for ext in ids {
            let ext = label(ext, 500)?;
            if !seen.insert(ext) {
                continue;
            }
            let child = db
                .query_row(
                    "SELECT id FROM local_players WHERE season_id=? AND external_id=?",
                    params![season, ext],
                    |r| r.get::<_, String>(0),
                )
                .optional()?;
            match child {
                Some(id) => found.push(id),
                None => counts
                    .warnings
                    .push(json!({"row":index,"code":"unmatched-child"})),
            }
        }
        found
    } else {
        previous_children
    };
    let after = json!({"fullName":name,"status":status,"canCoachMultipleTeams":multi,"certifications":certifications,"childPlayerIds":children});
    counts.record(
        &key,
        name,
        prior.as_ref(),
        &after,
        old.as_ref().map(|v| v.5.as_str()),
        old.as_ref().map(|v| v.6.as_str()),
    );
    if prior.as_ref() == Some(&after) {
        return Ok(());
    }
    if let Some(changed) = counts.history.last_mut() {
        changed["email"] = json!(&email);
    }
    db.execute("INSERT INTO local_coaches(id,season_id,email,full_name,status,can_coach_multiple_teams,certifications,modified_by) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET full_name=excluded.full_name,status=excluded.status,can_coach_multiple_teams=excluded.can_coach_multiple_teams,certifications=excluded.certifications,modified_by=excluded.modified_by,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now')",params![key,season,email,name,status,multi,serde_json::to_string(&certifications)?,profile])?;
    if row.child_registration_ids.is_some() {
        db.execute("DELETE FROM local_coach_children WHERE coach_id=?", [&key])?;
        for (i, p) in children.iter().enumerate() {
            db.execute(
                "INSERT INTO local_coach_children(coach_id,player_id,position) VALUES(?,?,?)",
                params![key, p, i as i64],
            )?;
        }
    }
    Ok(())
}

fn evaluation(
    db: &Connection,
    profile: &str,
    season: &str,
    row: &Evaluation,
    index: usize,
    counts: &mut Counts,
) -> Result<()> {
    let ext = label(&row.registration_id, 500)?;
    if row.years_played.is_some_and(|n| n > 30)
        || row.rating.is_some_and(|n| !(1..=5).contains(&n))
        || row
            .skill_tier
            .as_deref()
            .is_some_and(|s| !matches!(s, "novice" | "developing" | "advanced"))
    {
        return Err(invalid(
            "An evaluation has an out-of-range experience, rating or skill tier.",
        ));
    }
    let old=db.query_row("SELECT id,attributes,rating,modified_by,modified_at FROM local_players WHERE season_id=? AND external_id=?",params![season,ext],|r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<u8>>(2)?,r.get::<_,String>(3)?,r.get::<_,String>(4)?))).optional()?;
    let Some((key, raw, rating, actor, at)) = old else {
        counts.unmatched += 1;
        counts
            .warnings
            .push(json!({"row":index,"code":"unmatched-player"}));
        return Ok(());
    };
    let mut p: Value = serde_json::from_str(&raw)?;
    let before =
        json!({"yearsPlayed":p["years_played"],"skillTier":p["skill_tier"],"rating":rating});
    if let Some(v) = row.years_played {
        p["years_played"] = json!(v);
    }
    if let Some(v) = &row.skill_tier {
        p["skill_tier"] = json!(v);
    }
    let next_rating = row.rating.or(rating);
    let after =
        json!({"yearsPlayed":p["years_played"],"skillTier":p["skill_tier"],"rating":next_rating});
    let name = format!(
        "{} {}",
        p["first_name"].as_str().unwrap_or(""),
        p["last_name"].as_str().unwrap_or("")
    );
    counts.record(&key, &name, Some(&before), &after, Some(&actor), Some(&at));
    if after != before {
        db.execute("UPDATE local_players SET attributes=?,rating=?,modified_by=?,modified_at=strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id=? AND season_id=?",params![p.to_string(),next_rating,profile,key,season])?;
    }
    Ok(())
}
pub(super) fn apply(
    db: &Connection,
    profile: &str,
    season: &str,
    rows: &Import,
    revision: i64,
) -> Result<(Value, Value)> {
    let mut counts = Counts::default();
    let mut seen = HashSet::new();
    let n = match rows {
        Import::Coaches(rows) => rows.len(),
        Import::Evaluations(rows) => rows.len(),
    };
    if !(1..=10000).contains(&n) {
        return Err(invalid("Choose one to 10,000 rows."));
    }
    match rows {
        Import::Coaches(rows) => {
            for (i, r) in rows.iter().enumerate() {
                if !seen.insert(norm_email(&r.email)?) {
                    return Err(invalid("The same coach email occurs more than once."));
                }
                coach(db, profile, season, r, i + 1, &mut counts)?;
            }
        }
        Import::Evaluations(rows) => {
            for (i, r) in rows.iter().enumerate() {
                if !seen.insert(label(&r.registration_id, 500)?.to_owned()) {
                    return Err(invalid("The same registration ID occurs more than once."));
                }
                evaluation(db, profile, season, r, i + 1, &mut counts)?;
            }
        }
    }
    Ok((
        json!({"revision":revision,"created":counts.created,"updated":counts.updated,"unchanged":counts.unchanged,"unmatched":counts.unmatched,"changes":counts.diffs,"warnings":counts.warnings}),
        json!({"seasonId":season,"records":counts.history}),
    ))
}
