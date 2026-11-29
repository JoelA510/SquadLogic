use super::{
    apply,
    model::{Archive, Content, Record, Result, Source, INVALID},
    store, Staged,
};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    time::{Duration, Instant},
};
use uuid::Uuid;

pub(crate) struct LocalScope {
    pub family: Uuid,
    pub revision: i64,
    pub records: Vec<Value>,
    pub attachments: BTreeMap<String, String>,
    pub actors: BTreeMap<String, String>,
}

// An older deployment may explicitly send a documented default that the native
// archive omits (such as empty practicePairs). Keep the original server value as
// the common base while comparing both sides through the same typed file format.
pub(crate) fn same_content(left: &Value, right: &Value) -> bool {
    left == right
        || matches!(
            (serde_json::from_value::<Content>(left.clone()), serde_json::from_value::<Content>(right.clone())),
            (Ok(a), Ok(b)) if a.equivalent(&b)
        )
}

/// The digest of the document each permit has attached now. Only these are
/// ever sent to a shared organization.
pub(crate) fn attached_digests(rows: &[Value]) -> Result<BTreeSet<String>> {
    let typed = rows
        .iter()
        .cloned()
        .map(serde_json::from_value)
        .collect::<std::result::Result<Vec<Record>, _>>()
        .map_err(|_| INVALID)?;
    Ok(super::permits::attached_digests(&typed))
}

/// A league's records as a shared organization receives them, and the earlier
/// documents that stay behind.
pub(crate) struct Shared {
    pub rows: Vec<Value>,
    /// One entry per document the organization will not hold, as
    /// `{permitLineage, issuer, permitNumber, sha256, name, mime,
    /// byteLength}`, ordered by permit and then digest. The permit identity
    /// is the one the history recorded, so a deleted permit's documents are
    /// still named.
    pub documents: Vec<Value>,
}

