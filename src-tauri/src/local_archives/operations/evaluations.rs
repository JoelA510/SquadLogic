use super::types::{code, valid_id, Effects, Kind, Origin, Reason, Receipt, Terminal};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct HostedEvaluation {
    scope: Option<String>,
    pub scheduler_run_id: Option<String>,
    started_at: Option<String>,
    updated_at: String,
    idempotency_key: Option<String>,
    execution_ms: Option<i32>,
    severity: Option<String>,
    summary: Option<BTreeMap<String, Value>>,
    input: Option<BTreeMap<String, Value>>,
    auto_fix: Option<BTreeMap<String, Value>>,
    metrics: Vec<Measurement>,
}

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Measurement {
    id: String,
    key: String,
    value: Option<serde_json::Number>,
    thresholds: Option<BTreeMap<String, serde_json::Number>>,
    created_at: String,
}

fn timestamp(s: &str) -> Option<chrono::DateTime<chrono::FixedOffset>> {
    (s.len() <= 64)
        .then(|| chrono::DateTime::parse_from_rfc3339(s).ok())
        .flatten()
}

fn count(n: &Value) -> bool {
    n.as_u64().is_some_and(|v| u32::try_from(v).is_ok())
}

fn valid_summary(key: &str, value: &Value) -> bool {
    match key {
        "mode" => value == "verify",
        "ranIn" => value == "browser",
        "terminationReason" => value.as_str().is_some_and(code),
        "seedScore" | "bestScore" | "improvement" | "fairness_index" => value.is_number(),
        "restarts"
        | "teamCount"
        | "iterations"
        | "lockedLoaded"
        | "assignedCount"
        | "verifyRefused"
        | "timeTbdExcluded"
        | "unassignedCount"
        | "placementsProposed"
        | "preferKeepBreaches"
        | "approvedPreferencesLoaded"
        | "issueCount"
        | "errorCount"
        | "warningCount"
        | "practiceUnassigned"
        | "performanceMs" => count(value),
        "daylight" => value.as_object().is_some_and(|fields| {
            fields.iter().all(|(key, n)| {
                matches!(
                    key.as_str(),
                    "lockedRowsUnknown"
                        | "lockedRowsExamined"
                        | "placementsExamined"
                        | "litPlacementsExempt"
                        | "occurrencesExamined"
                        | "lockedRowsPastSunset"
                        | "placementsPastSunset"
                        | "lightingOverridesUnused"
                        | "unlitPlacementsExamined"
                        | "daylightUnknownPlacements"
                        | "occurrencesWithinDaylight"
                        | "daylightUnknownOccurrences"
                        | "undeclaredLightingPlacements"
                        | "lightingOverrideOccurrencesExempt"
                        | "lockedRowOccurrencesLightingExempt"
                        | "lockedRowOccurrencesLightingInProposedTbd"
                ) && count(n)
            })
        }),
        _ => false,
    }
}

fn valid_input(key: &str, value: &Value) -> bool {
    match key {
        "mode" => value == "verify",
        "digest" => value.as_str().is_some_and(|s| {
            s.len() == 64
                && s.bytes()
                    .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
        }),
        "teamCount" | "slotCount" | "lockedCount" => count(value),
        "seed" => value
            .as_i64()
            .is_some_and(|n| (i64::from(i32::MIN)..=i64::from(u32::MAX)).contains(&n)),
        "hasGames" | "hasPractice" => value.is_boolean(),
        _ => false,
    }
}

impl HostedEvaluation {
    pub fn valid(&self, receipt: &Receipt) -> bool {
        let Some(end) = receipt.completed_at.as_deref().and_then(timestamp) else {
            return false;
        };
        let mut ids = BTreeSet::new();
        let mut keys = BTreeSet::new();
        receipt.source == Origin::Hosted
            && receipt.operation_kind == Kind::Evaluation
            && matches!(
                receipt.status,
                Terminal::Completed | Terminal::CompletedWithWarnings | Terminal::Failed
            )
            && matches!(
                receipt.effect_set,
                Effects::Unavailable {
                    reason: Reason::SourceOnly
                }
            )
            && receipt.counts == super::types::Counts::default()
            && receipt.source_label.is_none()
            && receipt.total_rows.is_none()
            && receipt.processed_rows.is_none()
            && receipt.created_at.as_deref().and_then(timestamp).is_some()
            && self
                .scope
                .as_deref()
                .is_none_or(|s| matches!(s, "team" | "game" | "practice" | "composite"))
            && self
                .severity
                .as_deref()
                .is_none_or(|s| matches!(s, "errors" | "warnings" | "none"))
            && self
                .scheduler_run_id
                .iter()
                .chain(&self.idempotency_key)
                .all(|s| valid_id(s))
            && self
                .started_at
                .as_deref()
                .is_none_or(|s| timestamp(s).is_some_and(|start| start <= end))
            && timestamp(&self.updated_at).is_some()
            && self.execution_ms.is_none_or(|n| n >= 0)
            && self
                .summary
                .iter()
                .flatten()
                .all(|(k, v)| valid_summary(k, v))
            && self.input.iter().flatten().all(|(k, v)| valid_input(k, v))
            && self.auto_fix.as_ref().is_none_or(BTreeMap::is_empty)
            && self.metrics.len() <= 2000
            && self.metrics.iter().all(|m| {
                valid_id(&m.id)
                    && ids.insert(&m.id)
                    && keys.insert(&m.key)
                    && matches!(
                        m.key.as_str(),
                        "optimization_best_score"
                            | "optimization_seed_score"
                            | "execution_latency"
                            | "combined_fairness_index"
                            | "practice_coverage"
                    )
                    && timestamp(&m.created_at).is_some()
                    && m.thresholds
                        .iter()
                        .flat_map(|fields| fields.keys())
                        .all(|k| matches!(k.as_str(), "min" | "max" | "target"))
            })
    }
}
