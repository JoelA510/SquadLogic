use super::super::model::{text_ok, valid_id};
use chrono::DateTime;
use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GeneratedSummary {
    total_games: u32,
    scheduled_rate: f64,
    unscheduled_matchups: u32,
    teams_with_byes: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Assignment<'a> {
    division: &'a str,
    week_index: u16,
    slot_id: &'a str,
    field_id: Option<&'a str>,
    start: &'a str,
    end: &'a str,
    home_team_id: &'a str,
    away_team_id: &'a str,
    source: &'a str,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Bye<'a> {
    week_index: u16,
    division: &'a str,
    team_id: &'a str,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Matchup<'a> {
    home_team_id: &'a str,
    away_team_id: &'a str,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Unscheduled<'a> {
    week_index: u16,
    division: Option<&'a str>,
    reason: &'a str,
    #[serde(borrow)]
    matchup: Matchup<'a>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct DivisionUse<'a> {
    division: &'a str,
    count: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SharedSlot<'a> {
    slot_id: &'a str,
    field_id: Option<&'a str>,
    week_index: u16,
    start: &'a str,
    end: &'a str,
    total_assignments: u32,
    #[serde(borrow)]
    division_usage: Vec<DivisionUse<'a>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GameReview<'a> {
    #[serde(default, borrow)]
    warnings: Vec<Warning<'a>>,
    metric_termination_reason: Option<&'a str>,
    summary: GeneratedSummary,
    #[serde(borrow)]
    assignments: Vec<Assignment<'a>>,
    #[serde(borrow)]
    byes: Vec<Bye<'a>>,
    #[serde(default, borrow)]
    unscheduled: Option<Vec<Unscheduled<'a>>>,
    #[serde(borrow)]
    shared_slot_usage: Vec<SharedSlot<'a>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Warning<'a> {
    #[serde(rename = "type")]
    kind: &'a str,
    message: &'a str,
    #[serde(borrow)]
    details: UnscheduledDetails<'a>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct UnscheduledDetails<'a> {
    #[serde(borrow)]
    breakdown: BTreeMap<&'a str, u32>,
    #[serde(borrow)]
    division_breakdown: BTreeMap<&'a str, u32>,
}
fn valid_reason(reason: &str) -> bool {
    matches!(
        reason,
        "unknown-team"
            | "division-mismatch"
            | "duplicate-matchup"
            | "coach-coaches-both-teams"
            | "coach-scheduling-conflict"
            | "no-slot-available"
            | "imported-without-time"
    )
}
impl Warning<'_> {
    fn valid(&self, unscheduled: u32) -> bool {
        let breakdown = &self.details.breakdown;
        if self.kind != "unscheduled-matchups"
            || breakdown.is_empty()
            || breakdown.len() > 7
            || !breakdown.keys().all(|reason| valid_reason(reason))
            || breakdown.values().map(|n| u64::from(*n)).sum::<u64>() != u64::from(unscheduled)
            || self.details.division_breakdown.len() > 1000
            || !self
                .details
                .division_breakdown
                .keys()
                .all(|name| division(name))
        {
            return false;
        }
        let parts = breakdown
            .iter()
            .map(|(reason, count)| format!("{reason}: {count}"))
            .collect::<Vec<_>>()
            .join(", ");
        self.message == format!("{unscheduled} matchup(s) could not be scheduled ({parts}).")
    }
}

fn entity(key: &str) -> bool {
    matches!(
        key,
        "homeTeamId" | "awayTeamId" | "teamId" | "slotId" | "fieldId"
    )
}

pub(super) fn references(value: &Value, accept: &mut impl FnMut(&str)) {
    match value {
        Value::Array(rows) => rows.iter().for_each(|row| references(row, accept)),
        Value::Object(fields) => {
            for (key, child) in fields {
                if entity(key) {
                    if let Some(id) = child.as_str() {
                        accept(id);
                    }
                } else {
                    references(child, accept);
                }
            }
        }
        _ => (),
    }
}

pub(super) fn remap(value: &mut Value, map: &impl Fn(&str) -> String) {
    match value {
        Value::Array(rows) => rows.iter_mut().for_each(|row| remap(row, map)),
        Value::Object(fields) => {
            for (key, child) in fields {
                if entity(key) {
                    if let Some(id) = child.as_str() {
                        *child = Value::String(map(id));
                    }
                } else {
                    remap(child, map);
                }
            }
        }
        _ => (),
    }
}

fn division(name: &str) -> bool {
    text_ok(name, 160) && !name.contains('@')
}

fn window(start: &str, end: &str) -> bool {
    DateTime::parse_from_rfc3339(start)
        .ok()
        .zip(DateTime::parse_from_rfc3339(end).ok())
        .is_some_and(|(start, end)| start < end)
}

fn week(index: u16) -> bool {
    (1..=255).contains(&index)
}

pub(super) fn valid(value: &Value) -> bool {
    let Ok(review) = GameReview::deserialize(value) else {
        return false;
    };
    let summary = &review.summary;
    review.metric_termination_reason.is_none_or(|value| {
        !value.is_empty()
            && value.len() <= 96
            && value
                .bytes()
                .all(|v| v.is_ascii_alphanumeric() || matches!(v, b'_' | b'.' | b'-'))
    }) && review.warnings.len() <= 1
        && review
            .warnings
            .iter()
            .all(|warning| warning.valid(summary.unscheduled_matchups))
        && review.assignments.len() <= 100_000
        && review.byes.len() <= 100_000
        && summary.total_games as usize == review.assignments.len()
        && summary.teams_with_byes as usize == review.byes.len()
        && (0.0..=1.0).contains(&summary.scheduled_rate)
        && review.assignments.iter().all(|row| {
            week(row.week_index)
                && division(row.division)
                && valid_id(row.slot_id)
                && row.field_id.is_none_or(valid_id)
                && valid_id(row.home_team_id)
                && valid_id(row.away_team_id)
                && row.home_team_id != row.away_team_id
                && window(row.start, row.end)
                && matches!(row.source, "auto" | "manual")
        })
        && review
            .byes
            .iter()
            .all(|row| week(row.week_index) && division(row.division) && valid_id(row.team_id))
        && review.unscheduled.as_ref().is_none_or(|rows| {
            rows.len() <= 100_000
                && rows.len() == summary.unscheduled_matchups as usize
                && rows.iter().all(|row| {
                    week(row.week_index)
                        && row.division.is_none_or(division)
                        && valid_id(row.matchup.home_team_id)
                        && valid_id(row.matchup.away_team_id)
                        && matches!(
                            row.reason,
                            "unknown-team"
                                | "division-mismatch"
                                | "duplicate-matchup"
                                | "coach-coaches-both-teams"
                                | "coach-scheduling-conflict"
                                | "no-slot-available"
                                | "imported-without-time"
                        )
                })
        })
        && review.shared_slot_usage.len() <= 100_000
        && review.shared_slot_usage.iter().all(|row| {
            week(row.week_index)
                && valid_id(row.slot_id)
                && row.field_id.is_none_or(valid_id)
                && window(row.start, row.end)
                && row.division_usage.len() <= 1000
                && row
                    .division_usage
                    .iter()
                    .all(|usage| division(usage.division))
                && row
                    .division_usage
                    .iter()
                    .map(|usage| u64::from(usage.count))
                    .sum::<u64>()
                    == u64::from(row.total_assignments)
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const TEAM: &str = "4481cc18-3886-4858-9148-2c254120c3e1";
    const AWAY: &str = "366c976a-1218-4836-8656-70ead5b7b8e3";
    const SLOT: &str = "883f0fe9-21d5-486d-9472-aaeb5260c98a";
    const FIELD: &str = "0fc18fb1-9364-4dc2-99df-3b2e1bc40fe7";
    #[test]
    fn preserves_the_generated_unscheduled_warning_and_validates_its_counts_and_reason() {
        let mut saved = json!({"assignments":[],"byes":[],"sharedSlotUsage":[],
            "summary":{"totalGames":0,"scheduledRate":0,"unscheduledMatchups":1,"teamsWithByes":0},
            "unscheduled":[{"reason":"no-slot-available","division":"U10","weekIndex":1,"matchup":{"homeTeamId":TEAM,"awayTeamId":AWAY}}],
            "metricTerminationReason":"deterministic-round-robin",
            "warnings":[{"type":"unscheduled-matchups","message":"1 matchup(s) could not be scheduled (no-slot-available: 1).",
                 "details":{"breakdown":{"no-slot-available":1},"divisionBreakdown":{"U10":1}}}]});
        assert!(valid(&saved));
        for pointer in [
            "/warnings/0/message",
            "/metricTerminationReason",
            "/warnings/0/details/breakdown/no-slot-available",
        ] {
            let mut altered = saved.clone();
            *altered.pointer_mut(pointer).unwrap() = json!("unexpected value");
            assert!(!valid(&altered));
        }
        saved["warnings"][0]["details"]["extra"] = json!(1);
        assert!(!valid(&saved));
    }

    #[test]
    fn validates_the_saved_game_review_and_maps_only_domain_ids() {
        let mut review = json!({
            "summary":{"totalGames":1,"scheduledRate":1.0,"unscheduledMatchups":0,"teamsWithByes":1},
            "assignments":[{"division":FIELD,"weekIndex":1,"slotId":SLOT,"fieldId":FIELD,"start":"2026-10-10T10:00:00-07:00","end":"2026-10-10T11:00:00-07:00","homeTeamId":TEAM,"awayTeamId":AWAY,"source":"manual"}],
            "byes":[{"weekIndex":1,"division":"U10","teamId":AWAY}],
            "unscheduled":[],"sharedSlotUsage":[]
        });
        assert!(valid(&review));
        for key in ["start", "homeTeamId", "division"] {
            let mut broken = review.clone();
            broken["assignments"][0][key] = json!("private@example.invalid");
            assert!(!valid(&broken));
        }
        let mut extra = review.clone();
        extra["byes"][0]["contact"] = json!("unexpected");
        assert!(!valid(&extra));
        let mut refs = Vec::new();
        references(&review, &mut |id| refs.push(id.to_owned()));
        assert_eq!(refs.iter().filter(|id| id.as_str() == FIELD).count(), 1);
        remap(&mut review, &|id| {
            if id == FIELD {
                SLOT.to_owned()
            } else {
                id.to_owned()
            }
        });
        assert_eq!(review["assignments"][0]["fieldId"], SLOT);
        assert_eq!(review["assignments"][0]["division"], FIELD);
    }
}