/// Prepares records for an upload to a shared organization: only the document
/// a permit has attached now is sent, so each history record names the digests
/// whose bytes stay in this PC's encrypted league (owner's decision,
/// 2026-11-29). The records, their names and their history are unchanged here
/// and in every encrypted export.
pub(crate) fn shared_view(rows: &[Value]) -> Result<Shared> {
    let mut typed = rows
        .iter()
        .cloned()
        .map(serde_json::from_value)
        .collect::<std::result::Result<Vec<Record>, _>>()
        .map_err(|_| INVALID)?;
    let attached = super::permits::attached_digests(&typed);
    let mut documents = BTreeMap::new();
    // Which documents each record names that the organization will not hold.
    let withheld = typed
        .iter()
        .map(|row| {
            let mut named = BTreeSet::new();
            for document in super::permits::history_documents(&row.content)? {
                let file = document.file;
                if attached.contains(&file.sha256) {
                    continue;
                }
                // Keyed by the permit the history recorded and the digest:
                // two permits may hold the same bytes, and each is named.
                documents.entry((document.permit.clone(), file.sha256.clone())).or_insert_with(|| {
                    json!({"permitLineage":document.permit,"issuer":document.issuer,"permitNumber":document.number,
                        "sha256":file.sha256,"name":file.name,"mime":file.mime,"byteLength":file.byte_length})
                });
                named.insert(file.sha256);
            }
            Ok(named)
        })
        .collect::<Result<Vec<_>>>()?;
    for (row, named) in typed.iter_mut().zip(withheld) {
        if named.is_empty() {
            continue;
        }
        let Content::History { changes, .. } = &mut row.content else {
            return Err(INVALID.into());
        };
        changes
            .as_object_mut()
            .ok_or(INVALID)?
            .insert("offlineDocuments".into(), json!(named));
    }
    Ok(Shared {
        rows: typed
            .into_iter()
            .map(serde_json::to_value)
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|_| INVALID)?,
        documents: documents.into_values().collect(),
    })
}
pub(crate) fn attachment_references(
    rows: &[Value],
) -> Result<BTreeMap<String, crate::local_permits::Attachment>> {
    let typed = rows
        .iter()
        .cloned()
        .map(serde_json::from_value)
        .collect::<std::result::Result<Vec<Record>, _>>()
        .map_err(|_| INVALID)?;
    super::permits::references(&typed)
}
pub(crate) fn local(db: &Connection, profile: &str, league: Uuid) -> Result<LocalScope> {
    let source = store::read(db, profile, &league.to_string())?.archive;
    Ok(LocalScope {
        attachments: source.attachments,
        actors: source.source.actors,
        family: Uuid::parse_str(&source.league_lineage).map_err(|_| INVALID)?,
        revision: source.source.revision,
        records: source
            .records
            .into_iter()
            .map(serde_json::to_value)
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|_| INVALID)?,
    })
}
pub(crate) struct Candidate {
    stage: Staged,
    baseline: BTreeMap<String, Content>,
    pub details: Value,
}
/// `last_changes` is the deployment's own last-change metadata by record lineage, as
/// `(editor name, changed at)`. It is authoritative for an incoming row: the organization
/// recorded it against the signed-in account that made the change, while the archive's own
/// history records are only what the snapshot happened to carry. A lineage the deployment did
/// not record keeps the attribution derived from the archive, and the destination's current
/// editor (`previousActor` / `previousAt`) is local and never replaced.
#[allow(clippy::too_many_arguments)]
pub(crate) fn preview(
    db: &mut Connection,
    profile: &str,
    league: Option<Uuid>,
    family: Uuid,
    remote_revision: i64,
    rows: Vec<Value>,
    actors: &BTreeMap<Uuid, String>,
    common: &BTreeMap<Uuid, Option<Value>>,
    attachments: BTreeMap<String, String>,
    last_changes: &BTreeMap<String, (String, String)>,
) -> Result<Candidate> {
    let records = rows
        .into_iter()
        .map(serde_json::from_value)
        .collect::<std::result::Result<Vec<Record>, _>>()
        .map_err(|_| {
            "SYNC_SCHEMA: The deployment contains a record this desktop version cannot open."
        })?;
    let actors_in_records = super::model::record_actors(&records);
    let name=records.iter().find_map(|r| match &r.content{Content::League{name,..} if r.lineage==family.to_string()=>Some(name.clone()),_=>None}).ok_or("SYNC_FORMAT: This snapshot has no matching league root. An empty organization can receive a reviewed first upload.")?;
    let now: String = store::db(db.query_row(
        "SELECT strftime('%Y-%m-%dT%H:%M:%fZ','now')",
        [],
        |r| r.get(0),
    ))?;
    let actor_names = actors
        .iter()
        .filter_map(|(id, name)| {
            let key = id.to_string();
            actors_in_records
                .contains(key.as_str())
                .then(|| (key, name.clone()))
        })
        .collect();
    let archive = Archive::build(
        family.to_string(),
        Source {
            league_name: name,
            revision: remote_revision,
            exported_at: now,
            application_version: env!("CARGO_PKG_VERSION").into(),
            actors: actor_names,
        },
        records,
        attachments,
        true,
    )?;
    let mut target = league
        .map(|id| store::read(db, profile, &id.to_string()))
        .transpose()?;
    if target
        .as_ref()
        .is_some_and(|l| l.archive.league_lineage != archive.league_lineage)
    {
        return Err("SYNC_FAMILY: Open this organization as a new independent league. The selected local league belongs to another family.".into());
    }
    let baseline: BTreeMap<String, Content> = common
        .iter()
        .filter_map(|(id, v)| v.as_ref().map(|value| (id, value)))
        .map(|(id, v)| {
            Ok((
                id.to_string(),
                serde_json::from_value(v.clone()).map_err(|_| INVALID)?,
            ))
        })
        .collect::<Result<_>>()?;
    if let Some(t) = &mut target {
        t.baseline = baseline.clone()
    }
    let mut tx = store::db(db.transaction())?;
    let mut changes = serde_json::to_value(apply::reviewed_differences(
        &mut tx,
        &archive,
        target.as_ref(),
        profile,
    )?)
    .map_err(|_| INVALID)?;
    store::db(tx.commit())?;
    // Records absent from an entire remote snapshot can only represent an agreed deletion
    // when an earlier confirmed sync recorded them. The typed graph must represent the removed
    // entity before the local writer can change it. No unverified disappearance erases data.
    if let Some(local) = &target {
        let present: BTreeSet<_> = archive.records.iter().map(|r| r.lineage.as_str()).collect();
        for r in &local.archive.records {
            if baseline.contains_key(&r.lineage) && !present.contains(r.lineage.as_str()) {
                changes.as_array_mut().ok_or(INVALID)?.push(json!({"id":r.lineage,"kind":r.content.kind(),"label":r.content.label(),"action":"remove","conflict":true,"fields":[],"blockedReason":"The server no longer returns this previously synchronized record. A supported typed removal is required before the local record can be changed."}));
            }
        }
    }
    for row in changes.as_array_mut().ok_or(INVALID)? {
        let Some(lineage) = row["id"].as_str().map(str::to_owned) else {
            return Err(INVALID.into());
        };
        match last_changes.get(&lineage) {
            Some((actor, at)) => {
                row["actor"] = json!(actor);
                row["at"] = json!(at);
                row["actorOrigin"] = json!("server");
            }
            // An origin label the snapshot's own history supplied, not a verified server actor.
            None if !row["actor"].is_null() || !row["at"].is_null() => {
                row["actorOrigin"] = json!("archive")
            }
            None => (),
        }
    }
    let id = Uuid::new_v4().to_string();
    let stage = Staged {
        id: id.clone(),
        archive,
        target: league.map(|l| l.to_string()),
        base_revision: target.as_ref().map(|l| l.archive.source.revision),
        expires: Instant::now() + Duration::from_secs(30 * 60),
    };
    let details = json!({"previewId":id,"baseRevision":stage.base_revision,"changes":changes,"sourceLeague":stage.archive.source.league_name,"familyId":family});
    Ok(Candidate {
        stage,
        baseline,
        details,
    })
}
impl Candidate {
    pub fn id(&self) -> &str {
        &self.stage.id
    }
    pub fn confirm(
        &self,
        db: &mut Connection,
        profile: &str,
        op: Uuid,
        overrides: &BTreeSet<String>,
        copy_name: Option<&str>,
        after: impl FnOnce(&Connection, &Value) -> Result<()>,
    ) -> Result<Value> {
        if self.stage.expires <= Instant::now() {
            return Err("SYNC_EXPIRED: Open a new organization preview before confirming.".into());
        }
        let rows = self.details["changes"].as_array().ok_or(INVALID)?;
        let selectable: BTreeSet<_> = rows
            .iter()
            .filter(|r| r["conflict"] == true && r["blockedReason"].is_null())
            .filter_map(|r| r["id"].as_str())
            .collect();
        if !overrides.iter().all(|k| selectable.contains(k.as_str())) {
            return Err(
                "SYNC_SELECTION: Select only reviewed, available conflicting records.".into(),
            );
        }
        apply::confirm_from(
            db,
            profile,
            &self.stage,
            &op.to_string(),
            overrides,
            super::alias::normalize(copy_name)?,
            Some(&self.baseline),
            after,
        )
    }
}
