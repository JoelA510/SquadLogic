use super::model::{
    bounded_records, counts, records_digest, Archive, Content, Record, Result, Source, INVALID,
};
use super::schedule::Entry;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

// The first Windows file format with explicit removals stored the prior schedule entry.
// Its manifest counts games and practices separately. Verify that exact source representation
// before converting it into the assignment journal used by later files.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PriorRecord {
    lineage: String,
    content: PriorContent,
}

#[derive(Serialize, Deserialize)]
#[serde(untagged)]
enum PriorContent {
    Removal(Removal),
    Other(Content),
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
enum Removal {
    RemovedFixture { season: String, before: Entry },
}

impl Removal {
    fn label(&self) -> Result<&'static str> {
        match self {
            Self::RemovedFixture {
                before: Entry::Game { .. },
                ..
            } => Ok("removedGame"),
            Self::RemovedFixture {
                before: Entry::Practice { .. },
                ..
            } => Ok("removedPractice"),
            _ => Err(INVALID.into()),
        }
    }
    fn convert(self, lineage: &str) -> Result<Content> {
        let label = self.label()?;
        let Self::RemovedFixture { season, before } = self;
        before.validate_history()?;
        Ok(Content::RemovedFixture {
            season,
            schedule_kind: if label == "removedGame" {
                "games"
            } else {
                "practices"
            }
            .into(),
            before: before.assignment(lineage).ok_or(INVALID)?,
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Exchange {
    schema_version: u32,
    archive_id: String,
    league_lineage: String,
    source: Source,
    counts: BTreeMap<String, usize>,
    digest: String,
    #[serde(deserialize_with = "bounded_records")]
    records: Vec<PriorRecord>,
}

fn update_history(content: &mut Content) -> Result<()> {
    if let Content::History {
        action, changes, ..
    } = content
    {
        if action == "importLeagueArchive" {
            for row in changes["versions"].as_array_mut().into_iter().flatten() {
                let id = row["lineage"].as_str().ok_or(INVALID)?.to_owned();
                for key in ["before", "after"] {
                    if row[key]["kind"] == "removedFixture"
                        && row[key].get("scheduleKind").is_none()
                    {
                        let old: Removal =
                            serde_json::from_value(row[key].take()).map_err(|_| INVALID)?;
                        row[key] = serde_json::to_value(old.convert(&id)?).map_err(|_| INVALID)?;
                    }
                }
            }
        }
    }
    Ok(())
}

pub(super) fn decode(bytes: &[u8]) -> Result<Archive> {
    let old: Exchange = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    if old.schema_version != 4 || records_digest(&old.records)? != old.digest {
        return Err(INVALID.into());
    }
    let mut original_counts = BTreeMap::new();
    let mut records = Vec::with_capacity(old.records.len());
    for row in old.records {
        let label = match &row.content {
            PriorContent::Removal(r) => r.label()?,
            PriorContent::Other(c) => c.kind(),
        };
        *original_counts.entry(label.to_owned()).or_insert(0) += 1;
        let mut content = match row.content {
            PriorContent::Removal(r) => r.convert(&row.lineage)?,
            PriorContent::Other(c) => c,
        };
        update_history(&mut content)?;
        records.push(Record {
            lineage: row.lineage,
            content,
        });
    }
    if original_counts != old.counts {
        return Err(INVALID.into());
    }
    let archive = Archive {
        schema_version: old.schema_version,
        archive_id: old.archive_id,
        league_lineage: old.league_lineage,
        source: old.source,
        counts: counts(&records),
        digest: records_digest(&records)?,
        records,
        attachments: BTreeMap::new(),
    };
    archive.validate()?;
    Ok(archive)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    const EXCHANGE: &[u8] = include_bytes!("fixtures/v4-removals.json");

    #[test]
    fn reads_both_previous_removal_kinds_and_keeps_score_and_lock() {
        let archive = decode(EXCHANGE).unwrap();
        let removed = |row: &Record, kind: &str| match &row.content {
            Content::RemovedFixture {
                schedule_kind,
                before,
                ..
            } if schedule_kind == kind => {
                assert_eq!(before["id"], row.lineage);
                Some(before.clone())
            }
            _ => None,
        };
        let game = archive
            .records
            .iter()
            .find_map(|r| removed(r, "games"))
            .unwrap();
        assert_eq!(game["score"], json!({"homeScore": 0, "awayScore": 2}));
        assert_eq!(game["published"], true);
        let practice = archive
            .records
            .iter()
            .find_map(|r| removed(r, "practices"))
            .unwrap();
        assert_eq!(practice["locked"], true);
        assert_eq!(archive.counts.get("removedFixture"), Some(&2));
    }

    #[test]
    fn rejects_changed_contents_wrong_original_counts_and_other_versions() {
        for (path, value) in [
            ("/records/2/content/before/score/awayScore", json!(3)),
            ("/counts/removedGame", json!(2)),
            ("/schemaVersion", json!(5)),
        ] {
            let mut old: Value = serde_json::from_slice(EXCHANGE).unwrap();
            *old.pointer_mut(path).unwrap() = value;
            assert!(
                decode(&serde_json::to_vec(&old).unwrap()).is_err(),
                "{path}"
            );
        }
    }
}
