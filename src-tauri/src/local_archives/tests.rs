use super::*;
use crate::local_domain;
use std::{os::windows::fs::OpenOptionsExt, path::PathBuf};
use windows_sys::Win32::Storage::FileSystem::FILE_SHARE_READ;

const PASSPHRASE: &str = "a separate synthetic backup secret";

#[test]
fn an_undated_season_keeps_its_time_zone_through_export_copy_and_restart() {
    let fixture = Fixture::new();
    let origin = fixture.vault("origin");
    let profile = origin.create("Origin".into(), None, None).unwrap();
    let session = &profile.session;
    let league = new_league(&origin, session, "Two seasons");
    let league_id = league["id"].as_str().unwrap();
    act(
        &origin,
        session,
        json!({"type":"saveSeasonSettings","leagueId":league_id,"seasonId":league["seasonId"],"operationId":uuid(),"expectedRevision":0,"settings":{"timeZone":"America/Los_Angeles","startDate":"2026-03-01","endDate":"2026-11-30"}}),
    );
    let options = json!({"seasonName":"Unscheduled spring","seasonYear":2027,"startDate":null,"endDate":null});
    let reviewed = act(
        &origin,
        session,
        json!({"type":"previewRollover","leagueId":league_id,"sourceSeasonId":league["seasonId"],"expectedRevision":1,"settings":options}),
    );
    let next = act(
        &origin,
        session,
        json!({"type":"createSeasonFrom","leagueId":league_id,"sourceSeasonId":league["seasonId"],"expectedRevision":1,"operationId":uuid(),"settings":options,"previewToken":reviewed["previewToken"]}),
    );
    act(
        &origin,
        session,
        json!({"type":"setActiveSeason","leagueId":league_id,"seasonId":next["seasonId"],"operationId":uuid(),"expectedRevision":2}),
    );
    export(&origin, session, league_id, &fixture.file());
    let copy = fixture.vault("copy");
    let receiver = copy.create("Recipient".into(), None, None).unwrap();
    let p = preview(&copy, &receiver.session, None, &fixture.file());
    let saved = confirm(&copy, &receiver.session, &p, &uuid(), &[]).unwrap();
    let target = saved["leagueId"].as_str().unwrap();
    copy.lock(&receiver.session).unwrap();
    drop(copy);
    let copy = fixture.vault("copy");
    let reopened = copy.unlock(receiver.profile.id, None).unwrap();
    let reopened_league = &read(&copy, &reopened.session, target)["league"];
    assert_eq!(reopened_league["seasonName"], "Unscheduled spring");
    assert_eq!(reopened_league["timeZone"], "America/Los_Angeles");
    assert!(reopened_league["startDate"].is_null() && reopened_league["endDate"].is_null());
    let season = &reopened_league["seasonId"];
    let facilities = act(
        &copy,
        &reopened.session,
        json!({"type":"readFacilities","leagueId":target,"seasonId":season}),
    );
    assert_eq!(facilities["seasonId"], *season);
    let needs_dates = copy.with_connection(&reopened.session, |db,p|local_domain::dispatch(db,p,json!({"type":"previewActivation","leagueId":target,"seasonId":season,"expectedRevision":reopened_league["revision"]}))).unwrap_err();
    assert!(needs_dates.contains("both season dates"), "{needs_dates}");
    let again = fixture.0.join("Re-exported.squadlogic");
    export(&copy, &reopened.session, target, &again);
    let archived = open(&again, PASSPHRASE).unwrap();
    assert!(archived.records.iter().any(|r| matches!(&r.content, model::Content::Season { name, settings: Some(s), .. } if name == "Unscheduled spring" && s == &json!({"timeZone":"America/Los_Angeles","startDate":null,"endDate":null}))));
    for malformed in [
        json!({"timeZone":"Invalid/Example","startDate":null,"endDate":null}),
        json!({"timeZone":"UTC","startDate":null,"endDate":"2027-05-10"}),
        json!({"timeZone":"UTC"}),
        json!({"timeZone":"UTC","startDate":null,"endDate":null,"other":1}),
    ] {
        assert!(local_domain::validate_portable_season(&malformed).is_err());
    }
}

#[test]
fn archived_division_date_windows_and_gender_edits_follow_the_normal_season_guard() {
    let f = Fixture::new();
    let v = f.vault("source-divisions");
    let owner = v.create("Policy admin".into(), None, None).unwrap();
    let s = &owner.session;
    let l = new_league(&v, s, "Draft policy");
    let id = l["id"].as_str().unwrap();
    let season = &l["seasonId"];
    let send = |mut r: Value| {
        r["leagueId"] = json!(id);
        r["seasonId"] = season.clone();
        r["operationId"] = json!(uuid());
        r["expectedRevision"] = read(&v, s, id)["league"]["revision"].clone();
        act(&v, s, r)
    };
    let u10 = send(json!({"type":"createDivision","name":"U10"}))["divisionId"].clone();
    let u12 = send(json!({"type":"createDivision","name":"U12"}))["divisionId"].clone();
    let file = f.file();
    export(&v, s, id, &file);
    let copy = f.vault("receiver-divisions");
    let actor = copy.create("Operator".into(), None, None).unwrap();
    let t = &actor.session;
    let q = preview(&copy, t, None, &file);
    let c = confirm(&copy, t, &q, &uuid(), &[]).unwrap();
    let dest = c["leagueId"].as_str().unwrap();
    register(&copy, t, dest, "Example", c["revision"].as_i64().unwrap());
    send(
        json!({"type":"saveDivisionAgeBand","divisionId":u10,"band":{"minAge":8,"maxAge":10,"genderPolicy":"girls","birthdateStart":null,"birthdateEnd":null}}),
    );
    send(
        json!({"type":"saveDivisionAgeBand","divisionId":u12,"band":{"minAge":10,"maxAge":12,"genderPolicy":"coed","birthdateStart":"2014-01-01","birthdateEnd":"2016-12-31"}}),
    );
    let changed = f.0.join("Policy change.squadlogic");
    export(&v, s, id, &changed);
    let review = preview(&copy, t, Some(dest), &changed);
    let rows = review["changes"].as_array().unwrap();
    assert!(rows.iter().find(|r| r["id"] == u10).unwrap()["blockedReason"].is_null());
    assert!(
        rows.iter().find(|r| r["id"] == u12).unwrap()["blockedReason"]
            .as_str()
            .unwrap()
            .contains("eligibility dates")
    );
    confirm(&copy, t, &review, &uuid(), &[]).unwrap();
    let saved = read(&copy, t, dest);
    let divisions = saved["divisions"].as_array().unwrap();
    assert_eq!(
        divisions.iter().find(|r| r["name"] == "U10").unwrap()["gender_policy"],
        "girls"
    );
    assert!(divisions.iter().find(|r| r["name"] == "U12").unwrap()["birthdate_start"].is_null());
}
#[test]
fn independent_copies_keep_the_selected_and_live_season_cutoffs_and_completed_guards() {
    let f = Fixture::new();
    let v = f.vault("origin");
    let profile = v.create("Season admin".into(), None, None).unwrap();
    let s = &profile.session;
    let club = new_league(&v, s, "Season cup");
    let league = club["id"].as_str().unwrap();
    let origin = &club["seasonId"];
    let cmd = |key: &Value, mut r: Value| {
        r["leagueId"] = json!(league);
        r["expectedRevision"] = read(&v, s, league)["league"]["revision"].clone();
        let kind = r["type"].as_str().unwrap().to_owned();
        if matches!(kind.as_str(), "previewRollover" | "createSeasonFrom") {
            r["sourceSeasonId"] = key.clone()
        } else {
            r["seasonId"] = key.clone()
        }
        if !kind.starts_with("preview") {
            r["operationId"] = json!(uuid())
        }
        act(&v, s, r)
    };
    cmd(
        origin,
        json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-03-01","endDate":"2026-11-30"}}),
    );
    let division =
        cmd(origin, json!({"type":"createDivision","name":"Under 10"}))["divisionId"].clone();
    cmd(
        origin,
        json!({"type":"saveSeasonCutoff","cutoff":{"mode":"custom","month":9,"day":1}}),
    );
    let activate = |key: &Value| {
        let checked = cmd(key, json!({"type":"previewActivation"}));
        cmd(
            key,
            json!({"type":"activateSeason","previewToken":checked["previewToken"]}),
        )
    };
    activate(origin);
    let early = f.file();
    export(&v, s, league, &early);
    let t = f.vault("recipient");
    let receiver = t.create("Receiver".into(), None, None).unwrap();
    let r = &receiver.session;
    let p = preview(&t, r, None, &early);
    let c = confirm(&t, r, &p, &uuid(), &[]).unwrap();
    let copied = c["leagueId"].as_str().unwrap();
    let old_season = c["seasonId"].clone();
    let settings = json!({"seasonName":"Spring 2027","seasonYear":2027,"startDate":"2027-03-01","endDate":"2027-11-30"});
    let ready = cmd(
        origin,
        json!({"type":"previewRollover","settings":settings}),
    );
    let next = cmd(
        origin,
        json!({"type":"createSeasonFrom","settings":settings,"previewToken":ready["previewToken"]}),
    )["seasonId"]
        .clone();
    cmd(&next, json!({"type":"setActiveSeason"}));
    activate(&next);
    let saved = f.0.join("Next season.squadlogic");
    export(&v, s, league, &saved);
    let closed = preview(&t, r, Some(copied), &saved);
    let update = confirm(&t, r, &closed, &uuid(), &[]).unwrap();
    assert!(update["applied"].as_u64().unwrap() > 0);
    let rec = act(&t, r, json!({"type":"listSeasons","leagueId":copied}));
    let ss = rec["seasons"].as_array().unwrap();
    let old = ss.iter().find(|row| row["id"] == old_season).unwrap();
    let live = ss.iter().find(|row| row["status"] == "active").unwrap();
    assert_eq!(old["status"], "completed");
    assert_eq!(live["name"], "Spring 2027");
    assert_eq!(live["statusInferred"], false);
    let fresh = act(
        &t,
        r,
        json!({"type":"readLeague","leagueId":copied,"seasonId":live["id"]}),
    );
    assert_eq!(fresh["league"]["ageCutoffMode"], "custom");
    assert_eq!(fresh["league"]["ageCutoffMonth"], 9);
    assert_ne!(fresh["divisions"][0]["id"], division);
    let filtered = preview(&t, r, Some(copied), &early);
    let protected = filtered["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["kind"] == "season" && c["blockedReason"].is_string())
        .unwrap();
    assert!(protected["blockedReason"]
        .as_str()
        .unwrap()
        .contains("completed"));
    assert!(confirm(&t, r, &filtered, &uuid(), &[protected["id"].clone()]).is_err());
    let selected = act(
        &t,
        r,
        json!({"type":"setActiveSeason","leagueId":copied,"operationId":uuid(),"seasonId":old_season,"expectedRevision":rec["revision"]}),
    );
    let lists = act(&t, r, json!({"type":"listSeasons","leagueId":copied}));
    assert_eq!(lists["selectedSeasonId"], old_season);
    assert_eq!(lists["liveSeasonId"], live["id"]);
    let change=crate::local_permits::run(&t,r,serde_json::from_value(json!({"type":"save","leagueId":copied,"expectedRevision":selected["revision"],"operationId":uuid(),"permit":{"issuer":"Permit desk","validFrom":"2026-03-01","validTo":"2026-08-01","locationIds":[],"fieldIds":[]}})).unwrap(),|_|panic!("no file required"));
    assert!(change.unwrap_err().contains("completed"));
}
#[test]
fn transferred_schedule_file_jobs_keep_mapping_provenance_and_guarded_undo() {
    let f = Fixture::new();
    let v = f.vault("source-file");
    let owner = v.create("File reviewer".into(), None, None).unwrap();
    let s = &owner.session;
    let club = new_league(&v, s, "File cup");
    let league = club["id"].as_str().unwrap();
    let season = &club["seasonId"];
    register(&v, s, league, "Example", 0);
    let detail = read(&v, s, league);
    let division = &detail["divisions"][0]["id"];
    let home = uuid();
    let write = |req: Value| {
        let mut req = req;
        req["leagueId"] = json!(league);
        req["seasonId"] = season.clone();
        req["expectedRevision"] = read(&v, s, league)["league"]["revision"].clone();
        req["operationId"] = json!(uuid());
        act(&v, s, req)
    };
    write(
        json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":"2026-11-30"}}),
    );
    write(
        json!({"type":"saveRoster","divisionId":division,"teams":[{"id":home,"name":"Hosts","locked":false,"playerIds":[detail["players"][0]["id"]]}]}),
    );
    let loc =
        write(json!({"type":"saveFacility","record":{"kind":"location","name":"Existing park"}}));
    let field = write(
        json!({"type":"saveFacility","record":{"kind":"field","name":"Park ground","location_id":loc["id"],"supports_halves":false,"active":true,"priority_rating":1}}),
    );
    write(
        json!({"type":"saveFacility","record":{"kind":"blackout","scope":"field","scopeId":field["id"],"blackoutFrom":"2026-09-12","blackoutUntil":"2026-09-12","allDay":true,"reason":"maintenance"}}),
    );
    let external = uuid();
    let plan = json!({"kind":"games","entities":[{"kind":"outside","key":"new:visitors","name":"Visiting club","parent":division}],
        "games":[{"row":2,"division":division,"home":home,"away":"new:visitors","field":field["id"],"date":"2026-09-12","startTime":"10:00","endTime":"11:00","week":1,"externalRef":external},
            {"row":3,"division":division,"home":home,"away":"new:visitors","field":null,"date":"2026-09-13","startTime":null,"endTime":null,"week":2,"externalRef":"later-match"}],"practices":[]});
    let preview_file = act(
        &v,
        s,
        json!({"type":"previewScheduleFile","leagueId":league,"seasonId":season,"expectedRevision":read(&v,s,league)["league"]["revision"],"plan":plan}),
    );
    let job = write(
        json!({"type":"applyScheduleFile","plan":plan,"sourceLabel":"opening schedule.xlsx","previewToken":preview_file["previewToken"],"confirmChanges":true}),
    );
    assert_eq!(job["created"], 2);
    assert_eq!(
        job["warnings"],
        json!([{"row":2,"code":"game-during-field-closure"}])
    );
    let file = f.file();
    export(&v, s, league, &file);
    let archive = open(&file, PASSPHRASE).unwrap();
    // A later scheduling run deliberately replaces the imported fixture. Give that
    // separate scenario an open ground, while the original file keeps its warning.
    let scenario = f.vault("later-scheduler-source");
    let account = scenario
        .create("Scheduling reviewer".into(), None, None)
        .unwrap();
    let selected = preview(&scenario, &account.session, None, &file);
    let club = confirm(&scenario, &account.session, &selected, &uuid(), &[]).unwrap();
    let id = club["leagueId"].as_str().unwrap();
    let ground = act(
        &scenario,
        &account.session,
        json!({"type":"readFacilities","leagueId":id,"seasonId":club["seasonId"]}),
    );
    seasonal_write(
        &scenario,
        &account.session,
        id,
        &club["seasonId"],
        json!({"type":"removeBlackout","blackoutId":ground["closures"][0]["id"]}),
    );
    let later_file =
        f.0.join("Open ground for a later scheduling run.squadlogic");
    export(&scenario, &account.session, id, &later_file);
    hosted_import_scheduler_receipt_roundtrip(&f, &open(&later_file, PASSPHRASE).unwrap());
    let mut rejected = archive.clone();
    let row = rejected
        .records
        .iter_mut()
        .find(|r| r.content.kind() == "player")
        .unwrap();
    if let model::Content::Player { rating, .. } = &mut row.content {
        *rating = Some(6)
    }
    assert!(model::validate_graph(
        &rejected.league_lineage,
        &rejected.source.league_name,
        rejected
            .records
            .iter()
            .map(|r| (r.lineage.as_str(), &r.content))
    )
    .is_err());
    assert_eq!(archive.counts["scheduleFileKey"], 2);
    assert_eq!(archive.counts["scheduleFileJob"], 1);
    let receiv = f.vault("receiver-file");
    let account = receiv.create("Recipient".into(), None, None).unwrap();
    let t = &account.session;
    let incoming = preview(&receiv, t, None, &file);
    let copy = confirm(&receiv, t, &incoming, &uuid(), &[]).unwrap();
    let copied = copy["leagueId"].as_str().unwrap();
    let cs = &copy["seasonId"];
    let state = |kind: &str| {
        act(
            &receiv,
            t,
            json!({"type":kind,"leagueId":copied,"seasonId":cs}),
        )
    };
    let games = state("readSchedule");
    let fixture = &games["games"][0];
    assert_eq!(fixture["externalRef"], external);
    assert_eq!(games["unplaced"]["games"][0]["externalRef"], "later-match");
    let snapshot = state("readLeague");
    assert_eq!(snapshot["teams"].as_array().unwrap().len(), 1);
    assert_eq!(snapshot["externalTeams"][0]["name"], "Visiting club");
    assert_eq!(fixture["awayTeamId"], snapshot["externalTeams"][0]["id"]);
    let jobs = state("readScheduleFiles");
    let copy_job = &jobs["jobs"][0];
    assert_ne!(copy_job["id"], job["jobId"]);
    assert_eq!(copy_job["actor"], owner.profile.id);
    let history=timeline(&receiv,t,json!({"type":"list","leagueId":copied,"seasonId":cs,"kind":"game","entityId":fixture["id"]})).unwrap();
    assert!(history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["action"] == "applyScheduleFile"
            && e["source"] == "Archive-reported activity"
            && e["actor"] == "File reviewer"
            && e["after"]["id"] == fixture["id"]));
    let before_undo = f.0.join("Received file history.squadlogic");
    export(&receiv, t, copied, &before_undo);
    let reopened = open(&before_undo, PASSPHRASE).unwrap();
    let original = archive
        .records
        .iter()
        .find(|r| r.content.kind() == "scheduleFileJob")
        .unwrap();
    assert!(reopened.records.iter().any(|r| r == original));
    let separate = f.vault("second-recipient");
    let independent = separate
        .create("Second receiver".into(), None, None)
        .unwrap();
    let receiving = preview(&separate, &independent.session, None, &file);
    let address = confirm(&separate, &independent.session, &receiving, &uuid(), &[]).unwrap();
    let list = act(
        &separate,
        &independent.session,
        json!({"type":"readScheduleFiles","leagueId":address["leagueId"],"seasonId":address["seasonId"]}),
    );
    let local_job = &list["jobs"][0]["id"];
    let terminal =
        |v: &LocalVault, session: &str, league: &Value, season: &Value, mut query: Value| {
            query["leagueId"] = league.clone();
            query["seasonId"] = season.clone();
            self::archive(v, session, query, &file)
        };
    let recorded_job = |v: &LocalVault, session: &str, league: &Value, season: &Value| {
        let list = terminal(
            v,
            session,
            league,
            season,
            json!({"type":"listTerminalOperations"}),
        )
        .unwrap();
        let receipt = list["receipts"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| {
                r["sourceLabel"] == "opening schedule.xlsx"
                    && r["status"] == "completedWithWarnings"
            })
            .unwrap();
        receipt.clone()
    };
    let seen = recorded_job(
        &separate,
        &independent.session,
        &address["leagueId"],
        &address["seasonId"],
    );
    let command = |q: Value| {
        terminal(
            &separate,
            &independent.session,
            &address["leagueId"],
            &address["seasonId"],
            q,
        )
    };
    assert_eq!(seen["recordedHere"], false);
    assert_eq!(seen["undo"]["jobId"], *local_job);
    let undo_preview=command(json!({"type":"previewTerminalUndo","id":seen["id"],"expectedRevision":address["revision"]})).unwrap();
    assert_eq!(undo_preview["canApply"], true);
    assert!(undo_preview["results"].as_array().unwrap().len() >= 2);
    let before = act(
        &separate,
        &independent.session,
        json!({"type":"readSchedule","leagueId":address["leagueId"],"seasonId":address["seasonId"]}),
    );
    assert_eq!(before["games"].as_array().unwrap().len(), 1);
    let decision = json!({"type":"confirmTerminalUndo","id":seen["id"],"expectedRevision":address["revision"],"previewToken":undo_preview["previewToken"],"operationId":uuid()});
    let undone = command(decision.clone()).unwrap();
    assert_eq!(undone["status"], "rolledBack");
    assert_eq!(undone, command(decision).unwrap());
    let gone = command(json!({"type":"readTerminalOperation","id":seen["id"]})).unwrap();
    assert_eq!(gone["undo"]["available"], false);
    assert!(gone["undo"]["reason"].as_str().unwrap().contains("already"));
    let incoming_after = act(
        &separate,
        &independent.session,
        json!({"type":"readSchedule","leagueId":address["leagueId"],"seasonId":address["seasonId"]}),
    );
    assert_eq!(incoming_after["games"], json!([]));
    export(
        &separate,
        &independent.session,
        address["leagueId"].as_str().unwrap(),
        &f.0.join("Transferred job undone locally.squadlogic"),
    );
    let original_id = act(
        &v,
        s,
        json!({"type":"readSchedule","leagueId":league,"seasonId":season}),
    )["games"][0]["id"]
        .clone();
    write(json!({"type":"rollbackScheduleFile","jobId":job["jobId"]}));
    let history=timeline(&v,s,json!({"type":"list","leagueId":league,"seasonId":season,"kind":"game","entityId":original_id})).unwrap();
    assert!(history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["source"] == "Import rollback"
            && e["before"]["id"] == original_id
            && e["after"].is_null()));
    assert!(history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["source"] == "Local import" && e["after"]["id"] == original_id));

    let reverted = f.0.join("Source-rolled-back.squadlogic");
    export(&v, s, league, &reverted);
    let edit = |edit: Value| {
        act(
            &receiv,
            t,
            json!({"type":"changeSchedule","leagueId":copied,"seasonId":cs,"expectedRevision":read(&receiv,t,copied)["league"]["revision"],"operationId":uuid(),"edit":edit}),
        )
    };
    edit(json!({"type":"scoreGame","gameId":fixture["id"],"homeScore":0,"awayScore":2}));
    let scored = recorded_job(&receiv, t, &copy["leagueId"], cs);
    let refusal=terminal(&receiv,t,&copy["leagueId"],cs,json!({"type":"previewTerminalUndo","id":scored["id"],"expectedRevision":read(&receiv,t,copied)["league"]["revision"]})).unwrap_err();
    assert!(refusal.contains("scored"), "{refusal}");
    let protected = preview(&receiv, t, Some(copied), &reverted);
    let guarded = protected["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["kind"] == "scheduleFileJob")
        .unwrap();
    assert!(guarded["blockedReason"]
        .as_str()
        .unwrap()
        .contains("scored"));
    assert!(confirm(&receiv, t, &protected, &uuid(), &[guarded["id"].clone()]).is_err());
    assert_eq!(
        state("readSchedule")["games"][0]["score"],
        json!({"homeScore":0,"awayScore":2})
    );
    edit(json!({"type":"scoreGame","gameId":fixture["id"],"homeScore":null,"awayScore":null}));
    let ready = preview(&receiv, t, Some(copied), &reverted);
    let rollback = ready["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["kind"] == "scheduleFileJob")
        .unwrap();
    assert!(rollback["blockedReason"].is_null(), "{rollback}");
    let confirmed = confirm(&receiv, t, &ready, &uuid(), &[]).unwrap();
    assert!(confirmed["applied"].as_u64().unwrap() > 0);
    let final_state = state("readSchedule");
    assert_eq!(final_state["games"], json!([]));
    assert_eq!(final_state["unplaced"]["games"], json!([]));
    assert_eq!(
        state("readScheduleFiles")["jobs"][0]["status"],
        "rolledBack"
    );
    assert_eq!(state("readLeague")["teams"].as_array().unwrap().len(), 1);
    assert_eq!(state("readLeague")["externalTeams"], json!([]));
}

#[test]
fn a_copied_schedule_preserves_scores_byes_time_tbd_and_can_apply_its_current_staged_practice() {
    let f = Fixture::new();
    let source = f.vault("origin");
    let account = source.create("Scheduler".into(), None, None).unwrap();
    let s = &account.session;
    let club = new_league(&source, s, "Tournament");
    let league = club["id"].as_str().unwrap();
    let season = &club["seasonId"];
    register(&source, s, league, "Example", 0);
    let details = read(&source, s, league);
    let division = &details["divisions"][0]["id"];
    let teams = [uuid(), uuid(), uuid()];
    let mut rev = 1;
    let mut write = |mut action: Value| {
        for (key, v) in [
            ("operationId", json!(uuid())),
            ("leagueId", json!(league)),
            ("seasonId", season.clone()),
            ("expectedRevision", json!(rev)),
        ] {
            action[key] = v;
        }
        let receipt = act(&source, s, action);
        rev = receipt["revision"].as_i64().unwrap();
        receipt
    };
    write(
        json!({"type":"saveRoster","divisionId":division,"teams":[{"id":teams[0],"name":"Blue","locked":false,"playerIds":[details["players"][0]["id"]]},{"id":teams[1],"name":"Gold","locked":false,"playerIds":[]},{"id":teams[2],"name":"Green","locked":false,"playerIds":[]}]}),
    );
    write(
        json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":"2026-11-30"}}),
    );
    let loc = write(json!({"type":"saveFacility","record":{"kind":"location","name":"North"}}));
    let field = write(
        json!({"type":"saveFacility","record":{"kind":"field","name":"Main","location_id":loc["id"],"supports_halves":false,"active":true,"priority_rating":1}}),
    );
    let slot = write(
        json!({"type":"saveFacility","record":{"kind":"gameSlot","field_id":field["id"],"slot_date":"2026-09-12","start_time":"10:00","end_time":"11:00","week_index":1,"capacity":1}}),
    );
    let ps = write(
        json!({"type":"saveFacility","record":{"kind":"practiceSlot","field_id":field["id"],"day_of_week":"mon","start_time":"16:00","end_time":"17:00","capacity":1}}),
    );
    let game = uuid();
    let game_row = json!({"id":game,"divisionId":division,"homeTeamId":teams[1],"awayTeamId":teams[2],"slotId":slot["id"],"weekIndex":1,"start":"2026-09-12T17:00:00Z","end":"2026-09-12T18:00:00Z","published":false,"scored":false});
    let byes: Vec<_> = (0..3)
        .map(|i| json!({"divisionId":division,"teamId":teams[i],"weekIndex":i+1}))
        .collect();
    let missing:Vec<_>=(1..3).map(|i|json!({"id":uuid(),"divisionId":division,"homeTeamId":teams[(i+1)%3],"awayTeamId":teams[(i+2)%3],"weekIndex":i+1,"reason":"no-slot-available"})).collect();
    let run = write(
        json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"games","assignments":[game_row],"unplaced":missing,"byes":byes,"findings":[]}}}),
    );
    write(json!({"type":"changeSchedule","edit":{"type":"apply","runId":run["runId"]}}));
    write(
        json!({"type":"changeSchedule","edit":{"type":"publishGame","gameId":game,"published":true}}),
    );
    write(
        json!({"type":"changeSchedule","edit":{"type":"scoreGame","gameId":game,"homeScore":0,"awayScore":2}}),
    );
    let practice = uuid();
    let shortages:Vec<_>=teams.iter().skip(1).map(|team|json!({"id":uuid(),"teamId":team,"divisionId":division,"reason":"no-slot-available"})).collect();
    let staged = write(
        json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"practices","assignments":[{"id":practice,"divisionId":division,"teamId":teams[0],"slotId":ps["id"],"firstDate":"2026-09-07","lastDate":"2026-11-30","locked":false}],"unplaced":shortages,"byes":[],"findings":[]}}}),
    );
    let file = f.file();
    export(&source, s, league, &file);
    let target = f.vault("target");
    let receiver = target.create("Recipient".into(), None, None).unwrap();
    let t = &receiver.session;
    let p = preview(&target, t, None, &file);
    assert_eq!(p["counts"]["scheduleRun"], 2);
    let copy = confirm(&target, t, &p, &uuid(), &[]).unwrap();
    let read_schedule = || {
        act(
            &target,
            t,
            json!({"type":"readSchedule","leagueId":copy["leagueId"],"seasonId":copy["seasonId"]}),
        )
    };
    let before = read_schedule();
    let g = &before["games"][0];
    assert_ne!(g["id"], game);
    assert_eq!(g["score"], json!({"homeScore":0,"awayScore":2}));
    assert_eq!(g["published"], true);
    let no_dates = target
        .with_connection(t, |db, _| {
            local_domain::apply_portable_season_settings(
                db,
                copy["seasonId"].as_str().unwrap(),
                &json!({"timeZone":"America/Los_Angeles","startDate":null,"endDate":null}),
            )
        })
        .unwrap_err();
    assert!(no_dates.contains("saved fixture"), "{no_dates}");
    assert_eq!(read_schedule()["games"], before["games"]);
    assert_eq!(before["byes"].as_array().unwrap().len(), 3);
    assert_eq!(before["unplaced"]["games"].as_array().unwrap().len(), 2);
    assert_ne!(before["unplaced"]["games"][0]["id"], missing[0]["id"]);
    let stage = &before["staged"]["practices"];
    assert_ne!(stage["id"], staged["runId"]);
    assert_eq!(stage["stageRevision"], copy["revision"]);
    act(
        &target,
        t,
        json!({"type":"changeSchedule","operationId":uuid(),"leagueId":copy["leagueId"],"seasonId":copy["seasonId"],"expectedRevision":copy["revision"],"edit":{"type":"apply","runId":stage["id"]}}),
    );
    let after = read_schedule();
    assert_eq!(
        after["practices"][0]["id"],
        stage["review"]["assignments"][0]["id"]
    );
    assert_ne!(after["practices"][0]["id"], practice);
    assert_eq!(after["unplaced"]["practices"].as_array().unwrap().len(), 2);
    assert_eq!(after["games"], before["games"]);
    let again = f.0.join("Recipient.squadlogic");
    export(&target, t, copy["leagueId"].as_str().unwrap(), &again);
    let received = open(&again, PASSPHRASE).unwrap();
    assert!(received
        .records
        .iter()
        .any(|row| row.lineage == practice && row.content.kind() == "practice"));
    assert_eq!(received.counts["scheduleExceptions"], 2);
    // Restoring a former score on the copied published game leaves its kickoff, publication,
    // practice assignments and complete source history intact.
    let game_id = g["id"].as_str().unwrap();
    let h=timeline(&target,t,json!({"type":"list","leagueId":copy["leagueId"],"seasonId":copy["seasonId"],"kind":"game","entityId":game_id})).unwrap();
    let scoring = h["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["action"] == "changeSchedule.scoreGame")
        .unwrap();
    assert_eq!(scoring["source"], "Archive-reported activity");
    for side in ["before", "after"] {
        let plan=timeline(&target,t,json!({"type":"previewRestore","leagueId":copy["leagueId"],"seasonId":copy["seasonId"],"kind":"game","entityId":game_id,"versionId":scoring["versionId"],"side":side})).unwrap();
        let done = timeline(
            &target,
            t,
            json!({"type":"confirmRestore","previewId":plan["previewId"],"operationId":uuid()}),
        )
        .unwrap();
        assert_eq!(done["changed"], 1);
        let record = read_schedule();
        assert_eq!(record["games"][0]["start"], g["start"]);
        assert_eq!(record["games"][0]["published"], true);
        assert_eq!(
            record["games"][0]["score"],
            if side == "before" {
                Value::Null
            } else {
                g["score"].clone()
            }
        );
    }

    // A receiving scheduler can change the recurring dates and restore only this practice.
    let saved_practice = &after["practices"][0];
    let copy_id = copy["leagueId"].as_str().unwrap();
    let new_last = "2026-10-26";
    let revised = act(
        &target,
        t,
        json!({"type":"changeSchedule","leagueId":copy_id,"seasonId":copy["seasonId"],
        "expectedRevision":read(&target,t,copy_id)["league"]["revision"],"operationId":uuid(),
        "edit":{"type":"movePractice","practiceId":saved_practice["id"],"slotId":saved_practice["slotId"],"locked":false,"lastDate":new_last}}),
    );
    assert_eq!(read_schedule()["practices"][0]["lastDate"], new_last);
    let practice_history=timeline(&target,t,json!({"type":"list","leagueId":copy_id,"seasonId":copy["seasonId"],"kind":"practice","entityId":saved_practice["id"]})).unwrap();
    let moved = practice_history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["action"] == "changeSchedule.movePractice")
        .unwrap();
    assert_eq!(moved["before"]["slotId"], saved_practice["slotId"]);
    assert_eq!(moved["revision"], revised["revision"]);
    let plan=timeline(&target,t,json!({"type":"previewRestore","leagueId":copy_id,"seasonId":copy["seasonId"],"kind":"practice","entityId":saved_practice["id"],"versionId":moved["versionId"],"side":"before"})).unwrap();
    timeline(
        &target,
        t,
        json!({"type":"confirmRestore","previewId":plan["previewId"],"operationId":uuid()}),
    )
    .unwrap();
    assert_eq!(read_schedule()["practices"], after["practices"]);
    assert_eq!(read_schedule()["games"], before["games"]);
    // The source explicitly returns an earlier game to TIME TBD. The destination's scored,
    // published copy cannot be removed until the same normal Games actions release it.
    write(
        json!({"type":"changeSchedule","edit":{"type":"scoreGame","gameId":game,"homeScore":null,"awayScore":null}}),
    );
    write(
        json!({"type":"changeSchedule","edit":{"type":"publishGame","gameId":game,"published":false}}),
    );
    let mut all_missing = missing.clone();
    all_missing.push(json!({"id":game,"divisionId":division,"homeTeamId":teams[1],"awayTeamId":teams[2],"weekIndex":1,"reason":"no-slot-available"}));
    let rerun = write(
        json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"games","assignments":[],"unplaced":all_missing,"byes":byes,"findings":[]}}}),
    );
    write(json!({"type":"changeSchedule","edit":{"type":"apply","runId":rerun["runId"]}}));
    let updated = f.0.join("Return to TIME TBD.squadlogic");
    export(&source, s, league, &updated);
    let copy_id = copy["leagueId"].as_str().unwrap();
    let blocked = preview(&target, t, Some(copy_id), &updated);
    let row = blocked["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == game)
        .unwrap();
    assert_eq!(row["action"], "remove");
    assert!(row["blockedReason"].as_str().unwrap().contains("score"));
    assert!(confirm(&target, t, &blocked, &uuid(), &[json!(&game)]).is_err());
    assert!(confirm(&target, t, &blocked, &uuid(), &[]).is_err());
    assert_eq!(read_schedule()["games"], before["games"]);
    let mut rev = read(&target, t, copy_id)["league"]["revision"]
        .as_i64()
        .unwrap();
    for edit in [
        json!({"type":"scoreGame","gameId":g["id"],"homeScore":null,"awayScore":null}),
        json!({"type":"publishGame","gameId":g["id"],"published":false}),
    ] {
        rev=act(&target,t,json!({"type":"changeSchedule","leagueId":copy_id,"seasonId":copy["seasonId"],"expectedRevision":rev,"operationId":uuid(),"edit":edit}))["revision"].as_i64().unwrap();
    }
    let allowed = preview(&target, t, Some(copy_id), &updated);
    let remove = allowed["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == game)
        .unwrap();
    assert!(remove["blockedReason"].is_null());
    assert_eq!(remove["conflict"], true);
    confirm(&target, t, &allowed, &uuid(), &[json!(game)]).unwrap();
    assert!(read_schedule()["games"].as_array().unwrap().is_empty());
    assert!(read_schedule()["unplaced"]["games"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["id"] == g["id"]));
    // Both sides of the imported change can be reviewed and restored independently.
    let h=timeline(&target,t,json!({"type":"list","leagueId":copy_id,"seasonId":copy["seasonId"],"kind":"game","entityId":game_id})).unwrap();
    let placement = h["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| {
            v["action"] == "importLeagueArchive"
                && v["after"]["unplaced"]["id"] == game_id
                && v["before"]["slotId"].is_string()
        })
        .unwrap();
    assert!(h["labels"][placement["before"]["slotId"].as_str().unwrap()]
        .as_str()
        .unwrap()
        .contains("Main"));
    for side in ["before", "after"] {
        let plan=timeline(&target,t,json!({"type":"previewRestore","leagueId":copy_id,"seasonId":copy["seasonId"],"kind":"game","entityId":game_id,"versionId":placement["versionId"],"side":side})).unwrap();
        assert!(plan["blockedReason"].is_null(), "{plan}");
        timeline(
            &target,
            t,
            json!({"type":"confirmRestore","previewId":plan["previewId"],"operationId":uuid()}),
        )
        .unwrap();
        let state = read_schedule();
        assert_eq!(
            state["games"]
                .as_array()
                .unwrap()
                .iter()
                .any(|row| row["id"] == game_id),
            side == "before"
        );
        assert_eq!(
            state["unplaced"]["games"]
                .as_array()
                .unwrap()
                .iter()
                .any(|row| row["id"] == game_id),
            side == "after"
        );
    }
    let replay_file = f.0.join("Reviewed-return.squadlogic");
    export(&target, t, copy_id, &replay_file);
    let replay = open(&replay_file, PASSPHRASE).unwrap();
    assert!(replay.records.iter().any(|r| r.lineage == game
        && matches!(&r.content,model::Content::RemovedFixture{before,..} if before["id"]==game)));
}

