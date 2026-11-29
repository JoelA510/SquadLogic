use super::protocol::seconds;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

const SNAPSHOT:&str="SYNC_SNAPSHOT: The deployment returned an incomplete or inconsistent league snapshot. Start a new review.";
const LIMIT:&str="SYNC_SIZE: This league exceeds the desktop sync review limit. Use an encrypted league file or split the change.";
pub(super) enum Rpc {
    Begin,
    Read,
    Preview,
    Apply,
    Cancel,
}
impl Rpc {
    pub fn name(self) -> &'static str {
        match self {
            Self::Begin => "desktop_begin_organization_snapshot",
            Self::Read => "desktop_read_organization_snapshot",
            Self::Preview => "desktop_preview_organization_changes",
            Self::Apply => "desktop_apply_organization_changes",
            Self::Cancel => "desktop_cancel_organization_changes",
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Header {
    snapshot_id: Uuid,
    organization_id: Uuid,
    family_id: Uuid,
    revision: String,
    expires_at: String,
    schema_version: u8,
    archive_schema_version: u8,
    record_count: usize,
    can_adopt_family: bool,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Record {
    pub lineage: Uuid,
    pub content: Value,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Version {
    pub lineage: Uuid,
    pub revision: String,
    pub actor_id: Uuid,
    pub actor_name: String,
    pub changed_at: String,
    pub origin: String,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Actor {
    id: Uuid,
    name: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Page {
    snapshot_id: Uuid,
    revision: String,
    record_count: usize,
    records: Vec<Record>,
    next_after: Option<Uuid>,
    actors: Vec<Actor>,
    versions: Vec<Version>,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Snapshot {
    pub can_adopt_family: bool,
    pub snapshot_id: Uuid,
    pub organization_id: Uuid,
    pub family_id: Uuid,
    pub revision: String,
    pub actors: BTreeMap<Uuid, String>,
    pub versions: Vec<Version>,
    pub records: Vec<Record>,
}
impl Snapshot {
    /// The deployment's own record of who last changed each record, by lineage. `collect`
    /// already refused any version whose revision exceeds the pinned snapshot revision, whose
    /// origin is not the server, or whose lineage is outside the page it arrived with, so each
    /// entry here is a verified server actor. A lineage may carry several revisions; the
    /// highest is the last change, and the organization's revision counter is monotonic, so an
    /// older entry listed later never displaces it.
    pub fn last_changes(&self) -> BTreeMap<String, (String, String)> {
        let mut latest: BTreeMap<String, (i64, &Version)> = BTreeMap::new();
        for v in &self.versions {
            let Ok(number) = revision(&v.revision) else {
                continue;
            };
            let key = v.lineage.to_string();
            if latest.get(&key).is_none_or(|(prior, _)| *prior < number) {
                latest.insert(key, (number, v));
            }
        }
        latest
            .into_iter()
            .map(|(id, (_, v))| (id, (v.actor_name.clone(), v.changed_at.clone())))
            .collect()
    }
}
pub(super) fn revision(s: &str) -> Result<i64, String> {
    let parsed = s.parse::<i64>().map_err(|_| SNAPSHOT)?;
    if parsed < 0 || parsed.to_string() != s {
        return Err(SNAPSHOT.into());
    }
    Ok(parsed)
}
fn timestamp(s: &str) -> Result<i64, String> {
    chrono::DateTime::parse_from_rfc3339(s)
        .map(|v| v.timestamp())
        .map_err(|_| SNAPSHOT.into())
}
pub(super) fn collect(
    organization_id: Uuid,
    mut fetch: impl FnMut(Rpc, Value) -> Result<Value, String>,
) -> Result<Snapshot, String> {
    let head: Header = serde_json::from_value(fetch(
        Rpc::Begin,
        json!({"p_organization_id":organization_id}),
    )?)
    .map_err(|_| SNAPSHOT)?;
    let pinned = revision(&head.revision)?;
    if head.organization_id != organization_id
        || head.schema_version != 1
        || u32::from(head.archive_schema_version) != crate::local_archives::ARCHIVE_SCHEMA_VERSION
        || head.snapshot_id.is_nil()
        || head.family_id.is_nil()
    {
        return Err(SNAPSHOT.into());
    }
    if head.record_count > 100000 {
        return Err(LIMIT.into());
    }
    let expires = timestamp(&head.expires_at)?;
    let mut cursor = None;
    let mut records = Vec::with_capacity(head.record_count.min(1000));
    let mut seen = BTreeSet::new();
    let mut versions = Vec::new();
    let mut provenance = BTreeSet::new();
    let mut actors = BTreeMap::new();
    let mut size = 0;
    loop {
        if expires <= i64::try_from(seconds()?).map_err(|_| SNAPSHOT)? {
            return Err(
                "SYNC_EXPIRED: The organization snapshot expired. Start a fresh review.".into(),
            );
        }
        let raw = fetch(
            Rpc::Read,
            json!({"p_organization_id":organization_id,"p_snapshot_id":head.snapshot_id,"p_after":cursor,"p_limit":100}),
        )?;
        if raw.get("nextAfter").is_none() {
            return Err(SNAPSHOT.into());
        }
        size += serde_json::to_vec(&raw).map_err(|_| SNAPSHOT)?.len();
        if size > 128 * 1024 * 1024 {
            return Err(LIMIT.into());
        }
        let page: Page = serde_json::from_value(raw).map_err(|_| SNAPSHOT)?;
        if page.snapshot_id != head.snapshot_id
            || page.revision != head.revision
            || page.record_count != head.record_count
            || page.records.len() > 100
        {
            return Err(SNAPSHOT.into());
        }
        let mut last = cursor;
        let mut page_ids = BTreeSet::new();
        for r in page.records {
            if r.lineage.is_nil()
                || !r.content.is_object()
                || r.content["kind"].as_str().is_none()
                || last.is_some_and(|id| id >= r.lineage)
                || !seen.insert(r.lineage)
            {
                return Err(SNAPSHOT.into());
            }
            last = Some(r.lineage);
            page_ids.insert(r.lineage);
            records.push(r);
        }
        if records.len() > head.record_count {
            return Err(SNAPSHOT.into());
        }
        for actor in page.actors {
            if actor.id.is_nil()
                || actor.name.trim().is_empty()
                || actor.name.len() > 320
                || actors
                    .get(&actor.id)
                    .is_some_and(|name| name != &actor.name)
            {
                return Err(SNAPSHOT.into());
            }
            actors.insert(actor.id, actor.name);
        }
        for v in page.versions {
            let n = revision(&v.revision)?;
            if n > pinned
                || v.actor_id.is_nil()
                || v.actor_name.trim().is_empty()
                || v.actor_name.len() > 320
                || v.origin != "server"
                || timestamp(&v.changed_at).is_err()
                || !page_ids.contains(&v.lineage)
                || !provenance.insert((v.lineage, n))
            {
                return Err(SNAPSHOT.into());
            }
            versions.push(v);
        }
        match page.next_after {
            None => {
                if records.len() != head.record_count {
                    return Err(SNAPSHOT.into());
                }
                break;
            }
            Some(next) if last == Some(next) && Some(next) != cursor => cursor = Some(next),
            Some(_) => return Err(SNAPSHOT.into()),
        }
    }
    Ok(Snapshot {
        can_adopt_family: head.can_adopt_family,
        snapshot_id: head.snapshot_id,
        organization_id,
        family_id: head.family_id,
        revision: head.revision,
        records,
        actors,
        versions,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn inputs() -> (Uuid, Value, Vec<Value>) {
        let org = Uuid::new_v4();
        let id = Uuid::new_v4();
        let ids = [Uuid::from_u128(100), Uuid::from_u128(200)];
        let header = json!({"organizationId":org,"snapshotId":id,"familyId":Uuid::new_v4(),"revision":"3","schemaVersion":1,"archiveSchemaVersion":crate::local_archives::ARCHIVE_SCHEMA_VERSION,"recordCount":2,"canAdoptFamily":false,"expiresAt":"2099-01-01T00:00:00Z"});
        let page = |i: usize, next: Option<Uuid>| json!({"snapshotId":id,"revision":"3","recordCount":2,"records":[{"lineage":ids[i],"content":{"kind":"season"}}],"nextAfter":next,"actors":[],"versions":[]});
        (org, header, vec![page(0, Some(ids[0])), page(1, None)])
    }
    #[test]
    fn coverage_is_pinned_to_the_full_external_snapshot() {
        let (org, head, pages) = inputs();
        let mut replies = vec![head];
        replies.extend(pages);
        let mut source = replies.into_iter();
        let complete = collect(org, |_, _| {
            source.next().ok_or("unexpected extra page".into())
        })
        .unwrap();
        assert_eq!(complete.records.len(), 2);
        assert!(source.next().is_none());
    }
    #[test]
    fn different_typed_archive_versions_require_a_compatible_deployment_before_paging() {
        let (org, mut header, _) = inputs();
        for other in [
            crate::local_archives::ARCHIVE_SCHEMA_VERSION - 1,
            crate::local_archives::ARCHIVE_SCHEMA_VERSION + 1,
        ] {
            header["archiveSchemaVersion"] = json!(other);
            let mut count = 0;
            assert!(collect(org, |_, _| {
                count += 1;
                Ok(header.clone())
            })
            .is_err());
            assert_eq!(count, 1);
        }
    }
    #[test]
    fn missing_duplicate_changed_scope_and_unbounded_pages_never_reach_application() {
        let (org, head, pages) = inputs();
        for problem in [
            "missing",
            "duplicate",
            "scope",
            "revision",
            "count",
            "cursor",
            "terminal",
        ] {
            let mut pages = pages.clone();
            match problem {
                "missing" => pages[1]["records"] = json!([]),
                "duplicate" => pages[1]["records"] = pages[0]["records"].clone(),
                "scope" => pages[1]["snapshotId"] = json!(Uuid::new_v4()),
                "revision" => pages[1]["revision"] = json!("4"),
                "count" => pages[1]["recordCount"] = json!(1),
                "cursor" => pages[0]["nextAfter"] = json!(Uuid::new_v4()),
                _ => {
                    pages[1].as_object_mut().unwrap().remove("nextAfter");
                }
            }
            let mut responses = vec![head.clone()];
            responses.extend(pages);
            let mut s = responses.into_iter();
            assert!(
                collect(org, |_, _| s.next().ok_or("unexpected page".into())).is_err(),
                "{problem}"
            );
        }
    }
}
