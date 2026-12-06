use super::protocol::{Deployment, Membership};
use super::*;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use rusqlite::Connection;
use std::{
    fs,
    io::{Read, Write},
    net::TcpListener,
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    thread,
    time::Duration,
};
use zeroize::Zeroizing;

struct Fixture(PathBuf);
impl Fixture {
    fn new() -> Self {
        Self(std::env::temp_dir().join(format!("squadlogic-connection-test-{}", Uuid::new_v4())))
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        // Best-effort cleanup of only this test's temporary vault.
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn saved_deployment_metadata_and_grants_are_profile_scoped() {
    let folder = Fixture::new();
    let vault = LocalVault::new(folder.0.clone());
    let alice = vault.create("Synthetic One".into(), None, None).unwrap();
    let project = Project {
        deployment: Deployment {
            api_origin: "https://project.example".into(),
            auth_origin: "https://league.example".into(),
            public_key: "sb_publishable_fixture".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let user = Uuid::new_v4();
    let org = Membership {
        organization_id: Uuid::new_v4(),
        name: "Amber".into(),
        role: "admin".into(),
    };
    let id = vault
        .with_deployment(&alice.session, |db, state| {
            let saved = store::save(db, &project, user, &org, Some("fixture-refresh"))?;
            let grant = Grant {
                user,
                access: Zeroizing::new("fixture-access".into()),
                refresh: Zeroizing::new("fixture-refresh".into()),
                expires: seconds()? + 150,
            };
            state.grants.insert(saved.id, grant);
            state.validated.insert(saved.id);
            Ok(saved.id)
        })
        .unwrap();
    let offline = |session: &str, action| {
        run(&vault, &Operations::default(), session, action, |_| {
            panic!("offline metadata opened a browser")
        })
    };
    let listed = offline(&alice.session, Action::List).unwrap();
    let actual = &listed["connections"][0];
    assert_eq!(actual["connectionId"], id.to_string());
    assert_eq!(actual["remembered"], true);
    assert_eq!(actual["connected"], true);
    assert!(!listed.to_string().contains("fixture-"));
    let bob = vault.create("Synthetic Two".into(), None, None).unwrap();
    assert_eq!(
        offline(&bob.session, Action::List).unwrap()["connections"],
        json!([])
    );
    assert!(offline(&alice.session, Action::List).is_err());
    assert!(offline(&bob.session, Action::Forget { connection_id: id }).is_err());
    assert!(run(
        &vault,
        &Operations::default(),
        &bob.session,
        Action::OpenWorkspace { connection_id: id },
        |_| panic!("another profile must never launch the browser")
    )
    .is_err());
    let again = vault.unlock(alice.profile.id, None).unwrap();
    let workspace = run(
        &vault,
        &Operations::default(),
        &again.session,
        Action::OpenWorkspace { connection_id: id },
        |url| {
            assert_eq!(url.as_str(), "https://league.example/");
            Ok(())
        },
    )
    .unwrap();
    assert_eq!(workspace["status"], "opened");
    let management = run(
        &vault,
        &Operations::default(),
        &again.session,
        Action::OpenAccessManagement { connection_id: id },
        |url| {
            assert_eq!(
                url.as_str(),
                format!("https://league.example/desktop/access#account={user}")
            );
            Ok(())
        },
    )
    .unwrap();
    assert_eq!(management["status"], "opened");
    let listed = offline(&again.session, Action::List).unwrap();
    assert_eq!(listed["connections"][0]["connected"], false);
    assert_eq!(listed["connections"][0]["remembered"], true);
    assert_eq!(
        offline(&again.session, Action::Forget { connection_id: id }).unwrap()["status"],
        "forgotten"
    );
    assert_eq!(
        offline(&again.session, Action::List).unwrap()["connections"],
        json!([])
    );
}

#[test]
fn rotation_is_conditional_and_ephemeral_selections_have_no_saved_token() {
    let db = Connection::open_in_memory().unwrap();
    store::initialize(&db).unwrap();
    let project = Project {
        deployment: Deployment {
            api_origin: "https://a.example".into(),
            auth_origin: "https://b.example".into(),
            public_key: "sb_publishable_fixture".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let org = Membership {
        organization_id: Uuid::new_v4(),
        name: "Indigo".into(),
        role: "staff".into(),
    };
    let actor = Uuid::new_v4();
    let first = store::save(&db, &project, actor, &org, Some("r1")).unwrap();
    store::rotate(&db, &first, "r2").unwrap();
    assert!(store::rotate(&db, &first, "r3").is_err());
    assert_eq!(
        store::find(&db, first.id)
            .unwrap()
            .refresh
            .unwrap()
            .as_str(),
        "r2"
    );
    let replacement = store::save(&db, &project, actor, &org, None).unwrap();
    assert_eq!(replacement.id, first.id);
    assert!(replacement.refresh.is_none());
}

#[test]
fn official_metadata_and_personal_origins_accept_only_public_profile_configuration() {
    let p = Deployment {
        api_origin: "https://project.example".into(),
        auth_origin: "https://consent.example".into(),
        public_key: "sb_publishable_fixture".into(),
    };
    let id = Uuid::new_v4();
    let valid = json!({"product":"SquadLogic","apiOrigin":p.api_origin,"clientId":id,"publicKey":p.public_key});
    assert!(protocol::validate_descriptor(p.clone(), valid.clone(), false).is_ok());
    for (k, v) in [
        ("apiOrigin", "https://other.example"),
        ("publicKey", "sb_publishable_other"),
        ("clientId", "opaque"),
        ("clientSecret", "unused"),
    ] {
        let mut changed = valid.clone();
        changed[k] = json!(v);
        assert!(protocol::validate_descriptor(p.clone(), changed, false).is_err());
    }
    for api in [
        "http://127.0.0.1:1",
        "https://project.example/path",
        "https://name@project.example",
    ] {
        let bad = Deployment {
            api_origin: api.into(),
            ..p.clone()
        };
        assert!(bad.normalized(false).is_err());
    }
}

#[test]
fn rotated_grant_survives_recoverable_member_read_failure() {
    // Simulate a standard provider rotating the refresh token before its next authenticated read is available.
    let folder = Fixture::new();
    let vault = LocalVault::new(folder.0.clone());
    let unlocked = vault
        .create("Synthetic Profile".into(), None, None)
        .unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let user = Uuid::new_v4();
    let client = Uuid::new_v4();
    let org = Membership {
        organization_id: Uuid::new_v4(),
        name: "Blue".into(),
        role: "admin".into(),
    };
    let claims=URL_SAFE_NO_PAD.encode(json!({"iss":format!("{origin}/auth/v1"),"sub":user,"client_id":client,"role":"authenticated"}).to_string());
    let access = format!("e30.{claims}.signature");
    let work = Arc::new(AtomicBool::new(true));
    let running = Arc::clone(&work);
    let worker = thread::spawn(move || {
        listener.set_nonblocking(true).unwrap();
        while running.load(Ordering::Acquire) {
            let Ok((mut stream, _)) = listener.accept() else {
                thread::sleep(Duration::from_millis(10));
                continue;
            };
            stream.set_nonblocking(false).unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            let mut receipt = [0u8; 8192];
            let mut length = 0;
            while !receipt[..length].windows(4).any(|w| w == b"\r\n\r\n") {
                let n = stream.read(&mut receipt[length..]).unwrap();
                if n == 0 {
                    break;
                }
                length += n;
            }
            let req = String::from_utf8_lossy(&receipt[..length]);
            let (status, body) = if req.starts_with("POST /auth/v1/oauth/token ") {
                ("200 OK",json!({"access_token":access,"refresh_token":"rotated-refresh","expires_in":3600}).to_string())
            } else {
                ("503 Service Unavailable", "{}".into())
            };
            write!(stream,"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",body.len()).unwrap();
        }
    });
    let p = Project {
        deployment: Deployment {
            api_origin: origin.clone(),
            auth_origin: origin,
            public_key: "sb_publishable_fixture".into(),
        },
        client_id: client,
    };
    let id = vault
        .with_deployment(&unlocked.session, |db, _| {
            Ok(store::save(db, &p, user, &org, Some("original-refresh"))?.id)
        })
        .unwrap();
    let error = resume(
        &vault,
        &unlocked.session,
        id,
        &Provider::for_test().unwrap(),
    )
    .unwrap_err();
    work.store(false, Ordering::Release);
    worker.join().unwrap();
    assert!(error.starts_with("CONNECTION_UNAVAILABLE"));
    vault
        .with_deployment(&unlocked.session, |db, _| {
            assert_eq!(
                store::find(db, id)?.refresh.unwrap().as_str(),
                "rotated-refresh"
            );
            Ok(())
        })
        .unwrap();
}

#[test]
fn facility_transfer_validates_received_bytes_and_the_selected_upload_operation() {
    use crate::local_permits::Attachment;
    use sha2::{Digest, Sha256};
    use std::io::{BufRead, BufReader};
    let pdf = b"%PDF-1.4\nSynthetic field permit\n%%EOF";
    let file = Attachment {
        name: "Field.pdf".into(),
        mime: "application/pdf".into(),
        byte_length: pdf.len(),
        sha256: format!("{:x}", Sha256::digest(pdf)),
    };
    let org = Uuid::new_v4();
    let snapshot = Uuid::new_v4();
    let operation = Uuid::new_v4();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let digest = file.sha256.clone();
    let server = thread::spawn(move || {
        for index in 0..5 {
            let (mut peer, _) = listener.accept().unwrap();
            peer.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
            let mut reader = BufReader::new(peer.try_clone().unwrap());
            let mut request = String::new();
            reader.read_line(&mut request).unwrap();
            let mut headers = String::new();
            loop {
                let mut line = String::new();
                assert_ne!(reader.read_line(&mut line).unwrap(), 0);
                if line == "\r\n" {
                    break;
                }
                headers.push_str(&line.to_ascii_lowercase());
            }
            assert!(headers.contains("authorization: bearer synthetic-admin\r\n"));
            assert!(headers.contains("apikey: sb_publishable_fixture\r\n"));
            let method = if index < 3 { "GET" } else { "PUT" };
            assert!(
                request.starts_with(&format!("{method} /functions/v1/desktop-permit-transfer?"))
            );
            assert!(request.contains(&format!("organizationId={org}")));
            assert!(request.contains(&format!("sha256={digest}")));
            if index < 3 {
                assert!(request.contains(&format!("snapshotId={snapshot}")));
                let sent_digest = if index == 1 {
                    "unverified"
                } else {
                    digest.as_str()
                };
                let mut bytes = pdf.to_vec();
                if index == 2 {
                    bytes[10] = b'X';
                }
                write!(peer,"HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nContent-Length: {}\r\nX-Content-SHA256: {sent_digest}\r\nConnection: close\r\n\r\n",bytes.len()).unwrap();
                peer.write_all(&bytes).unwrap();
            } else {
                assert!(request.contains(&format!("operationId={operation}")));
                assert!(headers.contains("content-type: application/pdf\r\n"));
                let mut body = vec![0; pdf.len()];
                reader.read_exact(&mut body).unwrap();
                assert_eq!(body, pdf);
                let receipt=json!({"organizationId":org,"operationId":if index==3 {operation} else {Uuid::new_v4()},"sha256":digest,"size":pdf.len(),"mime":"application/pdf"}).to_string();
                write!(peer,"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{receipt}",receipt.len()).unwrap();
            }
        }
    });
    let project = Project {
        deployment: Deployment {
            api_origin: origin.clone(),
            auth_origin: origin,
            public_key: "sb_publishable_fixture".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let provider = Provider::for_test().unwrap();
    let download = || provider.read_permit(&project, "synthetic-admin", org, snapshot, &file);
    let upload = || {
        provider.stage_permit(
            &project,
            "synthetic-admin",
            org,
            operation,
            &file,
            pdf.to_vec(),
        )
    };
    assert_eq!(download().unwrap(), pdf);
    assert!(download().unwrap_err().starts_with("SYNC_ATTACHMENT"));
    assert!(download().unwrap_err().starts_with("SYNC_ATTACHMENT"));
    upload().unwrap();
    assert!(upload().unwrap_err().starts_with("SYNC_ATTACHMENT"));
    server.join().unwrap();
}

#[test]
fn preparing_current_documents_validates_its_receipt_and_separates_a_busy_deployment() {
    use super::protocol::{Prepared, Project};
    use std::io::BufRead;
    let org = Uuid::new_v4();
    // (status, body) for one call each, in the order asserted below.
    let replies = vec![
        (
            "200 OK",
            json!({"organizationId":org,"verified":4,"complete":false}),
        ),
        (
            "200 OK",
            json!({"organizationId":org,"verified":0,"complete":true}),
        ),
        ("409 Conflict", json!({"error":"changed"})),
        ("503 Service Unavailable", json!({"error":"busy"})),
        (
            "200 OK",
            json!({"organizationId":Uuid::new_v4(),"verified":1,"complete":true}),
        ),
        (
            "200 OK",
            json!({"organizationId":org,"verified":5,"complete":true}),
        ),
        (
            "200 OK",
            json!({"organizationId":org,"verified":1,"complete":"yes"}),
        ),
        ("200 OK", json!({"organizationId":org,"complete":true})),
        ("405 Method Not Allowed", json!({"error":"unsupported"})),
        ("401 Unauthorized", json!({"error":"sign in"})),
        ("403 Forbidden", json!({"error":"admin"})),
        ("500 Internal Server Error", json!({"error":"unexpected"})),
    ];
    let calls = replies.len();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let server = thread::spawn(move || {
        for (status, body) in replies {
            let (mut peer, _) = listener.accept().unwrap();
            peer.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
            let mut reader = std::io::BufReader::new(peer.try_clone().unwrap());
            let mut request = String::new();
            reader.read_line(&mut request).unwrap();
            let mut headers = String::new();
            loop {
                let mut line = String::new();
                assert_ne!(reader.read_line(&mut line).unwrap(), 0);
                if line == "\r\n" {
                    break;
                }
                headers.push_str(&line.to_ascii_lowercase());
            }
            // The preparation names only the organization, and carries the
            // administrator's own session.
            assert_eq!(
                request,
                format!(
                    "POST /functions/v1/desktop-permit-transfer?organizationId={org} HTTP/1.1\r\n"
                )
            );
            assert!(headers.contains("authorization: bearer synthetic-admin\r\n"));
            assert!(headers.contains("apikey: sb_publishable_fixture\r\n"));
            assert!(headers.contains("content-length: 0\r\n"));
            let body = body.to_string();
            write!(peer,"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",body.len()).unwrap();
        }
    });
    let project = Project {
        deployment: Deployment {
            api_origin: origin.clone(),
            auth_origin: origin,
            public_key: "sb_publishable_fixture".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let provider = protocol::Provider::for_test().unwrap();
    let prepare = || provider.prepare_permits(&project, "synthetic-admin", org);
    assert!(matches!(
        prepare().unwrap(),
        Prepared::Verified {
            count: 4,
            complete: false
        }
    ));
    assert!(matches!(
        prepare().unwrap(),
        Prepared::Verified {
            count: 0,
            complete: true
        }
    ));
    // A changed document and an unavailable service are both retryable.
    assert!(matches!(prepare().unwrap(), Prepared::Contended));
    assert!(matches!(prepare().unwrap(), Prepared::Contended));
    // A receipt for another organization, an impossible count, and a missing
    // or mistyped field are all refused rather than counted as progress.
    for _ in 0..4 {
        assert!(
            prepare().unwrap_err().starts_with("SYNC_ATTACHMENTS:"),
            "an invalid receipt must not report progress"
        );
    }
    assert!(prepare().unwrap_err().starts_with("SYNC_SETUP"));
    assert!(prepare().unwrap_err().starts_with("CONNECTION_SIGN_IN"));
    assert!(prepare().unwrap_err().starts_with("SYNC_PERMISSION"));
    assert!(prepare().unwrap_err().starts_with("SYNC_ATTACHMENTS:"));
    assert_eq!(calls, 12);
    server.join().unwrap();
}

#[test]
fn discovery_names_the_document_to_repair_on_a_misconfigured_site() {
    for (status, media, body) in [
        ("200 OK", "text/html", "<html>league homepage</html>"),
        (
            "200 OK",
            "application/json; charset=utf-8",
            "unreadable descriptor",
        ),
        ("404 Not Found", "application/json", "{}"),
    ] {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let origin = format!("http://{}", listener.local_addr().unwrap());
        let server = thread::spawn(move || {
            let (mut peer, _) = listener.accept().unwrap();
            peer.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            let mut headers = std::io::BufReader::new(&peer);
            let mut line = String::new();
            use std::io::BufRead;
            headers.read_line(&mut line).unwrap();
            assert_eq!(
                line,
                "GET /.well-known/squadlogic-desktop.json HTTP/1.1\r\n"
            );
            loop {
                line.clear();
                assert_ne!(headers.read_line(&mut line).unwrap(), 0);
                if line == "\r\n" {
                    break;
                }
            }
            write!(peer, "HTTP/1.1 {status}\r\nContent-Type: {media}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).unwrap();
        });
        let deployment = Deployment {
            api_origin: origin.clone(),
            auth_origin: origin.clone(),
            public_key: "sb_publishable_test".into(),
        };
        let error = protocol::Provider::for_test()
            .unwrap()
            .discover(&deployment)
            .err()
            .expect("invalid site must refuse discovery");
        assert!(
            error.contains(&format!("{origin}/.well-known/squadlogic-desktop.json")),
            "{error}"
        );
        assert!(error.contains("application/json"), "{error}");
        assert!(!error.contains(body), "Do not echo the returned document");
        server.join().unwrap();
    }
}

/// A temporary sign-in stays renewable while its profile is unlocked, so Reconnect has a grant
/// to use, and renewing it never writes the token to the profile vault.
#[test]
fn an_expired_session_sign_in_stays_renewable_until_the_profile_locks() {
    let folder = Fixture::new();
    let vault = LocalVault::new(folder.0.clone());
    let unlocked = vault.create("Synthetic One".into(), None, None).unwrap();
    let project = Project {
        deployment: Deployment {
            api_origin: "https://project.example".into(),
            auth_origin: "https://league.example".into(),
            public_key: "sb_publishable_fixture".into(),
        },
        client_id: Uuid::new_v4(),
    };
    let user = Uuid::new_v4();
    let org = Membership {
        organization_id: Uuid::new_v4(),
        name: "Amber".into(),
        role: "staff".into(),
    };
    // A session-only selection: nothing is remembered in the profile vault.
    let id = vault
        .with_deployment(&unlocked.session, |db, state| {
            let saved = store::save(db, &project, user, &org, None)?;
            state.grants.insert(
                saved.id,
                Grant {
                    user,
                    access: Zeroizing::new("fixture-access".into()),
                    refresh: Zeroizing::new("fixture-refresh".into()),
                    expires: seconds()? + 150,
                },
            );
            state.validated.insert(saved.id);
            Ok(saved.id)
        })
        .unwrap();
    let listed = |session: &str| {
        run(
            &vault,
            &Operations::default(),
            session,
            Action::List,
            |_| panic!("listing connections opened a browser"),
        )
        .unwrap()["connections"][0]
            .clone()
    };
    let signed_in = listed(&unlocked.session);
    assert_eq!(signed_in["connected"], true);
    assert_eq!(signed_in["remembered"], false);
    assert_eq!(signed_in["renewable"], true);

    // The access token expires with the profile still unlocked. The connection is no longer
    // signed in, but its refresh grant is still held, so it remains renewable.
    vault
        .with_deployment(&unlocked.session, |_, state| {
            let grant = state.grants.get_mut(&id).unwrap();
            grant.expires = seconds()? - 1;
            Ok(())
        })
        .unwrap();
    let expired = listed(&unlocked.session);
    assert_eq!(expired["connected"], false);
    assert_eq!(expired["remembered"], false);
    assert_eq!(expired["renewable"], true);

    // Working offline deliberately drops the grant: there is nothing left to renew.
    run(
        &vault,
        &Operations::default(),
        &unlocked.session,
        Action::Disconnect { connection_id: id },
        |_| panic!("disconnect opened a browser"),
    )
    .unwrap();
    let dropped = listed(&unlocked.session);
    assert_eq!(dropped["renewable"], false);
    assert_eq!(dropped["connected"], false);

    // The grant lived only in the unlocked profile's session: a lock and a fresh unlock leave
    // nothing renewable, and the vault never held the refresh token.
    vault.lock(&unlocked.session).unwrap();
    let again = vault.unlock(unlocked.profile.id.clone(), None).unwrap();
    let reopened = listed(&again.session);
    assert_eq!(reopened["renewable"], false);
    vault
        .with_deployment(&again.session, |db, _| {
            assert!(store::find(db, id)?.refresh.is_none());
            Ok(())
        })
        .unwrap();
    // A remembered sign-in is renewable from the vault alone, with no grant in memory.
    vault
        .with_deployment(&again.session, |db, _| {
            store::save(db, &project, user, &org, Some("remembered-refresh"))?;
            Ok(())
        })
        .unwrap();
    let remembered = listed(&again.session);
    assert_eq!(remembered["remembered"], true);
    assert_eq!(remembered["renewable"], true);
    assert_eq!(remembered["connected"], false);
    assert!(!remembered.to_string().contains("remembered-refresh"));
}
