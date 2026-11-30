use super::{
    checkpoint::{self, Intent, Scope},
    credential, protocol,
    protocol::{Grant, Prepared, Provider},
    store::{self, Saved},
    sync::{self, Record, Rpc, Snapshot},
    Operations, Reply,
};
use crate::{
    local_archives::connected::{self, Candidate},
    local_vault::LocalVault,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;
#[cfg(test)]
#[path = "transfer_tests.rs"]
mod transfer_tests;

const BAD:&str="SYNC_REVIEW: The deployment returned a review inconsistent with the selected changes. Start another review.";
const CLOSED: &str =
    "SYNC_OPERATION: This review is no longer pending for the selected connection.";
const PERMISSION: &str =
    "SYNC_PERMISSION: This account must be an administrator of the selected organization.";
const APPLIED:&str="SYNC_APPLIED: The deployment applied this transfer. Resume the operation to save its confirmed receipt.";
const PERMITS_UNFINISHED:&str="SYNC_ATTACHMENTS: This organization's current facility documents are not ready to download yet. Another administrator may be replacing one. Start the download again in a few minutes.";
const DOCUMENTS:&str="SYNC_DOCUMENTS: Review the earlier facility documents that will stay only in this PC's encrypted league, and confirm them by name. If the review's list has changed, open it again.";
const SUPERSEDED:&str="SYNC_DOCUMENTS: This confirmation names a facility document that is no longer the permit's current attachment. Cancel it and review the current documents again.";
const STALE:&str="SYNC_STALE: The local league has changed since this review. Cancel it and review the current changes.";
type ContentMap = BTreeMap<Uuid, Option<Value>>;

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(crate) enum Action {
    Status {
        connection_id: Uuid,
        league_id: Uuid,
    },
    PreviewPush {
        connection_id: Uuid,
        league_id: Uuid,
        operation_id: Uuid,
    },
    ConfirmPush {
        connection_id: Uuid,
        league_id: Uuid,
        operation_id: Uuid,
        overrides: Vec<Uuid>,
        /// The digests of the earlier documents the review said would stay in
        /// this PC's encrypted league. The confirmation is refused unless
        /// these are exactly the documents it showed.
        #[serde(default)]
        acknowledged_documents: Vec<String>,
    },
    CancelPush {
        connection_id: Uuid,
        league_id: Uuid,
        operation_id: Uuid,
    },
    PreviewPull {
        connection_id: Uuid,
        league_id: Option<Uuid>,
        mode: Mode,
    },
    ConfirmPull {
        connection_id: Uuid,
        league_id: Option<Uuid>,
        preview_id: Uuid,
        operation_id: Uuid,
        overrides: Vec<Uuid>,
        copy_name: Option<String>,
    },
    CancelPull {
        connection_id: Uuid,
        preview_id: Uuid,
    },
}
#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Mode {
    Copy,
    Update,
}
pub(super) struct Pull {
    destination: Option<Uuid>,
    id: Uuid,
    connection: Uuid,
    actor: Uuid,
    org: Uuid,
    family: Uuid,
    revision: String,
    records: ContentMap,
    stage: Candidate,
}

struct Transport<'a> {
    profile: String,
    vault: &'a LocalVault,
    session: &'a str,
    provider: Provider,
    row: Saved,
    grant: Grant,
}
impl<'a> Transport<'a> {
    fn new(vault: &'a LocalVault, session: &'a str, id: Uuid) -> Result<Self, String> {
        Self::with(Provider::new()?, vault, session, id)
    }
    /// Every upload and download guard runs through here: a transport exists only for an account
    /// the deployment reports as an administrator of this connection's own organization, by the
    /// role list `is_org_admin()` enforces server-side (`protocol::ADMIN_ROLES`). A saved role in
    /// the local store never authorizes anything; the membership is read from the deployment on
    /// each attempt.
    fn with(
        provider: Provider,
        vault: &'a LocalVault,
        session: &'a str,
        id: Uuid,
    ) -> Result<Self, String> {
        let (row, grant) = credential(vault, session, id, &provider)?;
        if !provider
            .memberships(&row.project, &grant)?
            .iter()
            .any(|m| m.administers(row.org.organization_id))
        {
            return Err(PERMISSION.into());
        }
        let profile = vault.with_connection(session, |_, actor| Ok(actor.to_owned()))?;
        let t = Self {
            profile,
            vault,
            session,
            provider,
            row,
            grant,
        };
        t.check()?;
        Ok(t)
    }
    fn check(&self) -> Result<(), String> {
        self.vault.with_deployment(self.session, |db, _| {
            let row = store::find(db, self.row.id)?;
            if row.user != self.grant.user
                || row.org.organization_id != self.row.org.organization_id
            {
                return Err(CLOSED.into());
            }
            Ok(())
        })
    }
    fn call(&self, rpc: Rpc, body: Value) -> Reply {
        self.check()?;
        self.provider
            .sync_call(&self.row.project, &self.grant.access, rpc, body)
    }
    fn snapshot(&self) -> Result<Snapshot, String> {
        with_prepared_attachments(
            || {
                sync::collect(self.row.org.organization_id, |rpc, args| {
                    self.call(rpc, args)
                })
            },
            || {
                // Re-checks the saved connection first, so a revoked
                // membership or a reopened profile stops the preparation.
                self.check()?;
                self.provider.prepare_permits(
                    &self.row.project,
                    &self.grant.access,
                    self.row.org.organization_id,
                )
            },
        )
    }
}

