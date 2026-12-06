use super::model::{text_ok, valid_id, Content, Record, Result, INVALID};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Lifecycle {
    pub status: String,
    pub inferred: bool,
    pub cutoff_mode: String,
    pub cutoff_month: Option<u8>,
    pub cutoff_day: Option<u8>,
}
impl Lifecycle {
    pub(super) fn legacy(selected: bool) -> Self {
        Self {
            status: if selected { "active" } else { "draft" }.into(),
            inferred: true,
            cutoff_mode: "school_year_aug_jul".into(),
            cutoff_month: None,
            cutoff_day: None,
        }
    }
    pub(super) fn validate(&self) -> Result<()> {
        if !matches!(self.status.as_str(), "draft" | "active" | "completed") {
            return Err(INVALID.into());
        }
        crate::local_domain::validate_portable_cutoff(
            &json!({"mode":self.cutoff_mode,"month":self.cutoff_month,"day":self.cutoff_day}),
        )
    }
}
pub(super) struct LockedSeasons {
    completed: BTreeMap<String, String>,
    divisions: BTreeMap<String, String>,
    players: BTreeSet<String>,
}
impl LockedSeasons {
    pub(super) fn new(current: &BTreeMap<&str, &Content>, incoming: &[Record]) -> Self {
        let mut result = Self {
            completed: BTreeMap::new(),
            divisions: BTreeMap::new(),
            players: BTreeSet::new(),
        };
        for (id, c) in current {
            match c {
                Content::Season {
                    lifecycle: Some(life),
                    name,
                    ..
                } if life.status == "completed" => {
                    result.completed.insert(id.to_string(), name.clone());
                }
                Content::Player { season, .. } => {
                    result.players.insert(season.clone());
                }
                _ => (),
            }
        }
        for (id, c) in current
            .iter()
            .map(|(&id, &c)| (id, c))
            .chain(incoming.iter().map(|r| (r.lineage.as_str(), &r.content)))
        {
            if let Content::Division { season, .. } = c {
                result.divisions.insert(id.to_owned(), season.clone());
            }
        }
        result
    }
    pub(super) fn blocked(
        &self,
        id: &str,
        old: Option<&Content>,
        after: &Content,
    ) -> Option<String> {
        let season = match after {
            Content::Season { .. } => Some(id),
            Content::Team { division, .. } => self.divisions.get(division).map(String::as_str),
            Content::Facility { season, .. } => season.as_deref(),
            Content::Division { season, .. }
            | Content::PracticeException { season, .. }
            | Content::PracticeLighting { season, .. }
            | Content::PracticePreference { season, .. }
            | Content::HistoricalGame { season, .. }
            | Content::RemovedFacility { season, .. }
            | Content::RemovedCoach { season, .. }
            | Content::Coach { season, .. }
            | Content::Player { season, .. }
            | Content::RosterRun { season, .. }
            | Content::RemovedFixture { season, .. }
            | Content::RemovedBlackout { season, .. }
            | Content::Schedule { season, .. }
            | Content::ScheduleFileJob { season, .. }
            | Content::FixtureSource { season, .. }
            | Content::ScheduleFileKey { season, .. } => Some(season.as_str()),
            _ => None,
        };
        if let Some(name) = season.and_then(|s| self.completed.get(s)) {
            return Some(format!("{} is completed and read-only. Open a separate league copy to inspect a different version.",name));
        }
        match (old, after) {
            (
                Some(Content::Season {
                    lifecycle: Some(prior),
                    name,
                    ..
                }),
                Content::Season {
                    lifecycle: Some(next),
                    ..
                },
            ) => {
                if prior.status == "active" && next.status == "draft" {
                    return Some(format!("{} is already active. A previous draft cannot replace this season's activation.",name));
                }
                if (&prior.cutoff_mode, prior.cutoff_month, prior.cutoff_day)
                    != (&next.cutoff_mode, next.cutoff_month, next.cutoff_day)
                    && (prior.status != "draft" || self.players.contains(id))
                {
                    return Some(format!("{} already has an active age policy or registered players. Use a new draft season for a different cutoff.",name));
                }
            }
            (
                Some(Content::Division {
                    eligibility: before,
                    name,
                    ..
                }),
                Content::Division {
                    eligibility: after,
                    season,
                    ..
                },
            ) if self.players.contains(season)
                && ["birthdateStart", "birthdateEnd"].iter().any(|key| {
                    before
                        .as_ref()
                        .and_then(|v| v.get(key))
                        .unwrap_or(&Value::Null)
                        != after
                            .as_ref()
                            .and_then(|v| v.get(key))
                            .unwrap_or(&Value::Null)
                }) =>
            {
                return Some(format!("Registered players already use this season's eligibility dates. Use a new draft season for different eligibility dates on {name}."));
            }
            _ => (),
        }
        None
    }
}
fn shape(v: &Value, keys: &[&str]) -> Result<()> {
    if v.as_object()
        .is_some_and(|m| m.len() == keys.len() && keys.iter().all(|k| m.contains_key(*k)))
    {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}
fn yes(value: bool) -> Result<()> {
    if value {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}
fn identity(v: &Value) -> Result<()> {
    shape(v, &["id", "name"])?;
    yes(v["id"].as_str().is_some_and(valid_id)
        && v["name"].as_str().is_some_and(|s| text_ok(s, 160)))
}
pub(super) fn check_history(action: &str, c: &Value) -> Result<()> {
    yes(c["seasonId"].as_str().is_some_and(valid_id))?;
    match action {
        "saveSeasonCutoff" => {
            shape(c, &["action", "seasonId", "before", "after"])?;
            yes(c["action"] == "season.cutoff_changed")?;
            for key in ["before", "after"] {
                crate::local_domain::validate_portable_cutoff(&c[key])?;
            }
        }
        "activateSeason" => {
            shape(c, &["action", "seasonId", "before", "after"])?;
            yes(c["action"] == "season.activated" && c["after"]["id"] == c["seasonId"])?;
            if !c["before"].is_null() {
                identity(&c["before"])?;
            }
            identity(&c["after"])?;
        }
        "createDivision" => {
            shape(c, &["action", "seasonId", "entityId", "after"])?;
            shape(&c["after"], &["name"])?;
            yes(c["action"] == "division.created"
                && c["entityId"].as_str().is_some_and(valid_id)
                && c["after"]["name"].as_str().is_some_and(|v| text_ok(v, 160)))?;
        }
        "createSeasonFrom" => {
            shape(c, &["action", "seasonId", "sourceSeasonId", "after"])?;
            let p = &c["after"];
            yes(c["action"] == "season.created_from"
                && c["sourceSeasonId"] == p["source"]["id"]
                && p["revision"].as_u64().is_some())?;
            shape(
                p,
                &[
                    "source",
                    "draft",
                    "divisions",
                    "shared",
                    "excluded",
                    "revision",
                ],
            )?;
            identity(&p["source"])?;
            let draft = &p["draft"];
            shape(
                draft,
                &[
                    "name",
                    "seasonYear",
                    "startDate",
                    "endDate",
                    "timeZone",
                    "ageCutoffMode",
                    "ageCutoffMonth",
                    "ageCutoffDay",
                ],
            )?;
            yes(draft["name"].as_str().is_some_and(|s| text_ok(s, 160))
                && draft["seasonYear"]
                    .as_i64()
                    .is_some_and(|v| (1900..=2200).contains(&v)))?;
            crate::local_domain::validate_portable_cutoff(
                &json!({"mode":draft["ageCutoffMode"],"month":draft["ageCutoffMonth"],"day":draft["ageCutoffDay"]}),
            )?;
            if !draft["timeZone"].is_null()
                || !draft["startDate"].is_null()
                || !draft["endDate"].is_null()
            {
                crate::local_domain::validate_portable_season(
                    &json!({"timeZone":draft["timeZone"],"startDate":draft["startDate"],"endDate":draft["endDate"]}),
                )?;
            }
            for (k, keys) in [
                (
                    "shared",
                    if p["shared"].get("practiceSlots").is_some() {
                        &[
                            "venues",
                            "fields",
                            "practiceSlots",
                            "gameSlots",
                            "blackouts",
                        ][..]
                    } else {
                        &["venues", "fields"][..]
                    },
                ),
                (
                    "excluded",
                    &[
                        "players",
                        "coaches",
                        "teams",
                        "games",
                        "practices",
                        "practiceSlots",
                        "gameSlots",
                        "blackouts",
                        "gameScores",
                        "gameTbd",
                        "practiceTbd",
                    ][..],
                ),
            ] {
                shape(&p[k], keys)?;
                yes(keys.iter().all(|name| p[k][name].as_u64().is_some()))?;
            }
            for original in p["divisions"].as_array().ok_or(INVALID)? {
                let mut d = original.clone();
                if let Some(aliases) = d.as_object_mut().ok_or(INVALID)?.remove("importAliases") {
                    let labels: Vec<String> =
                        serde_json::from_value(aliases).map_err(|_| INVALID)?;
                    yes(crate::local_domain::valid_division_aliases(
                        d["name"].as_str().ok_or(INVALID)?,
                        &labels,
                    ))?;
                }
                shape(
                    &d,
                    &[
                        "name",
                        "birthdateStart",
                        "birthdateEnd",
                        "rosterLimits",
                        "minAge",
                        "maxAge",
                        "genderPolicy",
                        "practicesPerWeek",
                        "practiceOnly",
                        "practiceMinutes",
                        "practicePairs",
                    ],
                )?;
                yes(d["name"].as_str().is_some_and(|s| text_ok(s, 160)))?;
                crate::local_domain::validate_portable_band(
                    &json!({"minAge":d["minAge"],"maxAge":d["maxAge"],"genderPolicy":d["genderPolicy"],"birthdateStart":d["birthdateStart"],"birthdateEnd":d["birthdateEnd"]}),
                )?;
                crate::local_domain::validate_portable_limits(&d["rosterLimits"])?;
                let rules:super::model::ScheduleRules=serde_json::from_value(json!({"practicesPerWeek":d["practicesPerWeek"],"practiceOnly":d["practiceOnly"],"practiceMinutes":d["practiceMinutes"],"practicePairs":d["practicePairs"]})).map_err(|_|INVALID)?;
                yes(rules.practices_per_week <= 7 && rules.valid_preferences())?;
            }
        }
        _ => return Err(INVALID.into()),
    }
    Ok(())
}
