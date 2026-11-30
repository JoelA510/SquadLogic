use super::types::{code, valid_id, Kind, Outcome, Receipt, Terminal};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Parameters {
    pub source: Option<String>,
    pub import_job_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub organization_id: Option<String>,
    pub arrive_published: Option<bool>,
    pub previous_run_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub generation_mode: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub team_count: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub slot_count: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub practice_only_team_count: Option<u32>,
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Summary {
    pub total_assignments: Option<u32>,
    pub source: Option<String>,
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Scheduler {
    pub scope: String,
    pub method: String,
    pub season_settings_id: Option<String>,
    pub started_at: Option<String>,
    pub updated_at: String,
    pub parameters: Parameters,
    pub metrics: BTreeMap<String, f64>,
    pub termination_reason: Option<String>,
    pub summary: Summary,
    pub warnings: Vec<super::types::Finding>,
    pub not_judged: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub game_review: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub practice_review: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub team_review: Option<serde_json::Value>,
}
impl Scheduler {
    pub fn valid(&self, receipt: &Receipt) -> bool {
        let stamp = |t: &str| chrono::DateTime::parse_from_rfc3339(t).ok();
        receipt.operation_kind == Kind::Scheduler
            && matches!(
                receipt.status,
                Terminal::Completed
                    | Terminal::CompletedWithWarnings
                    | Terminal::NeedsFix
                    | Terminal::Failed
            )
            && matches!(self.scope.as_str(), "team" | "game" | "practice")
            && code(&self.method)
            && self.termination_reason.as_deref().is_none_or(code)
            && stamp(&self.updated_at).is_some()
            && self
                .started_at
                .as_deref()
                .is_none_or(|s| stamp(s).is_some())
            && self
                .started_at
                .as_deref()
                .and_then(stamp)
                .zip(receipt.completed_at.as_deref().and_then(stamp))
                .is_none_or(|(a, b)| {
                    a <= b
                        || (receipt.source == super::types::Origin::Hosted
                            && ((self.scope == "game" && self.game_review.is_some())
                                || (self.scope == "practice" && self.practice_review.is_some())))
                })
            && [
                &self.season_settings_id,
                &self.parameters.import_job_id,
                &self.parameters.previous_run_id,
            ]
            .iter()
            .all(|id| id.as_deref().is_none_or(valid_id))
            && self.parameters.source.as_deref().is_none_or(code)
            && self.parameters.generation_mode.as_deref().is_none_or(code)
            && self.summary.source.as_deref().is_none_or(code)
            && (!matches!(self.method.as_str(), "import")
                || (self.parameters.source.as_deref() == Some("import")
                    && self.parameters.import_job_id.is_some()
                    && self.summary.source.as_deref() == Some("import")))
            && self
                .parameters
                .organization_id
                .as_deref()
                .is_none_or(valid_id)
            && self
                .game_review
                .as_ref()
                .is_none_or(|value| self.scope == "game" && super::generated_games::valid(value))
            && self
                .team_review
                .as_ref()
                .is_none_or(|doc| self.scope == "team" && super::generated_teams::valid(doc))
            && self.practice_review.as_ref().is_none_or(|doc| {
                self.scope == "practice" && super::generated_practices::valid(doc)
            })
            && self.metrics.iter().all(|(key, v)| {
                matches!(
                    key.as_str(),
                    "restarts"
                        | "bestScore"
                        | "elapsedMs"
                        | "seedScore"
                        | "iterations"
                        | "improvement"
                        | "progress"
                        | "generatedTeams"
                        | "assignedPlayers"
                        | "overflowPlayers"
                ) && v.is_finite()
            })
            && self.not_judged.len() <= 128
            && self.not_judged.iter().all(|s| code(s))
            && self.not_judged.iter().collect::<BTreeSet<_>>().len() == self.not_judged.len()
            && self.warnings.len() <= 5000
            && self.warnings.iter().all(|f| {
                code(&f.code)
                    && matches!(f.severity.as_str(), "warning" | "error" | "info")
                    && f.entity_ids.iter().all(|s| valid_id(s))
            })
    }
    pub fn map_ids(&mut self, map: &impl Fn(&str) -> String) {
        if let Some(report) = &mut self.team_review {
            super::generated_teams::remap(report, map);
        }
        if let Some(report) = &mut self.practice_review {
            super::generated_practices::remap(report, map);
        }
        if let Some(review) = &mut self.game_review {
            super::generated_games::remap(review, map);
        }
        for id in [
            &mut self.parameters.organization_id,
            &mut self.season_settings_id,
            &mut self.parameters.import_job_id,
            &mut self.parameters.previous_run_id,
        ]
        .into_iter()
        .flatten()
        {
            *id = map(id)
        }
        for row in &mut self.warnings {
            for id in &mut row.entity_ids {
                *id = map(id)
            }
        }
    }
    pub fn references(&self, mut f: impl FnMut(&str)) {
        if let Some(report) = &self.team_review {
            super::generated_teams::references(report, &mut f);
        }
        if let Some(report) = &self.practice_review {
            super::generated_practices::references(report, &mut f);
        }
        if let Some(review) = &self.game_review {
            super::generated_games::references(review, &mut f);
        }
        for id in [
            &self.parameters.organization_id,
            &self.season_settings_id,
            &self.parameters.import_job_id,
            &self.parameters.previous_run_id,
        ]
        .into_iter()
        .flatten()
        {
            f(id)
        }
        for row in &self.warnings {
            for id in &row.entity_ids {
                f(id)
            }
        }
    }
}
pub fn scope(receipt: &Receipt) -> Option<&str> {
    if let Outcome::SchedulerRun(run) = &receipt.outcome {
        Some(&run.scope)
    } else {
        None
    }
}