/// How many times a refused snapshot is prepared for and started again. A
/// document replaced between the preparation and the next snapshot refuses it
/// once more, so this is larger than one and still bounded.
const SNAPSHOT_PREPARATIONS: usize = 3;
/// How many preparation calls one of those rounds makes. The deployment
/// verifies at most four documents per call.
const PREPARE_CALLS: usize = 64;
/// Consecutive preparation calls that may report no verified document before
/// the round is abandoned.
const PREPARE_IDLE: usize = 3;

/// Takes a snapshot, preparing this organization's current facility documents
/// whenever the deployment refuses one until it has verified them.
///
/// A deployment that does not ask for the preparation never reaches
/// `prepare`, so an ordinary snapshot is unchanged. Every other refusal,
/// including a lost membership, a missing or changed document and an expired
/// snapshot, is returned as it was, with its own message.
fn with_prepared_attachments<T>(
    mut snapshot: impl FnMut() -> Result<T, String>,
    mut prepare: impl FnMut() -> Result<Prepared, String>,
) -> Result<T, String> {
    for round in 0..SNAPSHOT_PREPARATIONS {
        match snapshot() {
            Err(refusal) if refusal == protocol::PERMITS_PENDING => {
                if round + 1 == SNAPSHOT_PREPARATIONS {
                    return Err(PERMITS_UNFINISHED.into());
                }
            }
            outcome => return outcome,
        }
        let mut idle = 0;
        let mut prepared = false;
        for _ in 0..PREPARE_CALLS {
            match prepare()? {
                Prepared::Verified { complete: true, .. } => {
                    prepared = true;
                    break;
                }
                // The deployment filled a batch, so more documents remain.
                Prepared::Verified { count, .. } if count > 0 => idle = 0,
                // It verified nothing, or reported a document another
                // administrator holds: progress has stopped.
                _ => {
                    idle += 1;
                    if idle == PREPARE_IDLE {
                        return Err(protocol::PERMITS_BLOCKED.into());
                    }
                }
            }
        }
        if !prepared {
            return Err(PERMITS_UNFINISHED.into());
        }
    }
    Err(PERMITS_UNFINISHED.into())
}