#[test]
fn a_facility_permit_and_its_replaced_file_survive_a_transfer_with_new_local_identities() {
    use crate::local_permits;
    let f = Fixture::new();
    let v = f.vault("source-app");
    let acc = v.create("Issuer".into(), None, None).unwrap();
    let s = &acc.session;
    let l = new_league(&v, s, "Facility example");
    let league = l["id"].as_str().unwrap();
    let loc = act(
        &v,
        s,
        json!({"type":"saveFacility","leagueId":league,"seasonId":l["seasonId"],"expectedRevision":0,"operationId":uuid(),"record":{"kind":"location","name":"North park"}}),
    );
    let file = f.0.join("City permit.pdf");
    let permit = |a: Value| {
        local_permits::run(&v, s, serde_json::from_value(a).unwrap(), |_| {
            Ok(Some(file.clone().into()))
        })
        .unwrap()
    };
    let id=permit(json!({"type":"save","leagueId":league,"expectedRevision":1,"operationId":uuid(),"permit":{"issuer":"City","validFrom":"2027-01-01","validTo":"2027-06-30","locationIds":[loc["id"]],"fieldIds":[]}}))["id"].clone();
    let first = b"%PDF-1.4\nSynthetic old permit\n%%EOF";
    let second = b"%PDF-1.4\nSynthetic approved permit\n%%EOF";
    let mut hashes = vec![];
    for (revision, data) in [(2, first.as_slice()), (3, second.as_slice())] {
        fs::write(&file, data).unwrap();
        let stage = permit(
            json!({"type":"chooseAttachment","leagueId":league,"permitId":id,"expectedRevision":revision}),
        );
        hashes.push(stage["file"]["sha256"].as_str().unwrap().to_owned());
        permit(
            json!({"type":"confirmAttachment","leagueId":league,"permitId":id,"expectedRevision":revision,"previewId":stage["previewId"],"operationId":uuid()}),
        );
    }
    let archive = f.file();
    export(&v, s, league, &archive);
    let incoming = open(&archive, PASSPHRASE).unwrap();
    assert_eq!(incoming.attachments.len(), 2);
    assert_eq!(incoming.counts["permit"], 1);
    let mut damaged = incoming.clone();
    damaged.attachments.remove(&hashes[0]);
    assert!(damaged.validate().is_err());
    let mut unrecorded = incoming.clone();
    unrecorded
        .attachments
        .insert("a".repeat(64), "extra".into());
    assert!(unrecorded.validate().is_err());
    let mut corrupt = incoming.clone();
    corrupt
        .attachments
        .insert(hashes[0].clone(), incoming.attachments[&hashes[1]].clone());
    assert!(corrupt.validate().is_err());
    let target = f.vault("recipient-app");
    let person = target.create("Recipient".into(), None, None).unwrap();
    let t = &person.session;
    let preview = preview(&target, t, None, &archive);
    assert!(!preview.to_string().contains("JVBER"));
    let c = confirm(&target, t, &preview, &uuid(), &[]).unwrap();
    let dest = c["leagueId"].as_str().unwrap();
    let list = local_permits::run(
        &target,
        t,
        serde_json::from_value(json!({"type":"list","leagueId":dest})).unwrap(),
        |_| unreachable!(),
    )
    .unwrap();
    let r = &list["permits"][0];
    assert_ne!(r["id"], id);
    assert_ne!(r["locationIds"][0], loc["id"]);
    assert_eq!(
        local_permits::preview_bytes(&target, t, dest, r["id"].as_str().unwrap(), &hashes[1])
            .unwrap(),
        second
    );
    assert!(
        local_permits::preview_bytes(&target, t, dest, r["id"].as_str().unwrap(), &hashes[0])
            .is_err()
    );
    let back = f.0.join("Receipt.squadlogic");
    export(&target, t, dest, &back);
    let exported = open(&back, PASSPHRASE).unwrap();
    assert_eq!(exported.attachments, incoming.attachments);
    assert!(exported
        .records
        .iter()
        .any(|r| r.lineage == id && r.content.kind() == "permit"));
}

#[test]
fn picker_refusal_wrong_secret_and_a_late_database_constraint_preserve_the_original() {
    let f = Fixture::new();
    let v = f.vault("profiles-app");
    let actor = v.create("Account".into(), None, None).unwrap();
    let s = &actor.session;
    let l = new_league(&v, s, "Source");
    let id = l["id"].as_str().unwrap();
    let path = f.file();
    let original = export(&v, s, id, &path);
    let hold = OpenOptions::new()
        .read(true)
        .share_mode(FILE_SHARE_READ)
        .open(&path)
        .unwrap();
    assert!(archive(
        &v,
        s,
        json!({"type":"export","leagueId":id,"passphrase":PASSPHRASE}),
        &path
    )
    .unwrap_err()
    .starts_with("ARCHIVE_IO"));
    drop(hold);
    assert_eq!(model::digest(&fs::read(&path).unwrap()), original["sha256"]);
    let data_path = f.0.join("profiles-app/Unsafe.squadlogic");
    assert!(archive(
        &v,
        s,
        json!({"type":"export","leagueId":id,"passphrase":PASSPHRASE}),
        &data_path
    )
    .unwrap_err()
    .starts_with("ARCHIVE_LOCATION"));
    assert!(!data_path.exists());
    let request = || {
        serde_json::from_value(json!({"type":"preview","mode":"copy","passphrase":PASSPHRASE}))
            .unwrap()
    };
    assert_eq!(
        run(&v, s, request(), |_| Ok(None)).unwrap()["status"],
        "canceled"
    );
    assert!(archive(
        &v,
        s,
        json!({"type":"preview","mode":"copy","passphrase":"a different backup passphrase"}),
        &path
    )
    .unwrap_err()
    .starts_with("ARCHIVE_AUTH"));
    let p = preview(&v, s, None, &path);
    let cancel =
        serde_json::from_value(json!({"type":"cancel","previewId":p["previewId"]})).unwrap();
    run(&v, s, cancel, |_| panic!()).unwrap();
    assert!(confirm(&v, s, &p, &uuid(), &[])
        .unwrap_err()
        .starts_with("ARCHIVE_PREVIEW"));
    let p = preview(&v, s, None, &path);
    let copy = confirm(&v, s, &p, &uuid(), &[]).unwrap();
    let dest = copy["leagueId"].as_str().unwrap();
    register(&v, s, id, "Incoming player", 0);
    register(&v, s, dest, "Destination player", 0);
    let initial = read(&v, s, dest);
    export(&v, s, id, &path);
    let update = preview(&v, s, Some(dest), &path);
    assert!(confirm(&v, s, &update, &uuid(), &[])
        .unwrap_err()
        .starts_with("ARCHIVE_CONFLICT"));
    assert_eq!(initial, read(&v, s, dest));
    assert_eq!(
        act(&v, s, json!({"type":"listLeagues"}))
            .as_array()
            .unwrap()
            .len(),
        2
    );
}

