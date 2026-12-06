pub(crate) const ARCHIVE_SCHEMA_VERSION: u32 = 16;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashSet};
use uuid::Uuid;

pub(super) const INVALID: &str =
    "ARCHIVE_INVALID: The archive contains invalid or inconsistent league records.";
pub(super) const MAX_RECORDS: usize = 100_000;
pub(super) type Result<T> = std::result::Result<T, String>;

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Record {
    pub lineage: String,
    pub content: Content,
}

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(super) enum Content {
    League {
        name: String,
        active_season: String,
    },
    Season {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        lifecycle: Option<super::lifecycle::Lifecycle>,
        league: String,
        name: String,
        year: i32,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        settings: Option<Value>,
    },
    Division {
        season: String,
        name: String,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        import_aliases: Vec<String>,
        roster_limits: Option<Value>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        eligibility: Option<Value>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        schedule_rules: Option<ScheduleRules>,
    },
    PracticeException {
        season: String,
        data: Value,
    },
    PracticeLighting {
        season: String,
        data: Value,
    },
    OperationReceipt {
        season: Option<String>,
        receipt: super::operations::Receipt,
    },
    PracticePreference {
        season: String,
        rule: Value,
    },
    Coach {
        season: String,
        data: super::people::Coach,
    },
    Player {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        age_exception_division: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        rating: Option<u8>,
        season: String,
        division: Option<String>,
        external_id: Option<String>,
        attributes: Value,
        modified_by: String,
        modified_at: String,
    },
    Team {
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        external: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        staff: Option<super::people::Staff>,
        division: String,
        name: String,
        locked: bool,
        players: Vec<String>,
    },
    RosterRun {
        season: String,
        division: String,
        revision: i64,
        snapshot: Value,
        diagnostics: Option<Value>,
    },
    Facility {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        sharing: Option<super::shared::Sharing>,
        season: Option<String>,
        data: Value,
    },
    Subfield {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        effective_to: Option<String>,
        field: String,
        label: String,
        active: bool,
    },
    RemovedFixture {
        season: String,
        schedule_kind: String,
        before: Value,
    },
    RemovedFacility {
        season: String,
        before: Value,
    },
    RemovedCoach {
        season: String,
        before: super::people::Coach,
    },
    RemovedBlackout {
        season: String,
        before: Value,
    },
    Permit {
        metadata: crate::local_permits::Permit,
        file: Option<crate::local_permits::Attachment>,
    },
    Publication {
        season: Option<String>,
        baseline: super::publication::Baseline,
    },
    ScheduleFileJob {
        season: String,
        job: super::schedule_files::Job,
    },
    HistoricalGame {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        original_fixture: Option<String>,
        season: String,
        run: String,
        data: super::operations::historical_games::PreviousGame,
    },
    FixtureSource {
        season: String,
        fixture: String,
        run: String,
    },
    ScheduleFileKey {
        season: String,
        fixture: String,
        external_ref: Option<String>,
    },
    Schedule {
        season: String,
        data: super::schedule::Entry,
    },
    History {
        league: String,
        actor: String,
        revision: i64,
        occurred: String,
        action: String,
        changes: Value,
    },
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct ScheduleRules {
    pub practices_per_week: u8,
    pub practice_only: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub practice_minutes: Option<u16>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub practice_pairs: Vec<String>,
}

impl ScheduleRules {
    pub(super) fn valid_preferences(&self) -> bool {
        self.practice_minutes
            .is_none_or(|v| (15..=240).contains(&v))
            && (self.practices_per_week == 2 || self.practice_pairs.is_empty())
            && self
                .practice_pairs
                .iter()
                .all(|s| matches!(s.as_str(), "mon-wed" | "tue-thu" | "wed-fri"))
            && self.practice_pairs.iter().collect::<HashSet<_>>().len() == self.practice_pairs.len()
    }
}

impl Content {
    /// The same change, however it says which facility documents its holder
    /// keeps. A shared organization receives only the document a permit has
    /// attached now (owner's decision, 2026-11-29), so a history record that
    /// travelled through one names the digests whose bytes it does not hold,
    /// while the league that sent it still has them. Those two copies record
    /// the same change, and this comparison is symmetric between them.
    ///
    /// Nothing else is forgiven: a current permit's own file, a permit
    /// identity, and a document's name, size or digest each still differ when
    /// they differ.
    pub(super) fn equivalent(&self, other: &Self) -> bool {
        self == other
            || matches!((self, other), (Self::History { .. }, Self::History { .. }))
                && self.without_availability() == other.without_availability()
    }
    /// This record with any statement about document availability removed, so
    /// both copies of one change reduce to the same value.
    fn without_availability(&self) -> Self {
        let mut copy = self.clone();
        if let Self::History { changes, .. } = &mut copy {
            if let Some(object) = changes.as_object_mut() {
                object.remove("offlineDocuments");
            }
        }
        copy
    }
    pub(super) fn exception_lineage(&self) -> Option<String> {
        match self {
            Self::Schedule {
                season,
                data: super::schedule::Entry::Exceptions { schedule_kind, .. },
            } => Some(super::schedule::exception_id(season, schedule_kind)),
            _ => None,
        }
    }
    pub fn kind(&self) -> &'static str {
        match self {
            Self::League { .. } => "league",
            Self::Season { .. } => "season",
            Self::Division { .. } => "division",
            Self::PracticeException { .. } => "practiceException",
            Self::PracticeLighting { .. } => "practiceLighting",
            Self::OperationReceipt { .. } => "operationReceipt",
            Self::PracticePreference { .. } => "practicePreference",
            Self::Coach { .. } => "coach",
            Self::Player { .. } => "player",
            Self::Team { .. } => "team",
            Self::RosterRun { .. } => "rosterRun",
            Self::Facility { data, .. } => match data["kind"].as_str() {
                Some("location") => "location",
                Some("field") => "field",
                Some("practiceSlot") => "practiceSlot",
                Some("gameSlot") => "gameSlot",
                Some("blackout") => "blackout",
                _ => "unknownFacility",
            },
            Self::Subfield { .. } => "subfield",
            Self::RemovedFixture { .. } => "removedFixture",
            Self::RemovedFacility { .. } => "removedFacility",
            Self::RemovedCoach { .. } => "removedCoach",
            Self::RemovedBlackout { .. } => "removedBlackout",
            Self::Permit { .. } => "permit",
            Self::Publication { .. } => "publicationBaseline",
            Self::ScheduleFileJob { .. } => "scheduleFileJob",
            Self::HistoricalGame { .. } => "historicalGame",
            Self::FixtureSource { .. } => "fixtureSource",
            Self::ScheduleFileKey { .. } => "scheduleFileKey",
            Self::Schedule { data, .. } => data.kind(),
            Self::History { .. } => "history",
        }
    }

    pub fn label(&self) -> String {
        match self {
            Self::League { name, .. }
            | Self::Season { name, .. }
            | Self::Division { name, .. }
            | Self::Team { name, .. } => name.clone(),
            Self::PracticeException { data, .. } => format!(
                "Dated practice change from {}",
                data["firstDate"].as_str().unwrap_or_default()
            ),
            Self::PracticeLighting { data, .. } => format!(
                "Lighting request from {}",
                data["firstDate"].as_str().unwrap_or_default()
            ),
            Self::OperationReceipt { receipt, .. } => match &receipt.source_label {
                Some(name) => format!("{} - {}", receipt.operation_kind.label(), name),
                None => receipt.operation_kind.label().to_owned(),
            },
            Self::PracticePreference { rule, .. } => format!(
                "Practice preference ({}, {})",
                rule["level"].as_str().unwrap_or_default(),
                rule["status"].as_str().unwrap_or_default()
            ),
            Self::Coach { data, .. } => data.full_name.clone(),
            Self::Player { attributes, .. } => format!(
                "{} {}",
                attributes["first_name"].as_str().unwrap_or_default(),
                attributes["last_name"].as_str().unwrap_or_default()
            ),
            Self::RosterRun { revision, .. } => format!("Roster revision {revision}"),
            Self::Subfield { label, .. } => label.clone(),
            Self::Permit { metadata, .. } => format!(
                "{} permit, {} to {}",
                metadata.issuer, metadata.valid_from, metadata.valid_to
            ),
            Self::Publication { baseline, .. } => baseline.label(),
            Self::ScheduleFileJob { job, .. } => {
                format!("{} file import, {}", job.schedule_kind, job.at)
            }
            Self::HistoricalGame { .. } => "Game from an earlier schedule".into(),
            Self::FixtureSource { .. } => "Original scheduler run".into(),
            Self::ScheduleFileKey { external_ref, .. } => external_ref
                .clone()
                .unwrap_or_else(|| "Imported fixture".into()),
            Self::Schedule { data, .. } => data.label(),
            Self::RemovedFixture {
                schedule_kind,
                before,
                ..
            } => format!(
                "Removed {schedule_kind} assignment, {}",
                before["start"]
                    .as_str()
                    .or(before["firstDate"].as_str())
                    .unwrap_or_default()
            ),
            Self::RemovedFacility { before, .. } => format!(
                "Removed {}",
                before["name"]
                    .as_str()
                    .or(before["label"].as_str())
                    .or(before["kind"].as_str())
                    .unwrap_or("facility")
            ),
            Self::RemovedCoach { before, .. } => format!("Removed coach {}", before.full_name),
            Self::RemovedBlackout { before, .. } => format!(
                "{} closure, {}",
                before["reason"].as_str().unwrap_or_default(),
                before["blackoutFrom"].as_str().unwrap_or_default()
            ),
            Self::Facility { data, .. } => {
                if let Some(name) = data["name"].as_str() {
                    return name.to_owned();
                }
                if let Some(day) = data["slot_date"]
                    .as_str()
                    .or_else(|| data["day_of_week"].as_str())
                {
                    return format!(
                        "{} {}–{}",
                        day,
                        data["start_time"].as_str().unwrap_or_default(),
                        data["end_time"].as_str().unwrap_or_default()
                    );
                }
                format!(
                    "{} closure, {}",
                    data["reason"].as_str().unwrap_or_default(),
                    data["blackoutFrom"].as_str().unwrap_or_default()
                )
            }
            Self::History {
                action, revision, ..
            } => format!("{action}, revision {revision}"),
        }
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Archive {
    pub schema_version: u32,
    pub archive_id: String,
    pub league_lineage: String,
    pub source: Source,
    pub counts: BTreeMap<String, usize>,
    pub digest: String,
    #[serde(deserialize_with = "bounded_records")]
    pub records: Vec<Record>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub attachments: BTreeMap<String, String>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Source {
    pub league_name: String,
    pub revision: i64,
    pub exported_at: String,
    pub application_version: String,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub actors: BTreeMap<String, String>,
}

#[cfg(test)]
pub(super) fn digest(data: &[u8]) -> String {
    format!("{:x}", Sha256::digest(data))
}
pub(super) fn records_digest<T: Serialize>(records: &[T]) -> Result<String> {
    let mut hash = Sha256::new();
    serde_json::to_writer(&mut hash, records).map_err(|_| INVALID)?;
    Ok(format!("{:x}", hash.finalize()))
}
pub(super) fn bounded_records<'de, T: Deserialize<'de>, D: serde::Deserializer<'de>>(
    decoder: D,
) -> std::result::Result<Vec<T>, D::Error> {
    struct Records<T>(std::marker::PhantomData<T>);
    impl<'de, T: Deserialize<'de>> serde::de::Visitor<'de> for Records<T> {
        type Value = Vec<T>;
        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("a bounded list of league records")
        }
        fn visit_seq<A: serde::de::SeqAccess<'de>>(
            self,
            mut seq: A,
        ) -> std::result::Result<Vec<T>, A::Error> {
            let mut result = Vec::new();
            while let Some(row) = seq.next_element()? {
                if result.len() >= MAX_RECORDS {
                    return Err(serde::de::Error::custom("too many league records"));
                }
                result.push(row);
            }
            Ok(result)
        }
    }
    decoder.deserialize_seq(Records(std::marker::PhantomData))
}
pub(super) fn valid_id(value: &str) -> bool {
    Uuid::parse_str(value).is_ok_and(|id| id.to_string() == value)
}
pub(super) fn text_ok(value: &str, max: usize) -> bool {
    !value.trim().is_empty() && value.chars().count() <= max && !value.chars().any(char::is_control)
}
pub(super) fn counts(records: &[Record]) -> BTreeMap<String, usize> {
    let mut result = BTreeMap::new();
    for row in records {
        *result.entry(row.content.kind().to_owned()).or_insert(0) += 1;
    }
    result
}
pub(super) fn record_actors(records: &[Record]) -> HashSet<&str> {
    let mut actors: HashSet<&str> = records
        .iter()
        .filter_map(|r| match &r.content {
            Content::Coach { data, .. } | Content::RemovedCoach { before: data, .. } => {
                Some(data.modified_by.as_str())
            }
            Content::History { actor, .. } => Some(actor.as_str()),
            Content::Publication { baseline, .. } => baseline.recorded_by.as_deref(),
            Content::OperationReceipt { receipt, .. } => receipt.actor.as_deref(),
            Content::Player { modified_by, .. } => Some(modified_by.as_str()),
            _ => None,
        })
        .collect();
    for row in records {
        if let Content::HistoricalGame { data, .. } = &row.content {
            actors.extend(data.actors());
        }
        if let Content::PracticeException { data, .. } | Content::PracticeLighting { data, .. } =
            &row.content
        {
            actors.extend(
                ["createdBy", "requestedBy", "decidedBy", "withdrawnBy"]
                    .iter()
                    .filter_map(|k| data[k].as_str()),
            );
        }
        if let Content::PracticePreference { rule, .. } = &row.content {
            actors.extend(
                ["createdBy", "modifiedBy"]
                    .iter()
                    .filter_map(|key| rule[key].as_str()),
            );
        }
    }
    actors
}
impl Archive {
    pub fn build(
        league: String,
        source: Source,
        mut records: Vec<Record>,
        attachments: BTreeMap<String, String>,
        include_files: bool,
    ) -> Result<Self> {
        records.sort_by(|a, b| a.lineage.cmp(&b.lineage));
        let archive = Self {
            schema_version: ARCHIVE_SCHEMA_VERSION,
            attachments,
            archive_id: Uuid::new_v4().to_string(),
            league_lineage: league,
            source,
            counts: counts(&records),
            digest: records_digest(&records)?,
            records,
        };
        archive.validate_metadata()?;
        if include_files {
            super::permits::validate(&archive.records, &archive.attachments)?;
        }
        Ok(archive)
    }