pub(crate) fn run(vault: &LocalVault, ops: &Operations, session: &str, request: Action) -> Reply {
    ops.run(||match request{
        Action::Status{connection_id,league_id}=>{let row=vault.with_deployment(session,|db,_|store::find(db,connection_id))?;vault.with_league_sync(session,Some(league_id),|db,profile,_|{
            let s=Scope::new(&row,league_id,profile);let base=checkpoint::baseline(db,&s)?;
            let active=checkpoint::active(db,&s)?.map(|v|json!({"operationId":v.id,"stage":v.stage,"preview":v.preview,"overrides":v.overrides}));
            let pending_count=if base.family.is_some(){
                let mut rows=records(connected::local(db,profile,league_id)?.records)?;
                checkpoint::ignore_own_audits(db,&s,&mut rows)?;
                Some(checkpoint::changes(&base,&rows)?.len())
            }else{None};
            Ok(json!({"organizationId":s.org,"familyId":base.family,"bound":base.family.is_some(),"pendingCount":pending_count,"lastSyncedAt":checkpoint::confirmed_at(db,&s)?,"revision":base.revision,"pending":active}))
        })},
        Action::CancelPull{connection_id,preview_id}=>vault.with_sync(session,|db,_,state|{
            let row=store::find(db,connection_id)?;
            let p=state.pull.as_ref().filter(|p|p.connection==row.id&&p.actor==row.user&&p.id==preview_id).ok_or(CLOSED)?;
            if p.org!=row.org.organization_id{return Err(CLOSED.into())}
            state.pull=None; Ok(json!({"status":"canceled"}))
        }),
        Action::PreviewPull{connection_id,league_id,mode}=>{
            if (mode==Mode::Update)!=league_id.is_some(){return Err("SYNC_DESTINATION: Choose an existing league to update or open an independent copy.".into())}
            preview_pull(&Transport::new(vault,session,connection_id)?,league_id)
        },
        Action::ConfirmPull{connection_id,league_id,preview_id,operation_id,overrides,copy_name}=>confirm_pull(&Transport::new(vault,session,connection_id)?,preview_id,operation_id,&overrides,copy_name.as_deref(),league_id),
        Action::PreviewPush{connection_id,league_id,operation_id}=>preview_push(&Transport::new(vault,session,connection_id)?,league_id,operation_id),
        Action::ConfirmPush{connection_id,league_id,operation_id,overrides,acknowledged_documents}=>confirm_push(&Transport::new(vault,session,connection_id)?,league_id,operation_id,overrides,&acknowledged_documents),
        Action::CancelPush{connection_id,league_id,operation_id}=>cancel_push(&Transport::new(vault,session,connection_id)?,league_id,operation_id),
    })
}
fn uuid(v: &Value) -> Result<Uuid, String> {
    v.as_str()
        .and_then(|s| Uuid::parse_str(s).ok())
        .filter(|v| !v.is_nil())
        .ok_or_else(|| BAD.into())
}
fn records(v: Vec<Value>) -> Result<Vec<Record>, String> {
    v.into_iter()
        .map(|v| serde_json::from_value(v).map_err(|_| BAD.into()))
        .collect()
}
fn scope_rows(rows: &[Record]) -> Result<Vec<Value>, String> {
    rows.iter()
        .map(|r| serde_json::to_value(r).map_err(|_| BAD.into()))
        .collect()
}
/// The earlier documents this upload leaves behind: the ones named by a
/// record it actually sends, so a review that touches no permit history asks
/// the administrator about nothing.
fn withheld_in(changes: &[Value], documents: Vec<Value>) -> Vec<Value> {
    let sent: BTreeSet<&str> = changes
        .iter()
        .flat_map(|c| {
            c["incoming"]["changes"]["offlineDocuments"]
                .as_array()
                .into_iter()
                .flatten()
        })
        .filter_map(Value::as_str)
        .collect();
    documents
        .into_iter()
        .filter(|d| d["sha256"].as_str().is_some_and(|s| sent.contains(s)))
        .collect()
}
/// The digests of the documents a review said would stay behind.
fn withheld_digests(request: &Value) -> BTreeSet<String> {
    request["offlineDocuments"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|d| d["sha256"].as_str().map(str::to_owned))
        .collect()
}
fn id_set(ids: &[Uuid]) -> Result<BTreeSet<Uuid>, String> {
    let set: BTreeSet<_> = ids.iter().copied().collect();
    if set.len() != ids.len() || set.contains(&Uuid::nil()) {
        return Err(BAD.into());
    }
    Ok(set)
}
fn read_intent(t: &Transport, s: &Scope, op: Uuid) -> Result<Intent, String> {
    t.vault
        .with_league_sync(t.session, Some(s.league), |db, _, _| {
            checkpoint::read(db, s, op)?.ok_or(CLOSED.into())
        })
}
fn required_rows(review: &Value) -> Result<&Vec<Value>, String> {
    review["changes"].as_array().ok_or(BAD.into())
}
fn valid_review(raw: &Value, intent: &Intent, s: &Scope) -> Result<(), String> {
    uuid(&raw["previewId"])?;
    let req = &intent.request["rpc"];
    if uuid(&raw["organizationId"])? != s.org
        || raw["baseRevision"] != req["p_base_revision"].as_i64().ok_or(BAD)?.to_string()
        || raw["expiresAt"]
            .as_str()
            .and_then(|s| chrono::DateTime::parse_from_rfc3339(s).ok())
            .is_none()
    {
        return Err(BAD.into());
    }
    let expected = req["p_changes"]
        .as_array()
        .ok_or(BAD)?
        .iter()
        .map(|r| uuid(&r["lineage"]))
        .collect::<Result<BTreeSet<_>, _>>()?;
    let mut seen = BTreeSet::new();
    for row in required_rows(raw)? {
        let id = uuid(&row["id"])?;
        if !expected.contains(&id)
            || !seen.insert(id)
            || row["conflict"].as_bool().is_none()
            || !row["fields"].is_array()
            || !["kind", "action", "label"]
                .iter()
                .all(|k| row[k].as_str().is_some_and(|s| !s.is_empty()))
        {
            return Err(BAD.into());
        }
    }
    if expected != seen {
        return Err(BAD.into());
    }
    Ok(())
}
fn chosen(review: &Value, overrides: &[Uuid]) -> Result<BTreeSet<Uuid>, String> {
    let overrides = id_set(overrides)?;
    let mut allowed = BTreeSet::new();
    let mut take = BTreeSet::new();
    for r in required_rows(review)? {
        let id = uuid(&r["id"])?;
        if !r["blockedReason"].is_null() {
            continue;
        }
        if r["conflict"].as_bool().ok_or(BAD)? {
            allowed.insert(id);
        } else {
            take.insert(id);
        }
    }
    if !overrides.is_subset(&allowed) {
        return Err(
            "SYNC_SELECTION: Select only reviewed conflicts that allow an override.".into(),
        );
    }
    take.extend(overrides);
    Ok(take)
}
fn preview_push(t: &Transport, league: Uuid, op: Uuid) -> Reply {
    if op.is_nil() {
        return Err(BAD.into());
    }
    let scope = Scope::new(&t.row, league, &t.profile);
    let mut prior = t
        .vault
        .with_league_sync(t.session, Some(league), |db, _, _| {
            checkpoint::read(db, &scope, op)
        })?;
    if prior.is_none() {
        let snap = t.snapshot()?;
        let request=t.vault.with_league_sync(t.session,Some(league),|db,profile,_|{
            let local=connected::local(db,profile,league)?; let b=checkpoint::baseline(db,&scope)?;
            if b.family.is_some_and(|f|f!=local.family)||snap.family_id!=local.family&&(!snap.can_adopt_family||b.family.is_some()){return Err("SYNC_FAMILY: These league families differ. Open the organization as an independent local copy.".into())}
            let mut rows=records(local.records)?;checkpoint::ignore_own_audits(db,&scope,&mut rows)?;
            // The organization receives only the document each permit has
            // attached now, so the records it is sent name the earlier
            // documents that stay in this league (owner's decision, 2026-11-29).
            let shared=connected::shared_view(&scope_rows(&rows)?)?;
            let rows=records(shared.rows)?;
            let changes=checkpoint::changes(&b,&rows)?;
            if changes.is_empty(){return Ok(None)}
            let documents=withheld_in(&changes,shared.documents);
            let req=json!({"localRevision":local.revision,"offlineDocuments":documents,"rpc":{"p_organization_id":scope.org,"p_operation_id":op,"p_family_id":local.family,"p_base_revision":sync::revision(&snap.revision)?,"p_changes":changes}});
            checkpoint::put(db,&scope,op,&req)?;Ok(Some(req))
        })?;
        if request.is_none() {
            return Ok(
                json!({"status":"unchanged","organizationId":scope.org,"revision":snap.revision}),
            );
        }
        prior = Some(read_intent(t, &scope, op)?)
    }
    let i = prior.ok_or(CLOSED)?;
    if i.stage == "review" {
        return i.preview.ok_or(CLOSED.into());
    }
    if i.stage != "prepared" {
        return Err(CLOSED.into());
    }
    let mut result = t.call(Rpc::Preview, i.request["rpc"].clone())?;
    valid_review(&result, &i, &scope)?;
    // The administrator confirms these by name before the upload runs, and a
    // resumed review shows the same list.
    result["offlineDocuments"] = i.request["offlineDocuments"].clone();
    t.vault
        .with_league_sync(t.session, Some(league), |db, _, _| {
            checkpoint::advance(
                db,
                &scope,
                op,
                "prepared",
                "review",
                Some(&result),
                None,
                None,
            )?;
            Ok(result)
        })
}
fn cancel_push(t: &Transport, league: Uuid, op: Uuid) -> Reply {
    let scope = Scope::new(&t.row, league, &t.profile);
    let i = read_intent(t, &scope, op)?;
    if i.stage == "canceled" {
        return Ok(json!({"status":"canceled"}));
    }
    // An applied operation is not a cancelable one: its receipt is the only correct outcome.
    if matches!(i.stage.as_str(), "acknowledged" | "done") {
        return Err(APPLIED.into());
    }
    // "confirming" is the one genuinely ambiguous stage: the confirmation may have reached the
    // deployment and been answered by a reply this desktop never saw, so only resuming the
    // original operation can decide it. "stale" is not ambiguous — the deployment refused the
    // transaction before it wrote anything (`confirm_push`), so this review is safely cancelable.
    if !matches!(i.stage.as_str(), "prepared" | "review" | "stale") {
        return Err("SYNC_PENDING: Confirmation may already have reached the server. Resume the original operation before canceling.".into());
    }
    if matches!(i.stage.as_str(), "review" | "stale") {
        let p = i.preview.as_ref().ok_or(CLOSED)?;
        let receipt = t.call(
            Rpc::Cancel,
            json!({"p_organization_id":scope.org,"p_preview_id":uuid(&p["previewId"])?,"p_operation_id":op}),
        );
        match receipt {
            Ok(receipt) if receipt["status"] != "canceled" => return Err(BAD.into()),
            Ok(_) => (),
            // Best-effort only, and only for a stale review: the deployment has already ended it,
            // so closing its row is housekeeping and every error here is deliberately swallowed
            // rather than leaving the administrator unable to review the current changes. A live
            // ("review") cancellation still has to be confirmed by the deployment.
            Err(_) if i.stage == "stale" => (),
            Err(message) => return Err(message),
        }
    }
    t.vault
        .with_league_sync(t.session, Some(league), |db, _, _| {
            checkpoint::advance(db, &scope, op, &i.stage, "canceled", None, None, None)?;
            Ok(json!({"status":"canceled"}))
        })
}