#[test]
fn an_archive_override_preserves_the_destination_team_lock_and_reauthentication_expires_previews() {
    let f = Fixture::new();
    let v = f.vault("app");
    let account = v.create("Operator".into(), None, None).unwrap();
    let s = &account.session;
    let league = new_league(&v, s, "Team rules");
    let id = league["id"].as_str().unwrap();
    register(&v, s, id, "Example", 0);
    let initial = read(&v, s, id);
    let team_id = uuid();
    let persist = |league: &str,
                   revision: i64,
                   division: &Value,
                   player: &Value,
                   id: &Value,
                   name: &str,
                   locked: bool| {
        act(
            &v,
            s,
            json!({"type":"saveRoster","leagueId":league,"expectedRevision":revision,"operationId":uuid(),"divisionId":division,"teams":[{"id":id,"name":name,"locked":locked,"playerIds":[player]}],"diagnostics":{"unplaced":[],"playUp":[]}}),
        )
    };
    persist(
        id,
        1,
        &initial["divisions"][0]["id"],
        &initial["players"][0]["id"],
        &json!(team_id),
        "Herons",
        false,
    );
    let file = f.file();
    export(&v, s, id, &file);
    let copy = preview(&v, s, None, &file);
    let created = confirm(&v, s, &copy, &uuid(), &[]).unwrap();
    let target = created["leagueId"].as_str().unwrap();
    let local = read(&v, s, target);
    persist(
        target,
        created["revision"].as_i64().unwrap(),
        &local["divisions"][0]["id"],
        &local["players"][0]["id"],
        &local["teams"][0]["id"],
        "Herons",
        true,
    );
    act(
        &v,
        s,
        json!({"type":"changeTeam","leagueId":id,"seasonId":league["seasonId"],"expectedRevision":2,"operationId":uuid(),"teamId":team_id,"edit":{"type":"rename","name":"Revised Herons"}}),
    );
    export(&v, s, id, &file);
    let update = preview(&v, s, Some(target), &file);
    let find = update["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|entry| entry["kind"] == "team")
        .unwrap();
    assert!(find["blockedReason"].as_str().unwrap().contains("Herons"));
    assert!(confirm(&v, s, &update, &uuid(), &[find["id"].clone()])
        .unwrap_err()
        .starts_with("ARCHIVE_LOCKED"));
    let current = read(&v, s, target);
    assert_eq!(current["teams"][0]["name"], "Herons");
    assert_eq!(current["teams"][0]["locked"], true);
    let next = v.unlock(account.profile.id, None).unwrap();
    assert!(confirm(&v, &next.session, &update, &uuid(), &[])
        .unwrap_err()
        .starts_with("ARCHIVE_PREVIEW"));
}

#[test]
fn a_removed_closure_requires_confirmation_and_keeps_separate_receiver_changes() {
    let f = Fixture::new();
    let v = f.vault("profile");
    let profile = v.create("Operator".into(), None, None).unwrap();
    let s = &profile.session;
    let league = new_league(&v, s, "Closures");
    let id = league["id"].as_str().unwrap();
    let season = &league["seasonId"];
    let location = act(
        &v,
        s,
        json!({"type":"saveFacility","operationId":uuid(),"leagueId":id,"seasonId":season,"expectedRevision":0,"record":{"kind":"location","name":"Example Park"}}),
    );
    let closure = act(
        &v,
        s,
        json!({"type":"saveFacility","operationId":uuid(),"leagueId":id,"seasonId":season,"expectedRevision":1,"record":{"kind":"blackout","scope":"location","scopeId":location["id"],"blackoutFrom":"2026-10-02","blackoutUntil":"2026-10-03","allDay":true,"reason":"weather"}}),
    );
    let file = f.file();
    export(&v, s, id, &file);
    let p = preview(&v, s, None, &file);
    let peer = confirm(&v, s, &p, &uuid(), &[]).unwrap();
    let dest = &peer["leagueId"];
    let target_season = &peer["seasonId"];
    let facilities = || {
        act(
            &v,
            s,
            json!({"type":"readFacilities","leagueId":dest,"seasonId":target_season}),
        )
    };
    let mut local = facilities()["closures"][0].clone();
    local["blackoutUntil"] = json!("2026-10-05");
    act(
        &v,
        s,
        json!({"type":"saveFacility","operationId":uuid(),"leagueId":dest,"seasonId":target_season,"expectedRevision":0,"record":local}),
    );
    act(
        &v,
        s,
        json!({"type":"removeBlackout","operationId":uuid(),"leagueId":id,"seasonId":season,"expectedRevision":2,"blackoutId":closure["id"]}),
    );
    export(&v, s, id, &file);
    let p = preview(&v, s, dest.as_str(), &file);
    let removal = p["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["action"] == "remove")
        .unwrap();
    assert_eq!(removal["conflict"], true);
    assert_eq!(removal["previousActor"], "Operator");
    assert_eq!(facilities()["closures"][0]["blackoutUntil"], "2026-10-05");
    confirm(&v, s, &p, &uuid(), &[]).unwrap();
    assert_eq!(facilities()["closures"][0]["blackoutUntil"], "2026-10-05");
    let refreshed = preview(&v, s, dest.as_str(), &file);
    let chosen = refreshed["conflicts"].as_array().unwrap();
    assert_eq!(chosen.len(), 1);
    confirm(&v, s, &refreshed, &uuid(), chosen).unwrap();
    assert_eq!(facilities()["closures"], json!([]));
    assert_eq!(facilities()["locations"].as_array().unwrap().len(), 1);
    let reexport = f.0.join("Received.squadlogic");
    export(&v, s, dest.as_str().unwrap(), &reexport);
    let restored = open(&reexport, PASSPHRASE).unwrap();
    assert_eq!(restored.counts["removedBlackout"], 1);
}

#[test]
fn two_seasons_restore_separate_dates_availability_and_linked_subfields_with_recorded_actors() {
    let files = Fixture::new();
    let source = files.vault("source");
    let user = source
        .create("Facilities operator".into(), None, None)
        .unwrap();
    let s = &user.session;
    let league = new_league(&source, s, "Transfer example");
    let league_id = league["id"].as_str().unwrap();
    let autumn = &league["seasonId"];
    let save = |rev: i64, row: Value| {
        act(
            &source,
            s,
            json!({"type":"saveFacility","operationId":uuid(),"leagueId":league_id,"seasonId":autumn,"expectedRevision":rev,"record":row}),
        )
    };
    act(
        &source,
        s,
        json!({"type":"saveSeasonSettings","operationId":uuid(),"leagueId":league_id,"seasonId":autumn,"expectedRevision":0,"settings":{"timeZone":"America/Los_Angeles","startDate":"2026-08-01","endDate":"2026-11-30"}}),
    );
    let location = save(
        1,
        json!({"kind":"location","name":"North Park","lighting_available":null}),
    );
    let field = save(
        2,
        json!({"kind":"field","name":"Grass West","location_id":location["id"],"priority_rating":2,"equipment":"game","active":true,"supports_halves":true}),
    );
    let original = act(
        &source,
        s,
        json!({"type":"readFacilities","leagueId":league_id,"seasonId":autumn}),
    );
    let half = original["fieldSubunits"]
        .as_array()
        .unwrap()
        .iter()
        .find(|u| u["label"] == "Half B")
        .unwrap();
    save(
        3,
        json!({"kind":"practiceSlot","field_id":field["id"],"field_subunit_id":half["id"],"day_of_week":"thu","start_time":"16:00","end_time":"17:00","capacity":2}),
    );
    save(
        4,
        json!({"kind":"gameSlot","field_id":field["id"],"field_subunit_id":half["id"],"slot_date":"2026-09-12","start_time":"10:00","end_time":"11:00","capacity":1,"week_index":3}),
    );
    save(
        5,
        json!({"kind":"blackout","scope":"location","scopeId":location["id"],"blackoutFrom":"2026-10-09","blackoutUntil":"2026-10-10","allDay":true,"reason":"weather","note":null}),
    );
    let spring = act(
        &source,
        s,
        json!({"type":"createSeason","operationId":uuid(),"leagueId":league_id,"expectedRevision":6,"seasonName":"Spring","seasonYear":2027}),
    );
    act(
        &source,
        s,
        json!({"type":"setActiveSeason","operationId":uuid(),"leagueId":league_id,"seasonId":spring["seasonId"],"expectedRevision":7}),
    );
    let path = files.file();
    let saved = export(&source, s, league_id, &path);
    let receiving = files.vault("receiving");
    let operator = receiving
        .create("Receiving operator".into(), None, None)
        .unwrap();
    let r = &operator.session;
    let p = preview(&receiving, r, None, &path);
    assert_eq!(p["sha256"], saved["sha256"]);
    assert_eq!(p["counts"]["season"], 2);
    assert_eq!(p["counts"]["subfield"], 3);
    let field_preview = p["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["label"] == "Grass West")
        .unwrap();
    assert_eq!(field_preview["actor"], "Facilities operator");
    assert!(field_preview["at"].is_string());
    let copied = confirm(&receiving, r, &p, &uuid(), &[]).unwrap();
    let id = &copied["leagueId"];
    let seasons = act(&receiving, r, json!({"type":"listSeasons","leagueId":id}));
    let season = |name: &str| {
        seasons["seasons"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["name"] == name)
            .unwrap()["id"]
            .clone()
    };
    assert_eq!(seasons["activeSeasonId"], season("Spring"));
    let restored = act(
        &receiving,
        r,
        json!({"type":"readFacilities","leagueId":id,"seasonId":season("Autumn")}),
    );
    assert_eq!(restored["locations"][0]["lighting_available"], Value::Null);
    assert_eq!(restored["gameSlots"][0]["start"], "2026-09-12T17:00:00Z");
    assert_eq!(restored["gameSlots"][0]["week_index"], 3);
    assert_eq!(restored["fields"][0]["equipment"], "game");
    let new_half = restored["fieldSubunits"]
        .as_array()
        .unwrap()
        .iter()
        .find(|u| u["label"] == "Half B")
        .unwrap();
    assert_ne!(new_half["id"], half["id"]);
    assert_eq!(restored["gameSlots"][0]["field_subunit_id"], new_half["id"]);
    assert_eq!(
        restored["practiceSlots"][0]["field_subunit_id"],
        new_half["id"]
    );
    assert_eq!(
        restored["closures"][0]["scopeId"],
        restored["locations"][0]["id"]
    );
    let empty = act(
        &receiving,
        r,
        json!({"type":"readFacilities","leagueId":id,"seasonId":season("Spring")}),
    );
    assert_eq!(empty["fields"], restored["fields"]);
    assert_eq!(empty["gameSlots"], json!([]));
    assert_eq!(empty["practiceSlots"], json!([]));
    assert_eq!(empty["closures"], json!([]));
    let next = files.0.join("Receiver.squadlogic");
    export(&receiving, r, id.as_str().unwrap(), &next);
    let serialized = open(&next, PASSPHRASE).unwrap();
    assert_eq!(serialized.counts["history"], 10);
    assert_eq!(
        serialized.source.actors.get(&user.profile.id).unwrap(),
        "Facilities operator"
    );
}
#[test]
fn coach_links_evaluation_and_division_practice_preferences_follow_the_copy() {
    let f = Fixture::new();
    let a = f.vault("source");
    let s = a
        .create("Coach reviewer".into(), None, None)
        .unwrap()
        .session;
    let org = new_league(&a, &s, "Example club");
    let league = org["id"].as_str().unwrap();
    let season = &org["seasonId"];
    register(&a, &s, league, "Example", 0);
    let snapshot = read(&a, &s, league);
    let player = &snapshot["players"][0]["id"];
    let division = &snapshot["divisions"][0]["id"];
    let mut rev = 1;
    let mut write = |mut v: Value| {
        v["leagueId"] = json!(league);
        v["seasonId"] = season.clone();
        v["expectedRevision"] = json!(rev);
        v["operationId"] = json!(uuid());
        let result = act(&a, &s, v);
        rev = result["revision"].as_i64().unwrap();
        result
    };
    for (expected, input) in [
        (
            1,
            json!({"kind":"coaches","rows":[{"fullName":"North Example","email":"north@example.test","certifications":["Synthetic course"],"childRegistrationIds":["example-one"]},{"fullName":"West Example","email":"west@example.test"}]}),
        ),
        (
            2,
            json!({"kind":"evaluations","rows":[{"registrationId":"example-one","yearsPlayed":2,"rating":4,"skillTier":"developing"}]}),
        ),
    ] {
        let p = act(
            &a,
            &s,
            json!({"type":"previewPeople","leagueId":league,"seasonId":season,"expectedRevision":expected,"import":input}),
        );
        write(json!({"type":"applyPeople","import":input,"previewToken":p["previewToken"]}));
    }
    let people = act(
        &a,
        &s,
        json!({"type":"readPeople","leagueId":league,"seasonId":season}),
    );
    let coaches = &people["coaches"];
    let team = uuid();
    let roster = json!([{"id":team,"name":"North","locked":false,"playerIds":[player]}]);
    write(json!({"type":"saveRoster","divisionId":division,"teams":roster}));
    write(
        json!({"type":"setTeamCoaches","assignment":{"teamId":team,"leadCoachId":coaches[0]["id"],"assistantCoachIds":[coaches[1]["id"]]}}),
    );
    write(json!({"type":"saveRoster","divisionId":division,"teams":roster}));
    write(
        json!({"type":"changeSchedule","edit":{"type":"divisionRules","divisionId":division,"practicesPerWeek":2,"practiceOnly":false}}),
    );
    write(
        json!({"type":"changeSchedule","edit":{"type":"practiceTiming","divisionId":division,"practiceMinutes":75,"practicePairs":["mon-wed","tue-thu"]}}),
    );
    let file = f.file();
    export(&a, &s, league, &file);
    let r = f.vault("receiver");
    let t = r.create("Recipient".into(), None, None).unwrap().session;
    let p = preview(&r, &t, None, &file);
    assert_eq!(p["counts"]["coach"], 2);
    let c = confirm(&r, &t, &p, &uuid(), &[]).unwrap();
    let id = c["leagueId"].as_str().unwrap();
    let read = read(&r, &t, id);
    let people = act(
        &r,
        &t,
        json!({"type":"readPeople","leagueId":id,"seasonId":c["seasonId"]}),
    );
    let north = &people["coaches"][0];
    let west = &people["coaches"][1];
    assert_ne!(north["id"], coaches[0]["id"]);
    assert_eq!(north["childPlayerIds"][0], read["players"][0]["id"]);
    assert_eq!(north["certifications"], json!(["Synthetic course"]));
    assert_eq!(west["email"], "west@example.test");
    assert_eq!(read["teams"][0]["leadCoachId"], north["id"]);
    assert_eq!(read["teams"][0]["assistantCoachIds"][0], west["id"]);
    assert_eq!(read["runs"][0]["teams"][0]["leadCoachId"], north["id"]);
    assert_eq!(read["players"][0]["rating"], 4);
    assert_eq!(read["divisions"][0]["practice_minutes"], 75);
    assert_eq!(
        read["divisions"][0]["practice_pairs"],
        json!(["mon-wed", "tue-thu"])
    );
    let again = f.0.join("People copy.squadlogic");
    export(&r, &t, id, &again);
    let exported = open(&again, PASSPHRASE).unwrap();
    assert!(exported
        .records
        .iter()
        .any(|row| row.lineage == coaches[0]["id"] && row.content.kind() == "coach"));
}
#[test]
fn upgrades_keep_pre_alias_copy_names_and_preserve_new_copy_names() {
    let fixture = Fixture::new();
    let vault = fixture.vault("upgrade");
    let user = vault.create("Reviewer".to_owned(), None, None).unwrap();
    let source = new_league(&vault, &user.session, "Autumn");
    let file = fixture.file();
    export(&vault, &user.session, source["id"].as_str().unwrap(), &file);
    let copy = |name: Option<&str>| {
        let draft = preview(&vault, &user.session, None, &file);
        let operation = uuid();
        let result = archive(&vault, &user.session,
            json!({"type":"confirm","previewId":draft["previewId"],"operationId":operation,"overrides":[],"copyName":name}), &file).unwrap();
        (result["leagueId"].as_str().unwrap().to_owned(), operation)
    };
    let (legacy, original_operation) = copy(None);
    let (automatic, _) = copy(None);
    let (named, _) = copy(Some("Planning draft"));
    vault.with_connection(&user.session, |conn,_| {
        // A copy made before local naming had no leagueName in either stored receipt.
        // The earlier upgrade created its alias without changing that receipt.
        assert_eq!(conn.execute("UPDATE local_archive_receipts SET result=json_remove(result,'$.leagueName') WHERE operation_id=?1", [&original_operation]).unwrap(),1);
        assert_eq!(conn.execute("UPDATE local_league_changes SET result=json_remove(result,'$.leagueName') WHERE operation_id=?1", [&original_operation]).unwrap(),1);
        conn.execute("DELETE FROM local_archive_migrations WHERE version>7", []).unwrap();
        Ok(())
    }).unwrap();
    vault.lock(&user.session).unwrap();
    drop(vault);
    let vault = fixture.vault("upgrade");
    let user = vault.unlock(user.profile.id, None).unwrap();
    vault
        .with_connection(&user.session, |conn, actor| {
            let mut leagues = local_domain::dispatch(conn, actor, json!({"type":"listLeagues"}))?;
            alias::decorate(conn, actor, "listLeagues", &mut leagues)?;
            let displayed = |id: &str| {
                let league = leagues
                    .as_array()
                    .unwrap()
                    .iter()
                    .find(|l| l["id"] == id)
                    .unwrap();
                league["displayName"]
                    .as_str()
                    .unwrap_or_else(|| league["name"].as_str().unwrap())
                    .to_owned()
            };
            assert_eq!(displayed(&legacy), "Autumn");
            assert_eq!(displayed(&automatic), "Autumn (copy 2)");
            assert_eq!(displayed(&named), "Planning draft");
            Ok(())
        })
        .unwrap();
}

#[test]
fn copy_names_survive_restart_and_stay_local_to_the_picker() {
    let f = Fixture::new();
    let v = f.vault("same-profile");
    let profile = v.create("Reviewer".into(), None, None).unwrap();
    let s = &profile.session;
    let l = new_league(&v, s, "Autumn");
    let path = f.file();
    export(&v, s, l["id"].as_str().unwrap(), &path);
    let first = preview(&v, s, None, &path);
    let first = confirm(&v, s, &first, &uuid(), &[]).unwrap();
    let second = preview(&v, s, None, &path);
    let second = confirm(&v, s, &second, &uuid(), &[]).unwrap();
    assert_eq!(first["leagueName"], "Autumn (copy)");
    assert_eq!(second["leagueName"], "Autumn (copy 2)");
    let p = preview(&v, s, None, &path);
    let op = uuid();
    let named = |name: &str| {
        archive(
            &v,
            s,
            json!({"type":"confirm","previewId":p["previewId"],"operationId":op,"overrides":[],"copyName":name}),
            &path,
        )
    };
    assert!(named("AUTUMN (COPY)").is_err());
    let named_copy = named("Planning draft").unwrap();
    assert_eq!(named("Planning draft").unwrap(), named_copy);
    assert!(named("Different").is_err());
    let dest = named_copy["leagueId"].as_str().unwrap();
    let out = f.0.join("Outgoing.squadlogic");
    export(&v, s, dest, &out);
    let saved = open(&out, PASSPHRASE).unwrap();
    assert_eq!(saved.league_lineage, l["id"]);
    assert_eq!(saved.source.league_name, "Autumn");
    assert!(!serde_json::to_string(&saved)
        .unwrap()
        .contains("Planning draft"));
    drop(v);
    let reopen = f.vault("same-profile");
    let next = reopen.unlock(profile.profile.id, None).unwrap();
    let mut all = act(&reopen, &next.session, json!({"type":"listLeagues"}));
    reopen
        .with_connection(&next.session, |db, actor| {
            alias::decorate(db, actor, "listLeagues", &mut all)
        })
        .unwrap();
    let names: std::collections::BTreeSet<_> = all
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|row| row["displayName"].as_str())
        .collect();
    assert_eq!(
        names,
        std::collections::BTreeSet::from(["Autumn (copy)", "Autumn (copy 2)", "Planning draft"])
    );
}
fn timeline(v: &LocalVault, session: &str, request: Value) -> Result<Value> {
    activity::run(v, session, serde_json::from_value(request).unwrap())
}
#[test]
fn assignment_history_previews_both_teams_and_preserves_other_work_on_stale_or_locked_restore() {
    let f = Fixture::new();
    let v = f.vault("local");
    let owner = v.create("Roster reviewer".into(), None, None).unwrap();
    let s = &owner.session;
    let club = new_league(&v, s, "League");
    let league = club["id"].as_str().unwrap();
    let season = &club["seasonId"];
    register(&v, s, league, "River", 0);
    let initial = read(&v, s, league);
    let p = &initial["players"][0]["id"];
    let div = &initial["divisions"][0]["id"];
    let a = uuid();
    let b = uuid();
    let other = uuid();
    let mut revision = 1;
    let mut write = |mut req: Value| {
        req["leagueId"] = json!(league);
        req["expectedRevision"] = json!(revision);
        req["operationId"] = json!(uuid());
        if req["type"] == "changeTeam" {
            req["seasonId"] = season.clone();
        }
        let r = act(&v, s, req);
        revision = r["revision"].as_i64().unwrap();
        r
    };
    let roster = |first: bool| json!({"type":"saveRoster","divisionId":div,"teams":[{"id":a,"name":"North","locked":false,"playerIds":if first{json!([p])}else{json!([])}},{"id":b,"name":"West","locked":false,"playerIds":if first{json!([])}else{json!([p])}},{"id":other,"name":"South","locked":false,"playerIds":[]} ]});
    write(roster(true));
    write(roster(false));
    let query = json!({"type":"list","leagueId":league,"seasonId":season,"kind":"playerAssignment","entityId":p});
    let entries = timeline(&v, s, query.clone()).unwrap();
    assert_eq!(entries["entries"].as_array().unwrap().len(), 2);
    let entry = entries["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["after"]["teamId"] == b)
        .unwrap();
    assert_eq!(entry["actor"], "Roster reviewer");
    assert_eq!(entry["source"], "Local edit");
    let preview = || {
        timeline(&v,s,json!({"type":"previewRestore","leagueId":league,"seasonId":season,"kind":"playerAssignment","entityId":p,"versionId":entry["versionId"],"side":"before"})).unwrap()
    };
    let stage = preview();
    assert_eq!(stage["changes"].as_array().unwrap().len(), 2);
    let withheld = read(&v, s, league);
    assert_eq!(
        withheld["teams"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == b)
            .unwrap()["playerIds"],
        json!([p])
    );
    write(
        json!({"type":"changeTeam","teamId":other,"edit":{"type":"rename","name":"South revised"}}),
    );
    let confirm = |stage: &Value, op: &str| {
        timeline(
            &v,
            s,
            json!({"type":"confirmRestore","previewId":stage["previewId"],"operationId":op}),
        )
    };
    assert!(confirm(&stage, &uuid()).unwrap_err().starts_with("STALE"));
    write(json!({"type":"changeTeam","teamId":a,"edit":{"type":"lock","locked":true}}));
    assert!(preview()["blockedReason"]
        .as_str()
        .unwrap()
        .contains("North"));
    write(json!({"type":"changeTeam","teamId":a,"edit":{"type":"lock","locked":false}}));
    let retry = preview();
    let op = uuid();
    let done = confirm(&retry, &op).unwrap();
    assert_eq!(done["changed"], 2);
    assert_eq!(confirm(&retry, &op).unwrap(), done);
    let final_state = read(&v, s, league);
    let teams = final_state["teams"].as_array().unwrap();
    assert_eq!(
        teams.iter().find(|t| t["id"] == a).unwrap()["playerIds"],
        json!([p])
    );
    assert_eq!(
        teams.iter().find(|t| t["id"] == b).unwrap()["playerIds"],
        json!([])
    );
    assert_eq!(
        teams.iter().find(|t| t["id"] == other).unwrap()["name"],
        "South revised"
    );
    let current = timeline(&v, s, query).unwrap();
    assert!(current["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["action"] == "restoreLocalVersion" && e["after"]["teamId"] == a));
    let mut wrong =
        json!({"type":"list","leagueId":league,"seasonId":uuid(),"kind":"roster","entityId":a});
    assert!(timeline(&v, s, wrong.clone()).is_err());
    wrong["seasonId"] = season.clone();
    let roster_events = timeline(&v, s, wrong).unwrap();
    assert!(roster_events["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["action"] == "restoreLocalVersion"));
    let team_history = timeline(
        &v,
        s,
        json!({"type":"list","leagueId":league,"seasonId":season,"kind":"roster","entityId":other}),
    )
    .unwrap();
    let renamed = team_history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["action"] == "changeTeam")
        .unwrap();
    let restore_team=timeline(&v,s,json!({"type":"previewRestore","leagueId":league,"seasonId":season,"kind":"roster","entityId":other,"versionId":renamed["versionId"],"side":"before"})).unwrap();
    assert_eq!(restore_team["changes"].as_array().unwrap().len(), 1);
    confirm(&restore_team, &uuid()).unwrap();
    let current = read(&v, s, league);
    assert_eq!(
        current["teams"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == other)
            .unwrap()["name"],
        "South"
    );
    assert_eq!(
        current["teams"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == a)
            .unwrap()["playerIds"],
        json!([p])
    );
    let file = f.file();
    export(&v, s, league, &file);
    let r = f.vault("recipient");
    let rr = r.create("Archive reader".into(), None, None).unwrap();
    let stage = super::tests::preview(&r, &rr.session, None, &file);
    let copy = super::tests::confirm(&r, &rr.session, &stage, &uuid(), &[]).unwrap();
    let restored = read(&r, &rr.session, copy["leagueId"].as_str().unwrap());
    let imported=timeline(&r,&rr.session,json!({"type":"list","leagueId":copy["leagueId"],"seasonId":copy["seasonId"],"kind":"playerAssignment","entityId":restored["players"][0]["id"]})).unwrap();
    let local_team = &restored["teams"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["name"] == "North")
        .unwrap()["id"];
    assert_ne!(local_team, &json!(a));
    let imported_version = imported["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| {
            e["source"] == "Archive-reported activity" && e["action"] == "restoreLocalVersion"
        })
        .unwrap();
    assert_eq!(&imported_version["after"]["teamId"], local_team);
    assert_eq!(
        imported_version["entities"][local_team.as_str().unwrap()]["label"],
        "North"
    );
    assert_eq!(imported["labels"][local_team.as_str().unwrap()], "North");
    assert!(imported["recordedVersionCount"].as_u64().unwrap() > 0);
    assert!(imported["earliestRetainedAt"].is_string());
    assert!(imported["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["source"] == "Archive-reported activity"
            && e["actor"] == "Roster reviewer"
            && e["action"] == "restoreLocalVersion"));
}
struct Fixture(PathBuf);
impl Fixture {
    fn new() -> Self {
        let root = std::env::temp_dir().join(format!("squadlogic-archive-{}", Uuid::new_v4()));
        fs::create_dir(&root).unwrap();
        Self(root)
    }
    fn file(&self) -> PathBuf {
        self.0.join("Transfer.squadlogic")
    }
    fn vault(&self, name: &str) -> LocalVault {
        LocalVault::new(self.0.join(name))
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn act(v: &LocalVault, session: &str, request: Value) -> Value {
    v.with_connection(session, |db, profile| {
        local_domain::dispatch(db, profile, request)
    })
    .unwrap()
}
fn uuid() -> String {
    Uuid::new_v4().to_string()
}
fn new_league(v: &LocalVault, session: &str, name: &str) -> Value {
    act(
        v,
        session,
        json!({"type":"createLeague","operationId":uuid(),"name":name,"seasonName":"Autumn","seasonYear":2026}),
    )
}
fn register(v: &LocalVault, session: &str, league: &str, name: &str, revision: i64) -> Value {
    let rows = json!([{"first_name":name,"last_name":"Example","external_registration_id":"example-one","division_name":"U10","status":"active","natural_age":10}]);
    let preview = act(
        v,
        session,
        json!({"type":"previewRegistrations","leagueId":league,"expectedRevision":revision,"rows":rows}),
    );
    act(
        v,
        session,
        json!({"type":"applyRegistrations","operationId":uuid(),"leagueId":league,"expectedRevision":revision,"rows":rows,"previewToken":preview["previewToken"]}),
    )
}
#[test]
fn a_hosted_evaluation_keeps_measurements_and_the_original_clocks_in_an_independent_league() {
    let f = Fixture::new();
    let origin = f.vault("evaluation-source");
    let admin = origin.create("Source admin".into(), None, None).unwrap();
    let created = new_league(&origin, &admin.session, "Evaluation league");
    let league = created["id"].as_str().unwrap();
    let file = f.file();
    export(&origin, &admin.session, league, &file);
    let source = open(&file, PASSPHRASE).unwrap();
    let measure = uuid();
    let owner = uuid();
    let operation = uuid();
    let record: model::Record = serde_json::from_value(json!({"lineage":operation,"content":{
        "kind":"operationReceipt","season":created["seasonId"],"receipt":{
            "operationKind":"evaluation","source":"hosted","status":"completed",
            "createdAt":"2026-10-01T12:00:03Z","completedAt":"2026-10-01T12:00:02Z","actor":owner,
            "sourceLabel":null,"totalRows":null,"processedRows":null,"counts":{},
            "effectSet":{"kind":"unavailable","reason":"sourceOnly"},"outcome":{
                "kind":"hostedEvaluation","scope":"practice","schedulerRunId":null,
                "startedAt":"2026-10-01T12:00:01Z","updatedAt":"2026-10-01T12:00:03Z","idempotencyKey":null,
                "executionMs":1000,"severity":"none","autoFix":{},"summary":{"seedScore":0,"bestScore":1},
                "input":{"teamCount":2,"slotCount":4,"seed":0},
                "metrics":[{"id":measure,"key":"optimization_best_score","value":1,
                    "thresholds":{"min":0.8,"target":0.95},"createdAt":"2026-10-01T12:00:03Z"}]
            }
        }
    }})).unwrap();
    let mut records = source.records.clone();
    records.push(record.clone());
    let incoming = model::Archive::build(
        source.league_lineage,
        source.source,
        records,
        source.attachments,
        true,
    )
    .unwrap();
    let exchange = f.0.join("Evaluation.squadlogic");
    encryption::encrypt(
        serde_json::to_vec(&incoming).unwrap().as_slice(),
        std::fs::File::create(&exchange).unwrap(),
        PASSPHRASE,
    )
    .unwrap();
    let receiver = f.vault("evaluation-recipient");
    let recipient = receiver
        .create("Receiving admin".into(), None, None)
        .unwrap();
    let p = preview(&receiver, &recipient.session, None, &exchange);
    let saved = confirm(&receiver, &recipient.session, &p, &uuid(), &[]).unwrap();
    let destination = saved["leagueId"].as_str().unwrap();
    let copied = f.0.join("Copied evaluation.squadlogic");
    export(&receiver, &recipient.session, destination, &copied);
    let again = open(&copied, PASSPHRASE).unwrap();
    let recovered = again
        .records
        .iter()
        .find(|r| r.lineage == operation)
        .unwrap();
    assert!(recovered.content == record.content);

    let original = serde_json::to_value(&record.content).unwrap();
    for (path, invalid) in [
        (
            "/receipt/outcome/input",
            json!({"unknownLabel":"unsupported"}),
        ),
        ("/receipt/outcome/metrics/0/thresholds", json!({"other":1})),
        ("/receipt/outcome/startedAt", json!("2026-10-01T12:00:04Z")),
        ("/receipt/source", json!("local")),
    ] {
        let mut content = original.clone();
        *content.pointer_mut(path).unwrap() = invalid;
        let item: model::Content = serde_json::from_value(content).unwrap();
        let model::Content::OperationReceipt { receipt, .. } = item else {
            unreachable!()
        };
        assert!(receipt.validate().is_err(), "{path}");
    }
}

fn archive(v: &LocalVault, session: &str, request: Value, path: &Path) -> Result<Value> {
    let action: Action = serde_json::from_value(request).unwrap();
    run(v, session, action, |_| Ok(Some(path.to_owned().into())))
}
fn export(v: &LocalVault, session: &str, league: &str, path: &Path) -> Value {
    archive(
        v,
        session,
        json!({"type":"export","leagueId":league,"passphrase":PASSPHRASE}),
        path,
    )
    .unwrap()
}
fn preview(v: &LocalVault, session: &str, league: Option<&str>, path: &Path) -> Value {
    archive(v,session,json!({"type":"preview","mode":if league.is_some(){"update"}else{"copy"},"leagueId":league,"passphrase":PASSPHRASE}),path).unwrap()
}
fn confirm(
    v: &LocalVault,
    session: &str,
    p: &Value,
    op: &str,
    overrides: &[Value],
) -> Result<Value> {
    run(v,session,serde_json::from_value(json!({"type":"confirm","previewId":p["previewId"],"operationId":op,"overrides":overrides})).unwrap(),|_|panic!("confirmation reopened the picker"))
}
fn read(v: &LocalVault, session: &str, id: &str) -> Value {
    act(v, session, json!({"type":"readLeague","leagueId":id}))
}

#[test]
fn independent_copies_preserve_scope_membership_lineage_history_and_receive_exact_bytes() {
    let file = Fixture::new();
    let a = file.vault("device-a");
    let first = a
        .create("Origin".into(), Some("123456".into()), None)
        .unwrap();
    let sid = &first.session;
    let original = new_league(&a, sid, "Coastal Example");
    let original_id = original["id"].as_str().unwrap();
    new_league(&a, sid, "Unrelated league");
    register(&a, sid, original_id, "Cedar", 0);
    let input = read(&a, sid, original_id);
    let player = &input["players"][0]["id"];
    let division = &input["divisions"][0]["id"];
    act(
        &a,
        sid,
        json!({"type":"saveRoster","leagueId":original_id,"expectedRevision":1,"operationId":uuid(),"divisionId":division,"teams":[{"id":uuid(),"name":"Herons","locked":false,"playerIds":[player]}],"diagnostics":{"unplaced":[],"playUp":[]}}),
    );
    let p = file.file();
    let saved = export(&a, sid, original_id, &p);
    let encrypted = fs::read(&p).unwrap();
    assert_eq!(saved["sha256"], model::digest(&encrypted));
    assert_eq!(saved["byteLength"], encrypted.len());
    assert!(!encrypted.windows(5).any(|w| w == b"Cedar"));
    let recipient = file.vault("device-b");
    let second = recipient.create("Recipient".into(), None, None).unwrap();
    let s = &second.session;
    let reviewed = preview(&recipient, s, None, &p);
    assert_eq!(reviewed["counts"]["player"], 1);
    assert_eq!(reviewed["counts"]["history"], 3);
    let existing = act(&recipient, s, json!({"type":"listLeagues"}));
    assert_eq!(existing.as_array().unwrap().len(), 0);
    let op = uuid();
    let copied = confirm(&recipient, s, &reviewed, &op, &[]).unwrap();
    let duplicate = confirm(&recipient, s, &reviewed, &op, &[]).unwrap();
    assert_eq!(copied, duplicate);
    let copied_id = copied["leagueId"].as_str().unwrap();
    let restored = read(&recipient, s, copied_id);
    assert_ne!(copied_id, original_id);
    assert_ne!(restored["players"][0]["id"], *player);
    assert_eq!(restored["players"][0]["first_name"], "Cedar");
    assert_eq!(restored["teams"][0]["name"], "Herons");
    assert_eq!(
        restored["teams"][0]["playerIds"][0],
        restored["players"][0]["id"]
    );
    let copy_archive = file.0.join("Reexport.squadlogic");
    export(&recipient, s, copied_id, &copy_archive);
    let data = open(&copy_archive, PASSPHRASE).unwrap();
    assert_eq!(data.league_lineage, original_id);
    assert_eq!(data.counts["history"], 4);
    assert_eq!(data.counts["rosterRun"], 1);
    let same = preview(&a, sid, None, &p);
    let extra = confirm(&a, sid, &same, &uuid(), &[]).unwrap();
    assert_ne!(extra["leagueId"], original_id);
    assert_eq!(
        act(&a, sid, json!({"type":"listLeagues"}))
            .as_array()
            .unwrap()
            .len(),
        3
    );
}

#[test]
fn reviewed_source_edits_refuse_stale_overrides_and_keep_unrelated_leagues() {
    let fixture = Fixture::new();
    let v = fixture.vault("local");
    let a = v.create("Operator".into(), None, None).unwrap();
    let s = &a.session;
    let source = new_league(&v, s, "Original");
    let id = source["id"].as_str().unwrap();
    register(&v, s, id, "River", 0);
    let path = fixture.file();
    export(&v, s, id, &path);
    let p = preview(&v, s, None, &path);
    let copied = confirm(&v, s, &p, &uuid(), &[]).unwrap();
    let dest = copied["leagueId"].as_str().unwrap();
    let other = new_league(&v, s, "Unrelated control");
    register(&v, s, dest, "Local change", 0);
    register(&v, s, id, "Incoming change", 1);
    export(&v, s, id, &path);
    let p = preview(&v, s, Some(dest), &path);
    assert_eq!(p["conflicts"].as_array().unwrap().len(), 1);
    let previous = &p["conflicts"][0];
    assert!(p["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|c| c["id"] == *previous
            && c["fields"]
                .as_array()
                .unwrap()
                .iter()
                .any(|f| f["field"] == "attributes.first_name"
                    && f["before"] == "Local change"
                    && f["incoming"] == "Incoming change")));
    register(&v, s, dest, "A third intervening edit", 1);
    assert!(confirm(&v, s, &p, &uuid(), &[previous.clone()])
        .unwrap_err()
        .starts_with("ARCHIVE_STALE"));
    let fresh = preview(&v, s, Some(dest), &path);
    let overrides = fresh["conflicts"].as_array().unwrap().clone();
    confirm(&v, s, &fresh, &uuid(), &overrides).unwrap();
    assert_eq!(
        read(&v, s, dest)["players"][0]["first_name"],
        "Incoming change"
    );
    assert_eq!(
        read(&v, s, other["id"].as_str().unwrap())["league"]["name"],
        "Unrelated control"
    );
}

#[test]
fn concurrent_edits_to_other_registration_fields_survive_an_explicit_overwrite() {
    let fixture = Fixture::new();
    let vault = fixture.vault("local");
    let identity = vault.create("Operator".into(), None, None).unwrap();
    let session = &identity.session;
    let source = new_league(&vault, session, "Reference");
    let source_id = source["id"].as_str().unwrap();
    register(&vault, session, source_id, "Original", 0);
    let path = fixture.file();
    export(&vault, session, source_id, &path);
    let initial = preview(&vault, session, None, &path);
    let copy = confirm(&vault, session, &initial, &uuid(), &[]).unwrap();
    let target = copy["leagueId"].as_str().unwrap();
    let rows = json!([{"first_name":"Local name","last_name":"Local family","external_registration_id":"example-one","division_name":"U10","status":"active","natural_age":10}]);
    let prepared = act(
        &vault,
        session,
        json!({"type":"previewRegistrations","leagueId":target,"expectedRevision":0,"rows":rows}),
    );
    act(
        &vault,
        session,
        json!({"type":"applyRegistrations","operationId":uuid(),"leagueId":target,"expectedRevision":0,"rows":rows,"previewToken":prepared["previewToken"]}),
    );
    register(&vault, session, source_id, "Remote name", 1);
    export(&vault, session, source_id, &path);
    let update = preview(&vault, session, Some(target), &path);
    assert_eq!(update["conflicts"].as_array().unwrap().len(), 1);
    confirm(
        &vault,
        session,
        &update,
        &uuid(),
        update["conflicts"].as_array().unwrap(),
    )
    .unwrap();
    let changed = read(&vault, session, target);
    assert_eq!(changed["players"][0]["first_name"], "Remote name");
    assert_eq!(changed["players"][0]["last_name"], "Local family");
    let repeat = preview(&vault, session, Some(target), &path);
    assert_eq!(repeat["changes"].as_array().unwrap().len(), 0);
    let equal = confirm(&vault, session, &repeat, &uuid(), &[]).unwrap();
    assert_eq!(equal["revision"], changed["league"]["revision"]);
}

#[test]
fn published_rows_keep_the_original_digest_and_resolve_team_ids_after_transfer() {
    let f = Fixture::new();
    let v = f.vault("published");
    let profile = v.create("Publisher".into(), None, None).unwrap();
    let s = &profile.session;
    let league = new_league(&v, s, "Cup");
    let id = league["id"].as_str().unwrap();
    let season = &league["seasonId"];
    register(&v, s, id, "Example", 0);
    let state = read(&v, s, id);
    let team = "77777777-7777-4777-8777-777777777777";
    act(
        &v,
        s,
        json!({"type":"saveRoster","leagueId":id,"divisionId":state["divisions"][0]["id"],"expectedRevision":1,"operationId":uuid(),
        "teams":[{"id":team,"name":"North","locked":false,"playerIds":[state["players"][0]["id"]]}]}),
    );
    let invoke = |v: &LocalVault, s: &str, q: Value| {
        super::publication::run(v, s, serde_json::from_value(q).unwrap())
    };
    // The digest is from the core publicationDigest, including an astral Unicode character.
    let doc = json!({"version":1,"snapshotId":"cup-opening","label":"Opening schedule","channel":"League office","publishedAt":"2027-09-10T15:30:00",
        "publishedBy":"Supplied display","notes":null,"columns":["Team ID","Team Name","Start","Field"],
        "rows":[{"Team ID":team,"Team Name":"North","Start":"2027-09-11T10:00:00","Field":"\u{1f3df} / Caf\u{e9}"}],"digest":"3741535e2ae3d86f"});
    let request = json!({"type":"record","operationId":uuid(),"leagueId":id,"seasonId":season,"expectedRevision":2,"document":doc});
    let mut invalid = request.clone();
    invalid["document"]["rows"][0]["Start"] = json!("2027-09-12T10:00:00");
    assert!(invoke(&v, s, invalid).unwrap_err().contains("digest"));
    let result = invoke(&v, s, request.clone()).unwrap();
    assert_eq!(result["version"], 1);
    assert_eq!(result["rowCount"], 1);
    assert_eq!(invoke(&v, s, request.clone()).unwrap(), result);
    let mut repeated = request;
    repeated["operationId"] = json!(uuid());
    repeated["expectedRevision"] = result["revision"].clone();
    assert!(invoke(&v, s, repeated)
        .unwrap_err()
        .contains("snapshot name"));
    let park = act(
        &v,
        s,
        json!({"type":"saveFacility","operationId":uuid(),"leagueId":id,"seasonId":season,"expectedRevision":3,"record":{"kind":"location","name":"Test park"}}),
    );
    let field=act(&v,s,json!({"type":"saveFacility","operationId":uuid(),"leagueId":id,"seasonId":season,"expectedRevision":4,
        "record":{"kind":"field","name":"Test field","location_id":park["id"],"supports_halves":false,"active":true,"priority_rating":1}}))["id"].as_str().unwrap().to_owned();
    let mut field_doc = doc.clone();
    field_doc["snapshotId"] = json!("dated-field");
    field_doc["rows"][0]["Field"] = json!(field);
    let document: super::publication::Document = serde_json::from_value(field_doc.clone()).unwrap();
    field_doc["digest"] = json!(document.digest().unwrap());
    let field_receipt=invoke(&v,s,json!({"type":"record","operationId":uuid(),"leagueId":id,"seasonId":season,"expectedRevision":5,"document":field_doc})).unwrap();
    let file = f.file();
    export(&v, s, id, &file);
    drop(v);
    let reopened = f.vault("published");
    let old = reopened.unlock(profile.profile.id.clone(), None).unwrap();
    let source = invoke(
        &reopened,
        &old.session,
        json!({"type":"read","id":result["id"],"leagueId":id,"seasonId":season}),
    )
    .unwrap();
    assert_eq!(source["document"]["publishedBy"], profile.profile.id);
    assert_eq!(source["source"], "local");
    assert_eq!(source["document"]["rows"], doc["rows"]);
    let copied = f.vault("received");
    let other = copied.create("Receiver".into(), None, None).unwrap();
    let r = &other.session;
    let p = preview(&copied, r, None, &file);
    let club = confirm(&copied, r, &p, &uuid(), &[]).unwrap();
    let list = invoke(
        &copied,
        r,
        json!({"type":"list","leagueId":club["leagueId"],"seasonId":club["seasonId"]}),
    )
    .unwrap();
    assert_eq!(list["baselines"].as_array().unwrap().len(), 2);
    let field_row = &list["baselines"][0];
    assert_eq!(field_row["digest"], field_receipt["digest"]);
    let copied_field_baseline=invoke(&copied,r,json!({"type":"read","id":field_row["id"],"leagueId":club["leagueId"],"seasonId":club["seasonId"]})).unwrap();
    let resources = act(
        &copied,
        r,
        json!({"type":"readFacilities","leagueId":club["leagueId"],"seasonId":club["seasonId"]}),
    );
    assert_eq!(
        copied_field_baseline["fieldIdMap"][&field],
        resources["fields"][0]["id"]
    );
    assert_ne!(copied_field_baseline["fieldIdMap"][&field], field);
    assert_eq!(copied_field_baseline["document"]["rows"][0]["Field"], field);
    let row = &list["baselines"][1];
    assert_eq!(row["digest"], result["digest"]);
    assert_ne!(row["id"], result["id"]);
    let res=invoke(&copied,r,json!({"type":"read","leagueId":club["leagueId"],"seasonId":club["seasonId"],"id":row["id"]})).unwrap();
    let new_team = &read(&copied, r, club["leagueId"].as_str().unwrap())["teams"][0]["id"];
    assert_ne!(new_team, &json!(team));
    assert_eq!(&res["teamIdMap"][team], new_team);
    assert_eq!(res["source"], "archive");
    assert_eq!(res["document"], source["document"]);
    assert!(invoke(
        &copied,
        r,
        json!({"type":"read","leagueId":club["leagueId"],"seasonId":uuid(),"id":row["id"]})
    )
    .is_err());
    let again = f.0.join("Published schedule copy.squadlogic");
    export(&copied, r, club["leagueId"].as_str().unwrap(), &again);
    let original = open(&file, PASSPHRASE).unwrap();
    let transferred = open(&again, PASSPHRASE).unwrap();
    // A real historical team may have been removed since publication. A current league or
    // division is never a valid substitute for that team, even with an otherwise valid document.
    let check_reference = |target: &str| {
        let mut rows = original.records.clone();
        let baseline = rows
            .iter_mut()
            .find_map(|r| match &mut r.content {
                super::model::Content::Publication { baseline, .. } => Some(baseline),
                _ => None,
            })
            .unwrap();
        baseline.team_ids.insert(team.to_owned(), target.to_owned());
        super::model::validate_graph(
            &original.league_lineage,
            &original.source.league_name,
            rows.iter().map(|r| (r.lineage.as_str(), &r.content)),
        )
    };
    assert!(check_reference(&original.league_lineage).is_err());
    assert!(check_reference(&uuid()).is_ok());

    assert_eq!(original.counts["publicationBaseline"], 2);
    assert!(original
        .records
        .iter()
        .filter(|row| row.content.kind() == "publicationBaseline")
        .all(|r| transferred.records.contains(r)));
}
#[test]
fn separate_profiles_share_one_canonical_slot_with_a_booked_game_and_keep_enrollment_history() {
    let files = Fixture::new();
    let source = files.vault("source");
    let account = source.create("Club organizer".into(), None, None).unwrap();
    let s = &account.session;
    let created = new_league(&source, s, "Shared Grounds");
    let league = created["id"].as_str().unwrap();
    let origin = &created["seasonId"];
    let write = |season: &Value, mut req: Value| {
        req["leagueId"] = json!(league);
        req["operationId"] = json!(uuid());
        req["expectedRevision"] = read(&source, s, league)["league"]["revision"].clone();
        if req["type"] != "createSeason" {
            req["seasonId"] = season.clone();
        }
        act(&source, s, req)
    };
    let dates = json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":"2026-11-30"}});
    write(origin, dates.clone());
    let loc = write(
        origin,
        json!({"type":"saveFacility","record":{"kind":"location","name":"Central"}}),
    );
    let field = write(
        origin,
        json!({"type":"saveFacility","record":{"kind":"field","name":"West","location_id":loc["id"],"supports_halves":false,"active":true,"priority_rating":1}}),
    );
    let slot = write(
        origin,
        json!({"type":"saveFacility","record":{"kind":"gameSlot","field_id":field["id"],"slot_date":"2026-09-12","start_time":"10:00","end_time":"11:00","week_index":1,"capacity":1}}),
    );
    let late = write(
        origin,
        json!({"type":"createSeason","seasonName":"Fall Tournament","seasonYear":2026}),
    );
    let other = &late["seasonId"];
    let before_sharing = files.0.join("Before-sharing.squadlogic");
    export(&source, s, league, &before_sharing);
    let share = |mode: &str, seasons: Value| {
        let change =
            json!({"kind":"gameSlot","recordId":slot["id"],"mode":mode,"seasonIds":seasons});
        let preview = act(
            &source,
            s,
            json!({"type":"previewAvailabilitySharing","leagueId":league,"seasonId":origin,"expectedRevision":read(&source,s,league)["league"]["revision"],"change":change}),
        );
        write(
            origin,
            json!({"type":"applyAvailabilitySharing","change":change,"previewToken":preview["previewToken"]}),
        )
    };
    share("organization", json!([]));
    share("selected", json!([origin, other]));
    write(other, json!({"type":"setActiveSeason"}));
    write(other, dates);
    let rev = read(&source, s, league)["league"]["revision"]
        .as_i64()
        .unwrap();
    register(&source, s, league, "Finch", rev);
    let live = read(&source, s, league);
    let player = &live["players"][0]["id"];
    write(
        other,
        json!({"type":"setPlayerStatus","playerId":player,"status":"inactive"}),
    );
    write(
        other,
        json!({"type":"setPlayerStatus","playerId":player,"status":"pending"}),
    );
    let division = &live["divisions"][0]["id"];
    let (home, away) = (uuid(), uuid());
    write(
        other,
        json!({"type":"saveRoster","divisionId":division,"teams":[{"id":home,"name":"Blue","locked":false,"playerIds":[]},{"id":away,"name":"Gold","locked":false,"playerIds":[]}]}),
    );
    let game = uuid();
    let review = json!({"kind":"games","assignments":[{"id":game,"homeTeamId":home,"awayTeamId":away,"divisionId":division,"weekIndex":1,"slotId":slot["id"],"start":"2026-09-12T17:00:00Z","end":"2026-09-12T18:00:00Z","published":false,"scored":false}],"unplaced":[],"byes":[],"findings":[]});
    let staged = write(
        other,
        json!({"type":"changeSchedule","edit":{"type":"stage","review":review}}),
    );
    write(
        other,
        json!({"type":"changeSchedule","edit":{"type":"apply","runId":staged["runId"]}}),
    );
    // The administrator closes the pitch after the unscored match was already booked.
    write(
        other,
        json!({"type":"saveFacility","record":{"kind":"blackout","scope":"field","scopeId":field["id"],"blackoutFrom":"2026-09-12","blackoutUntil":"2026-09-12","allDay":true,"reason":"weather"}}),
    );
    let path = files.file();
    export(&source, s, league, &path);
    let received = files.vault("other");
    let r = received
        .create("Receiving organizer".into(), None, None)
        .unwrap();
    let t = &r.session;
    let prepared = preview(&received, t, None, &path);
    let copied = confirm(&received, t, &prepared, &uuid(), &[]).unwrap();
    let dest = copied["leagueId"].as_str().unwrap();
    let listed = act(&received, t, json!({"type":"listSeasons","leagueId":dest}));
    let seasons = listed["seasons"].as_array().unwrap();
    let mut selected = vec![];
    for season in seasons {
        let facilities = act(
            &received,
            t,
            json!({"type":"readFacilities","leagueId":dest,"seasonId":season["id"]}),
        );
        assert_eq!(facilities["gameSlots"].as_array().unwrap().len(), 1);
        selected.push(facilities["gameSlots"][0]["id"].clone());
    }
    assert_eq!(selected.len(), 2);
    assert_eq!(selected[0], selected[1]);
    assert_ne!(selected[0], slot["id"]);
    let sched = act(
        &received,
        t,
        json!({"type":"readSchedule","leagueId":dest,"seasonId":copied["seasonId"]}),
    );
    assert_eq!(sched["games"][0]["slotId"], selected[0]);
    assert_ne!(sched["games"][0]["id"], game);
    let closure_state = act(
        &received,
        t,
        json!({"type":"readFacilities","leagueId":dest,"seasonId":copied["seasonId"]}),
    );
    assert_eq!(closure_state["closures"][0]["reason"], "weather");
    let placement = json!({"type":"changeSchedule","operationId":uuid(),"expectedRevision":copied["revision"],"leagueId":dest,
        "seasonId":copied["seasonId"],"edit":{"type":"moveGame","gameId":sched["games"][0]["id"],"slotId":selected[0]}});
    assert!(received
        .with_connection(t, |db, profile| local_domain::dispatch(
            db, profile, placement
        ))
        .unwrap_err()
        .contains("blackout"));
    assert_eq!(read(&received, t, dest)["players"][0]["status"], "pending");
    let before_update = read(&received, t, dest);
    let earlier = preview(&received, t, Some(dest), &before_sharing);
    let change = earlier["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["kind"] == "gameSlot")
        .unwrap();
    assert!(
        change["blockedReason"]
            .as_str()
            .unwrap()
            .contains("saved fixture"),
        "{change}"
    );
    assert!(
        confirm(&received, t, &earlier, &uuid(), &[change["id"].clone()])
            .unwrap_err()
            .contains("saved fixture")
    );
    assert_eq!(read(&received, t, dest), before_update);
    let again = files.0.join("Second.squadlogic");
    export(&received, t, dest, &again);
    let original = open(&path, PASSPHRASE).unwrap();
    let copied = open(&again, PASSPHRASE).unwrap();
    for row in &original.records {
        let recovered = copied
            .records
            .iter()
            .find(|r| r.lineage == row.lineage)
            .unwrap();
        assert_eq!(
            serde_json::to_value(&recovered.content).unwrap(),
            serde_json::to_value(&row.content).unwrap(),
            "{}",
            row.content.kind()
        );
    }
}
#[test]
fn approved_practice_preferences_staged_shortages_and_removed_rules_survive_independent_transfer() {
    let f = Fixture::new();
    let a = f.vault("rules");
    let owner = a.create("Origin scheduler".into(), None, None).unwrap();
    let s = &owner.session;
    let created = new_league(&a, s, "Tournament rules");
    let league = created["id"].as_str().unwrap();
    let season = &created["seasonId"];
    let write = seasonal_write;
    let pref = |v: &LocalVault, session: &str, id: &str, season: &Value, change: Value| {
        let reviewed = write(
            v,
            session,
            id,
            season,
            json!({"type":"previewPracticePreferences","change":change}),
        );
        write(
            v,
            session,
            id,
            season,
            json!({"type":"applyPracticePreferences","change":change,"previewToken":reviewed["previewToken"]}),
        )
    };
    let input = json!({"kind":"coaches","rows":[{"fullName":"Coach Example","email":"rules@example.test"}]});
    let previewed = write(
        &a,
        s,
        league,
        season,
        json!({"type":"previewPeople","import":input}),
    );
    write(
        &a,
        s,
        league,
        season,
        json!({"type":"applyPeople","import":input,"previewToken":previewed["previewToken"]}),
    );
    let coach = act(
        &a,
        s,
        json!({"type":"readPeople","leagueId":league,"seasonId":season}),
    )["coaches"][0]["id"]
        .clone();
    let division = write(
        &a,
        s,
        league,
        season,
        json!({"type":"createDivision","name":"Green"}),
    )["divisionId"]
        .clone();
    let team = uuid();
    write(
        &a,
        s,
        league,
        season,
        json!({"type":"saveRoster","divisionId":division,"teams":[{"id":team,"name":"Blue","locked":false,"playerIds":[],"leadCoachId":coach}]}),
    );
    write(
        &a,
        s,
        league,
        season,
        json!({"type":"saveSeasonSettings","settings":{"startDate":"2026-08-01","endDate":"2026-11-30","timeZone":"America/Los_Angeles"}}),
    );
    let venue = write(
        &a,
        s,
        league,
        season,
        json!({"type":"saveFacility","record":{"kind":"location","name":"Central park"}}),
    )["id"]
        .clone();
    let rule = uuid();
    pref(
        &a,
        s,
        league,
        season,
        json!({"type":"import","rules":[{"id":rule,"teamId":team,"coachId":coach,"level":"must","venueIds":[venue],"weekdays":["MON"],"effectiveFrom":"2026-09-01"}]}),
    );
    let pending = f.file();
    export(&a, s, league, &pending);
    pref(
        &a,
        s,
        league,
        season,
        json!({"type":"decideMust","id":rule,"decision":"accept"}),
    );
    let findings = json!([{"code":"practice-coach-preference-conflict","teamId":team,"level":"must","rules":[rule],"dimensions":["venue","weekday"]}]);
    let stage = write(
        &a,
        s,
        league,
        season,
        json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"practices","asOf":"2026-09-12","assignments":[],"unplaced":[{"id":uuid(),"teamId":team,"divisionId":division,"reason":"coach-preference","rules":[rule],"dimensions":["venue","weekday"]}],"byes":[],"findings":findings}}}),
    );
    assert!(stage["runId"].is_string());
    let accepted = f.0.join("accepted.squadlogic");
    export(&a, s, league, &accepted);
    let receiver = f.vault("copy");
    let profile = receiver
        .create("Destination reviewer".into(), None, None)
        .unwrap();
    let t = &profile.session;
    let p = preview(&receiver, t, None, &accepted);
    let c = confirm(&receiver, t, &p, &uuid(), &[]).unwrap();
    let l = c["leagueId"].as_str().unwrap();
    let cs = &c["seasonId"];
    let rules = || {
        act(
            &receiver,
            t,
            json!({"type":"readPracticePreferences","leagueId":l,"seasonId":cs}),
        )["rules"]
            .clone()
    };
    let received = rules();
    let rr = &received[0];
    assert_ne!(rr["id"], rule);
    assert_eq!(rr["mustDecision"], "accepted");
    assert_eq!(rr["level"], "must");
    assert_eq!(rr["source"], "import");
    assert_eq!(rr["createdBy"], owner.profile.id);
    assert_eq!(rr["modifiedBy"], owner.profile.id);
    assert_eq!(rr["teamId"], read(&receiver, t, l)["teams"][0]["id"]);
    assert_eq!(
        rr["coachId"],
        act(
            &receiver,
            t,
            json!({"type":"readPeople","leagueId":l,"seasonId":cs})
        )["coaches"][0]["id"]
    );
    assert_eq!(
        rr["venueIds"][0],
        act(
            &receiver,
            t,
            json!({"type":"readFacilities","leagueId":l,"seasonId":cs})
        )["locations"][0]["id"]
    );
    let schedule = act(
        &receiver,
        t,
        json!({"type":"readSchedule","leagueId":l,"seasonId":cs}),
    );
    let stage = &schedule["staged"]["practices"]["review"];
    assert_eq!(stage["asOf"], "2026-09-12");
    assert_eq!(stage["unplaced"][0]["rules"][0], rr["id"]);
    assert_eq!(stage["findings"][0]["rules"][0], rr["id"]);
    let recovered = f.0.join("received.squadlogic");
    export(&receiver, t, l, &recovered);
    let original = open(&accepted, PASSPHRASE).unwrap();
    let again = open(&recovered, PASSPHRASE).unwrap();
    for row in &original.records {
        assert!(
            again
                .records
                .iter()
                .any(|v| v.lineage == row.lineage && v.content == row.content),
            "{}",
            row.content.kind()
        );
    }
    pref(&receiver, t, l, cs, json!({"type":"remove","id":rr["id"]}));
    let old = preview(&receiver, t, Some(l), &pending);
    let changed = old["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["kind"] == "practicePreference")
        .unwrap();
    assert!(changed["blockedReason"]
        .as_str()
        .unwrap()
        .contains("historical"));
    assert!(confirm(&receiver, t, &old, &uuid(), &[changed["id"].clone()]).is_err());
    assert_eq!(rules()[0]["status"], "removed");
    let ground = write(
        &a,
        s,
        league,
        season,
        json!({"type":"saveFacility","record":{"kind":"field","name":"East","location_id":venue,"active":true,"supports_halves":false,"priority_rating":1}}),
    );
    let plan = json!({"kind":"practices","entities":[],"games":[],"practices":[{"row":2,"division":division,"team":team,"field":ground["id"],"day":"tue","startTime":"17:00","endTime":"18:00","capacity":1,"firstDate":"2026-09-01","lastDate":"2026-10-01"}]});
    let file_review = write(
        &a,
        s,
        league,
        season,
        json!({"type":"previewScheduleFile","plan":plan}),
    );
    assert!(file_review["warnings"]
        .as_array()
        .unwrap()
        .iter()
        .any(|w| w["code"] == "accepted-coach-preference-conflict"));
    write(
        &a,
        s,
        league,
        season,
        json!({"type":"applyScheduleFile","plan":plan,"previewToken":file_review["previewToken"],"confirmChanges":true}),
    );
    let output = f.0.join("Practice-file-warning.squadlogic");
    export(&a, s, league, &output);
    let after_file = preview(&receiver, t, None, &output);
    assert_eq!(after_file["counts"]["scheduleFileJob"], 1);
}

fn seasonal_write(
    v: &LocalVault,
    session: &str,
    id: &str,
    season: &Value,
    mut request: Value,
) -> Value {
    request["leagueId"] = json!(id);
    request["seasonId"] = season.clone();
    request["expectedRevision"] = read(v, session, id)["league"]["revision"].clone();
    if !request["type"].as_str().unwrap().starts_with("preview") {
        request["operationId"] = json!(uuid());
    }
    act(v, session, request)
}
#[test]
fn independent_encrypted_copies_keep_actual_dated_occurrences_and_two_distinct_lighting_actors() {
    let f = Fixture::new();
    let a = f.vault("practice-source");
    let origin = a.create("Local coach admin".into(), None, None).unwrap();
    let s = &origin.session;
    let league = new_league(&a, s, "Weeknight league");
    let l = league["id"].as_str().unwrap();
    let se = &league["seasonId"];
    let cmd = |r: Value| seasonal_write(&a, s, l, se, r);
    cmd(
        json!({"type":"saveSeasonSettings","settings":{"startDate":"2026-09-01","endDate":"2026-11-30","timeZone":"America/Los_Angeles"}}),
    );
    let div = cmd(json!({"type":"createDivision","name":"U10"}))["divisionId"].clone();
    let (team, peer) = (uuid(), uuid());
    cmd(
        json!({"type":"saveRoster","divisionId":div,"teams":[{"id":team,"name":"Mondays","locked":false,"playerIds":[]},{"id":peer,"name":"Spares","locked":false,"playerIds":[]}]}),
    );
    let place = cmd(json!({"type":"saveFacility","record":{"kind":"location","name":"Hill Park"}}))
        ["id"]
        .clone();
    let field=cmd(json!({"type":"saveFacility","record":{"kind":"field","name":"East","location_id":place,"active":true,"supports_halves":false,"priority_rating":1}}))["id"].clone();
    let slot = |day: &str| {
        cmd(json!({"type":"saveFacility","record":{"kind":"practiceSlot","day_of_week":day,"field_id":field,"start_time":"16:00","end_time":"17:00","capacity":1}}))["id"].clone()
    };
    let (mon, tue) = (slot("mon"), slot("tue"));
    let (first, second) = (uuid(), uuid());
    let planned = cmd(
        json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"practices","assignments":[{"id":first,"divisionId":div,"teamId":team,"slotId":mon,"firstDate":"2026-09-01","lastDate":"2026-11-30","locked":false}],"unplaced":[{"id":second,"divisionId":div,"teamId":peer,"reason":"no-slot-available"}],"byes":[],"findings":[]}}}),
    );
    cmd(json!({"type":"changeSchedule","edit":{"type":"apply","runId":planned["runId"]}}));
    let change = |v: &LocalVault, session: &str, league: &str, season: &Value, c: Value| {
        let r = seasonal_write(
            v,
            session,
            league,
            season,
            json!({"type":"previewPracticeOverride","change":c}),
        );
        seasonal_write(
            v,
            session,
            league,
            season,
            json!({"type":"applyPracticeOverride","change":c,"previewToken":r["previewToken"]}),
        )
    };
    let action = |c: Value| change(&a, s, l, se, c);
    let relocated = uuid();
    let tbd = uuid();
    let lighting = uuid();
    action(
        json!({"type":"recordException","id":relocated,"practiceId":first,"firstDate":"2026-09-07","lastDate":"2026-09-08","kind":"relocated","slotId":tue}),
    );
    cmd(
        json!({"type":"changeSchedule","edit":{"type":"movePractice","practiceId":second,"slotId":mon,"firstDate":"2026-09-07","lastDate":"2026-09-07","locked":false}}),
    );
    action(
        json!({"type":"recordException","id":tbd,"practiceId":first,"firstDate":"2026-09-14","lastDate":"2026-09-14","kind":"time_tbd","reason":"past-sunset","causeKind":"daylight"}),
    );
    action(
        json!({"type":"requestLighting","id":lighting,"slotId":mon,"firstDate":"2026-09-01","lastDate":"2026-10-31"}),
    );
    let original = f.file();
    export(&a, s, l, &original);
    let dest = f.vault("practice-receiver");
    let second_actor = dest.create("Receiving admin".into(), None, None).unwrap();
    let t = &second_actor.session;
    let p = preview(&dest, t, None, &original);
    let c = confirm(&dest, t, &p, &uuid(), &[]).unwrap();
    let id = c["leagueId"].as_str().unwrap();
    let season = &c["seasonId"];
    let read_schedule = |v: &LocalVault, s: &str, id: &str, se: &Value| {
        act(
            v,
            s,
            json!({"type":"readSchedule","leagueId":id,"seasonId":se}),
        )
    };
    let received = read_schedule(&dest, t, id, season);
    let ex = &received["practiceExceptions"];
    assert_eq!(ex.as_array().unwrap().len(), 2);
    let live = &received["practices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == ex[0]["practiceId"])
        .unwrap();
    assert_eq!(live["teamId"], ex[0]["teamId"]);
    assert_ne!(ex[0]["practiceId"], first);
    assert_ne!(ex[0]["slotId"], tue);
    assert_ne!(ex[0]["slotId"], live["slotId"]);
    assert_eq!(ex[1]["reason"], "past-sunset");
    assert_eq!(ex[1]["createdBy"], origin.profile.id);
    assert_eq!(received["lightingOverrides"][0]["slotId"], live["slotId"]);
    assert_eq!(
        received["lightingOverrides"][0]["requestedBy"],
        origin.profile.id
    );
    let roundtrip = f.0.join("receiving-copy.squadlogic");
    export(&dest, t, id, &roundtrip);
    let archived = open(&original, PASSPHRASE).unwrap();
    let again = open(&roundtrip, PASSPHRASE).unwrap();
    for r in &archived.records {
        assert!(
            again
                .records
                .iter()
                .any(|n| n.lineage == r.lineage && n.content == r.content),
            "{}",
            r.content.kind()
        );
    }
    let req = &received["lightingOverrides"][0]["id"];
    change(
        &dest,
        t,
        id,
        season,
        json!({"type":"decideLighting","id":req,"decision":"approve"}),
    );
    change(
        &dest,
        t,
        id,
        season,
        json!({"type":"withdrawException","id":ex[1]["id"]}),
    );
    let next = f.0.join("approved-lighting.squadlogic");
    export(&dest, t, id, &next);
    let third = f.vault("other-device");
    let administrator = third.create("Backup owner".into(), None, None).unwrap();
    let u = &administrator.session;
    let reviewed = preview(&third, u, None, &next);
    let restored = confirm(&third, u, &reviewed, &uuid(), &[]).unwrap();
    let carried = read_schedule(
        &third,
        u,
        restored["leagueId"].as_str().unwrap(),
        &restored["seasonId"],
    );
    let decision = &carried["lightingOverrides"][0];
    assert_eq!(decision["status"], "approved");
    assert_eq!(decision["requestedBy"], origin.profile.id);
    assert_eq!(decision["decidedBy"], second_actor.profile.id);
    assert_eq!(
        carried["practiceExceptions"][1]["withdrawnBy"],
        second_actor.profile.id
    );
    let update = preview(&a, s, Some(l), &next);
    let conflict = update["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == lighting)
        .unwrap();
    assert!(conflict["blockedReason"]
        .as_str()
        .unwrap()
        .contains("different authorized administrator"));
    assert!(confirm(&a, s, &update, &uuid(), &[conflict["id"].clone()]).is_err());
    assert_eq!(
        read_schedule(&a, s, l, se)["lightingOverrides"][0]["status"],
        "requested"
    );
    // The original file repeats the copy's baseline. The independent withdrawal is kept.
    let unchanged = preview(&dest, t, Some(id), &original);
    assert!(!unchanged["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["id"] == tbd));
    confirm(&dest, t, &unchanged, &uuid(), &[]).unwrap();
    assert_eq!(
        read_schedule(&dest, t, id, season)["practiceExceptions"][1]["withdrawnBy"],
        second_actor.profile.id
    );
    // Both admins independently withdrew the same record. Preserve the recorded local actor.
    action(json!({"type":"withdrawException","id":tbd}));
    let other_withdrawal = f.0.join("origin-withdrawal.squadlogic");
    export(&a, s, l, &other_withdrawal);
    let old = preview(&dest, t, Some(id), &other_withdrawal);
    let stale = old["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == tbd)
        .unwrap();
    assert!(stale["blockedReason"]
        .as_str()
        .unwrap()
        .contains("historical"));
    let mut impossible = open(&original, PASSPHRASE).unwrap();
    let moved = impossible
        .records
        .iter_mut()
        .find(|r| r.lineage == relocated)
        .unwrap();
    let model::Content::PracticeException { data, .. } = &mut moved.content else {
        unreachable!()
    };
    data["firstDate"] = json!("2026-09-09");
    data["lastDate"] = json!("2026-09-10");
    let impossible = model::Archive::build(
        impossible.league_lineage,
        impossible.source,
        impossible.records,
        impossible.attachments,
        true,
    )
    .unwrap();
    let invalid = f.0.join("missing-weekday.squadlogic");
    encryption::encrypt(
        serde_json::to_vec(&impossible).unwrap().as_slice(),
        std::fs::File::create(&invalid).unwrap(),
        PASSPHRASE,
    )
    .unwrap();
    let before = act(&dest, t, json!({"type":"listLeagues"}));
    let staged = preview(&dest, t, None, &invalid);
    let refusal = confirm(&dest, t, &staged, &uuid(), &[]).unwrap_err();
    assert!(refusal.contains("weekday"), "{refusal}");
    assert_eq!(before, act(&dest, t, json!({"type":"listLeagues"})));
}
#[test]
fn portable_ground_metadata_and_retirement_use_the_actual_confirmed_dated_occurrences() {
    let f = Fixture::new();
    let a = f.vault("parks");
    let owner = a.create("Venue owner".into(), None, None).unwrap();
    let s = &owner.session;
    let org = new_league(&a, s, "Park seasons");
    let l = org["id"].as_str().unwrap();
    let se = &org["seasonId"];
    let write = |r: Value| seasonal_write(&a, s, l, se, r);
    write(
        json!({"type":"saveSeasonSettings","settings":{"startDate":"2026-09-01","endDate":"2026-11-30","timeZone":"America/Los_Angeles"}}),
    );
    let div = write(json!({"type":"createDivision","name":"U10"}))["divisionId"].clone();
    let team = uuid();
    write(
        json!({"type":"saveRoster","divisionId":div,"teams":[{"id":team,"name":"United","locked":false,"playerIds":[]}]}),
    );
    let save = |r: Value| write(json!({"type":"saveFacility","record":r}))["id"].clone();
    let loc = save(
        json!({"kind":"location","name":"Park A","address":"80 Example Road","effective_to":"2026-12-30"}),
    );
    let loc2 = save(json!({"kind":"location","name":"Park B"}));
    let mut ground = json!({"kind":"field","name":"East","max_age":"12U","effective_to":"2026-12-01","location_id":loc,"active":true,"supports_halves":false,"priority_rating":1});
    ground["id"] = save(ground.clone());
    let mut peer = ground.clone();
    peer.as_object_mut().unwrap().remove("id");
    peer["location_id"] = loc2.clone();
    peer["name"] = json!("West");
    let field2 = save(peer);
    let slot = |field: &Value, day: &str, label: &str| {
        save(
            json!({"kind":"practiceSlot","day_of_week":day,"field_id":field,"start_time":"16:00","end_time":"17:00","capacity":1,"label":label}),
        )
    };
    let first = slot(&ground["id"], "mon", "Monday group");
    let alt = slot(&field2, "tue", "Tuesday group");
    let fixture = uuid();
    let stage = write(
        json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"practices","assignments":[{"id":fixture,"divisionId":div,"teamId":team,"slotId":first,"firstDate":"2026-09-01","lastDate":"2026-09-29","locked":false}],"unplaced":[],"byes":[],"findings":[]}}}),
    );
    write(json!({"type":"changeSchedule","edit":{"type":"apply","runId":stage["runId"]}}));
    export(&a, s, l, &f.file());
    let b = f.vault("recipient");
    let remote = b.create("Ground manager".into(), None, None).unwrap();
    let t = &remote.session;
    let q = preview(&b, t, None, &f.file());
    let copied = confirm(&b, t, &q, &uuid(), &[]).unwrap();
    let dl = copied["leagueId"].as_str().unwrap();
    let ds = &copied["seasonId"];
    let facilities = || {
        act(
            &b,
            t,
            json!({"type":"readFacilities","leagueId":dl,"seasonId":ds}),
        )
    };
    let first_read = facilities();
    let entry = |r: &Value, key: &str, name: &str, value: &str| {
        r[key]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v[name] == value)
            .unwrap()
            .clone()
    };
    assert_eq!(
        entry(&first_read, "locations", "name", "Park A")["address"],
        "80 Example Road"
    );
    assert_eq!(
        entry(&first_read, "fields", "name", "East")["max_age"],
        "12U"
    );
    assert_eq!(
        entry(&first_read, "practiceSlots", "day_of_week", "mon")["label"],
        "Monday group"
    );
    let old = open(&f.file(), PASSPHRASE).unwrap();
    let old_records = old
        .records
        .into_iter()
        .map(|mut r| {
            if let model::Content::Facility { data, .. } = &mut r.content {
                let shape = data.as_object_mut().unwrap();
                for key in ["address", "effective_to", "label", "max_age"] {
                    shape.remove(key);
                }
                if shape["kind"] == "location" && shape["name"] == "Park A" {
                    shape.insert("name".into(), json!("Renamed in earlier edition"));
                }
            }
            r
        })
        .collect();
    let mut old = model::Archive::build(
        old.league_lineage,
        old.source,
        old_records,
        old.attachments,
        true,
    )
    .unwrap();
    old.schema_version = 11;
    let prior = f.0.join("earlier-edition.squadlogic");
    encryption::encrypt(
        serde_json::to_vec(&old).unwrap().as_slice(),
        std::fs::File::create(&prior).unwrap(),
        PASSPHRASE,
    )
    .unwrap();
    let old_preview = preview(&b, t, Some(dl), &prior);
    confirm(&b, t, &old_preview, &uuid(), &[]).unwrap();
    assert_eq!(
        entry(
            &facilities(),
            "locations",
            "name",
            "Renamed in earlier edition"
        )["address"],
        "80 Example Road"
    );
    let installed = || {
        act(
            &b,
            t,
            json!({"type":"readSchedule","leagueId":dl,"seasonId":ds}),
        )
    };
    let change = json!({"type":"recordException","id":uuid(),"practiceId":fixture,"firstDate":"2026-09-14","lastDate":"2026-09-29","kind":"relocated","slotId":alt});
    let checked = write(json!({"type":"previewPracticeOverride","change":change}));
    write(
        json!({"type":"applyPracticeOverride","change":change,"previewToken":checked["previewToken"]}),
    );
    ground["effective_to"] = json!("2026-09-07");
    save(ground.clone());
    let next = f.0.join("moved-before-retirement.squadlogic");
    export(&a, s, l, &next);
    let bundle = open(&next, PASSPHRASE).unwrap();
    // The destination still uses East after September 7. Remove only the new exception from a
    // synthetic independent source. Its retirement must be refused without moving that practice.
    let rows = bundle
        .records
        .iter()
        .filter(|r| r.content.kind() != "practiceException")
        .cloned()
        .collect();
    let early = model::Archive::build(
        bundle.league_lineage.clone(),
        bundle.source.clone(),
        rows,
        bundle.attachments.clone(),
        true,
    )
    .unwrap();
    let wrong = f.0.join("retire-without-move.squadlogic");
    encryption::encrypt(
        serde_json::to_vec(&early).unwrap().as_slice(),
        std::fs::File::create(&wrong).unwrap(),
        PASSPHRASE,
    )
    .unwrap();
    let refused = preview(&b, t, Some(dl), &wrong);
    let held = refused["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == ground["id"])
        .unwrap();
    assert!(held["blockedReason"]
        .as_str()
        .unwrap()
        .contains("saved practice"));
    assert!(confirm(&b, t, &refused, &uuid(), &[held["id"].clone()]).is_err());
    assert_eq!(
        entry(&facilities(), "fields", "name", "East")["effective_to"],
        "2026-12-01"
    );
    let reviewed = preview(&b, t, Some(dl), &next);
    confirm(&b, t, &reviewed, &uuid(), &[]).unwrap();
    assert_eq!(
        entry(&facilities(), "fields", "name", "East")["effective_to"],
        "2026-09-07"
    );
    assert_eq!(
        installed()["practiceExceptions"][0]["firstDate"],
        "2026-09-14"
    );
}
#[test]
fn terminal_coach_job_preserves_source_file_and_only_undoes_reviewed_current_records_in_its_season()
{
    let f = Fixture::new();
    let a = f.vault("source");
    let admin = a.create("Registrar".into(), None, None).unwrap();
    let s = &admin.session;
    let org = new_league(&a, s, "Club");
    let l = org["id"].as_str().unwrap();
    let season = &org["seasonId"];
    let send = |v: &LocalVault, s: &str, l: &str, se: &Value, mut q: Value| {
        q["leagueId"] = json!(l);
        q["seasonId"] = se.clone();
        q["expectedRevision"] = read(v, s, l)["league"]["revision"].clone();
        if !q["type"].as_str().unwrap().starts_with("preview") {
            q["operationId"] = json!(uuid());
        }
        act(v, s, q)
    };
    let input = json!({"kind":"coaches","rows":[{"fullName":"Preserved One","email":"keep@example.test"},{"fullName":"Remove Two","email":"undo@example.test"}]});
    let q = send(
        &a,
        s,
        l,
        season,
        json!({"type":"previewPeople","import":input}),
    );
    send(
        &a,
        s,
        l,
        season,
        json!({"type":"applyPeople","import":input,"sourceLabel":"crew.xlsx","previewToken":q["previewToken"]}),
    );
    let index = |v: &LocalVault, s: &str, l: &str, se: &Value| {
        archive(
            v,
            s,
            json!({"type":"listTerminalOperations","leagueId":l,"seasonId":se}),
            &f.file(),
        )
        .unwrap()
    };
    let listed = index(&a, s, l, season);
    let row = &listed["receipts"][0];
    assert_eq!(row["sourceLabel"], "crew.xlsx");
    assert_eq!(row["recordedHere"], true);
    assert_eq!(row["counts"]["created"], 2);
    assert_eq!(row["undo"]["available"], true);
    let first_op = row["id"].clone();
    export(&a, s, l, &f.file());
    let dest = f.vault("recipient");
    let user = dest.create("Recipient".into(), None, None).unwrap();
    let t = &user.session;
    let p = preview(&dest, t, None, &f.file());
    let copied = confirm(&dest, t, &p, &uuid(), &[]).unwrap();
    let dl = copied["leagueId"].as_str().unwrap();
    let ds = &copied["seasonId"];
    let copied_job = index(&dest, t, dl, ds)["receipts"][0]["id"].clone();
    assert_ne!(copied_job, first_op);
    let coaches = || {
        act(
            &dest,
            t,
            json!({"type":"readPeople","leagueId":dl,"seasonId":ds}),
        )["coaches"]
            .clone()
    };
    let kept = coaches()
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["email"] == "keep@example.test")
        .unwrap()["id"]
        .clone();
    let division = send(
        &dest,
        t,
        dl,
        ds,
        json!({"type":"createDivision","name":"U10"}),
    )["divisionId"]
        .clone();
    let peek = |v: &LocalVault, s: &str, l: &str, se: &Value, job: &Value| {
        archive(v,s,json!({"type":"previewTerminalUndo","leagueId":l,"seasonId":se,"id":job,"expectedRevision":read(v,s,l)["league"]["revision"]}),&f.file()).unwrap()
    };
    let commit = |v: &LocalVault,
                  s: &str,
                  l: &str,
                  se: &Value,
                  job: &Value,
                  q: &Value,
                  op: &str| {
        archive(
            v,
            s,
            json!({"type":"confirmTerminalUndo","leagueId":l,"seasonId":se,"id":job,"expectedRevision":q["revision"],"previewToken":q["previewToken"],"operationId":op}),
            &f.file(),
        )
    };
    let stale = peek(&dest, t, dl, ds, &copied_job);
    assert_eq!(stale["results"].as_array().unwrap().len(), 2);
    send(
        &dest,
        t,
        dl,
        ds,
        json!({"type":"saveRoster","divisionId":division,"teams":[{"id":uuid(),"name":"North","locked":false,"playerIds":[],"leadCoachId":kept}]}),
    );
    assert!(commit(&dest, t, dl, ds, &copied_job, &stale, &uuid())
        .unwrap_err()
        .contains("STALE"));
    let current = peek(&dest, t, dl, ds, &copied_job);
    assert_eq!(current["labels"][kept.as_str().unwrap()], "Preserved One");
    let blocked = current["results"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["id"] == kept)
        .unwrap();
    assert_eq!(blocked["reason"], "assignedCoach");
    assert_eq!(coaches().as_array().unwrap().len(), 2);
    let op = uuid();
    let actual = commit(&dest, t, dl, ds, &copied_job, &current, &op).unwrap();
    assert_eq!(actual["status"], "partiallyRolledBack");
    assert_eq!(actual["counts"]["blocked"], 1);
    assert_eq!(actual["counts"]["deleted"], 1);
    assert_eq!(
        commit(&dest, t, dl, ds, &copied_job, &current, &op).unwrap(),
        actual
    );
    assert_eq!(coaches().as_array().unwrap().len(), 1);
    assert_eq!(coaches()[0]["id"], kept);
    let remaining = peek(&dest, t, dl, ds, &copied_job);
    assert_eq!(remaining["alreadyUndone"], 1);
    assert_eq!(remaining["canApply"], false);
    let another = new_league(&dest, t, "Other club");
    let absent = archive(
        &dest,
        t,
        json!({"type":"readTerminalOperation","leagueId":another["id"],"seasonId":another["seasonId"],"id":copied_job}),
        &f.file(),
    );
    assert!(absent.is_err());
    assert_eq!(
        index(
            &dest,
            t,
            another["id"].as_str().unwrap(),
            &another["seasonId"]
        )["receipts"],
        json!([])
    );
    let after = f.0.join("partial.squadlogic");
    export(&dest, t, dl, &after);
    let third = f.vault("third");
    let third_user = third.create("Next admin".into(), None, None).unwrap();
    let u = &third_user.session;
    let p = preview(&third, u, None, &after);
    let c = confirm(&third, u, &p, &uuid(), &[]).unwrap();
    let restored = index(&third, u, c["leagueId"].as_str().unwrap(), &c["seasonId"]);
    assert!(restored["receipts"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["status"] == "partiallyRolledBack" && r["counts"]["deleted"] == 1));
    let owned = act(
        &a,
        s,
        json!({"type":"readPeople","leagueId":l,"seasonId":season}),
    );
    assert_eq!(owned["coaches"].as_array().unwrap().len(), 2);
    let source_id = owned["coaches"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["email"] == "undo@example.test")
        .unwrap()["id"]
        .clone();
    let initial = preview(&a, s, Some(l), &after);
    let removed = initial["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["id"] == source_id)
        .unwrap();
    assert_eq!(removed["kind"], "removedCoach");
    assert!(removed["blockedReason"].is_null());
    let newer = json!({"kind":"coaches","rows":[{"fullName":"New working name","email":"undo@example.test"}]});
    let p = send(
        &a,
        s,
        l,
        season,
        json!({"type":"previewPeople","import":newer}),
    );
    send(
        &a,
        s,
        l,
        season,
        json!({"type":"applyPeople","import":newer,"previewToken":p["previewToken"]}),
    );
    assert!(confirm(&a, s, &initial, &uuid(), &[])
        .unwrap_err()
        .contains("STALE"));
    let drift = preview(&a, s, Some(l), &after);
    let held = drift["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["id"] == source_id)
        .unwrap();
    assert!(held["blockedReason"]
        .as_str()
        .unwrap()
        .contains("changed after the import"));
    assert!(confirm(&a, s, &drift, &uuid(), &[source_id]).is_err());
    let original = f.vault("clean-origin");
    let original_user = original.create("Reviewer".into(), None, None).unwrap();
    let o = &original_user.session;
    let initial = preview(&original, o, None, &f.file());
    let candidate = confirm(&original, o, &initial, &uuid(), &[]).unwrap();
    let ol = candidate["leagueId"].as_str().unwrap();
    let matched = preview(&original, o, Some(ol), &after);
    confirm(&original, o, &matched, &uuid(), &[]).unwrap();
    let copied = act(
        &original,
        o,
        json!({"type":"readPeople","leagueId":ol,"seasonId":candidate["seasonId"]}),
    );
    assert_eq!(copied["coaches"].as_array().unwrap().len(), 1);
    assert_eq!(copied["coaches"][0]["email"], "keep@example.test");
}

fn unplaced_fixture_origin(
    archive: &model::Archive,
    game: &model::Record,
    season: &str,
    run: &str,
) {
    let model::Content::Schedule {
        data:
            schedule::Entry::Game {
                division,
                home_team,
                away_team,
                ..
            },
        ..
    } = &game.content
    else {
        panic!("expected a scheduled game")
    };
    let rows = archive
        .records
        .iter()
        .map(|row| (row.lineage.as_str(), &row.content))
        .collect();
    let item = json!({"id":uuid(),"weekIndex":1,"divisionId":division,"homeTeamId":home_team,"awayTeamId":away_team,"reason":"no-slot-available","origin":{"runId":run,"divisionLabel":"U10"}});
    let review = |item: Value| schedule::Entry::Exceptions {
        schedule_kind: "games".into(),
        byes: json!([]),
        unplaced: json!([item]),
    };
    assert!(review(item.clone()).validate(season, &rows).unwrap());
    let mut incompatible = item;
    incompatible["origin"]["runId"] = json!(home_team);
    assert!(
        !review(incompatible).validate(season, &rows).unwrap(),
        "a team cannot supply a scheduler receipt"
    );
}

fn hosted_import_scheduler_receipt_roundtrip(f: &Fixture, source: &model::Archive) {
    use model::{Archive, Content, Record};
    let current = source
        .records
        .iter()
        .find(|r| r.content.kind() == "game")
        .unwrap();
    let Content::Schedule { season, .. } = &current.content else {
        unreachable!()
    };
    let import = source
        .records
        .iter()
        .find(|r| r.content.kind() == "scheduleFileJob")
        .unwrap();
    let run = uuid();
    let spec = json!({"operationKind":"scheduler","source":"hosted","status":"completed","createdAt":"2026-10-01T12:00:00.000003Z","completedAt":"2026-10-01T12:00:00.000002Z","actor":null,"sourceLabel":null,"totalRows":null,"processedRows":null,"counts":{},"effectSet":{"kind":"unavailable","reason":"sourceOnly"},"outcome":{"kind":"schedulerRun","scope":"game","method":"import","seasonSettingsId":season,"startedAt":"2026-10-01T12:00:00.000001Z","updatedAt":"2026-10-01T12:00:00.000003Z","parameters":{"source":"import","importJobId":import.lineage,"arrivePublished":false,"previousRunId":null},"metrics":{},"terminationReason":null,"summary":{"totalAssignments":1,"source":"import"},"warnings":[],"notJudged":["coach-conflict","home-away-imbalance"]}});
    let receipt: operations::Receipt = serde_json::from_value(spec.clone()).unwrap();
    let mut bad = spec.clone();
    bad["outcome"]["scope"] = json!("other");
    assert!(serde_json::from_value::<operations::Receipt>(bad)
        .unwrap()
        .validate()
        .is_err());
    let mut bad = spec;
    bad["outcome"]["parameters"]["unmappedOutput"] = json!("opaque content");
    assert!(serde_json::from_value::<operations::Receipt>(bad).is_err());
    let mut records = source.records.clone();
    records.push(Record {
        lineage: run.clone(),
        content: Content::OperationReceipt {
            season: Some(season.clone()),
            receipt,
        },
    });
    let link = operations::fixture_source_id(&current.lineage);
    records.push(Record {
        lineage: link.clone(),
        content: Content::FixtureSource {
            season: season.clone(),
            fixture: current.lineage.clone(),
            run: run.clone(),
        },
    });
    let incoming = Archive::build(
        source.league_lineage.clone(),
        source.source.clone(),
        records,
        source.attachments.clone(),
        true,
    )
    .unwrap();
    unplaced_fixture_origin(&incoming, current, season, &run);
    older_game_run_transfer(
        f,
        &incoming,
        season,
        &run,
        &current.lineage,
        &import.lineage,
    );
    let path = f.0.join("synthetic-hosted-game.squadlogic");
    encryption::encrypt(
        serde_json::to_vec(&incoming).unwrap().as_slice(),
        std::fs::File::create(&path).unwrap(),
        PASSPHRASE,
    )
    .unwrap();
    let receiver = f.vault("scheduler-receipts");
    let actor = receiver
        .create("Local scorekeeper".into(), None, None)
        .unwrap();
    let s = &actor.session;
    let stage = preview(&receiver, s, None, &path);
    let result = confirm(&receiver, s, &stage, &uuid(), &[]).unwrap();
    let dl = result["leagueId"].as_str().unwrap();
    let se = &result["seasonId"];
    let list = archive(
        &receiver,
        s,
        json!({"type":"listTerminalOperations","leagueId":dl,"seasonId":se}),
        &path,
    )
    .unwrap();
    let receipt = list["receipts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["operationKind"] == "scheduler")
        .unwrap();
    assert_ne!(receipt["id"], run);
    let row = archive(
        &receiver,
        s,
        json!({"type":"readTerminalOperation","leagueId":dl,"seasonId":se,"id":receipt["id"]}),
        &path,
    )
    .unwrap();
    let normal = act(
        &receiver,
        s,
        json!({"type":"readSchedule","leagueId":dl,"seasonId":se}),
    );
    assert_eq!(row["receipt"]["outcome"]["seasonSettingsId"], *se);
    assert_eq!(row["receipt"]["outcome"]["notJudged"][0], "coach-conflict");
    let fixture = normal["games"][0]["id"].as_str().unwrap();
    assert_ne!(fixture, current.lineage);
    let revision = read(&receiver, s, dl)["league"]["revision"].clone();
    act(
        &receiver,
        s,
        json!({"type":"changeSchedule","leagueId":dl,"seasonId":se,"expectedRevision":revision,"operationId":uuid(),"edit":{"type":"scoreGame","gameId":fixture,"homeScore":2,"awayScore":1}}),
    );
    let out = f.0.join("native-scored-hosted-game.squadlogic");
    export(&receiver, s, dl, &out);
    let again = open(&out, PASSPHRASE).unwrap();
    for key in [&link, &run] {
        let before = incoming.records.iter().find(|r| r.lineage == *key).unwrap();
        assert!(again
            .records
            .iter()
            .any(|r| r.lineage == *key && r.content == before.content));
    }
    let scored = again
        .records
        .iter()
        .find(|r| r.lineage == current.lineage)
        .unwrap();
    assert_eq!(
        serde_json::to_value(&scored.content).unwrap()["data"]["score"],
        json!({"homeScore":2,"awayScore":1})
    );
}

#[test]
fn area_retirement_reaches_independent_copy_and_earlier_archive_cannot_clear_it() {
    let f = Fixture::new();
    let v = f.vault("area-source");
    let account = v.create("Site manager".into(), None, None).unwrap();
    let s = &account.session;
    let org = new_league(&v, s, "Academy greens");
    let l = org["id"].as_str().unwrap();
    let se = &org["seasonId"];
    let location = seasonal_write(
        &v,
        s,
        l,
        se,
        json!({"type":"saveFacility","record":{"kind":"location","name":"Hub"}}),
    );
    seasonal_write(
        &v,
        s,
        l,
        se,
        json!({"type":"saveFacility","record":{"kind":"field","name":"Meadow","location_id":location["id"],"active":true,"supports_halves":true,"priority_rating":1}}),
    );
    let sites = act(
        &v,
        s,
        json!({"type":"readFacilities","leagueId":l,"seasonId":se}),
    );
    let half = sites["fieldSubunits"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["label"] == "Half A")
        .unwrap();
    seasonal_write(
        &v,
        s,
        l,
        se,
        json!({"type":"setSubfieldEnd","subfieldId":half["id"],"effectiveTo":"2026-10-31"}),
    );
    export(&v, s, l, &f.file());
    let mut original = open(&f.file(), PASSPHRASE).unwrap();
    assert!(original.schema_version >= 14);
    let b = f.vault("area-destination");
    let account = b.create("Other manager".into(), None, None).unwrap();
    let t = &account.session;
    let contents = preview(&b, t, None, &f.file());
    let ids = confirm(&b, t, &contents, &uuid(), &[]).unwrap();
    let observed = || {
        act(
            &b,
            t,
            json!({"type":"readFacilities","leagueId":ids["leagueId"],"seasonId":ids["seasonId"]}),
        )["fieldSubunits"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["label"] == "Half A")
            .unwrap()
            .clone()
    };
    assert_eq!(observed()["effective_to"], "2026-10-31");
    original.schema_version = 13;
    for r in &mut original.records {
        if let model::Content::Subfield { effective_to, .. } = &mut r.content {
            *effective_to = None;
        }
    }
    let mut original = model::Archive::build(
        original.league_lineage,
        original.source,
        original.records,
        original.attachments,
        true,
    )
    .unwrap();
    original.schema_version = 13;
    let old = f.0.join("Earlier areas.squadlogic");
    encryption::encrypt(
        serde_json::to_vec(&original).unwrap().as_slice(),
        std::fs::File::create(&old).unwrap(),
        PASSPHRASE,
    )
    .unwrap();
    let old_review = preview(&b, t, ids["leagueId"].as_str(), &old);
    assert!(!old_review["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["kind"] == "subfield"));
    seasonal_write(
        &v,
        s,
        l,
        se,
        json!({"type":"setSubfieldEnd","subfieldId":half["id"],"effectiveTo":null}),
    );
    export(&v, s, l, &f.file());
    let update = preview(&b, t, ids["leagueId"].as_str(), &f.file());
    assert!(update["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["kind"] == "subfield"));
    confirm(&b, t, &update, &uuid(), &[]).unwrap();
    assert!(observed()["effective_to"].is_null());
}
#[test]
fn receipt_review_checks_current_shared_membership_on_each_command() {
    let f = Fixture::new();
    let v = f.vault("league-office");
    let b = f.vault("league-office");
    let owner = v.create("Owner".into(), None, None).unwrap();
    let member = b.create("Deputy".into(), None, None).unwrap();
    let s = &owner.session;
    let t = &member.session;
    let league = new_league(&v, s, "Desk");
    let l = league["id"].as_str().unwrap();
    let se = &league["seasonId"];
    register(&v, s, l, "Example", 0);
    let access = |change: &str| {
        let current = v
            .league_action(s, json!({"type":"readLeague","leagueId":l}))
            .unwrap()["league"]["revision"]
            .clone();
        let mut req = json!({"type":"previewLocalAccess","leagueId":l,"profileId":member.profile.id,"expectedRevision":current,"change":change});
        let proof = v.league_action(s, req.clone()).unwrap();
        req["operationId"] = json!(uuid());
        req["type"] = json!("applyLocalAccess");
        req["previewToken"] = proof["previewToken"].clone();
        v.league_action(s, req).unwrap();
    };
    let call = |mut query: Value| {
        query["leagueId"] = json!(l);
        query["seasonId"] = se.clone();
        archive(&b, t, query, &f.file())
    };
    assert!(call(json!({"type":"listTerminalOperations"})).is_err());
    access("grant");
    let index = call(json!({"type":"listTerminalOperations"})).unwrap();
    let receipt = &index["receipts"][0]["id"];
    assert_eq!(
        call(json!({"type":"readTerminalOperation","id":receipt})).unwrap()["receipt"]
            ["operationKind"],
        "registrations"
    );
    access("revoke");
    assert!(call(json!({"type":"readTerminalOperation","id":receipt})).is_err());
    assert!(call(
        json!({"type":"previewTerminalUndo","id":receipt,"expectedRevision":index["revision"]})
    )
    .is_err());
}

#[test]
fn transferred_field_journal_restores_only_matching_facilities_and_preserves_dependent_venues() {
    use model::{Archive, Content, Record};
    let f = Fixture::new();
    let v = f.vault("grounds-admin");
    let user = v.create("Grounds".into(), None, None).unwrap();
    let s = &user.session;
    let org = new_league(&v, s, "Reservable grounds");
    let l = org["id"].as_str().unwrap();
    let se = &org["seasonId"];
    let save = |r: Value| {
        seasonal_write(&v, s, l, se, json!({"type":"saveFacility","record":r}))["id"].clone()
    };
    let unused = save(json!({"kind":"location","name":"Weekend annex"}));
    let retained = save(json!({"kind":"location","name":"Central park"}));
    let updated = save(json!({"kind":"location","name":"Little meadow","address":"2 Field Road"}));
    save(
        json!({"kind":"field","name":"North","location_id":retained,"active":true,"supports_halves":false,"priority_rating":1}),
    );
    let new_field = save(
        json!({"kind":"field","name":"Weekend meadow","location_id":unused,"active":true,"supports_halves":false,"priority_rating":1}),
    );
    let parts = act(
        &v,
        s,
        json!({"type":"readFacilities","leagueId":l,"seasonId":se}),
    )["fieldSubunits"]
        .clone();
    let unit = parts
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["field_id"] == new_field)
        .unwrap()["id"]
        .clone();
    let game = save(
        json!({"kind":"gameSlot","field_id":new_field,"field_subunit_id":unit,"capacity":1,"slot_date":"2026-09-20","start_time":"10:00","end_time":"11:00"}),
    );
    let practice = save(
        json!({"kind":"practiceSlot","field_id":new_field,"field_subunit_id":unit,"capacity":1,"day_of_week":"fri","start_time":"16:00","end_time":"17:00","label":"Friday practice"}),
    );
    export(&v, s, l, &f.file());
    let mut source = open(&f.file(), PASSPHRASE).unwrap();
    let mut changes: Vec<_> = [&unused, &new_field, &game, &practice, &retained, &updated]
        .iter()
        .map(|id| {
            let row = source
                .records
                .iter()
                .find(|r| r.lineage == id.as_str().unwrap())
                .unwrap();
            let Content::Facility { data, .. } = &row.content else {
                panic!("facility")
            };
            let before = if id.as_str() == updated.as_str() {
                let mut old = data.clone();
                old["address"] = json!("1 Field Road");
                Some(old)
            } else {
                None
            };
            json!({"entityId":id,"before":before,"after":data})
        })
        .collect();
    changes.push(json!({"entityId":unit,"before":null,"after":{"kind":"subfield","id":unit,"field_id":new_field,"label":"Full","active":true,"effective_to":null}}));
    let receipt=serde_json::from_value(json!({"operationKind":"fields","source":"hosted","status":"completed","sourceLabel":"park-config.csv","counts":{"created":6,"updated":1},"effectSet":{"kind":"facilities","records":changes},"outcome":{"kind":"import"}})).unwrap();
    source.records.push(Record {
        lineage: uuid(),
        content: Content::OperationReceipt {
            season: Some(se.as_str().unwrap().into()),
            receipt,
        },
    });
    let wire = Archive::build(
        source.league_lineage,
        source.source,
        source.records,
        source.attachments,
        true,
    )
    .unwrap();
    let path = f.0.join("Field report.squadlogic");
    encryption::encrypt(
        serde_json::to_vec(&wire).unwrap().as_slice(),
        fs::File::create(&path).unwrap(),
        PASSPHRASE,
    )
    .unwrap();
    let dest = f.vault("second-ground");
    let admin = dest.create("Receiving editor".into(), None, None).unwrap();
    let t = &admin.session;
    let copied = confirm(&dest, t, &preview(&dest, t, None, &path), &uuid(), &[]).unwrap();
    let dl = copied["leagueId"].as_str().unwrap();
    let ds = &copied["seasonId"];
    let cmd = |mut q: Value| {
        q["leagueId"] = json!(dl);
        q["seasonId"] = ds.clone();
        archive(&dest, t, q, &path)
    };
    let list = cmd(json!({"type":"listTerminalOperations"})).unwrap();
    let key = &list["receipts"][0]["id"];
    let revision = &list["revision"];
    let review =
        cmd(json!({"type":"previewTerminalUndo","id":key,"expectedRevision":revision})).unwrap();
    let rows = || {
        act(
            &dest,
            t,
            json!({"type":"readFacilities","leagueId":dl,"seasonId":ds}),
        )
    };
    assert_eq!(rows()["locations"].as_array().unwrap().len(), 3);
    let expected = |label: &str| {
        review["results"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| review["labels"][r["id"].as_str().unwrap()] == label)
            .unwrap()
            .clone()
    };
    for name in ["Weekend annex", "Weekend meadow", "Full", "Friday practice"] {
        assert_eq!(expected(name)["result"], "deleted", "{name}");
    }
    assert_eq!(expected("Central park")["reason"], "relatedRecords");
    assert_eq!(expected("Little meadow")["result"], "restored");
    let decision = json!({"type":"confirmTerminalUndo","id":key,"expectedRevision":revision,"previewToken":review["previewToken"],"operationId":uuid()});
    let done = cmd(decision.clone()).unwrap();
    assert_eq!(done["status"], "partiallyRolledBack");
    assert_eq!(done, cmd(decision).unwrap());
    let sites = rows();
    assert_eq!(sites["locations"].as_array().unwrap().len(), 2);
    assert_eq!(sites["fields"][0]["name"], "North");
    assert_eq!(
        sites["locations"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["name"] == "Little meadow")
            .unwrap()["address"],
        "1 Field Road"
    );
    let reverted = f.0.join("Returned grounds.squadlogic");
    export(&dest, t, dl, &reverted);
    let returned = open(&reverted, PASSPHRASE).unwrap();
    assert_eq!(returned.counts["removedFacility"], 5);
    let review = preview(&v, s, Some(l), &reverted);
    let selected: Vec<_> = review["changes"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| r["conflict"] == true && r["blockedReason"].is_null())
        .map(|r| r["id"].clone())
        .collect();
    confirm(&v, s, &review, &uuid(), &selected).unwrap();
    let original = act(
        &v,
        s,
        json!({"type":"readFacilities","leagueId":l,"seasonId":se}),
    );
    assert_eq!(original["locations"].as_array().unwrap().len(), 2);
}

#[test]
fn saved_equipment_report_records_the_received_bytes_and_a_retry_never_repicks_the_file() {
    let f = Fixture::new();
    let v = f.vault("report");
    let owner = v.create("Operations desk".into(), None, None).unwrap();
    let s = &owner.session;
    let created = new_league(&v, s, "Sample report league");
    let league = &created["id"];
    let season = &created["seasonId"];
    let case = |revision: i64| json!({"leagueId":league,"seasonId":season,"expectedRevision":revision,"operationId":uuid(),"reportKind":"equipment"});
    let legacy = f.0.join("Unscoped older report.csv");
    let unscoped = crate::local_reports::save(
        &v,
        s,
        "csv".into(),
        "Earlier.csv".into(),
        "Team,Name".into(),
        |_| Ok(Some(legacy.clone().into())),
    )
    .unwrap();
    assert_eq!(unscoped["status"], "saved");
    assert!(unscoped.get("historyId").is_none());
    assert_eq!(fs::read(&legacy).unwrap(), b"Team,Name");
    let first = case(0);
    let bytes = "Item,Quantity\r\nFlags,4\r\n";
    let name = "Equipment.csv";
    let path = f.0.join("Receiving league equipment.csv");
    let save =
        |context: Value,
         content: &str,
         choose: &mut dyn FnMut(FileSelection) -> Result<Option<PickedFile>>| {
            crate::local_reports::save_scoped(
                &v,
                s,
                "csv".into(),
                name.into(),
                content.into(),
                Some(serde_json::from_value(context).unwrap()),
                choose,
            )
        };
    let canceled = save(first.clone(), bytes, &mut |_| Ok(None)).unwrap();
    assert_eq!(canceled["status"], "canceled");
    let log = || {
        archive(
            &v,
            s,
            json!({"type":"listTerminalOperations","leagueId":league,"seasonId":season}),
            &f.file(),
        )
        .unwrap()
    };
    assert!(log()["receipts"].as_array().unwrap().is_empty());
    let saved = save(first.clone(), bytes, &mut |_| Ok(Some(path.clone().into()))).unwrap();
    assert_eq!(saved["fileName"], "Receiving league equipment.csv");
    assert_eq!(saved["revision"], 1);
    assert_eq!(saved["byteLength"], bytes.len());
    assert_eq!(fs::read(&path).unwrap(), bytes.as_bytes());
    assert_eq!(
        saved,
        save(first.clone(), bytes, &mut |_| panic!(
            "a saved receipt should bypass the picker"
        ))
        .unwrap()
    );
    assert!(save(first, "Changed,report", &mut |_| panic!(
        "reused decision opened the picker"
    ))
    .is_err());
    let list = log();
    let row = &list["receipts"][0];
    assert_eq!(row["id"], saved["historyId"]);
    assert_eq!(row["recordedHere"], true);
    let details = archive(
        &v,
        s,
        json!({"type":"readTerminalOperation","leagueId":league,"seasonId":season,"id":row["id"]}),
        &f.file(),
    )
    .unwrap();
    assert_eq!(details["receipt"]["outcome"]["reportKind"], "equipment");
    assert_eq!(details["receipt"]["outcome"]["sha256"], saved["sha256"]);
    assert_eq!(details["undo"]["available"], false);
    export(&v, s, league.as_str().unwrap(), &f.file());
    let b = f.vault("report-receiver");
    let borrower = b.create("Receiver".into(), None, None).unwrap();
    let t = &borrower.session;
    let copy = confirm(&b, t, &preview(&b, t, None, &f.file()), &uuid(), &[]).unwrap();
    let copied=archive(&b,t,json!({"type":"listTerminalOperations","leagueId":copy["leagueId"],"seasonId":copy["seasonId"]}),&f.file()).unwrap();
    assert_eq!(copied["receipts"].as_array().unwrap().len(), 1);
    assert_eq!(copied["receipts"][0]["recordedHere"], false);
    v.with_league(s,league.as_str().unwrap(),|db,_|db.execute_batch("CREATE TRIGGER simulated_full_history BEFORE INSERT ON local_operation_receipts BEGIN SELECT RAISE(ABORT,'synthetic history fault'); END;").map_err(|e|e.to_string())).unwrap();
    let another = f.0.join("Delivered with history warning.csv");
    let landed = save(case(1), bytes, &mut |_| Ok(Some(another.clone().into()))).unwrap();
    assert_eq!(fs::read(&another).unwrap(), bytes.as_bytes());
    assert_eq!(landed["status"], "saved");
    assert!(landed["historyWarning"]
        .as_str()
        .unwrap()
        .contains("Windows saved the file"));
    assert!(landed["historyId"].is_null());
    assert_eq!(log()["revision"], 1);
}

fn older_game_run_transfer(
    f: &Fixture,
    incoming: &model::Archive,
    season: &str,
    first_run: &str,
    first_game: &str,
    import: &str,
) {
    use model::{Archive, Content, Record};
    let record = |key: &str| {
        incoming
            .records
            .iter()
            .find(|r| r.lineage == key)
            .unwrap()
            .content
            .clone()
    };
    let first = record(first_game);
    let Content::Schedule { data: entry, .. } = &first else {
        panic!("game")
    };
    let played = entry.assignment(first_game).unwrap();
    let first_link = operations::fixture_source_id(first_game);
    let new_game = uuid();
    let new_run = uuid();
    let field = match record(played["slotId"].as_str().unwrap()) {
        Content::Facility { data, .. } => data["field_id"].clone(),
        _ => panic!("game slot"),
    };
    let reference = match record(&schedule_files::key_id(first_game)) {
        Content::ScheduleFileKey { external_ref, .. } => external_ref,
        _ => panic!("file key"),
    };
    let historical = json!({"homeTeam":played["homeTeamId"],"awayTeam":played["awayTeamId"],"divisionLabel":"U10","gameSlot":played["slotId"],"slot":played["slotId"],"field":field,
        "week":played["weekIndex"],"start":played["start"],"end":played["end"],"assignmentSource":"manual","externalRef":reference,"importJobId":import,
        "published":played["published"],"publishedAt":null,"publishedBy":null,"createdAt":"2026-09-01T08:00:00Z","updatedAt":"2026-09-06T09:10:00Z","score":null});
    let previous = Content::HistoricalGame {
        original_fixture: None,
        season: season.into(),
        run: first_run.into(),
        data: serde_json::from_value(historical.clone()).unwrap(),
    };
    let mut next = incoming.records.clone();
    next.retain(|r| {
        r.lineage != first_game
            && r.lineage != first_link
            && r.lineage != schedule_files::key_id(first_game)
    });
    next.extend([
        Record {
            lineage: first_game.into(),
            content: previous.clone(),
        },
        Record {
            lineage: new_game.clone(),
            content: first,
        },
        Record {
            lineage: new_run.clone(),
            content: record(first_run),
        },
        Record {
            lineage: operations::fixture_source_id(&new_game),
            content: Content::FixtureSource {
                season: season.into(),
                fixture: new_game.clone(),
                run: new_run.clone(),
            },
        },
    ]);
    let next = Archive::build(
        incoming.league_lineage.clone(),
        incoming.source.clone(),
        next,
        incoming.attachments.clone(),
        true,
    )
    .unwrap();
    let write = |a: &Archive, n: &str| {
        let p = f.0.join(n);
        encryption::encrypt(
            serde_json::to_vec(a).unwrap().as_slice(),
            fs::File::create(&p).unwrap(),
            PASSPHRASE,
        )
        .unwrap();
        p
    };
    let first_path = write(incoming, "First active run.squadlogic");
    let path = write(&next, "Replacement active run.squadlogic");
    let vault = f.vault("past-fixtures");
    let editor = vault.create("Earlier games".into(), None, None).unwrap();
    let s = &editor.session;
    let copy = |p: &Path| confirm(&vault, s, &preview(&vault, s, None, p), &uuid(), &[]).unwrap();
    let fresh = copy(&path);
    let mut scored = historical.clone();
    scored["score"] = json!({"homeScore":3,"awayScore":2,"createdAt":"2026-09-01T23:15:00Z","updatedAt":"2026-09-02T09:30:00Z","updatedBy":uuid(),"scoreRevision":uuid()});
    let mut scored_rows = next.records.clone();
    for r in &mut scored_rows {
        if r.lineage == first_game {
            r.content = Content::HistoricalGame {
                original_fixture: None,
                season: season.into(),
                run: first_run.into(),
                data: serde_json::from_value(scored.clone()).unwrap(),
            };
        }
    }
    let mut with_actor = next.source.clone();
    with_actor.actors.insert(
        scored["score"]["updatedBy"].as_str().unwrap().into(),
        "Original scorekeeper".into(),
    );
    let scored_snapshot = Archive::build(
        next.league_lineage.clone(),
        with_actor,
        scored_rows,
        next.attachments.clone(),
        true,
    )
    .unwrap();
    let scored_path = write(&scored_snapshot, "Former game final score.squadlogic");
    let observer = copy(&scored_path);
    let seen = act(
        &vault,
        s,
        json!({"type":"readSchedule","leagueId":observer["leagueId"],"seasonId":observer["seasonId"]}),
    );
    assert_eq!(seen["games"].as_array().unwrap().len(), 1);
    assert!(seen["games"][0]["score"].is_null());
    let outcome = f.0.join("Historical score received.squadlogic");
    export(&vault, s, observer["leagueId"].as_str().unwrap(), &outcome);
    let out = open(&outcome, PASSPHRASE).unwrap();
    let historic = out
        .records
        .iter()
        .find(|r| r.lineage == first_game)
        .unwrap();
    assert_eq!(
        serde_json::to_value(&historic.content).unwrap()["data"]["score"],
        scored["score"]
    );
    let earlier = copy(&first_path);
    let guarded = copy(&first_path);
    let live = |a: &Value| {
        act(
            &vault,
            s,
            json!({"type":"readSchedule","leagueId":a["leagueId"],"seasonId":a["seasonId"]}),
        )["games"]
            .as_array()
            .unwrap()
            .clone()
    };
    let edit = json!({"type":"changeSchedule","edit":{"type":"scoreGame","gameId":live(&guarded)[0]["id"],"homeScore":2,"awayScore":1}});
    seasonal_write(
        &vault,
        s,
        guarded["leagueId"].as_str().unwrap(),
        &guarded["seasonId"],
        edit,
    );
    let refused = preview(&vault, s, guarded["leagueId"].as_str(), &path);
    assert!(refused["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["kind"] == "historicalGame" && r["blockedReason"].is_string()));
    assert_eq!(live(&guarded)[0]["score"]["homeScore"], 2);
    let former = live(&earlier)[0]["id"].clone();
    let change = preview(&vault, s, earlier["leagueId"].as_str(), &path);
    assert!(change["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["kind"] == "historicalGame"
            && r["action"] == "archive"
            && r["blockedReason"].is_null()));
    confirm(&vault, s, &change, &uuid(), &[]).unwrap();
    assert_ne!(live(&earlier)[0]["id"], former);
    for a in [&fresh, &earlier] {
        assert_eq!(live(a).len(), 1);
        let l = a["leagueId"].as_str().unwrap();
        let se = &a["seasonId"];
        let terminal = |mut q: Value| {
            q["leagueId"] = json!(l);
            q["seasonId"] = se.clone();
            archive(&vault, s, q, &path).unwrap()
        };
        let receipts = terminal(json!({"type":"listTerminalOperations"}));
        let mut found = 0;
        for item in receipts["receipts"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|r| r["operationKind"] == "scheduler")
        {
            let result = terminal(json!({"type":"readTerminalOperation","id":item["id"]}));
            let page =
                terminal(json!({"type":"listHistoricalGames","runId":item["id"],"offset":0}));
            assert_eq!(
                page["games"].as_array().unwrap().len() as u64,
                result["historicalGameCount"].as_u64().unwrap()
            );
            if let Some(one) = page["games"].as_array().unwrap().first() {
                assert_ne!(one["id"], live(a)[0]["id"]);
                assert_eq!(one["homeName"], "Hosts");
                assert_eq!(one["fieldName"], "Park ground");
                assert_eq!(one["game"]["updatedAt"], historical["updatedAt"]);
                assert_eq!(one["game"]["externalRef"], historical["externalRef"]);
                found += 1;
            }
        }
        assert_eq!(found, 1);
        let replay = f.0.join(format!("{}-old-run.squadlogic", l));
        export(&vault, s, l, &replay);
        let reopened = open(&replay, PASSPHRASE).unwrap();
        assert_eq!(reopened.counts["historicalGame"], 1);
        assert_eq!(reopened.counts["game"], 1);
        assert!(reopened
            .records
            .iter()
            .any(|r| r.lineage == first_game && r.content == previous));
    }
    // No active assignment remains in this imported snapshot. A later, explicitly chosen
    // completed run can re-publish the same hosted fixture ID and retain its former receipt.
    let mut only = next.records.clone();
    only.retain(|r| {
        r.lineage != new_game
            && r.lineage != operations::fixture_source_id(&new_game)
            && r.lineage != new_run
    });
    let only = Archive::build(
        next.league_lineage.clone(),
        next.source.clone(),
        only,
        next.attachments.clone(),
        true,
    )
    .unwrap();
    let only_path = write(&only, "Prior games only.squadlogic");
    let inactive = copy(&only_path);
    let dl = inactive["leagueId"].as_str().unwrap();
    assert!(live(&inactive).is_empty());
    let stale = preview(&vault, s, Some(dl), &first_path);
    assert!(stale["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["action"] == "republish" && r["blockedReason"].is_string()));
    let mut promoted = incoming.records.clone();
    let mut receipt = record(first_run);
    if let Content::OperationReceipt { receipt, .. } = &mut receipt {
        receipt.created_at = Some("2026-10-02T12:00:00Z".into());
        receipt.completed_at = Some("2026-10-02T12:01:00Z".into());
        if let operations::Outcome::SchedulerRun(outcome) = &mut receipt.outcome {
            outcome.updated_at = "2026-10-02T12:01:00Z".into();
            outcome.started_at = Some("2026-10-02T12:00:00Z".into());
        }
    }
    promoted.push(Record {
        lineage: new_run.clone(),
        content: receipt,
    });
    for r in &mut promoted {
        if r.lineage == first_link {
            r.content = Content::FixtureSource {
                season: season.into(),
                fixture: first_game.into(),
                run: new_run.clone(),
            };
        }
    }
    let promoted = Archive::build(
        incoming.league_lineage.clone(),
        incoming.source.clone(),
        promoted,
        incoming.attachments.clone(),
        true,
    )
    .unwrap();
    let promoted_path = write(&promoted, "Republished original game.squadlogic");
    let stage = preview(&vault, s, Some(dl), &promoted_path);
    let choice = stage["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["action"] == "republish")
        .unwrap();
    assert!(choice["blockedReason"].is_null());
    assert_eq!(choice["conflict"], true);
    confirm(&vault, s, &stage, &uuid(), &[choice["id"].clone()]).unwrap();
    assert_eq!(live(&inactive).len(), 1);
    let output = f.0.join("Live alongside earlier original.squadlogic");
    export(&vault, s, dl, &output);
    let again = open(&output, PASSPHRASE).unwrap();
    let retained = operations::historical_games::version_id(first_game, first_run);
    assert!(again.records.iter().any(|r|r.lineage==retained && matches!(&r.content,Content::HistoricalGame{original_fixture:Some(id),run,..} if id==first_game && run==first_run)));
    assert!(again
        .records
        .iter()
        .any(|r| r.lineage == first_game && r.content.kind() == "game"));
    let third = copy(&output);
    assert_eq!(live(&third).len(), 1);
    let legacy = copy(&only_path);
    let target = legacy["leagueId"].as_str().unwrap();
    let update = preview(&vault, s, Some(target), &output);
    confirm(&vault, s, &update, &uuid(), &[json!(first_game)]).unwrap();
    assert_eq!(live(&legacy).len(), 1);
    let sent =
        f.0.join("Republished fixture after second update.squadlogic");
    export(&vault, s, target, &sent);
    assert_eq!(open(&sent, PASSPHRASE).unwrap().counts["historicalGame"], 1);
}

#[path = "reviewed_exchanges.rs"]
mod reviewed_exchanges;

// --- Facility documents shared with an organization (owner's decision, 2026-11-29).

/// A permit's metadata, as both a live record and a recorded history image.
/// Its coverage is the venue and field it was issued for: a permit with
/// neither is refused, and every image of one permit names the same pair.
fn permit_metadata(
    id: &str,
    issuer: &str,
    number: Option<&str>,
    scope: (&str, &str),
) -> serde_json::Value {
    json!({"id":id,"issuer":issuer,"permitNumber":number,"validFrom":"2026-01-01","validTo":"2026-12-31",
        "notes":null,"locationIds":[scope.0],"fieldIds":[scope.1]})
}
fn attachment(sha: String, name: &str, size: u64) -> serde_json::Value {
    json!({"name":name,"mime":"application/pdf","byteLength":size,"sha256":sha})
}
/// One permit, the document it has attached now, the document it replaced, and
/// one an earlier archive import recorded. The digests order c < d < e, so a
/// report of them is deterministic.
fn permit_rows() -> (String, Vec<serde_json::Value>) {
    let permit = uuid();
    let (venue, field) = (uuid(), uuid());
    let scope = (venue.as_str(), field.as_str());
    let metadata = permit_metadata(&permit, "City of Riverside", Some("RIV-2026-14"), scope);
    let saved = |sha: String, name: &str| {
        let mut row = metadata.clone();
        row["file"] = attachment(sha, name, 2048);
        row
    };
    let rows = vec![
        json!({"lineage":permit,"content":{"kind":"permit","metadata":metadata,
            "file":attachment("c".repeat(64),"Current.pdf",2048)}}),
        json!({"lineage":uuid(),"content":{"kind":"history","league":uuid(),"actor":uuid(),"revision":4,"occurred":"2026-11-01T00:00:00Z",
            "action":"setFacilityPermitFile","changes":{"before":saved("d".repeat(64),"Replaced.pdf"),"after":saved("c".repeat(64),"Current.pdf")}}}),
        json!({"lineage":uuid(),"content":{"kind":"history","league":uuid(),"actor":uuid(),"revision":5,"occurred":"2026-11-02T00:00:00Z",
            "action":"importLeagueArchive","changes":{"sourceArchive":uuid(),"sourceRevision":1,"mode":"update","applied":1,"kept":0,
            "versions":[{"lineage":permit,
                "before":{"kind":"permit","metadata":permit_metadata(&permit,"City of Riverside",Some("RIV-2026-14"),scope),
                    "file":attachment("e".repeat(64),"Imported.pdf",1024)},
                "after":{"kind":"permit","metadata":permit_metadata(&permit,"City of Riverside",Some("RIV-2026-14"),scope),"file":null}}]}}}),
    ];
    (permit, rows)
}
fn typed_rows(rows: &[serde_json::Value]) -> Vec<super::model::Record> {
    rows.iter()
        .cloned()
        .map(|r| serde_json::from_value(r).unwrap())
        .collect()
}
fn digests(documents: &[serde_json::Value]) -> Vec<String> {
    documents
        .iter()
        .map(|d| d["sha256"].as_str().unwrap().to_owned())
        .collect()
}

#[test]
fn an_upload_sends_the_current_document_and_names_the_earlier_ones_it_keeps() {
    let (permit, rows) = permit_rows();
    let shared = connected::shared_view(&rows).unwrap();
    // Each superseded document is named once, against the permit that held it
    // and with what it is. The document attached now is not among them.
    assert_eq!(
        shared
            .documents
            .iter()
            .map(|d| (
                d["permitLineage"].as_str().unwrap().to_owned(),
                d["sha256"].as_str().unwrap().to_owned(),
                d["name"].as_str().unwrap().to_owned(),
                d["issuer"].as_str().unwrap().to_owned(),
                d["permitNumber"].as_str().unwrap().to_owned(),
                d["byteLength"].as_u64().unwrap()
            ))
            .collect::<Vec<_>>(),
        vec![
            (
                permit.clone(),
                "d".repeat(64),
                "Replaced.pdf".to_owned(),
                "City of Riverside".to_owned(),
                "RIV-2026-14".to_owned(),
                2048
            ),
            (
                permit.clone(),
                "e".repeat(64),
                "Imported.pdf".to_owned(),
                "City of Riverside".to_owned(),
                "RIV-2026-14".to_owned(),
                1024
            ),
        ]
    );
    // The permit record, its own attachment included, is sent unchanged.
    assert_eq!(shared.rows[0], rows[0]);
    // Each history record states which of its documents are not shared,
    // including one a nested archive import recorded.
    assert_eq!(
        shared.rows[1]["content"]["changes"]["offlineDocuments"],
        json!(["d".repeat(64)])
    );
    assert_eq!(
        shared.rows[2]["content"]["changes"]["offlineDocuments"],
        json!(["e".repeat(64)])
    );
    // Only the current attachment's bytes are asked of the organization,
    // while the league still references all three for its encrypted export.
    assert_eq!(
        permits::references(&typed_rows(&shared.rows))
            .unwrap()
            .keys()
            .cloned()
            .collect::<Vec<_>>(),
        vec!["c".repeat(64)]
    );
    assert_eq!(permits::references(&typed_rows(&rows)).unwrap().len(), 3);
    assert_eq!(
        connected::attached_digests(&rows).unwrap(),
        ["c".repeat(64)].into_iter().collect()
    );
}

#[test]
fn a_deleted_permit_and_two_permits_sharing_a_document_name_are_each_identified() {
    let (_, mut rows) = permit_rows();
    let other = uuid();
    let (venue, field) = (uuid(), uuid());
    let metadata = permit_metadata(&other, "Oak Park District", None, (&venue, &field));
    let mut image = metadata.clone();
    // The same file name and size as the first permit's replaced document.
    image["file"] = attachment("f".repeat(64), "Replaced.pdf", 2048);
    rows.push(
        json!({"lineage":uuid(),"content":{"kind":"history","league":uuid(),"actor":uuid(),"revision":6,"occurred":"2026-11-03T00:00:00Z",
            "action":"saveFacilityPermit","changes":{"before":null,"after":image}}}),
    );
    // The second permit has no live record at all: it was deleted, and only
    // its history remains.
    rows.remove(0);
    let shared = connected::shared_view(&rows).unwrap();
    // Nothing is attached now, so every recorded document stays behind, each
    // against its own permit and issuer.
    // The review lists documents permit by permit, and the two permits here
    // have random identities, so the lists are compared without their order.
    let mut found = digests(&shared.documents);
    found.sort();
    assert_eq!(
        found,
        vec![
            "c".repeat(64),
            "d".repeat(64),
            "e".repeat(64),
            "f".repeat(64)
        ]
    );
    let mut by_name: Vec<_> = shared
        .documents
        .iter()
        .filter(|d| d["name"] == json!("Replaced.pdf"))
        .map(|d| d["issuer"].as_str().unwrap())
        .collect();
    by_name.sort();
    assert_eq!(by_name, vec!["City of Riverside", "Oak Park District"]);
    assert!(shared
        .documents
        .iter()
        .any(|d| d["permitLineage"] == json!(other) && d["permitNumber"] == json!(null)));
    // An upload with no current attachment asks the organization for no bytes.
    assert!(permits::references(&typed_rows(&shared.rows))
        .unwrap()
        .is_empty());
}

#[test]
fn a_received_record_does_not_release_bytes_another_record_of_this_league_holds() {
    let (permit, rows) = permit_rows();
    // The organization's copy of the replacement history, which does not hold
    // the replaced document's bytes.
    let received = connected::shared_view(&rows).unwrap().rows[1].clone();
    // The same permit identity and coverage the replacement history recorded.
    let recorded = rows[1]["content"]["changes"]["after"].clone();
    let metadata = permit_metadata(
        &permit,
        "City of Riverside",
        Some("RIV-2026-14"),
        (
            recorded["locationIds"][0].as_str().unwrap(),
            recorded["fieldIds"][0].as_str().unwrap(),
        ),
    );
    let mut attached = metadata.clone();
    attached["file"] = attachment("d".repeat(64), "Replaced.pdf", 2048);
    let mut detached = metadata.clone();
    detached["file"] = json!(null);
    // This league's own, independent history of attaching those same bytes
    // and then removing them. It says nothing about availability.
    let local = json!({"lineage":uuid(),"content":{"kind":"history","league":uuid(),"actor":uuid(),"revision":7,"occurred":"2026-11-04T00:00:00Z",
        "action":"setFacilityPermitFile","changes":{"before":attached,"after":detached}}});
    // Alone, the received record asks only for the document the permit has
    // attached now, which its unmarked image names. The replaced document it
    // marks is not required, which is what lets an organization's own
    // snapshot open.
    assert_eq!(
        permits::references(&typed_rows(&[received.clone()]))
            .unwrap()
            .keys()
            .cloned()
            .collect::<Vec<_>>(),
        vec!["c".repeat(64)]
    );
    // Beside this league's own history of those replaced bytes, they are
    // required again, so an export cannot leave them out.
    assert_eq!(
        permits::references(&typed_rows(&[received, local.clone()]))
            .unwrap()
            .keys()
            .cloned()
            .collect::<Vec<_>>(),
        vec!["c".repeat(64), "d".repeat(64)]
    );
    // The current-only rule still decides what an upload sends.
    let shared = connected::shared_view(&[rows[0].clone(), local]).unwrap();
    assert_eq!(digests(&shared.documents), vec!["d".repeat(64)]);
    assert_eq!(
        permits::references(&typed_rows(&shared.rows))
            .unwrap()
            .keys()
            .cloned()
            .collect::<Vec<_>>(),
        vec!["c".repeat(64)]
    );
}

#[test]
fn the_shared_and_local_copies_of_one_change_compare_equal_both_ways() {
    let (_, rows) = permit_rows();
    let shared = connected::shared_view(&rows).unwrap();
    let local = &rows[1]["content"];
    let organization = &shared.rows[1]["content"];
    assert_ne!(local, organization);
    assert!(connected::same_content(local, organization));
    assert!(connected::same_content(organization, local));
    // A different document in that same history is still a difference.
    for field in ["sha256", "name"] {
        let mut other = organization.clone();
        other["changes"]["before"]["file"][field] = json!("f".repeat(64));
        assert!(!connected::same_content(local, &other), "{field}");
        assert!(!connected::same_content(&other, local), "{field}");
    }
    // So are a different permit identity and a different current attachment.
    let mut moved = organization.clone();
    moved["changes"]["before"]["id"] = json!(uuid());
    assert!(!connected::same_content(local, &moved));
    let mut detached = rows[0]["content"].clone();
    detached["file"] = json!(null);
    assert!(!connected::same_content(&rows[0]["content"], &detached));
    let mut replaced_now = rows[0]["content"].clone();
    replaced_now["file"]["sha256"] = json!("d".repeat(64));
    assert!(!connected::same_content(&rows[0]["content"], &replaced_now));
}

#[test]
fn an_explicit_play_format_and_an_older_unconfigured_division_survive_a_copy() {
    let f = Fixture::new();
    let source = f.vault("format-source");
    let owner = source.create("Origin".into(), None, None).unwrap();
    let league = new_league(&source, &owner.session, "Format round trip");
    let league_id = league["id"].as_str().unwrap();
    let submit = |mut request: Value| {
        request["leagueId"] = json!(league_id);
        request["seasonId"] = league["seasonId"].clone();
        request["expectedRevision"] =
            read(&source, &owner.session, league_id)["league"]["revision"].clone();
        request["operationId"] = json!(uuid());
        act(&source, &owner.session, request)
    };
    let division = submit(json!({"type":"createDivision","name":"Juniors"}))["divisionId"].clone();
    submit(json!({"type":"createDivision","name":"Unconfigured"}));
    submit(
        json!({"type":"saveDivisionRosterLimits","divisionId":division,
        "rosterLimits":{"minRosterSize":5,"targetTeamSize":8,"maxRosterSize":14,"playFormat":"7v7"}}),
    );
    let format_only =
        submit(json!({"type":"createDivision","name":"Format only"}))["divisionId"].clone();
    for format in ["7v7", "7v6"] {
        submit(
            json!({"type":"saveDivisionRosterLimits","divisionId":format_only,"formatOnly":true,
            "rosterLimits":{"minRosterSize":10,"targetTeamSize":12,"maxRosterSize":14,"playFormat":format}}),
        );
    }
    export(&source, &owner.session, league_id, &f.file());
    let copy = f.vault("format-copy");
    let recipient = copy.create("Recipient".into(), None, None).unwrap();
    let reviewed = preview(&copy, &recipient.session, None, &f.file());
    let saved = confirm(&copy, &recipient.session, &reviewed, &uuid(), &[]).unwrap();
    drop(copy);
    let copy = f.vault("format-copy");
    let unlocked = copy.unlock(recipient.profile.id, None).unwrap();
    let restored = read(
        &copy,
        &unlocked.session,
        saved["leagueId"].as_str().unwrap(),
    );
    let divisions = restored["divisions"].as_array().unwrap();
    assert_eq!(divisions.len(), 3);
    let limits_for =
        |name: &str| &divisions.iter().find(|row| row["name"] == name).unwrap()["rosterLimits"];
    assert_eq!(
        limits_for("Juniors"),
        &json!({"minRosterSize":5,"targetTeamSize":8,"maxRosterSize":14,"playFormat":"7v7"})
    );
    assert!(limits_for("Unconfigured").get("playFormat").is_none());
    assert_eq!(limits_for("Format only")["playFormat"], "7v6");
    let again = f.0.join("Recipient.squadlogic");
    export(
        &copy,
        &unlocked.session,
        saved["leagueId"].as_str().unwrap(),
        &again,
    );
    let archive = open(&again, PASSPHRASE).unwrap();
    let rows: Vec<_> = archive.records.iter().map(|r| json!(r)).collect();
    let shared = connected::shared_view(&rows).unwrap();
    let exported = shared
        .rows
        .iter()
        .find(|row| row["content"]["name"] == "Format only")
        .unwrap();
    assert_eq!(
        exported["content"]["rosterLimits"],
        json!({"playFormat":"7v6"})
    );
}

#[test]
fn assigned_division_and_player_history_survive_an_encrypted_copy_and_restart() {
    let f = Fixture::new();
    let source = f.vault("division-source");
    let owner = source.create("Registrar".into(), None, None).unwrap();
    let session = &owner.session;
    let league = new_league(&source, session, "Division assignment");
    let league_id = league["id"].as_str().unwrap();
    let submit = |mut request: Value| {
        request["leagueId"] = json!(league_id);
        request["seasonId"] = league["seasonId"].clone();
        request["expectedRevision"] =
            read(&source, session, league_id)["league"]["revision"].clone();
        if !request["type"].as_str().unwrap().starts_with("preview") {
            request["operationId"] = json!(uuid());
        }
        act(&source, session, request)
    };
    let rows = json!([{"first_name":"Same","last_name":"Player","status":"active","natural_age":8},
                      {"first_name":"Same","last_name":"Player","status":"active","natural_age":10}]);
    let previewed = submit(json!({"type":"previewRegistrations","rows":rows}));
    submit(
        json!({"type":"applyRegistrations","rows":rows,"previewToken":previewed["previewToken"]}),
    );
    let division = submit(json!({"type":"createDivision","name":"U10"}))["divisionId"].clone();
    let by_age = |snap: &Value, age: i64| {
        snap["players"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["natural_age"] == age)
            .unwrap()
            .clone()
    };
    let chosen = by_age(&read(&source, session, league_id), 10)["id"].clone();
    submit(json!({"type":"setPlayerDivision","divisionId":division,"playerId":chosen}));
    let mut event = json!({"action":"player.division_assigned","seasonId":league["seasonId"],"playerId":chosen,"before":null,"after":{"divisionId":division}});
    history::validate_change("setPlayerDivision", &event).unwrap();
    event.as_object_mut().unwrap().remove("before");
    assert!(
        history::validate_change("setPlayerDivision", &event).is_err(),
        "a missing old value must be refused on both sides of a transfer"
    );
    export(&source, session, league_id, &f.file());
    let copy = f.vault("division-copy");
    let recipient = copy
        .create("Receiving registrar".into(), None, None)
        .unwrap();
    let reviewed = preview(&copy, &recipient.session, None, &f.file());
    let saved = confirm(&copy, &recipient.session, &reviewed, &uuid(), &[]).unwrap();
    copy.lock(&recipient.session).unwrap();
    drop(copy);
    let copy = f.vault("division-copy");
    let unlocked = copy.unlock(recipient.profile.id, None).unwrap();
    let restored = read(
        &copy,
        &unlocked.session,
        saved["leagueId"].as_str().unwrap(),
    );
    assert_eq!(restored["players"].as_array().unwrap().len(), 2);
    let selected = by_age(&restored, 10);
    assert!(by_age(&restored, 8)["division_id"].is_null());
    assert_ne!(selected["id"], chosen);
    let dest = &restored["divisions"][0];
    assert_ne!(dest["id"], division);
    assert_eq!(selected["division_id"], dest["id"]);
    let mut query = json!({"type":"list","leagueId":saved["leagueId"],"seasonId":restored["league"]["seasonId"],"kind":"playerAssignment","entityId":selected["id"]});
    let versions = timeline(&copy, &unlocked.session, query.clone()).unwrap();
    let event = versions["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["action"] == "setPlayerDivision")
        .unwrap();
    assert!(event["before"].is_null());
    assert_eq!(event["after"]["divisionId"], dest["id"]);
    assert_eq!(versions["labels"][dest["id"].as_str().unwrap()], "U10");
    query["type"] = json!("previewRestore");
    query["versionId"] = event["versionId"].clone();
    query["side"] = json!("before");
    let refused = timeline(&copy, &unlocked.session, query).unwrap();
    assert!(refused["previewId"].is_null());
    assert!(refused["changes"].as_array().unwrap().is_empty());
    assert!(refused["blockedReason"]
        .as_str()
        .unwrap()
        .contains("registration division"));
}

#[test]
fn renamed_division_reopens_in_an_independent_copy_with_its_previous_import_label() {
    let f = Fixture::new();
    let source = f.vault("division-identity-source");
    let owner = source.create("Registrar".into(), None, None).unwrap();
    let league = new_league(&source, &owner.session, "Division identity");
    let id = league["id"].as_str().unwrap();
    let rows = json!([{"first_name":"Example","last_name":"Player","status":"active","division_name":"U10","external_registration_id":"REG-01"}]);
    let send = |vault: &LocalVault, session: &str, league_id: &str, mut request: Value| {
        let current = read(vault, session, league_id);
        request["leagueId"] = json!(league_id);
        request["seasonId"] = current["league"]["seasonId"].clone();
        request["expectedRevision"] = current["league"]["revision"].clone();
        if !request["type"].as_str().unwrap().starts_with("preview") {
            request["operationId"] = json!(uuid());
        }
        act(vault, session, request)
    };
    let previewed = send(
        &source,
        &owner.session,
        id,
        json!({"type":"previewRegistrations","rows":rows}),
    );
    send(
        &source,
        &owner.session,
        id,
        json!({"type":"applyRegistrations","rows":rows,"previewToken":previewed["previewToken"]}),
    );
    let current = read(&source, &owner.session, id);
    let division = &current["divisions"][0]["id"];
    send(
        &source,
        &owner.session,
        id,
        json!({"type":"renameDivision","divisionId":division,"name":"Falcons","genderPolicy":"coed"}),
    );
    let image = json!({"name":"U10","genderPolicy":null,"importAliases":[]});
    let mut change = json!({"seasonId":league["seasonId"],"divisionId":division,"before":image,"after":{"name":"Falcons","genderPolicy":"coed","importAliases":["U10"]}});
    history::validate_change("renameDivision", &change).unwrap();
    change["before"]
        .as_object_mut()
        .unwrap()
        .remove("genderPolicy");
    assert!(history::validate_change("renameDivision", &change).is_err());
    let original_player = &current["players"][0]["id"];
    send(
        &source,
        &owner.session,
        id,
        json!({"type":"setPlayerAgeException","playerId":original_player,"divisionId":division,"enabled":true}),
    );
    export(&source, &owner.session, id, &f.file());
    let copy = f.vault("division-identity-copy");
    let recipient = copy
        .create("Receiving registrar".into(), None, None)
        .unwrap();
    let reviewed = preview(&copy, &recipient.session, None, &f.file());
    let saved = confirm(&copy, &recipient.session, &reviewed, &uuid(), &[]).unwrap();
    copy.lock(&recipient.session).unwrap();
    drop(copy);
    let copy = f.vault("division-identity-copy");
    let unlocked = copy.unlock(recipient.profile.id, None).unwrap();
    let copied_id = saved["leagueId"].as_str().unwrap();
    let reviewed = send(
        &copy,
        &unlocked.session,
        copied_id,
        json!({"type":"previewRegistrations","rows":rows}),
    );
    send(
        &copy,
        &unlocked.session,
        copied_id,
        json!({"type":"applyRegistrations","rows":rows,"previewToken":reviewed["previewToken"]}),
    );
    let restored = read(&copy, &unlocked.session, copied_id);
    assert_eq!(restored["divisions"].as_array().unwrap().len(), 1);
    let new = &restored["divisions"][0];
    assert_ne!(new["id"], *division);
    assert_eq!(new["name"], "Falcons");
    assert_eq!(new["importAliases"], json!(["U10"]));
    assert_eq!(new["min_age"], 10);
    assert_eq!(new["max_age"], 10);
    assert_eq!(restored["players"].as_array().unwrap().len(), 1);
    assert_eq!(restored["players"][0]["division_id"], new["id"]);
    assert!(
        saved["revision"].as_i64().unwrap()
            >= read(&source, &owner.session, id)["league"]["revision"]
                .as_i64()
                .unwrap()
    );
    let other_player = &restored["players"][0];
    assert_ne!(&other_player["id"], original_player);
    assert_eq!(other_player["ageExceptionDivisionId"], new["id"]);
    send(
        &copy,
        &unlocked.session,
        copied_id,
        json!({"type":"setPlayerAgeException","playerId":other_player["id"],"divisionId":new["id"],"enabled":false}),
    );
    assert!(read(&copy, &unlocked.session, copied_id)["players"][0]
        .get("ageExceptionDivisionId")
        .is_none());
    assert_eq!(
        &read(&source, &owner.session, id)["players"][0]["ageExceptionDivisionId"],
        division
    );
    send(
        &copy,
        &unlocked.session,
        copied_id,
        json!({"type":"renameDivision","divisionId":new["id"],"name":"Hawks","genderPolicy":"coed"}),
    );
    send(
        &source,
        &owner.session,
        id,
        json!({"type":"renameDivision","divisionId":division,"name":"Eagles","genderPolicy":"coed"}),
    );
    let exchange = f.0.join("competing-names.squadlogic");
    export(&source, &owner.session, id, &exchange);
    let update = preview(&copy, &unlocked.session, Some(copied_id), &exchange);
    let overrides = update["conflicts"].as_array().unwrap();
    assert!(!overrides.is_empty());
    confirm(&copy, &unlocked.session, &update, &uuid(), overrides).unwrap();
    let final_state = read(&copy, &unlocked.session, copied_id);
    let record = &final_state["divisions"][0];
    assert_eq!(record["name"], "Eagles");
    for alias in ["U10", "Falcons", "Hawks"] {
        assert!(record["importAliases"]
            .as_array()
            .unwrap()
            .contains(&json!(alias)));
    }
}

#[test]
fn declined_player_keeps_its_age_history_until_overwrite() {
    let files = Fixture::new();
    let source = files.vault("source");
    let destination = files.vault("copy");
    let a = source.create("Registrar A".into(), None, None).unwrap();
    let b = destination
        .create("Registrar B".into(), None, None)
        .unwrap();
    let league = new_league(&source, &a.session, "Youth league");
    let id = league["id"].as_str().unwrap();
    register(&source, &a.session, id, "Example", 0);
    let change = |vault: &LocalVault, session: &str, league: &str, mut command: Value| {
        let current = read(vault, session, league);
        command["leagueId"] = json!(league);
        command["seasonId"] = current["league"]["seasonId"].clone();
        command["expectedRevision"] = current["league"]["revision"].clone();
        command["operationId"] = json!(uuid());
        command["playerId"] = current["players"][0]["id"].clone();
        if command["type"] == "setPlayerAgeException" {
            command["divisionId"] = current["divisions"][0]["id"].clone();
        }
        act(vault, session, command)
    };
    let transfer = files.file();
    export(&source, &a.session, id, &transfer);
    let copy = preview(&destination, &b.session, None, &transfer);
    let saved = confirm(&destination, &b.session, &copy, &uuid(), &[]).unwrap();
    let target = saved["leagueId"].as_str().unwrap();
    change(
        &source,
        &a.session,
        id,
        json!({"type":"setPlayerAgeException","enabled":true}),
    );
    change(
        &source,
        &a.session,
        id,
        json!({"type":"setPlayerStatus","status":"pending"}),
    );
    change(
        &destination,
        &b.session,
        target,
        json!({"type":"setPlayerStatus","status":"inactive"}),
    );
    let edited = files.0.join("edited.squadlogic");
    export(&source, &a.session, id, &edited);
    for overwrite in [false, true] {
        let review = preview(&destination, &b.session, Some(target), &edited);
        let conflicts = review["conflicts"].as_array().unwrap();
        assert!(!conflicts.is_empty());
        confirm(
            &destination,
            &b.session,
            &review,
            &uuid(),
            if overwrite { conflicts } else { &[] },
        )
        .unwrap();
        let player = read(&destination, &b.session, target)["players"][0].clone();
        assert_eq!(player.get("ageExceptionDivisionId").is_some(), overwrite);
        let result = files.0.join(format!("review-{overwrite}.squadlogic"));
        export(&destination, &b.session, target, &result);
        let archive = open(&result, PASSPHRASE).unwrap();
        let events: Vec<_> = archive
            .records
            .iter()
            .filter_map(|row| match &row.content {
                model::Content::History {
                    action, revision, ..
                } if action == "setPlayerAgeException" => Some(*revision),
                _ => None,
            })
            .collect();
        assert_eq!(events.len(), usize::from(overwrite));
        if overwrite {
            let removed = change(
                &destination,
                &b.session,
                target,
                json!({"type":"setPlayerAgeException","enabled":false}),
            );
            assert!(removed["revision"].as_i64().unwrap() > events[0]);
        }
    }
}
