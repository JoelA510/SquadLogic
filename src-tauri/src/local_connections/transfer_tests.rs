use super::*;
use crate::local_connections::protocol::{self, Deployment, Membership, Project};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::TcpListener,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread,
    time::Duration,
};
use zeroize::Zeroizing;

struct Files(std::path::PathBuf);
impl Drop for Files {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
} // Only this test's unique temporary profile.
#[derive(Default)]
struct Server {
    family: Uuid,
    org: Uuid,
    actor: Uuid,
    snapshot: Uuid,
    preview: Uuid,
    prepared: Value,
    records: BTreeMap<Uuid, Value>,
    applied: Option<Value>,
    missed_once: bool,
    apply_calls: usize,
    previews: usize,
    /// The signed-in account and the single membership this deployment reports for it. An
    /// empty `role` reports no membership at all.
    user: Uuid,
    member_org: Uuid,
    role: String,
    rpc_calls: usize,
    /// When set, the apply RPC answers the way its transaction does when the organization or
    /// the review moved on: PostgreSQL 40001, before it writes anything.
    refuse_apply_as_stale: bool,
    cancels: usize,
    /// Recorded last-change metadata the snapshot reports, by lineage.
    versions: Vec<Value>,
    /// Current facility documents this deployment has not verified yet. While
    /// any remain it refuses a snapshot with SLP01, as the hosted RPC does.
    unverified_permits: usize,
    permit_preparations: usize,
    /// How many times a confirmed upload asked for superseded and abandoned
    /// facility documents to be removed.
    permit_cleanups: usize,
}
impl Server {
    /// The facility-document preparation endpoint: it verifies at most four
    /// current documents per call and reports whether more remain.
    fn prepare(&mut self) -> (&'static str, Value) {
        self.permit_preparations += 1;
        let verified = self.unverified_permits.min(4);
        self.unverified_permits -= verified;
        (
            "200 OK",
            json!({"organizationId":self.org,"verified":verified,"complete":verified<4}),
        )
    }
    /// The two authenticated member reads `Provider::memberships` makes, in order.
    fn member(&self, path: &str) -> Value {
        if path.starts_with("/auth/v1/user") {
            return json!({"id":self.user});
        }
        assert!(
            path.starts_with("/rest/v1/organization_members?"),
            "Unexpected authenticated read {path}"
        );
        // The second page request carries the keyset cursor; an empty page ends the walk.
        if path.contains("organization_id=gt.") || self.role.is_empty() {
            return json!([]);
        }
        json!([{"organization_id":self.member_org,"role":self.role,
                "organizations":{"id":self.member_org,"name":"Synthetic"}}])
    }
    fn respond(&mut self, path: &str, v: Value) -> (&'static str, Value) {
        self.rpc_calls += 1;
        let revision = self.applied.is_some() as u8;
        let result = match path {
            "desktop_begin_organization_snapshot" => {
                if self.unverified_permits > 0 {
                    return (
                        "400 Bad Request",
                        json!({"code":"SLP01","message":"Current facility documents are not verified"}),
                    );
                }
                json!({"snapshotId":self.snapshot,"organizationId":self.org,"familyId":self.family,"schemaVersion":1,"archiveSchemaVersion":crate::local_archives::ARCHIVE_SCHEMA_VERSION,"recordCount":self.records.len(),"revision":revision.to_string(),"expiresAt":"2099-01-01T00:00:00Z","canAdoptFamily":self.records.is_empty()})
            }
            "desktop_read_organization_snapshot" => {
                json!({"snapshotId":self.snapshot,"revision":revision.to_string(),"recordCount":self.records.len(),"actors":[{"id":self.actor,"name":"QA profile"}],"versions":self.versions.clone(),"nextAfter":null,"records":self.records.iter().map(|(id,x)|json!({"lineage":id,"content":x})).collect::<Vec<_>>()})
            }
            "desktop_preview_organization_changes" => {
                self.previews += 1;
                self.prepared = v.clone();
                let list=v["p_changes"].as_array().unwrap().iter().map(|r|json!({"id":r["lineage"],"kind":r["incoming"]["kind"],"label":"Reviewed record","action":"add","conflict":false,"fields":[],"previousActor":null,"previousAt":null})).collect::<Vec<_>>();
                json!({"organizationId":self.org,"previewId":self.preview,"baseRevision":revision.to_string(),"changes":list,"expiresAt":"2099-01-01T00:00:00Z"})
            }
            "desktop_cancel_organization_changes" => {
                self.cancels += 1;
                json!({"status":"canceled"})
            }
            "desktop_apply_organization_changes" => {
                self.apply_calls += 1;
                if self.refuse_apply_as_stale {
                    return ("409 Conflict", json!({"code":"40001"}));
                }
                if let Some(saved) = &self.applied {
                    return ("200 OK", saved.clone());
                }
                self.family = uuid(&self.prepared["p_family_id"]).unwrap();
                for row in self.prepared["p_changes"].as_array().unwrap() {
                    let mut c = row["incoming"].clone();
                    if c["kind"] == "season" {
                        c["name"] = json!("Other device season");
                    }
                    self.records.insert(uuid(&row["lineage"]).unwrap(), c);
                }
                let ack = self
                    .records
                    .iter()
                    .map(|(id, c)| json!({"lineage":id,"content":c}))
                    .collect::<Vec<_>>();
                let v = json!({"organizationId":self.org,"revision":"1","applied":ack.len(),"kept":0,"acknowledged":ack});
                self.applied = Some(v.clone());
                if !self.missed_once {
                    self.missed_once = true;
                    return ("503 Service Unavailable", json!({"code":"not_confirmed"}));
                }
                v
            }
            _ => panic!("Unexpected RPC {path}"),
        };
        ("200 OK", result)
    }
}
struct FixtureServer {
    url: String,
    state: Arc<Mutex<Server>>,
    run: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<()>>,
}
impl FixtureServer {
    fn new(org: Uuid, actor: Uuid) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let mut s = Server::default();
        s.org = org;
        s.actor = actor;
        s.user = actor;
        s.member_org = org;
        s.role = "admin".into();
        s.family = Uuid::new_v4();
        s.preview = Uuid::new_v4();
        s.snapshot = Uuid::new_v4();
        let state = Arc::new(Mutex::new(s));
        let server = state.clone();
        let run = Arc::new(AtomicBool::new(true));
        let signal = run.clone();
        let handle = thread::spawn(move || {
            while signal.load(Ordering::Acquire) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        stream.set_nonblocking(false).unwrap();
                        stream
                            .set_read_timeout(Some(Duration::from_secs(2)))
                            .unwrap();
                        let mut r = BufReader::new(&stream);
                        let mut first = String::new();
                        r.read_line(&mut first).unwrap();
                        let mut words = first.split_whitespace();
                        let method = words.next().unwrap().to_owned();
                        let target = words.next().unwrap().to_owned();
                        // The preparation endpoint carries no body, a member read is an
                        // authenticated GET, and every other request is an RPC with its
                        // arguments. The preparation is a POST, so it is recognised by its
                        // own path before the method is considered.
                        let prepare = target
                            .starts_with("/functions/v1/desktop-permit-transfer?organizationId=");
                        let mut size = 0;
                        let mut member = false;
                        loop {
                            let mut line = String::new();
                            r.read_line(&mut line).unwrap();
                            if line == "\r\n" {
                                break;
                            }
                            let (name, v) = line.split_once(':').unwrap();
                            if name.eq_ignore_ascii_case("content-length") {
                                size = v.trim().parse::<usize>().unwrap()
                            }
                            if name.eq_ignore_ascii_case("authorization") {
                                member = v.trim() == "Bearer synthetic-member"
                            }
                        }
                        assert!(member);
                        assert!(size <= 4 * 1024 * 1024);
                        let mut bytes = vec![0; size];
                        r.read_exact(&mut bytes).unwrap();
                        drop(r);
                        let mut state = server.lock().unwrap();
                        let (status, body) = if prepare && method == "DELETE" {
                            assert!(bytes.is_empty());
                            state.permit_cleanups += 1;
                            (
                                "200 OK",
                                json!({"organizationId":state.org,"removed":0,"remaining":0}),
                            )
                        } else if prepare {
                            assert!(bytes.is_empty());
                            state.prepare()
                        } else if method == "GET" {
                            ("200 OK", state.member(&target))
                        } else {
                            let path = target.strip_prefix("/rest/v1/rpc/").unwrap();
                            state.respond(path, serde_json::from_slice(&bytes).unwrap())
                        };
                        drop(state);
                        let body = body.to_string();
                        write!(stream,"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",body.len()).unwrap();
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(2))
                    }
                    Err(e) => panic!("{e}"),
                }
            }
        });
        Self {
            url,
            state,
            run,
            thread: Some(handle),
        }
    }
}
impl Drop for FixtureServer {
    fn drop(&mut self) {
        self.run.store(false, Ordering::Release);
        if !thread::panicking() {
            self.thread.take().unwrap().join().unwrap()
        }
    }
}
fn member<'a>(v: &'a LocalVault, session: &'a str, id: Uuid) -> Transport<'a> {
    let row = v
        .with_deployment(session, |db, _| store::find(db, id))
        .unwrap();
    let grant = Grant {
        access: Zeroizing::new("synthetic-member".into()),
        refresh: Zeroizing::new("synthetic-refresh".into()),
        user: row.user,
        expires: u64::MAX,
    };
    Transport {
        profile: v
            .with_connection(session, |_, actor| Ok(actor.to_owned()))
            .unwrap(),
        vault: v,
        session,
        row,
        grant,
        provider: Provider::for_test().unwrap(),
    }
}
#[test]
fn saved_operation_resumes_same_selection_after_reopen_and_second_device_field_is_not_reuploaded() {
    let files =
        Files(std::env::temp_dir().join(format!("squadlogic-sync-test-{}", Uuid::new_v4())));
    let v = LocalVault::new(files.0.clone());
    let first = v.create("QA profile".into(), None, None).unwrap();
    let actor = Uuid::parse_str(&first.profile.id).unwrap();
    let org = Uuid::new_v4();
    let external = FixtureServer::new(org, actor);
    let project = Project {
        deployment: Deployment {
            api_origin: external.url.clone(),
            auth_origin: external.url.clone(),
            public_key: "sb_publishable_synthetic".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let membership = Membership {
        organization_id: org,
        name: "Synthetic".into(),
        role: "admin".into(),
    };
    let id = v
        .with_deployment(&first.session, |db, _| {
            Ok(store::save(db, &project, actor, &membership, None)?.id)
        })
        .unwrap();
    let league=v.with_connection(&first.session,|db,profile|crate::local_domain::dispatch(db,profile,json!({"type":"createLeague","name":"Synthetic Cup","seasonName":"Local autumn","seasonYear":2026,"operationId":Uuid::new_v4()}))).unwrap();
    let l = uuid(&league["id"]).unwrap();
    let op = Uuid::new_v4();
    let t = member(&v, &first.session, id);
    let ops = Operations::default();
    let status = run(
        &v,
        &ops,
        &first.session,
        Action::Status {
            connection_id: id,
            league_id: l,
        },
    )
    .unwrap();
    assert_eq!(status["bound"], false);
    assert!(status["pendingCount"].is_null() && status["lastSyncedAt"].is_null());
    let review = preview_push(&t, l, op).unwrap();
    assert!(required_rows(&review).unwrap().len() >= 2);
    assert!(external.state.lock().unwrap().records.is_empty());
    assert!(confirm_push(&t, l, op, vec![], &[])
        .unwrap_err()
        .starts_with("SYNC_UNCONFIRMED"));
    assert_eq!(
        read_intent(&t, &Scope::new(&t.row, l, &t.profile), op)
            .unwrap()
            .stage,
        "confirming"
    );
    v.lock(&first.session).unwrap();
    drop(t);
    drop(v);
    let v = LocalVault::new(files.0.clone());
    let next = v.unlock(first.profile.id.clone(), None).unwrap();
    let t = member(&v, &next.session, id);
    assert!(confirm_push(&t, l, op, vec![Uuid::new_v4()], &[]).is_err());
    let ack = confirm_push(&t, l, op, vec![], &[]).unwrap();
    assert_eq!(ack["revision"], "1");
    let actual = v
        .with_connection(&next.session, |db, profile| {
            connected::local(db, profile, l)
        })
        .unwrap();
    assert!(
        actual
            .records
            .iter()
            .any(|r| r["content"]["kind"] == "season"
                && r["content"]["name"] == "Other device season")
    );
    let second = preview_push(&t, l, Uuid::new_v4()).unwrap();
    assert_eq!(second["status"], "unchanged");
    let status = run(
        &v,
        &ops,
        &next.session,
        Action::Status {
            connection_id: id,
            league_id: l,
        },
    )
    .unwrap();
    assert_eq!(status["pendingCount"], 0);
    assert!(chrono::DateTime::parse_from_rfc3339(status["lastSyncedAt"].as_str().unwrap()).is_ok());
    let dropped = preview_pull(&t, None).unwrap();
    let dropped = uuid(&dropped["previewId"]).unwrap();
    run(
        &v,
        &ops,
        &next.session,
        Action::CancelPull {
            connection_id: id,
            preview_id: dropped,
        },
    )
    .unwrap();
    assert!(confirm_pull(&t, dropped, Uuid::new_v4(), &[], Some("Dismissed"), None).is_err());
    let chosen = preview_pull(&t, None).unwrap();
    let cid = uuid(&chosen["previewId"]).unwrap();
    let pull_op = Uuid::new_v4();
    let copy = confirm_pull(&t, cid, pull_op, &[], Some("Independent league"), None).unwrap();
    let copy_id = uuid(&copy["leagueId"]).unwrap();
    assert_ne!(copy_id, l);
    assert_eq!(
        confirm_pull(&t, cid, pull_op, &[], Some("Independent league"), None).unwrap(),
        copy
    );
    assert!(confirm_pull(&t, cid, pull_op, &[], Some("Different choice"), None).is_err());
    let saved = run(
        &v,
        &ops,
        &next.session,
        Action::Status {
            connection_id: id,
            league_id: copy_id,
        },
    )
    .unwrap();
    assert_eq!(saved["pendingCount"], 0);
    let server = external.state.lock().unwrap();
    assert_eq!((server.previews, server.apply_calls), (1, 2));
    // The confirmed upload asked the deployment to tidy its facility documents.
    assert!(server.permit_cleanups >= 1);
}

#[test]
fn a_shared_league_routes_each_members_review_and_cold_receipt_without_exposing_connection_secrets()
{
    let files =
        Files(std::env::temp_dir().join(format!("squadlogic-shared-sync-{}", Uuid::new_v4())));
    let owner_vault = LocalVault::new(files.0.clone());
    let guest_vault = LocalVault::new(files.0.clone());
    let owner = owner_vault
        .create("Local owner".into(), Some("First-432-secure".into()), None)
        .unwrap();
    let guest = guest_vault
        .create(
            "Local deputy".into(),
            Some("Second-432-secure".into()),
            None,
        )
        .unwrap();
    let actor = Uuid::parse_str(&owner.profile.id).unwrap();
    let org = Uuid::new_v4();
    let external = FixtureServer::new(org, actor);
    let project = Project {
        deployment: Deployment {
            api_origin: external.url.clone(),
            auth_origin: external.url.clone(),
            public_key: "sb_publishable_synthetic".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let membership = Membership {
        organization_id: org,
        name: "Synthetic".into(),
        role: "admin".into(),
    };
    let sign_in = |v: &LocalVault, session: &str| {
        v.with_deployment(session, |db, _| {
            Ok(store::save(
                db,
                &project,
                actor,
                &membership,
                Some("synthetic-saved-refresh"),
            )?
            .id)
        })
        .unwrap()
    };
    let owner_id = sign_in(&owner_vault, &owner.session);
    let guest_id = sign_in(&guest_vault, &guest.session);
    let league=owner_vault.league_action(&owner.session,json!({"type":"createLeague","name":"Shared Cup","seasonName":"Normal season","seasonYear":2026,"operationId":Uuid::new_v4()})).unwrap();
    let league_id = uuid(&league["id"]).unwrap();
    let owner_client = member(&owner_vault, &owner.session, owner_id);
    let init = Uuid::new_v4();
    preview_push(&owner_client, league_id, init).unwrap();
    assert!(confirm_push(&owner_client, league_id, init, vec![], &[])
        .unwrap_err()
        .starts_with("SYNC_UNCONFIRMED"));
    confirm_push(&owner_client, league_id, init, vec![], &[]).unwrap();
    let access = |kind: &str| {
        let read = owner_vault
            .league_action(
                &owner.session,
                json!({"type":"readLeague","leagueId":league_id}),
            )
            .unwrap();
        let rev = read["league"]["revision"].clone();
        let preview=owner_vault.league_action(&owner.session,json!({"type":"previewLocalAccess","leagueId":league_id,"expectedRevision":rev,"profileId":guest.profile.id,"change":kind})).unwrap();
        owner_vault.league_action(&owner.session,json!({"type":"applyLocalAccess","leagueId":league_id,"expectedRevision":rev,"profileId":guest.profile.id,"change":kind,"previewToken":preview["previewToken"],"operationId":Uuid::new_v4()})).unwrap();
    };
    access("grant");
    let status = |v: &LocalVault, s: &str, id| {
        run(
            v,
            &Operations::default(),
            s,
            Action::Status {
                connection_id: id,
                league_id,
            },
        )
    };
    assert_eq!(
        status(&owner_vault, &owner.session, owner_id).unwrap()["bound"],
        true
    );
    assert_eq!(
        status(&guest_vault, &guest.session, guest_id).unwrap()["bound"],
        false
    );
    guest_vault
        .with_league(&guest.session, &league_id.to_string(), |db, _| {
            let count: i64 = db
                .query_row(
                    "SELECT count(*) FROM sqlite_schema WHERE name='local_deployment_connections'",
                    [],
                    |r| r.get(0),
                )
                .map_err(|e| e.to_string())?;
            assert_eq!(count, 0);
            Ok(())
        })
        .unwrap();
    let client = member(&guest_vault, &guest.session, guest_id);
    let review = preview_pull(&client, Some(league_id)).unwrap();
    let preview = uuid(&review["previewId"]).unwrap();
    let op = Uuid::new_v4();
    assert!(confirm_pull(&client, preview, op, &[], None, Some(Uuid::new_v4())).is_err());
    let receipt = confirm_pull(&client, preview, op, &[], None, Some(league_id)).unwrap();
    assert_eq!(receipt["leagueId"], league["id"]);
    assert_eq!(
        status(&guest_vault, &guest.session, guest_id).unwrap()["bound"],
        true
    );
    guest_vault.lock(&guest.session).unwrap();
    drop(client);
    drop(guest_vault);
    let guest_vault = LocalVault::new(files.0.clone());
    let next = guest_vault
        .unlock(guest.profile.id.clone(), Some("Second-432-secure".into()))
        .unwrap();
    let client = member(&guest_vault, &next.session, guest_id);
    assert_eq!(
        confirm_pull(&client, preview, op, &[], None, Some(league_id)).unwrap(),
        receipt
    );
    access("revoke");
    assert!(status(&guest_vault, &next.session, guest_id).is_err());
    assert!(confirm_pull(&client, preview, op, &[], None, Some(league_id)).is_err());
    assert_eq!(
        status(&owner_vault, &owner.session, owner_id).unwrap()["bound"],
        true
    );
}

/// The guard every organization upload and download passes through is the deployment's own
/// membership, judged by the role list `is_org_admin()` enforces (`protocol::ADMIN_ROLES`).
/// A refused account must not reach a single transfer RPC, and the saved role in the local
/// store must not authorize anything on its own.
#[test]
fn only_the_deployments_administrator_roles_may_upload_or_download_an_organization() {
    let files =
        Files(std::env::temp_dir().join(format!("squadlogic-sync-roles-{}", Uuid::new_v4())));
    let v = LocalVault::new(files.0.clone());
    let first = v.create("QA profile".into(), None, None).unwrap();
    let actor = Uuid::parse_str(&first.profile.id).unwrap();
    let org = Uuid::new_v4();
    let external = FixtureServer::new(org, actor);
    let project = Project {
        deployment: Deployment {
            api_origin: external.url.clone(),
            auth_origin: external.url.clone(),
            public_key: "sb_publishable_synthetic".into(),
        },
        client_id: Uuid::new_v4(),
    };
    // The locally saved role is deliberately the one the server never reports back.
    let membership = Membership {
        organization_id: org,
        name: "Synthetic".into(),
        role: "admin".into(),
    };
    let id = v
        .with_deployment(&first.session, |db, state| {
            let saved = store::save(db, &project, actor, &membership, None)?;
            state.grants.insert(
                saved.id,
                Grant {
                    access: Zeroizing::new("synthetic-member".into()),
                    refresh: Zeroizing::new("synthetic-refresh".into()),
                    user: actor,
                    expires: u64::MAX,
                },
            );
            Ok(saved.id)
        })
        .unwrap();
    let league=v.league_action(&first.session,json!({"type":"createLeague","name":"Role Cup","seasonName":"Local autumn","seasonYear":2026,"operationId":Uuid::new_v4()})).unwrap();
    let l = uuid(&league["id"]).unwrap();
    let reported = |role: &str, member_org: Uuid| {
        let mut s = external.state.lock().unwrap();
        s.role = role.into();
        s.member_org = member_org;
        s.rpc_calls = 0;
    };
    let connect = || Transport::with(Provider::for_test().unwrap(), &v, &first.session, id);

    // One reviewed first upload, so afterwards both guarded paths have records to read.
    reported("admin", org);
    let t = connect().unwrap();
    let op = Uuid::new_v4();
    preview_push(&t, l, op).unwrap();
    assert!(confirm_push(&t, l, op, vec![], &[])
        .unwrap_err()
        .starts_with("SYNC_UNCONFIRMED"));
    confirm_push(&t, l, op, vec![], &[]).unwrap();
    drop(t);

    for role in protocol::ADMIN_ROLES {
        reported(role, org);
        let t = connect().unwrap_or_else(|e| panic!("{role} administers this organization: {e}"));
        assert_eq!(
            preview_push(&t, l, Uuid::new_v4()).unwrap()["status"],
            "unchanged",
            "{role} upload"
        );
        preview_pull(&t, None).unwrap_or_else(|e| panic!("{role} download: {e}"));
        assert!(
            external.state.lock().unwrap().rpc_calls > 0,
            "{role} reached the deployment"
        );
    }
    let other = Uuid::new_v4();
    for (role, member_org, note) in [
        ("coach", org, "a coach"),
        ("parent", org, "a parent"),
        ("player", org, "a player"),
        ("viewer", org, "an unknown role"),
        ("admin", other, "an administrator of another organization"),
        ("", org, "an account with no membership"),
    ] {
        reported(role, member_org);
        // Match on the Err branch rather than unwrapping it: `unwrap_err` would require the
        // transport itself to implement Debug, and a connected transport must never be
        // printable — it holds the account's access and refresh grant.
        match connect() {
            Err(message) => assert_eq!(message, PERMISSION, "{note}"),
            Ok(_) => panic!("{note} must not reach an authorized transport"),
        }
        assert_eq!(
            external.state.lock().unwrap().rpc_calls,
            0,
            "{note} reached no transfer RPC"
        );
    }
    // The refusal is the membership, not a lost connection: the same account is admitted again.
    reported("staff", org);
    assert!(connect().is_ok(), "staff is admitted again");
}

/// A confirmation the deployment refused as stale wrote nothing, so the administrator can close
/// that operation and review the current changes as a new one, keeping every local edit. An
/// ambiguous outcome and an already applied operation keep their own, different refusals.
#[test]
fn a_server_refused_stale_confirmation_can_be_canceled_and_reviewed_again() {
    let files =
        Files(std::env::temp_dir().join(format!("squadlogic-sync-stale-{}", Uuid::new_v4())));
    let v = LocalVault::new(files.0.clone());
    let first = v.create("QA profile".into(), None, None).unwrap();
    let actor = Uuid::parse_str(&first.profile.id).unwrap();
    let org = Uuid::new_v4();
    let external = FixtureServer::new(org, actor);
    let project = Project {
        deployment: Deployment {
            api_origin: external.url.clone(),
            auth_origin: external.url.clone(),
            public_key: "sb_publishable_synthetic".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let membership = Membership {
        organization_id: org,
        name: "Synthetic".into(),
        role: "admin".into(),
    };
    let id = v
        .with_deployment(&first.session, |db, _| {
            Ok(store::save(db, &project, actor, &membership, None)?.id)
        })
        .unwrap();
    let league=v.league_action(&first.session,json!({"type":"createLeague","name":"Stale Cup","seasonName":"Local autumn","seasonYear":2026,"operationId":Uuid::new_v4()})).unwrap();
    let l = uuid(&league["id"]).unwrap();
    let t = member(&v, &first.session, id);
    let scope = Scope::new(&t.row, l, &t.profile);

    // The deployment refuses the apply the way its own transaction does, before writing.
    external.state.lock().unwrap().refuse_apply_as_stale = true;
    let refused = Uuid::new_v4();
    preview_push(&t, l, refused).unwrap();
    assert!(confirm_push(&t, l, refused, vec![], &[])
        .unwrap_err()
        .starts_with("SYNC_STALE"));
    assert_eq!(
        read_intent(&t, &scope, refused).unwrap().stage,
        "stale",
        "a refused apply ends the operation"
    );
    // Confirming it again is closed, not retried against the ended review.
    assert_eq!(
        confirm_push(&t, l, refused, vec![], &[]).unwrap_err(),
        CLOSED
    );
    // The administrator can close it. The deployment's own review row is closed too.
    let before = external.state.lock().unwrap().cancels;
    assert_eq!(
        cancel_push(&t, l, refused).unwrap()["status"],
        "canceled",
        "a stale review is cancelable"
    );
    assert_eq!(external.state.lock().unwrap().cancels, before + 1);
    // Cancelling is idempotent and the server records nothing applied.
    assert_eq!(cancel_push(&t, l, refused).unwrap()["status"], "canceled");
    assert!(external.state.lock().unwrap().applied.is_none());

    // Every local edit survived: a brand-new operation reviews the same changes and confirms.
    external.state.lock().unwrap().refuse_apply_as_stale = false;
    let retry = Uuid::new_v4();
    let review = preview_push(&t, l, retry).unwrap();
    assert!(required_rows(&review).unwrap().len() >= 2);
    assert!(confirm_push(&t, l, retry, vec![], &[])
        .unwrap_err()
        .starts_with("SYNC_UNCONFIRMED"));
    // An interrupted reply stays ambiguous: it may have reached the deployment, so it is not
    // cancelable and only resuming the same operation can decide it.
    assert_eq!(read_intent(&t, &scope, retry).unwrap().stage, "confirming");
    assert!(cancel_push(&t, l, retry)
        .unwrap_err()
        .starts_with("SYNC_PENDING"));
    let receipt = confirm_push(&t, l, retry, vec![], &[]).unwrap();
    assert_eq!(receipt["revision"], "1");
    // An applied operation is never cancelable either, and says so in its own words.
    assert!(cancel_push(&t, l, retry)
        .unwrap_err()
        .starts_with("SYNC_APPLIED"));
    assert_eq!(confirm_push(&t, l, retry, vec![], &[]).unwrap(), receipt);
}

/// The organization's own record of who last changed each record reaches the reviewed row. The
/// archive's attribution is only the fallback, nothing else in the row is rewritten (the
/// destination's own editor included), and a superseded historical version never displaces the
/// latest one.
#[test]
fn the_deployments_recorded_editor_reaches_each_reviewed_download_row() {
    let files =
        Files(std::env::temp_dir().join(format!("squadlogic-sync-actors-{}", Uuid::new_v4())));
    let v = LocalVault::new(files.0.clone());
    let first = v.create("QA profile".into(), None, None).unwrap();
    let actor = Uuid::parse_str(&first.profile.id).unwrap();
    let org = Uuid::new_v4();
    let external = FixtureServer::new(org, actor);
    let project = Project {
        deployment: Deployment {
            api_origin: external.url.clone(),
            auth_origin: external.url.clone(),
            public_key: "sb_publishable_synthetic".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let membership = Membership {
        organization_id: org,
        name: "Synthetic".into(),
        role: "admin".into(),
    };
    let id = v
        .with_deployment(&first.session, |db, _| {
            Ok(store::save(db, &project, actor, &membership, None)?.id)
        })
        .unwrap();
    let league=v.league_action(&first.session,json!({"type":"createLeague","name":"Attribution Cup","seasonName":"Local autumn","seasonYear":2026,"operationId":Uuid::new_v4()})).unwrap();
    let l = uuid(&league["id"]).unwrap();
    let t = member(&v, &first.session, id);
    let reported = |items: Vec<Value>| external.state.lock().unwrap().versions = items;
    let version = |lineage: &Value, revision: &str, name: &str, at: &str| {
        json!({"lineage":lineage,"revision":revision,"actorId":Uuid::new_v4(),
               "actorName":name,"changedAt":at,"origin":"server"})
    };

    // The deployment applied this upload but its reply was lost, so the local league still holds
    // its own values. An update review therefore has a real difference and a real local editor.
    let op = Uuid::new_v4();
    preview_push(&t, l, op).unwrap();
    assert!(confirm_push(&t, l, op, vec![], &[])
        .unwrap_err()
        .starts_with("SYNC_UNCONFIRMED"));
    let plain = preview_pull(&t, Some(l)).unwrap();
    let plain_rows = required_rows(&plain).unwrap().clone();
    assert!(
        !plain_rows.is_empty(),
        "the organization's copy differs from the local league"
    );
    assert!(
        plain_rows.iter().any(|r| !r["previousActor"].is_null()),
        "the local league records its own editor for a reviewed row"
    );
    let named: Vec<Value> = plain_rows
        .iter()
        .enumerate()
        .map(|(i, r)| {
            version(
                &r["id"],
                "1",
                &format!("Remote editor {i}"),
                &format!("2026-11-2{}T09:00:00Z", i % 10),
            )
        })
        .collect();
    reported(named.clone());
    let attributed = preview_pull(&t, Some(l)).unwrap();
    let rows = required_rows(&attributed).unwrap();
    assert_eq!(rows.len(), plain_rows.len());
    for ((before, after), recorded) in plain_rows.iter().zip(rows).zip(&named) {
        assert_eq!(before["id"], after["id"]);
        assert_eq!(after["actor"], recorded["actorName"]);
        assert_eq!(after["at"], recorded["changedAt"]);
        assert_eq!(after["actorOrigin"], "server");
        // Local attribution and every other reviewed value stay exactly as they were.
        for key in [
            "previousActor",
            "previousAt",
            "action",
            "conflict",
            "fields",
            "label",
            "kind",
            "blockedReason",
        ] {
            assert_eq!(before[key], after[key], "{key}");
        }
    }

    // Reconcile, then review an independent copy: every record is a reviewed row, so two rows
    // with different recorded editors can be compared, one of them against a superseded version.
    reported(vec![]);
    confirm_push(&t, l, op, vec![], &[]).unwrap();
    let whole = preview_pull(&t, None).unwrap();
    let ids: Vec<Value> = required_rows(&whole)
        .unwrap()
        .iter()
        .map(|r| r["id"].clone())
        .collect();
    assert!(ids.len() >= 2, "an independent copy reviews every record");
    reported(vec![
        version(&ids[0], "1", "Dana Reyes", "2026-11-20T09:00:00Z"),
        version(&ids[1], "1", "Priya Shah", "2026-11-24T18:30:00Z"),
        // Superseded, and deliberately listed after the version that replaced it.
        version(&ids[0], "0", "Former coordinator", "2026-02-01T00:00:00Z"),
    ]);
    let review = preview_pull(&t, None).unwrap();
    let rows = required_rows(&review).unwrap();
    let row = |wanted: &Value| {
        rows.iter()
            .find(|r| r["id"] == *wanted)
            .expect("every reviewed record keeps its lineage")
    };
    let dana = row(&ids[0]);
    assert_eq!(dana["actor"], "Dana Reyes");
    assert_eq!(dana["at"], "2026-11-20T09:00:00Z");
    assert_eq!(dana["actorOrigin"], "server");
    let priya = row(&ids[1]);
    assert_eq!(priya["actor"], "Priya Shah");
    assert_eq!(priya["at"], "2026-11-24T18:30:00Z");
    assert_eq!(priya["actorOrigin"], "server");
    // Neither row borrows the other's editor, and the superseded entry reaches nothing at all.
    assert_ne!(dana["actor"], priya["actor"]);
    assert!(!review.to_string().contains("Former coordinator"));
    // A record the deployment did not record keeps the archive's own attribution, and is never
    // labelled as the organization's verified record.
    for r in rows {
        if r["id"] == ids[0] || r["id"] == ids[1] {
            continue;
        }
        assert_ne!(r["actorOrigin"], "server", "{}", r["id"]);
        if r["actor"].is_null() && r["at"].is_null() {
            assert!(r["actorOrigin"].is_null(), "{}", r["id"]);
        } else {
            assert_eq!(r["actorOrigin"], "archive", "{}", r["id"]);
        }
    }
}
#[test]
fn an_ordinary_snapshot_never_prepares_facility_documents() {
    // An older deployment answers the snapshot without asking for anything,
    // and another refusal keeps its own message.
    let mut prepared = 0;
    assert_eq!(
        with_prepared_attachments(
            || Ok::<u8, String>(7),
            || {
                prepared += 1;
                Ok(Prepared::Verified {
                    count: 0,
                    complete: true,
                })
            },
        )
        .unwrap(),
        7
    );
    let expired = with_prepared_attachments(
        || Err::<u8, String>("SYNC_EXPIRED: The organization snapshot expired.".into()),
        || {
            prepared += 1;
            Ok(Prepared::Verified {
                count: 0,
                complete: true,
            })
        },
    )
    .unwrap_err();
    assert!(expired.starts_with("SYNC_EXPIRED"), "{expired}");
    assert_eq!(prepared, 0);
}

#[test]
fn a_refused_snapshot_prepares_the_current_documents_and_starts_again() {
    let mut snapshots = 0;
    let mut prepared = 0;
    let taken = with_prepared_attachments(
        || {
            snapshots += 1;
            if snapshots == 1 {
                return Err(protocol::PERMITS_PENDING.into());
            }
            Ok(9u8)
        },
        || {
            prepared += 1;
            Ok(Prepared::Verified {
                count: if prepared < 3 { 4 } else { 1 },
                complete: prepared == 3,
            })
        },
    )
    .unwrap();
    assert_eq!((taken, snapshots, prepared), (9, 2, 3));
}

#[test]
fn a_snapshot_refused_after_every_preparation_stops_with_an_actionable_message() {
    let mut snapshots = 0;
    let mut prepared = 0;
    let error = with_prepared_attachments(
        || {
            snapshots += 1;
            Err::<u8, String>(protocol::PERMITS_PENDING.into())
        },
        || {
            prepared += 1;
            Ok(Prepared::Verified {
                count: 1,
                complete: true,
            })
        },
    )
    .unwrap_err();
    assert!(error.starts_with("SYNC_ATTACHMENTS:"), "{error}");
    assert!(error.contains("again"), "{error}");
    assert_eq!(
        (snapshots, prepared),
        (SNAPSHOT_PREPARATIONS, SNAPSHOT_PREPARATIONS - 1)
    );
}

#[test]
fn no_progress_and_repeated_contention_both_end_the_preparation() {
    for contended in [true, false] {
        let mut prepared = 0;
        let error = with_prepared_attachments(
            || Err::<u8, String>(protocol::PERMITS_PENDING.into()),
            || {
                prepared += 1;
                Ok(if contended {
                    Prepared::Contended
                } else {
                    // The deployment reports remaining work it did not do.
                    Prepared::Verified {
                        count: 0,
                        complete: false,
                    }
                })
            },
        )
        .unwrap_err();
        assert!(error.starts_with("SYNC_ATTACHMENTS:"), "{error}");
        assert_eq!(prepared, PREPARE_IDLE, "contended: {contended}");
    }
}

#[test]
fn a_preparation_that_keeps_finding_work_is_bounded() {
    let mut prepared = 0;
    let error = with_prepared_attachments(
        || Err::<u8, String>(protocol::PERMITS_PENDING.into()),
        || {
            prepared += 1;
            Ok(Prepared::Verified {
                count: 4,
                complete: false,
            })
        },
    )
    .unwrap_err();
    assert!(error.starts_with("SYNC_ATTACHMENTS:"), "{error}");
    assert_eq!(prepared, PREPARE_CALLS);
}

#[test]
fn a_refused_preparation_reaches_the_administrator_unchanged() {
    for refusal in [
        "CONNECTION_SIGN_IN: Sign in to this deployment again.",
        "SYNC_PERMISSION: Administrator access is required for these facility documents.",
        "SYNC_SETUP: This deployment cannot prepare its facility documents for desktop download.",
    ] {
        let error = with_prepared_attachments(
            || Err::<u8, String>(protocol::PERMITS_PENDING.into()),
            || Err(refusal.into()),
        )
        .unwrap_err();
        assert_eq!(error, refusal);
    }
}

#[test]
fn a_snapshot_refused_until_current_documents_are_verified_completes_after_preparation() {
    let files =
        Files(std::env::temp_dir().join(format!("squadlogic-permit-test-{}", Uuid::new_v4())));
    let v = LocalVault::new(files.0.clone());
    let first = v.create("QA profile".into(), None, None).unwrap();
    let actor = Uuid::parse_str(&first.profile.id).unwrap();
    let org = Uuid::new_v4();
    let external = FixtureServer::new(org, actor);
    // Nine current documents, verified four at a time.
    external.state.lock().unwrap().unverified_permits = 9;
    let project = Project {
        deployment: Deployment {
            api_origin: external.url.clone(),
            auth_origin: external.url.clone(),
            public_key: "sb_publishable_synthetic".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let membership = Membership {
        organization_id: org,
        name: "Synthetic".into(),
        role: "admin".into(),
    };
    let id = v
        .with_deployment(&first.session, |db, _| {
            Ok(store::save(db, &project, actor, &membership, None)?.id)
        })
        .unwrap();
    let t = member(&v, &first.session, id);
    assert_eq!(t.snapshot().unwrap().organization_id, org);
    {
        let state = external.state.lock().unwrap();
        assert_eq!(state.unverified_permits, 0);
        assert_eq!(state.permit_preparations, 3);
    }
    // A deployment with nothing left to verify answers the next snapshot
    // without another preparation.
    assert_eq!(t.snapshot().unwrap().organization_id, org);
    assert_eq!(external.state.lock().unwrap().permit_preparations, 3);
    drop(t);
    drop(v);
}
#[test]
fn a_review_asks_only_about_the_documents_its_own_records_leave_behind() {
    let replaced = "d".repeat(64);
    let untouched = "e".repeat(64);
    let document = |sha: &String| json!({"permitLineage":Uuid::new_v4(),"sha256":sha,"name":"Replaced.pdf","mime":"application/pdf","byteLength":2048});
    // One record of this upload names the replaced document; the other
    // league document belongs to no record being sent.
    let changes = vec![
        json!({"lineage":Uuid::new_v4(),"base":null,"incoming":{"kind":"history","changes":{"offlineDocuments":[replaced]}}}),
        json!({"lineage":Uuid::new_v4(),"base":null,"incoming":{"kind":"team","name":"West"}}),
    ];
    let asked = withheld_in(&changes, vec![document(&replaced), document(&untouched)]);
    assert_eq!(asked.len(), 1);
    assert_eq!(asked[0]["sha256"], json!(replaced));

    // The confirmation must name exactly that document.
    let request = json!({"offlineDocuments":asked});
    let expected = withheld_digests(&request);
    assert_eq!(expected, [replaced.clone()].into_iter().collect());
    assert_ne!(expected, BTreeSet::new());
    assert_ne!(expected, [untouched].into_iter().collect());
    assert_ne!(
        expected,
        [replaced.clone(), "f".repeat(64)].into_iter().collect()
    );

    // A review that leaves nothing behind asks for nothing.
    assert!(withheld_in(&changes[1..], vec![document(&replaced)]).is_empty());
    assert_eq!(withheld_digests(&json!({})), BTreeSet::new());
}
