pub(super) use super::super::model::valid_id;
use super::super::model::{text_ok, Result, INVALID};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

#[derive(Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    Scheduler,
    Registrations,
    Coaches,
    Fields,
    FieldAvailability,
    Games,
    Practices,
    Evaluation,
    Export,
}
impl Kind {
    pub fn label(self) -> &'static str {
        match self {
            Self::Scheduler => "Scheduler run",
            Self::Registrations => "Registrations",
            Self::Coaches => "Coach import",
            Self::Fields => "Field import",
            Self::FieldAvailability => "Availability import",
            Self::Games => "Game import",
            Self::Practices => "Practice import",
            Self::Evaluation => "Evaluation",
            Self::Export => "Export",
        }
    }
}
#[derive(Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Terminal {
    Completed,
    CompletedWithWarnings,
    NeedsFix,
    Failed,
    Canceled,
    RolledBack,
    PartiallyRolledBack,
}
#[derive(Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Origin {
    Local,
    Hosted,
}
#[derive(Default, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Counts {
    pub created: Option<u32>,
    pub updated: Option<u32>,
    pub unchanged: Option<u32>,
    pub unmatched: Option<u32>,
    pub warnings: Option<u32>,
    pub errors: Option<u32>,
    pub deleted: Option<u32>,
    pub restored: Option<u32>,
    pub blocked: Option<u32>,
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CoachState {
    pub full_name: String,
    pub status: String,
    pub can_coach_multiple_teams: bool,
    pub certifications: Vec<String>,
    pub child_player_ids: Vec<String>,
}
impl CoachState {
    fn validate(&self) -> bool {
        text_ok(&self.full_name, 160)
            && matches!(
                self.status.as_str(),
                "active" | "inactive" | "pending-confirmation"
            )
            && self.certifications.len() <= 128
            && self.certifications.iter().all(|c| text_ok(c, 120))
            && self.child_player_ids.iter().all(|id| valid_id(id))
            && self.child_player_ids.iter().collect::<BTreeSet<_>>().len()
                == self.child_player_ids.len()
    }
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CoachEffect {
    pub entity_id: String,
    pub email: String,
    pub before: Option<CoachState>,
    pub after: CoachState,
}
#[derive(Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Reason {
    NoJobUndo,
    NoChanges,
    MissingJournal,
    UnsupportedEffects,
    SourceOnly,
    AlreadyRolledBack,
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum Effects {
    Unavailable {
        reason: Reason,
    },
    ScheduleJob {
        job_id: String,
    },
    Coaches {
        records: Vec<CoachEffect>,
    },
    Facilities {
        records: Vec<super::facilities::Effect>,
    },
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Metric {
    pub key: String,
    pub value: f64,
    pub minimum: Option<f64>,
    pub maximum: Option<f64>,
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Finding {
    pub code: String,
    pub severity: String,
    pub count: u32,
    pub entity_ids: Vec<String>,
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct UndoRow {
    pub id: String,
    pub result: String,
    pub reason: Option<String>,
}
impl UndoRow {
    pub fn valid(&self) -> bool {
        valid_id(&self.id)
            && match self.result.as_str() {
                "deleted" | "restored" => self.reason.is_none(),
                "blocked" => matches!(
                    self.reason.as_deref(),
                    Some(
                        "assignedCoach"
                            | "changedRecord"
                            | "missingRecord"
                            | "historicRule"
                            | "changedAssignment"
                            | "missingChild"
                            | "bookedSlot"
                            | "relatedRecords"
                    )
                ),
                _ => false,
            }
    }
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum Outcome {
    SchedulerRun(super::scheduler::Scheduler),
    Import {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        registration_review: Option<super::registrations::RegistrationReview>,
    },
    PlayerRatings,
    HostedEvaluation(super::evaluations::HostedEvaluation),
    Evaluation {
        metrics: Vec<Metric>,
        findings: Vec<Finding>,
    },
    Export {
        report_kind: String,
        schema: Option<String>,
        file_name: Option<String>,
        byte_length: Option<u64>,
        sha256: Option<String>,
    },
    Rollback {
        job_id: String,
        results: Vec<UndoRow>,
    },
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Receipt {
    pub operation_kind: Kind,
    pub source: Origin,
    pub status: Terminal,
    pub created_at: Option<String>,
    pub completed_at: Option<String>,
    pub actor: Option<String>,
    pub source_label: Option<String>,
    pub total_rows: Option<u32>,
    pub processed_rows: Option<u32>,
    pub counts: Counts,
    pub effect_set: Effects,
    pub outcome: Outcome,
}
pub fn file_label(value: &str) -> bool {
    crate::local_domain::valid_source_label(value)
}
pub(super) fn code(v: &str) -> bool {
    !v.is_empty()
        && v.len() <= 96
        && v.bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.'))
}
impl Receipt {
    pub fn validate(&self) -> Result<()> {
        let stamp = |t: &str| chrono::DateTime::parse_from_rfc3339(t).ok();
        let range = self
            .created_at
            .as_deref()
            .and_then(stamp)
            .zip(self.completed_at.as_deref().and_then(stamp));
        if self
            .created_at
            .iter()
            .chain(&self.completed_at)
            .any(|v| v.len() > 64 || stamp(v).is_none())
            || (self.operation_kind != Kind::Scheduler
                && !matches!(&self.outcome, Outcome::HostedEvaluation(_))
                && range.is_some_and(|(a, b)| b < a))
            || self.actor.as_ref().is_some_and(|v| !valid_id(v))
            || self.source_label.as_deref().is_some_and(|v| !file_label(v))
            || self
                .processed_rows
                .zip(self.total_rows)
                .is_some_and(|(processed, total)| processed > total && !(total == 0
                    && matches!(&self.outcome, Outcome::Import { registration_review: Some(review) } if review.confirms_promoted(processed))))
        {
            return Err(INVALID.into());
        }
        let ok = match &self.effect_set {
            Effects::Unavailable { .. } => true,
            Effects::ScheduleJob { job_id } => {
                matches!(self.operation_kind, Kind::Games | Kind::Practices) && valid_id(job_id)
            }
            Effects::Facilities { records } => {
                matches!(self.operation_kind, Kind::Fields | Kind::FieldAvailability)
                    && !records.is_empty()
                    && records.len() <= 50000
                    && records.iter().all(|r| r.valid())
                    && records
                        .iter()
                        .map(|r| &r.entity_id)
                        .collect::<BTreeSet<_>>()
                        .len()
                        == records.len()
            }
            Effects::Coaches { records } => {
                self.operation_kind == Kind::Coaches
                    && !records.is_empty()
                    && records.len() <= 50000
                    && records
                        .iter()
                        .map(|r| &r.entity_id)
                        .collect::<BTreeSet<_>>()
                        .len()
                        == records.len()
                    && records.iter().all(|r| {
                        valid_id(&r.entity_id)
                            && crate::local_domain::portable_coach_email(&r.email)
                            && r.after.validate()
                            && r.before.as_ref().is_none_or(CoachState::validate)
                    })
            }
        } && match &self.outcome {
            Outcome::SchedulerRun(s) => s.valid(self),
            Outcome::Import {
                registration_review,
            } => {
                !matches!(
                    self.operation_kind,
                    Kind::Evaluation | Kind::Export | Kind::Scheduler
                ) && registration_review.as_ref().is_none_or(|r| {
                    self.operation_kind == Kind::Registrations
                        && self.source == Origin::Hosted
                        && self.status == Terminal::Completed
                        && matches!(
                            self.effect_set,
                            Effects::Unavailable {
                                reason: Reason::SourceOnly
                            }
                        )
                        && r.valid()
                })
            }
            Outcome::PlayerRatings => self.operation_kind == Kind::Evaluation,
            Outcome::HostedEvaluation(e) => e.valid(self),
            Outcome::Evaluation { metrics, findings } => {
                self.operation_kind == Kind::Evaluation
                    && metrics.len() <= 2000
                    && findings.len() <= 5000
                    && metrics.iter().all(|m| {
                        code(&m.key)
                            && m.value.is_finite()
                            && [m.minimum, m.maximum]
                                .into_iter()
                                .flatten()
                                .all(f64::is_finite)
                    })
                    && findings.iter().all(|f| {
                        code(&f.code)
                            && matches!(f.severity.as_str(), "error" | "warning" | "info")
                            && f.entity_ids.len() <= 50000
                            && f.entity_ids.iter().all(|v| valid_id(v))
                    })
            }
            Outcome::Export {
                report_kind,
                schema,
                file_name,
                sha256,
                ..
            } => {
                self.operation_kind == Kind::Export
                    && matches!(
                        report_kind.as_str(),
                        "master"
                            | "team"
                            | "games"
                            | "practices"
                            | "calendar"
                            | "roster"
                            | "equipment"
                    )
                    && schema.as_deref().is_none_or(code)
                    && file_name.as_deref().is_none_or(file_label)
                    && sha256.as_ref().is_none_or(|s| {
                        s.len() == 64
                            && s.bytes()
                                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
                    })
            }
            Outcome::Rollback { job_id, results } => {
                results.len() <= 50000
                    && [
                        ("restored", self.counts.restored),
                        ("deleted", self.counts.deleted),
                        ("blocked", self.counts.blocked),
                    ]
                    .into_iter()
                    .all(|(key, n)| {
                        n == Some(results.iter().filter(|r| r.result == key).count() as u32)
                    })
                    && (self.status == Terminal::PartiallyRolledBack)
                        == results.iter().any(|r| r.result == "blocked")
                    && results.iter().all(UndoRow::valid)
                    && results.iter().map(|v| &v.id).collect::<BTreeSet<_>>().len() == results.len()
                    && valid_id(job_id)
                    && matches!(
                        self.status,
                        Terminal::RolledBack | Terminal::PartiallyRolledBack
                    )
                    && !matches!(
                        self.operation_kind,
                        Kind::Registrations | Kind::Export | Kind::Evaluation | Kind::Scheduler
                    )
            }
        };
        if ok {
            Ok(())
        } else {
            Err(INVALID.into())
        }
    }
}
