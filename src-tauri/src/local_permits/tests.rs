use super::*;
use crate::{local_domain, local_vault::LocalVault};
use std::{fs, path::PathBuf};

struct Fixture(PathBuf);
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0); // Only this test's randomly named temporary directory.
    }
}
fn op() -> String {
    Uuid::new_v4().to_string()
}

#[test]
fn replacement_is_reviewed_and_the_exact_permit_reopens_after_restart() {
    let f = Fixture(std::env::temp_dir().join(format!("sq-permit-{}", op())));
    fs::create_dir(&f.0).unwrap();
    let outside = f.0.join("Facility.pdf");
    let first = b"%PDF-1.4\nSynthetic facility permit\n%%EOF\n";
    fs::write(&outside, first).unwrap();
    let root = f.0.join("app");
    let vault = LocalVault::new(root.clone());
    let account = vault
        .create("Facility reviewer".into(), None, None)
        .unwrap();
    let s = &account.session;
    let domain = |v| {
        vault
            .with_connection(s, |db, profile| local_domain::dispatch(db, profile, v))
            .unwrap()
    };
    let club = domain(
        json!({"type":"createLeague","operationId":op(),"name":"Synthetic club","seasonName":"Spring","seasonYear":2027}),
    );
    let l = &club["id"];
    let site = domain(
        json!({"type":"saveFacility","operationId":op(),"leagueId":l,"seasonId":club["seasonId"],"expectedRevision":0,"record":{"kind":"location","name":"North park"}}),
    );
    let save = json!({"type":"save","leagueId":l,"expectedRevision":1,"operationId":op(),"permit":{"issuer":"City","validFrom":"2027-01-01","validTo":"2027-06-30","locationIds":[site["id"]],"fieldIds":[]}});
    let action = |v| serde_json::from_value(v).unwrap();
    let invoke = |v| run(&vault, s, action(v), |_| Ok(Some(outside.clone().into())));
    let created = invoke(save.clone()).unwrap();
    assert_eq!(invoke(save).unwrap(), created);
    let id = &created["id"];
    let select = json!({"type":"chooseAttachment","leagueId":l,"permitId":id,"expectedRevision":2});
    assert_eq!(
        run(&vault, s, action(select.clone()), |_| Ok(None)).unwrap()["status"],
        "canceled"
    );
    let stage = invoke(select.clone()).unwrap();
    assert!(stage["previousFile"].is_null());
    assert!(invoke(json!({"type":"list","leagueId":l})).unwrap()["permits"][0]["file"].is_null());
    let confirm = json!({"type":"confirmAttachment","leagueId":l,"permitId":id,"expectedRevision":2,"operationId":op(),"previewId":stage["previewId"]});
    let applied = invoke(confirm.clone()).unwrap();
    assert_eq!(invoke(confirm).unwrap(), applied);
    let digest = applied["file"]["sha256"].as_str().unwrap();
    assert_eq!(
        preview_bytes(&vault, s, l.as_str().unwrap(), id.as_str().unwrap(), digest).unwrap(),
        first
    );
    fs::write(&outside, b"unrelated text").unwrap();
    let mut replace = select;
    replace["expectedRevision"] = json!(3);
    assert!(invoke(replace.clone()).is_err());
    let second = b"%PDF-1.7\nUpdated facility permit\n%%EOF\n";
    fs::write(&outside, second).unwrap();
    let next = invoke(replace).unwrap();
    assert_eq!(next["previousFile"], applied["file"]);
    let cancel = invoke(json!({"type":"cancelAttachment","previewId":next["previewId"]})).unwrap();
    assert_eq!(cancel["status"], "canceled");
    assert!(invoke(json!({"type":"confirmAttachment","leagueId":l,"permitId":id,"expectedRevision":3,"operationId":op(),"previewId":next["previewId"]})).is_err());
    drop(vault);
    let reopened = LocalVault::new(root);
    let owner = reopened.unlock(account.profile.id, None).unwrap();
    assert_eq!(
        preview_bytes(
            &reopened,
            &owner.session,
            l.as_str().unwrap(),
            id.as_str().unwrap(),
            digest
        )
        .unwrap(),
        first
    );
    let export = f.0.join("Saved copy.pdf");
    let receipt = run(
        &reopened,
        &owner.session,
        action(json!({"type":"exportAttachment","leagueId":l,"permitId":id})),
        |_| Ok(Some(export.clone().into())),
    )
    .unwrap();
    assert_eq!(receipt["sha256"], digest);
    assert_eq!(fs::read(export).unwrap(), first);
    let other = reopened
        .create("Second profile".into(), None, None)
        .unwrap();
    assert!(preview_bytes(
        &reopened,
        &other.session,
        l.as_str().unwrap(),
        id.as_str().unwrap(),
        digest
    )
    .is_err());
    assert!(preview_bytes(
        &reopened,
        &owner.session,
        l.as_str().unwrap(),
        id.as_str().unwrap(),
        digest
    )
    .is_err());
}
