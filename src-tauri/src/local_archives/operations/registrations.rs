use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;

const FINALIZE: &[&str] = &[
    "staged_rows",
    "promoted_rows",
    "updated_players",
    "waitlisted_rows",
    "inserted_players",
    "created_divisions",
    "valid_staged_rows",
    "total_promoted_rows",
    "without_external_id",
    "validation_error_rows",
    "duplicate_external_rows",
    "unmatched_division_rows",
];
const BUDDIES: &[&str] = &[
    "promoted_rows",
    "requested_rows",
    "self_request_rows",
    "materialized_pairs",
    "invalid_code_groups",
    "existing_relationships",
    "inserted_relationships",
    "unmatched_request_rows",
    "candidate_relationships",
    "unmatched_promoted_rows",
    "missing_external_id_rows",
    "nonreciprocal_request_rows",
    "cross_division_request_rows",
];
const HEADERS: &[&str] = &[
    "Registration ID",
    "First Name",
    "Last Name",
    "Date of Birth",
    "Division",
    "Player ID",
    "Program",
    "Program Name",
    "Team",
    "Team Name",
    "Gender",
    "Status",
    "Registration Status",
    "Natural Age",
    "Play Up",
    "Friend Request",
];

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct RegistrationReview(Value);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ReviewFields {
    started_at: Option<String>,
    heartbeat_at: Option<String>,
    progress_percent: Option<u8>,
    #[serde(rename = "usesSeasonAgeRule")]
    _uses_season_age_rule: bool,
    age_rule_revision: Option<String>,
    finalize: Option<BTreeMap<String, Value>>,
    buddy_pairs: Option<BTreeMap<String, Value>>,
    efficiency: Option<Efficiency>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Efficiency {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    latency: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    efficiency: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    needs_confirmation: Option<Vec<String>>,
}
fn valid_step(values: &BTreeMap<String, Value>, allowed: &[&str]) -> bool {
    matches!(
        values.get("status").and_then(Value::as_str),
        Some("completed" | "completed_with_warnings" | "failed")
    ) && values.iter().all(|(key, value)| {
        key == "status"
            || (allowed.contains(&key.as_str())
                && value.as_u64().is_some_and(|n| u32::try_from(n).is_ok()))
    })
}
impl RegistrationReview {
    pub fn confirms_promoted(&self, count: u32) -> bool {
        self.0
            .pointer("/finalize/total_promoted_rows")
            .and_then(Value::as_u64)
            == Some(u64::from(count))
    }

    pub fn valid(&self) -> bool {
        let Some(fields) = self.0.as_object() else {
            return false;
        };
        if fields.len() != 8 {
            return false;
        }
        serde_json::from_value::<ReviewFields>(self.0.clone()).is_ok_and(|review| review.valid())
    }
}
impl ReviewFields {
    fn valid(&self) -> bool {
        self.started_at
            .iter()
            .chain(&self.heartbeat_at)
            .all(|t| t.len() <= 64 && chrono::DateTime::parse_from_rfc3339(t).is_ok())
            && self.progress_percent.is_none_or(|n| n <= 100)
            && self.age_rule_revision.as_ref().is_none_or(|n| {
                n.parse::<i64>()
                    .is_ok_and(|value| value >= 0 && value.to_string() == *n)
            })
            && self
                .finalize
                .as_ref()
                .is_none_or(|step| valid_step(step, FINALIZE))
            && self
                .buddy_pairs
                .as_ref()
                .is_none_or(|step| valid_step(step, BUDDIES))
            && self.efficiency.as_ref().is_none_or(|e| {
                e.efficiency.is_none_or(|n| (0.0..=100.0).contains(&n))
                    && e.latency.is_none_or(|n| n.is_finite() && n >= 0.0)
                    && e.needs_confirmation.as_ref().is_none_or(|headers| {
                        headers.len() <= 100
                            && headers.iter().all(|h| HEADERS.contains(&h.as_str()))
                    })
            })
    }
}
