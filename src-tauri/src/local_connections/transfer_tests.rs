use super::*;
use crate::local_connections::protocol::{Deployment, Membership, Project};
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
    /// Current facility documents this deployment has not verified yet. While
    /// any remain it refuses a snapshot with SLP01, as the hosted RPC does.
    unverified_permits: usize,
    permit_preparations: usize,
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
    fn respond(&mut self, path: &str, v: Value) -> (&'static str, Value) {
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
                json!({"snapshotId":self.snapshot,"revision":revision.to_string(),"recordCount":self.records.len(),"actors":[{"id":self.actor,"name":"QA profile"}],"versions":[],"nextAfter":null,"records":self.records.iter().map(|(id,x)|json!({"lineage":id,"content":x})).collect::<Vec<_>>()})
            }
            "desktop_preview_organization_changes" => {
                self.previews += 1;
                self.prepared = v.clone();
                let list=v["p_changes"].as_array().unwrap().iter().map(|r|json!({"id":r["lineage"],"kind":r["incoming"]["kind"],"label":"Reviewed record","action":"add","conflict":false,"fields":[],"previousActor":null,"previousAt":null})).collect::<Vec<_>>();
                json!({"organizationId":self.org,"previewId":self.preview,"baseRevision":revision.to_string(),"changes":list,"expiresAt":"2099-01-01T00:00:00Z"})
            }
            "desktop_apply_organization_changes" => {
                self.apply_calls += 1;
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
                        let target = first.split_whitespace().nth(1).unwrap().to_owned();
                        // The preparation endpoint carries no body; every
                        // other request is an RPC with its arguments.
                        let prepare = target
                            .starts_with("/functions/v1/desktop-permit-transfer?organizationId=");
                        let path = if prepare {
                            ""
                        } else {
                            target.strip_prefix("/rest/v1/rpc/").unwrap()
                        };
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
                        let (status, body) = if prepare {
                            assert!(bytes.is_empty());
                            state.prepare()
                        } else {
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
    assert!(confirm_push(&t, l, op, vec![])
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
    assert!(confirm_push(&t, l, op, vec![Uuid::new_v4()]).is_err());
    let ack = confirm_push(&t, l, op, vec![]).unwrap();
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
    assert!(confirm_push(&owner_client, league_id, init, vec![])
        .unwrap_err()
        .starts_with("SYNC_UNCONFIRMED"));
    confirm_push(&owner_client, league_id, init, vec![]).unwrap();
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
