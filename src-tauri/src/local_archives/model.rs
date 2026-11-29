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
        league: String,
        name: String,
        year: i32,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        settings: Option<Value>,
    },
    Division {
        season: String,
        name: String,
        roster_limits: Option<Value>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        eligibility: Option<Value>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        schedule_rules: Option<ScheduleRules>,
    },
    Player {
        season: String,
        division: Option<String>,
        external_id: Option<String>,
        attributes: Value,
        modified_by: String,
        modified_at: String,
    },
    Team {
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
        season: Option<String>,
        data: Value,
    },
    Subfield {
        field: String,
        label: String,
        active: bool,
    },
    RemovedFixture {
        season: String,
        before: super::schedule::Entry,
    },
    RemovedBlackout {
        season: String,
        before: Value,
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
}

impl Content {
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
            Self::RemovedFixture { before, .. } => {
                if before.kind() == "game" {
                    "removedGame"
                } else {
                    "removedPractice"
                }
            }
            Self::RemovedBlackout { .. } => "removedBlackout",
            Self::Schedule { data, .. } => data.kind(),
            Self::History { .. } => "history",
        }
    }

    pub(super) fn write_phase(&self) -> &'static str {
        match self {
            // Release the season's single staged slot before its replacement claims it.
            Self::Schedule {
                data: super::schedule::Entry::Run { status, .. },
                ..
            } if status != "staged" => "finishedScheduleRun",
            _ => self.kind(),
        }
    }

    pub fn label(&self) -> String {
        match self {
            Self::League { name, .. }
            | Self::Season { name, .. }
            | Self::Division { name, .. }
            | Self::Team { name, .. } => name.clone(),
            Self::Player { attributes, .. } => format!(
                "{} {}",
                attributes["first_name"].as_str().unwrap_or_default(),
                attributes["last_name"].as_str().unwrap_or_default()
            ),
            Self::RosterRun { revision, .. } => format!("Roster revision {revision}"),
            Self::Subfield { label, .. } => label.clone(),
            Self::Schedule { data, .. } => data.label(),
            Self::RemovedFixture { before, .. } => before.label(),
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
fn records_digest(records: &[Record]) -> Result<String> {
    let mut hash = Sha256::new();
    serde_json::to_writer(&mut hash, records).map_err(|_| INVALID)?;
    Ok(format!("{:x}", hash.finalize()))
}
fn bounded_records<'de, D: serde::Deserializer<'de>>(
    decoder: D,
) -> std::result::Result<Vec<Record>, D::Error> {
    struct Records;
    impl<'de> serde::de::Visitor<'de> for Records {
        type Value = Vec<Record>;
        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("a bounded list of league records")
        }
        fn visit_seq<A: serde::de::SeqAccess<'de>>(
            self,
            mut seq: A,
        ) -> std::result::Result<Vec<Record>, A::Error> {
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
    decoder.deserialize_seq(Records)
}
pub(super) fn valid_id(value: &str) -> bool {
    Uuid::parse_str(value).is_ok_and(|id| id.to_string() == value)
}
fn text_ok(value: &str, max: usize) -> bool {
    !value.trim().is_empty() && value.chars().count() <= max && !value.chars().any(char::is_control)
}
fn counts(records: &[Record]) -> BTreeMap<String, usize> {
    let mut result = BTreeMap::new();
    for row in records {
        *result.entry(row.content.kind().to_owned()).or_insert(0) += 1;
    }
    result
}
impl Archive {
    pub fn build(league: String, source: Source, mut records: Vec<Record>) -> Result<Self> {
        records.sort_by(|a, b| a.lineage.cmp(&b.lineage));
        let archive = Self {
            schema_version: 4,
            archive_id: Uuid::new_v4().to_string(),
            league_lineage: league,
            source,
            counts: counts(&records),
            digest: records_digest(&records)?,
            records,
        };
        archive.validate()?;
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
        if !(1..=4).contains(&self.schema_version) {
            return Err("ARCHIVE_VERSION: The league archive schema is unsupported.".into());
        }
        if !valid_id(&self.archive_id)
            || !valid_id(&self.league_lineage)
            || !text_ok(&self.source.league_name, 160)
            || !timestamp(&self.source.exported_at)
            || !text_ok(&self.source.application_version, 64)
            || self.source.revision < 0
            || self.source.actors.len() > MAX_RECORDS
            || self
                .source
                .actors
                .iter()
                .any(|(id, label)| !valid_id(id) || !text_ok(label, 80))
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
            } => {
                if let Some(value) = settings {
                    crate::local_domain::validate_portable_season(value)?;
                }
                *league == family && text_ok(name, 160) && (1900..=2200).contains(year)
            }
            Content::Division {
                season,
                name,
                roster_limits,
                eligibility,
                schedule_rules,
            } => {
                if let Some(value) = eligibility {
                    crate::local_domain::validate_portable_band(value)?;
                }
                if schedule_rules
                    .as_ref()
                    .is_some_and(|r| r.practices_per_week > 7)
                {
                    return Err(INVALID.into());
                }
                if let Some(value) = roster_limits {
                    crate::local_domain::validate_portable_limits(value)?;
                }
                kind(season, "season") && text_ok(name, 160)
            }
            Content::Player {
                season,
                division,
                external_id,
                attributes,
                modified_by,
                modified_at,
            } => {
                crate::local_domain::validate_portable_player(attributes)?;
                kind(season,"season") && division.as_ref().is_none_or(|id| matches!(ids.get(id.as_str()), Some(Content::Division{season:s,..}) if s==season)) && external_id.as_deref()==attributes["external_registration_id"].as_str() && valid_id(modified_by) && timestamp(modified_at)
            }
            Content::Team {
                division,
                name,
                players,
                ..
            } => {
                let Some(Content::Division { season, .. }) = ids.get(division.as_str()) else {
                    return Err(INVALID.into());
                };
                text_ok(name,160) && players.iter().all(|id| placed.insert(id) && matches!(ids.get(id.as_str()), Some(Content::Player {season:s,..}) if s==season))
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
            Content::Facility { season, data } => {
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
            Content::Subfield { field, label, .. } => {
                kind(field, "field") && matches!(label.as_str(), "Full" | "Half A" | "Half B")
            }
            Content::RemovedFixture { season, before } => {
                kind(season, "season")
                    && matches!(before.kind(), "game" | "practice")
                    && before.validate(season, &ids)?
            }
            Content::RemovedBlackout { season, before } => {
                crate::local_domain::validate_portable_facility(before)?;
                before["kind"] == "blackout" && before["id"] == *lineage && kind(season, "season")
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