    /// Early archives used the local season key for a newly recorded exception collection.
    /// Adapt those identities after verifying the digest of the selected file.
    pub(super) fn canonicalize_exceptions(&mut self) -> Result<()> {
        for row in &mut self.records {
            if let Some(id) = row.content.exception_lineage() {
                row.lineage = id;
            }
            normalize_exception_history(&mut row.content)?;
        }
        self.records.sort_by(|a, b| a.lineage.cmp(&b.lineage));
        self.digest = records_digest(&self.records)?;
        self.validate()
    }

    pub fn validate(&self) -> Result<()> {
        self.validate_metadata()?;
        super::permits::validate(&self.records, &self.attachments)
    }
    fn validate_metadata(&self) -> Result<()> {
        if !(1..=ARCHIVE_SCHEMA_VERSION).contains(&self.schema_version) {
            return Err("ARCHIVE_VERSION: The league archive schema is unsupported.".into());
        }
        let actors = record_actors(&self.records);
        if !valid_id(&self.archive_id)
            || !valid_id(&self.league_lineage)
            || !text_ok(&self.source.league_name, 160)
            || !timestamp(&self.source.exported_at)
            || !text_ok(&self.source.application_version, 64)
            || self.source.revision < 0
            || self.source.actors.len() > MAX_RECORDS
            || self.source.actors.iter().any(|(id, label)| {
                !actors.contains(id.as_str()) || !valid_id(id) || !text_ok(label, 80)
            })
            || self.records.len() > MAX_RECORDS
            || self.records.is_empty()
            || self.counts != counts(&self.records)
            || self.digest != records_digest(&self.records)?
        {
            return Err(INVALID.into());
        }
        validate_graph(
            &self.league_lineage,
            &self.source.league_name,
            self.records
                .iter()
                .map(|r| (r.lineage.as_str(), &r.content)),
        )
    }
}