fn preview_pull(t: &Transport, league: Option<Uuid>) -> Reply {
    let snap = t.snapshot()?;
    let rows = scope_rows(&snap.records)?;
    let refs = connected::attachment_references(&rows)?;
    if refs.values().map(|f| f.byte_length).sum::<usize>() > 128 * 1024 * 1024 {
        return Err("SYNC_SIZE: This review includes more than 128 MiB of facility attachments. Use an encrypted league file.".into());
    }
    // The deployment's verified last-change metadata, read before the snapshot is consumed.
    let last_changes = snap.last_changes();
    let mut blobs = BTreeMap::new();
    for (sha, file) in refs {
        t.check()?;
        let bytes = t.provider.read_permit(
            &t.row.project,
            &t.grant.access,
            snap.organization_id,
            snap.snapshot_id,
            &file,
        )?;
        blobs.insert(sha, STANDARD.encode(bytes));
    }
    t.vault
        .with_league_sync(t.session, league, |db, profile, state| {
            let baseline = match league {
                Some(l) => checkpoint::baseline(db, &Scope::new(&t.row, l, &t.profile))?.records,
                None => BTreeMap::new(),
            };
            let stage = connected::preview(
                db,
                profile,
                league,
                snap.family_id,
                sync::revision(&snap.revision)?,
                rows,
                &snap.actors,
                &baseline,
                blobs,
                &last_changes,
            )?;
            let id = Uuid::parse_str(stage.id()).map_err(|_| BAD)?;
            let mut details = stage.details.clone();
            details["snapshotId"] = json!(snap.snapshot_id);
            details["organizationId"] = json!(snap.organization_id);
            details["remoteRevision"] = json!(snap.revision);
            let records = snap
                .records
                .into_iter()
                .map(|r| (r.lineage, Some(r.content)))
                .collect();
            state.pull = Some(Pull {
                destination: league,
                id,
                connection: t.row.id,
                actor: t.row.user,
                org: snap.organization_id,
                family: snap.family_id,
                revision: snap.revision,
                records,
                stage,
            });
            Ok(details)
        })
}
fn confirm_pull(
    t: &Transport,
    preview: Uuid,
    op: Uuid,
    ids: &[Uuid],
    name: Option<&str>,
    explicit_league: Option<Uuid>,
) -> Reply {
    if op.is_nil() {
        return Err(BAD.into());
    }
    let set = id_set(ids)?;
    let selection = json!({"overrides":set,"copyName":name});
    let staged = t.vault.with_deployment(t.session, |_, state| {
        Ok(state
            .pull
            .as_ref()
            .filter(|p| {
                p.id == preview
                    && p.connection == t.row.id
                    && p.actor == t.row.user
                    && p.org == t.row.org.organization_id
            })
            .map(|p| p.destination))
    })?;
    if explicit_league.is_some() && staged.is_some_and(|d| d != explicit_league) {
        return Err(CLOSED.into());
    }
    let destination = explicit_league.or(staged.flatten());
    t.vault
        .with_league_sync(t.session, destination, |db, profile, state| {
            if let Some(receipt) =
                checkpoint::pull_receipt(db, &t.row, &t.profile, op, preview, &selection)?
            {
                if destination
                    .is_some_and(|id| receipt["leagueId"].as_str() != Some(id.to_string().as_str()))
                {
                    return Err(CLOSED.into());
                }
                return Ok(receipt);
            }
            let pull = state
                .pull
                .as_ref()
                .filter(|p| {
                    p.id == preview
                        && p.destination == destination
                        && p.org == t.row.org.organization_id
                        && p.connection == t.row.id
                        && p.actor == t.row.user
                })
                .ok_or(CLOSED)?;
            let take = chosen(&pull.stage.details, ids)?;
            let reviewed = required_rows(&pull.stage.details)?
                .iter()
                .map(|r| uuid(&r["id"]))
                .collect::<Result<BTreeSet<_>, _>>()?;
            let selected = set.iter().map(Uuid::to_string).collect();
            let result = pull
                .stage
                .confirm(db, profile, op, &selected, name, |db, receipt| {
                    let league = uuid(&receipt["leagueId"])?;
                    let scope = Scope::new(&t.row, league, &t.profile);
                    let current = records(connected::local(db, profile, league)?.records)?
                        .into_iter()
                        .map(|r| (r.lineage, r.content))
                        .collect::<BTreeMap<_, _>>();
                    let common: ContentMap = pull
                        .records
                        .iter()
                        .filter(|(id, value)| {
                            take.contains(id)
                                || !reviewed.contains(id)
                                    && match (current.get(id), value.as_ref()) {
                                        (Some(current), Some(remote)) => {
                                            connected::same_content(current, remote)
                                        }
                                        (None, None) => true,
                                        _ => false,
                                    }
                        })
                        .map(|(id, v)| (*id, v.clone()))
                        .collect();
                    checkpoint::save_checkpoint(db, &scope, pull.family, &pull.revision, &common)?;
                    checkpoint::save_pull(db, &scope, op, pull.id, &selection, receipt)
                })?;
            state.pull = None;
            Ok(result)
        })
}
fn valid_ack(
    receipt: &Value,
    scope: &Scope,
    intent: &Intent,
    selected: &BTreeSet<Uuid>,
) -> Result<ContentMap, String> {
    let revision = sync::revision(receipt["revision"].as_str().ok_or(BAD)?)?;
    let before = intent.request["rpc"]["p_base_revision"]
        .as_i64()
        .ok_or(BAD)?;
    if uuid(&receipt["organizationId"])? != scope.org
        || revision < before
        || receipt["applied"].as_u64().ok_or(BAD)? + receipt["kept"].as_u64().ok_or(BAD)?
            != required_rows(intent.preview.as_ref().ok_or(BAD)?)?.len() as u64
    {
        return Err(BAD.into());
    }
    let mut actual = ContentMap::new();
    for row in receipt["acknowledged"].as_array().ok_or(BAD)? {
        let id = uuid(&row["lineage"])?;
        let content = row.get("content").ok_or(BAD)?;
        if !selected.contains(&id)
            || (!content.is_null() && content["kind"].as_str().is_none())
            || actual
                .insert(id, (!content.is_null()).then(|| content.clone()))
                .is_some()
        {
            return Err(BAD.into());
        }
    }
    if actual.len() != selected.len() {
        return Err(BAD.into());
    }
    Ok(actual)
}
fn selected_changed_rows(i: &Intent, ids: &BTreeSet<Uuid>) -> Result<Vec<Value>, String> {
    let mut result = vec![];
    for row in i.request["rpc"]["p_changes"].as_array().ok_or(BAD)? {
        if ids.contains(&uuid(&row["lineage"])?) && !row["incoming"].is_null() {
            result.push(json!({"lineage":row["lineage"],"content":row["incoming"]}))
        }
    }
    Ok(result)
}
fn confirm_push(
    t: &Transport,
    league: Uuid,
    op: Uuid,
    requested: Vec<Uuid>,
    acknowledged: &[String],
) -> Reply {
    let s = Scope::new(&t.row, league, &t.profile);
    let mut i = read_intent(t, &s, op)?;
    let overrides: Vec<_> = id_set(&requested)?.into_iter().collect();
    if i.overrides
        .as_ref()
        .is_some_and(|prior| prior != &overrides)
    {
        return Err("SYNC_SELECTION: An earlier confirmation used different choices. Resume that confirmation.".into());
    }
    if i.stage == "done" {
        return i.receipt.ok_or(CLOSED.into());
    }
    let review = i.preview.as_ref().ok_or(CLOSED)?;
    let selected = chosen(review, &overrides)?;
    if i.stage != "acknowledged" {
        if !matches!(i.stage.as_str(), "review" | "confirming") {
            return Err(CLOSED.into());
        }
        // The upload leaves these earlier documents in this PC's encrypted
        // league. It runs only once the administrator has confirmed exactly
        // the documents the review showed.
        if withheld_digests(&i.request) != acknowledged.iter().cloned().collect() {
            return Err(DOCUMENTS.into());
        }
        let files = connected::attachment_references(&selected_changed_rows(&i, &selected)?)?;
        let mut blobs = t
            .vault
            .with_league_sync(t.session, Some(league), |db, profile, _| {
                let l = connected::local(db, profile, league)?;
                // An operation prepared before this rule, or one whose permit
                // changed since, must not send a superseded document's bytes.
                let attached = connected::attached_digests(&l.records)?;
                if files.keys().any(|sha| !attached.contains(sha)) {
                    return Err(SUPERSEDED.into());
                }
                if i.stage == "review" {
                    if Some(l.revision) != i.request["localRevision"].as_i64() {
                        return Err(STALE.into());
                    }
                    checkpoint::advance(
                        db,
                        &s,
                        op,
                        "review",
                        "confirming",
                        None,
                        Some(&overrides),
                        None,
                    )?;
                }
                Ok(l.attachments)
            })?;
        for (sha, file) in files {
            let bytes=STANDARD.decode(blobs.remove(&sha).ok_or("SYNC_ATTACHMENT: The previously reviewed facility attachment is no longer available locally.")?).map_err(|_|BAD)?;
            t.check()?;
            t.provider
                .stage_permit(&t.row.project, &t.grant.access, s.org, op, &file, bytes)?;
        }
        let applied=t.call(Rpc::Apply,json!({"p_organization_id":s.org,"p_operation_id":op,"p_preview_id":uuid(&review["previewId"])?,"p_overrides":overrides}));
        let raw = match applied {
            Err(message) if message.starts_with("SYNC_STALE:") => {
                // An authoritative stale transaction rejection made no change (every 40001 the
                // apply function raises happens before it writes), so a fresh review is safe and
                // `cancel_push` accepts this stage. The local league keeps every edit: only the
                // reviewed operation ends, and the next review is a new operation.
                t.vault
                    .with_league_sync(t.session, Some(league), |db, _, _| {
                        checkpoint::advance(db, &s, op, "confirming", "stale", None, None, None)
                    })?;
                return Err(message);
            }
            other => other?,
        };
        valid_ack(&raw, &s, &i, &selected)?;
        t.vault
            .with_league_sync(t.session, Some(league), |db, _, _| {
                checkpoint::advance(
                    db,
                    &s,
                    op,
                    "confirming",
                    "acknowledged",
                    None,
                    None,
                    Some(&raw),
                )
            })?;
        i = read_intent(t, &s, op)?;
    }
    let receipt = i.receipt.as_ref().ok_or(CLOSED)?;
    let canonical = valid_ack(receipt, &s, &i, &selected)?;
    let settled = t.vault.with_league_sync(t.session,Some(league),|db,profile,_|{
        let raw=&i.request["rpc"];
        let family=uuid(&raw["p_family_id"])?;
        let revision=receipt["revision"].as_str().ok_or(BAD)?;
        let local=connected::local(db,profile,league)?;
        if family!=local.family{return Err(CLOSED.into())}
        let current: BTreeMap<Uuid,Value>=records(local.records)?.into_iter().map(|r|(r.lineage,r.content)).collect();
        let mut next=current.clone();
        let mut submitted=ContentMap::new();
        for row in raw["p_changes"].as_array().ok_or(BAD)?{
            let id=uuid(&row["lineage"])?;
            if !selected.contains(&id){continue}
            let sent=row.get("incoming").ok_or(BAD)?.clone();
            submitted.insert(id,(!sent.is_null()).then_some(sent.clone()));
            let saved=canonical.get(&id).ok_or(BAD)?;
            if let Some(value)=saved{
                let combined=merge_ack(&sent,current.get(&id).unwrap_or(&Value::Null),value);
                if combined.is_null(){next.remove(&id);}else if !current.get(&id).is_some_and(|existing|connected::same_content(existing,&combined)){
                    next.insert(id,combined);
                }
            }else if !sent.is_null(){return Err(BAD.into())}
        }
        let update_checkpoint=|db:&rusqlite::Connection|{
            checkpoint::save_checkpoint(db,&s,family,revision,&canonical)?;
            checkpoint::advance(db,&s,op,"acknowledged","done",None,None,None)
        };
        if current==next{
            let tx=db.transaction().map_err(|_|BAD)?;update_checkpoint(&tx)?;tx.commit().map_err(|_|BAD)?;
        }else{
            let rows=next.into_iter().map(|(id,c)|json!({"lineage":id,"content":c})).collect();
            let actors=local.actors.iter().map(|(id,name)|Ok((Uuid::parse_str(id).map_err(|_|BAD)?,name.clone()))).collect::<Result<_,String>>()?;
            // Reconciling this computer's own acknowledged upload: the deployment returned no
            // version metadata with the receipt, so these rows keep their archive attribution.
            let stage=connected::preview(db,profile,Some(league),family,sync::revision(revision)?,rows,&actors,&submitted,local.attachments,&BTreeMap::new())?;
            if required_rows(&stage.details)?.iter().any(|r|r["conflict"]==true||!r["blockedReason"].is_null()){return Err("SYNC_RECONCILE: The server confirmed this transfer, but a local change prevents reconciliation. Keep the saved operation and review the affected local records before retrying.".into())}
            let audit=Uuid::new_v4();
            stage.confirm(db,profile,audit,&BTreeSet::new(),None,|db,_|{
                checkpoint::mark_audit(db,&s,audit)?;update_checkpoint(db)
            })?;
        }
        Ok(receipt.clone())
    })?;
    // The upload is confirmed and reconciled. Whatever it superseded, and any
    // upload an earlier review abandoned, is now removed from the deployment.
    // This is tidying only: the deployment keeps its record of each document
    // until it is gone, so a failure here is retried after the next upload and
    // never undoes a confirmed one.
    let _ = t
        .provider
        .reclaim_permits(&t.row.project, &t.grant.access, s.org);
    Ok(settled)
}
// Server changes apply where the local value still matches the submitted version.
// Edits made on this computer after submission retain their current value.
fn merge_ack(sent: &Value, current: &Value, accepted: &Value) -> Value {
    if current == sent {
        return accepted.clone();
    }
    if accepted == sent || current == accepted {
        return current.clone();
    }
    let (Some(s), Some(l), Some(r)) = (sent.as_object(), current.as_object(), accepted.as_object())
    else {
        return current.clone();
    };
    let mut result = serde_json::Map::new();
    let keys = s
        .keys()
        .chain(l.keys())
        .chain(r.keys())
        .collect::<BTreeSet<_>>();
    for k in keys {
        let v = match (s.get(k), l.get(k), r.get(k)) {
            (old, local, remote) if local == old => remote.cloned(),
            (Some(old), Some(local), Some(remote)) => Some(merge_ack(old, local, remote)),
            (_, local, _) => local.cloned(),
        };
        if let Some(v) = v {
            result.insert(k.clone(), v);
        }
    }
    Value::Object(result)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_server_default_compares_equal_without_replacing_its_original_common_base() {
        let id = Uuid::new_v4();
        let remote = json!({"kind":"division","season":Uuid::new_v4(),"name":"U10","rosterLimits":null,"scheduleRules":{"practicesPerWeek":2,"practiceOnly":false,"practicePairs":[]}});
        let base = checkpoint::Baseline {
            family: Some(Uuid::new_v4()),
            revision: Some("3".into()),
            records: BTreeMap::from([(id, Some(remote.clone()))]),
        };
        let mut native = remote.clone();
        native["scheduleRules"]
            .as_object_mut()
            .unwrap()
            .remove("practicePairs");
        let rows = |content| {
            [Record {
                lineage: id,
                content,
            }]
        };
        assert!(checkpoint::changes(&base, &rows(native.clone()))
            .unwrap()
            .is_empty());
        native["scheduleRules"]["practicePairs"] = json!(["mon-wed"]);
        let actual = checkpoint::changes(&base, &rows(native.clone())).unwrap();
        assert_eq!(
            actual,
            vec![json!({"lineage":id,"base":remote,"incoming":native})]
        );
    }
    #[test]
    fn accepted_disjoint_edits_settle_without_another_push_and_later_edits_survive() {
        let sent = json!({"kind":"team","name":"Home","details":{"color":"red","coach":"First"}});
        let ack =
            json!({"kind":"team","name":"Home","details":{"color":"red","coach":"Other device"}});
        let id = Uuid::new_v4();
        let baseline = checkpoint::Baseline {
            family: Some(Uuid::new_v4()),
            revision: Some("4".into()),
            records: BTreeMap::from([(id, Some(ack.clone()))]),
        };
        let after = merge_ack(&sent, &sent, &ack);
        assert!(checkpoint::changes(
            &baseline,
            &[Record {
                lineage: id,
                content: after
            }]
        )
        .unwrap()
        .is_empty());
        let mut late = sent.clone();
        late["details"]["color"] = json!("blue");
        let merged = merge_ack(&sent, &late, &ack);
        assert_eq!(merged["details"]["coach"], "Other device");
        assert_eq!(merged["details"]["color"], "blue");
        assert_eq!(
            checkpoint::changes(
                &baseline,
                &[Record {
                    lineage: id,
                    content: merged
                }]
            )
            .unwrap()
            .len(),
            1
        );
    }
}