pub(super) fn normalize_exception_history(content: &mut Content) -> Result<()> {
    if let Content::History {
        action, changes, ..
    } = content
    {
        if action == "importLeagueArchive" {
            if let Some(rows) = changes.get_mut("versions").and_then(Value::as_array_mut) {
                for row in rows {
                    if row["after"]["data"]["entry"] == "exceptions" {
                        let source: Content =
                            serde_json::from_value(row["after"].clone()).map_err(|_| INVALID)?;
                        row["lineage"] =
                            serde_json::json!(source.exception_lineage().ok_or(INVALID)?);
                    }
                }
            }
        }
    }
    Ok(())
}

fn timestamp(value: &str) -> bool {
    value.len() <= 64 && chrono::DateTime::parse_from_rfc3339(value).is_ok()
}

pub(super) fn validate_graph<'a>(
    family: &str,
    league_name: &str,
    records: impl Iterator<Item = (&'a str, &'a Content)>,
) -> Result<()> {
    let mut ids = BTreeMap::new();
    for (lineage, content) in records {
        if !valid_id(lineage) || ids.insert(lineage, content).is_some() {
            return Err(INVALID.into());
        }
    }
    if ids.len() > MAX_RECORDS || ids.values().filter(|row| row.kind() == "league").count() != 1 {
        return Err(INVALID.into());
    }
    let kind = |id: &str, tag: &str| ids.get(id).is_some_and(|row| row.kind() == tag);
    let mut placed = HashSet::new();
    let mut found_live = false;
    for (lineage, content) in &ids {
        let valid = match content {
            Content::League {
                name,
                active_season,
            } => *lineage == family && *name == league_name && kind(active_season, "season"),
            Content::Season {
                league,
                name,
                year,
                settings,
                lifecycle,
            } => {
                if let Some(life) = lifecycle {
                    life.validate()?;
                    if life.status == "active" && std::mem::replace(&mut found_live, true) {
                        return Err("ARCHIVE_CONFLICT: The selected records would leave two active seasons. Review the season statuses together.".into());
                    }
                }
                if let Some(value) = settings {
                    crate::local_domain::validate_portable_season(value)?;
                }
                *league == family && text_ok(name, 160) && (1900..=2200).contains(year)
            }
            Content::Division {
                season,
                name,
                import_aliases,
                roster_limits,
                eligibility,
                schedule_rules,
            } => {
                if let Some(value) = eligibility {
                    crate::local_domain::validate_portable_band(value)?;
                }
                if schedule_rules
                    .as_ref()
                    .is_some_and(|r| r.practices_per_week > 7 || !r.valid_preferences())
                {
                    return Err(INVALID.into());
                }
                if let Some(value) = roster_limits {
                    crate::local_domain::validate_portable_limits(value)?;
                }
                kind(season, "season")
                    && text_ok(name, 160)
                    && crate::local_domain::valid_division_aliases(name, import_aliases)
            }
            Content::PracticeException { season, data }
            | Content::PracticeLighting { season, data } => super::dated_practice::graph(
                lineage,
                season,
                data,
                matches!(content, Content::PracticeLighting { .. }),
                &ids,
            )?,
            Content::OperationReceipt { season, receipt } => {
                receipt.validate()?;
                season.as_deref().is_none_or(|s| kind(s, "season"))
                    && match &receipt.effect_set {
                        super::operations::Effects::ScheduleJob { job_id } => {
                            matches!(ids.get(job_id.as_str()),Some(Content::ScheduleFileJob{season:s,job}) if Some(s)==season.as_ref() && matches!((job.schedule_kind.as_str(),receipt.operation_kind),("games",super::operations::Kind::Games)|("practices",super::operations::Kind::Practices)))
                        }
                        super::operations::Effects::Facilities{records}=>season.as_ref().is_some_and(|season|records.iter().all(|r|{
                            ids.get(r.entity_id.as_str()).is_none_or(|c|match c{
                                Content::Facility {season:s,data,..}=>s.as_ref().is_none_or(|s|s==season) && data["kind"]==r.after["kind"],
                                Content::Subfield{..}=>r.after["kind"]=="subfield",
                                Content::RemovedFacility{season:s,before}=>s==season && before["kind"]==r.after["kind"],
                                _=>false})
                        })),
                        super::operations::Effects::Coaches{records} => season.as_ref().is_some_and(|season| records.iter().all(|r|{
                            ids.get(r.entity_id.as_str()).is_none_or(|c| matches!(c, Content::Coach{season:s,..}|Content::RemovedCoach{season:s,..} if s==season))
                                && r.before.iter().chain(std::iter::once(&r.after)).flat_map(|s| &s.child_player_ids).all(|id|
                                    ids.get(id.as_str()).is_none_or(|c|matches!(c, Content::Player{season:s,..} if s==season)))
                        })),
                        _ => true,
                    }
                    && match &receipt.outcome {
                        super::operations::Outcome::HostedEvaluation(e) => season.is_some() && e.scheduler_run_id.as_deref().is_none_or(|id| match ids.get(id) {
                            Some(Content::RosterRun { season: s, .. }) => Some(s) == season.as_ref(),
                            Some(Content::OperationReceipt { season: s, receipt: r }) => s == season && r.operation_kind == super::operations::Kind::Scheduler,
                            _ => false,
                        }),
                        super::operations::Outcome::Rollback{job_id,results} => matches!(ids.get(job_id.as_str()),Some(Content::OperationReceipt{season:owner,receipt:source}) if owner==season && source.operation_kind==receipt.operation_kind && !matches!(&source.outcome,super::operations::Outcome::Rollback{..}) && match &source.effect_set{
                            super::operations::Effects::Coaches{records}=> {let known:HashSet<_>=records.iter().map(|r|&r.entity_id).collect();results.iter().all(|r|known.contains(&r.id))},
                            _=>true,
                        }),
                        _=>true,
                    }
            }
            Content::PracticePreference { season, rule } => {
                super::preferences::graph(lineage, season, rule, &ids)?
            }
            Content::RemovedFacility { season, before } => {
                super::operations::facilities::check(before, lineage)?;
                kind(season, "season")
            }
            Content::RemovedCoach { season, before } => {
                before.validate()?;
                kind(season, "season")
            }
            Content::Coach { season, data } => {
                data.validate()?;
                kind(season,"season")&&data.child_player_ids.iter().all(|id|matches!(ids.get(id.as_str()),Some(Content::Player{season:s,..}) if s==season))
            }
            Content::Player {
                age_exception_division,
                rating,
                season,
                division,
                external_id,
                attributes,
                modified_by,
                modified_at,
            } => {
                if rating.is_some_and(|v| !(1..=5).contains(&v)) {
                    return Err(INVALID.into());
                }
                crate::local_domain::validate_portable_player(attributes)?;
                kind(season,"season") && age_exception_division.as_ref().is_none_or(|grant| division.as_ref()==Some(grant)) && division.as_ref().is_none_or(|id| matches!(ids.get(id.as_str()), Some(Content::Division{season:s,..}) if s==season)) && external_id.as_deref()==attributes["external_registration_id"].as_str() && valid_id(modified_by) && timestamp(modified_at)
            }
            Content::Team {
                division,
                name,
                players,
                staff,
                ..
            } => {
                let Some(Content::Division { season, .. }) = ids.get(division.as_str()) else {
                    return Err(INVALID.into());
                };
                if let Some(staff) = staff {
                    staff.validate()?;
                    if !staff.lead_coach_id.iter().chain(&staff.assistant_coach_ids).all(|id|matches!(ids.get(id.as_str()),Some(Content::Coach{season:s,..}) if s==season)){return Err(INVALID.into())}
                }
                (!matches!(content,Content::Team{external:true,..}) || (players.is_empty()&&staff.is_none())) && text_ok(name,160) && players.iter().all(|id| placed.insert(id) && matches!(ids.get(id.as_str()), Some(Content::Player {season:s,..}) if s==season))
            }
            Content::RosterRun {
                season,
                division,
                revision,
                snapshot,
                diagnostics,
            } => {
                super::history::validate_run(snapshot, diagnostics.as_ref())?;
                matches!(ids.get(division.as_str()), Some(Content::Division{season:s,..}) if s==season)
                    && *revision >= 0
            }
            Content::Facility {
                season,
                data,
                sharing,
            } => {
                if let Some(scope) = sharing {
                    if !matches!(
                        data["kind"].as_str(),
                        Some("practiceSlot" | "gameSlot" | "blackout")
                    ) || !scope.valid(season.as_deref(), |s| kind(s, "season"))
                    {
                        return Err(INVALID.into());
                    }
                }
                crate::local_domain::validate_portable_facility(data)?;
                if data["id"] != *lineage {
                    return Err(INVALID.into());
                }
                let field_id = data["field_id"].as_str().unwrap_or_default();
                match content.kind(){
                        "location"=>season.is_none(),
                        "field"=>season.is_none() && kind(data["location_id"].as_str().unwrap_or_default(),"location"),
                        "practiceSlot"|"gameSlot"=>season.as_ref().is_some_and(|s|kind(s,"season")) && kind(field_id,"field")
                            && data["field_subunit_id"].as_str().is_none_or(|u|matches!(ids.get(u),Some(Content::Subfield{field,..}) if field==field_id))
                            && data["division_id"].as_str().is_none_or(|d|matches!(ids.get(d),Some(Content::Division{season:s,..}) if Some(s)==season.as_ref())),
                        "blackout"=>season.as_ref().is_some_and(|s|kind(s,"season")) && matches!(data["scope"].as_str(),Some("location"|"field")) && kind(data["scopeId"].as_str().unwrap_or_default(),data["scope"].as_str().unwrap_or_default()),
                        _=>false
                    }
            }
            Content::Subfield {
                field,
                label,
                effective_to,
                ..
            } => {
                if effective_to.as_deref().is_some_and(|s| {
                    s.len() != 10 || chrono::NaiveDate::parse_from_str(s, "%Y-%m-%d").is_err()
                }) {
                    return Err(INVALID.into());
                }
                // A hosted organization spells the two halves 'A' and 'B',
                // while this desktop writes 'Half A' and 'Half B'. A section
                // keeps the label it was saved with, so neither spelling is
                // renamed into the other or merged with it.
                kind(field, "field")
                    && matches!(label.as_str(), "Full" | "Half A" | "Half B" | "A" | "B")
            }
            Content::RemovedFixture {
                season,
                schedule_kind,
                before,
            } => {
                crate::local_domain::validate_portable_fixture(schedule_kind, before, true)?;
                matches!(schedule_kind.as_str(), "games" | "practices")
                    && before["id"] == *lineage
                    && kind(season, "season")
            }
            Content::RemovedBlackout { season, before } => {
                crate::local_domain::validate_portable_facility(before)?;
                before["kind"] == "blackout" && before["id"] == *lineage && kind(season, "season")
            }
            Content::Permit { metadata, file } => {
                metadata.validate()?;
                if let Some(f) = file {
                    f.validate()?;
                }
                metadata.id.as_deref() == Some(*lineage)
                    && metadata.location_ids.iter().all(|id| kind(id, "location"))
                    && metadata.field_ids.iter().all(|id| kind(id, "field"))
            }
            Content::Publication { season, baseline } => {
                baseline.validate()?;
                season.as_deref().is_none_or(|s| kind(s, "season"))
                    && baseline.team_ids.values().all(|target| match ids.get(target.as_str()) {
                        None => true, // A historical team can have disappeared since publication.
                        Some(Content::Team { division, .. }) => matches!(ids.get(division.as_str()),
                            Some(Content::Division { season: team_season, .. }) if season.as_ref().is_none_or(|s| s == team_season)),
                        _ => false,
                    })
                    && baseline.field_ids.values().all(|target| ids.get(target.as_str()).is_none_or(|row| row.kind() == "field"))
            }
            Content::ScheduleFileJob { season, job } => {
                job.validate(family, season, lineage)?;
                kind(season, "season")
            }
            Content::HistoricalGame {
                original_fixture,
                season,
                run,
                data,
            } => {
                if original_fixture.as_ref().is_some_and(|id| {
                    !valid_id(id) || ids.get(id.as_str()).is_some_and(|r|!matches!(r,Content::HistoricalGame{season:s,..}|Content::Schedule{season:s,data:super::schedule::Entry::Game{..}}|Content::RemovedFixture{season:s,..} if s==season))
                        || super::operations::historical_games::version_id(id, run) != *lineage
                }) {
                    return Err(INVALID.into());
                }
                kind(season, "season") && data.graph(season, run, &ids)?
            }
            Content::FixtureSource {
                season,
                fixture,
                run,
            } => {
                let proper = match ids.get(fixture.as_str()) {
                    Some(Content::Schedule {
                        season: owner,
                        data: super::schedule::Entry::Game { .. },
                    }) if owner == season => Some("game"),
                    Some(Content::Schedule {
                        season: owner,
                        data: super::schedule::Entry::Practice { .. },
                    }) if owner == season => Some("practice"),
                    _ => None,
                };
                *lineage == super::operations::fixture_source_id(fixture)
                    && proper.is_some()
                    && matches!(ids.get(run.as_str()),Some(Content::OperationReceipt{season:Some(owner),receipt})if owner==season&&super::operations::scheduler::scope(receipt)==proper)
            }
            Content::ScheduleFileKey {
                season,
                fixture,
                external_ref,
            } => {
                kind(season, "season")
                    && valid_id(fixture)
                    && external_ref.as_deref().is_none_or(|s| text_ok(s, 160))
                    && *lineage == super::schedule_files::key_id(fixture)
            }
            Content::Schedule { season, data } => {
                kind(season, "season") && data.validate(season, &ids)?
            }
            Content::History {
                league,
                actor,
                revision,
                occurred,
                action,
                changes,
            } => {
                super::history::validate_change(action, changes)?;
                *league == family && valid_id(actor) && *revision >= 0 && timestamp(occurred)
            }
        };
        if !valid {
            return Err(INVALID.into());
        }
    }
    Ok(())
}
