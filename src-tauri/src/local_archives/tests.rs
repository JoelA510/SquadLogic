use super::*;
use crate::local_domain;

const PASSPHRASE: &str = "a separate synthetic backup secret";

#[test]
fn a_copied_schedule_preserves_scores_byes_time_tbd_and_can_apply_its_current_staged_practice() {
    verify_schedule_copy(ScheduleCase::Copy);
}

#[test]
fn an_exception_collection_created_after_copy_keeps_the_portable_season_identity() {
    verify_schedule_copy(ScheduleCase::Exceptions);
}

#[test]
fn an_import_cannot_shorten_the_season_past_a_recipient_only_practice() {
    verify_schedule_copy(ScheduleCase::Dates);
}

#[test]
fn regeneration_offers_fixture_removals_and_preserves_protected_destination_games() {
    verify_schedule_copy(ScheduleCase::Removal);
}

#[derive(PartialEq)]
enum ScheduleCase {
    Copy,
    Exceptions,
    Dates,
    Removal,
}

fn verify_schedule_copy(case: ScheduleCase) {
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
    if case == ScheduleCase::Copy {
        return;
    }
    let portable_practices = super::schedule::exception_id(season.as_str().unwrap(), "practices");
    if case == ScheduleCase::Exceptions {
        assert!(received
            .records
            .iter()
            .any(|row| row.lineage == portable_practices));
        let local_missing:Vec<_>=teams.iter().map(|team|json!({"id":uuid(),"teamId":team,"divisionId":division,"reason":"no-slot-available"})).collect();
        let other = write(
            json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"practices","assignments":[],"unplaced":local_missing,"byes":[],"findings":[]}}}),
        );
        write(json!({"type":"changeSchedule","edit":{"type":"apply","runId":other["runId"]}}));
        let incoming = preview(&source, s, Some(league), &again);
        let change = incoming["changes"]
            .as_array()
            .unwrap()
            .iter()
            .find(|row| row["id"] == portable_practices)
            .unwrap();
        assert_eq!(change["action"], "update");
        assert_eq!(change["conflict"], true);
        confirm(&source, s, &incoming, &uuid(), &[]).unwrap();
        let schedule = act(
            &source,
            s,
            json!({"type":"readSchedule","leagueId":league,"seasonId":season}),
        );
        assert_eq!(
            schedule["unplaced"]["practices"].as_array().unwrap().len(),
            3
        );
        return;
    }

    // This date change is valid at the source, where the practice is still just a review.
    let dest = copy["leagueId"].as_str().unwrap();
    let set_end = |end: &str| json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":end}});
    if case == ScheduleCase::Dates {
        write(set_end("2026-11-15"));
        export(&source, s, league, &file);
        let short = preview(&target, t, Some(dest), &file);
        assert!(confirm(&target, t, &short, &uuid(), &[])
            .unwrap_err()
            .contains("exclude a saved practice"));
        assert_eq!(read_schedule(), after);
        return;
    }

    // Local regeneration drops only an ordinary fixture. Its removal travels as a reviewed change.
    write(
        json!({"type":"changeSchedule","edit":{"type":"scoreGame","gameId":game,"homeScore":null,"awayScore":null}}),
    );
    write(
        json!({"type":"changeSchedule","edit":{"type":"publishGame","gameId":game,"published":false}}),
    );
    write(
        json!({"type":"changeSchedule","edit":{"type":"divisionRules","divisionId":division,"practiceOnly":true,"practicesPerWeek":1}}),
    );
    let empty = write(
        json!({"type":"changeSchedule","edit":{"type":"stage","review":{"kind":"games","assignments":[],"unplaced":[],"byes":[],"findings":[]}}}),
    );
    write(json!({"type":"changeSchedule","edit":{"type":"apply","runId":empty["runId"]}}));
    export(&source, s, league, &file);
    let protected = preview(&target, t, Some(dest), &file);
    let removed = protected["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == game)
        .unwrap();
    assert_eq!(removed["action"], "remove");
    assert!(removed["blockedReason"].as_str().unwrap().contains("score"));
    assert!(confirm(&target, t, &protected, &uuid(), &[json!(game)])
        .unwrap_err()
        .starts_with("ARCHIVE_LOCKED"));
    assert_eq!(read_schedule()["games"], after["games"]);
    for edit in [
        json!({"type":"scoreGame","gameId":g["id"],"homeScore":null,"awayScore":null}),
        json!({"type":"publishGame","gameId":g["id"],"published":false}),
    ] {
        act(
            &target,
            t,
            json!({"type":"changeSchedule","operationId":uuid(),"leagueId":dest,"seasonId":copy["seasonId"],"expectedRevision":read_schedule()["revision"],"edit":edit}),
        );
    }
    let allowed = preview(&target, t, Some(dest), &file);
    let cleared = allowed["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == game)
        .unwrap();
    assert!(cleared["blockedReason"].is_null());
    assert_eq!(cleared["conflict"], true);
    confirm(&target, t, &allowed, &uuid(), &[json!(game)]).unwrap();
    assert!(read_schedule()["games"].as_array().unwrap().is_empty());
    assert_eq!(read_schedule()["practices"], after["practices"]);
    export(&target, t, dest, &again);
    let returned = open(&again, PASSPHRASE).unwrap();
    assert!(returned
        .records
        .iter()
        .any(|row| row.lineage == game && row.content.kind() == "removedGame"));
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
        json!({"kind":"field","name":"Grass West","location_id":location["id"],"priority_rating":2,"active":true,"supports_halves":true}),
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
fn archive(v: &LocalVault, session: &str, request: Value, path: &Path) -> Result<Value> {
    let action: Action = serde_json::from_value(request).unwrap();
    run(v, session, action, |_| Ok(Some(path.to_owned())))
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
        json!({"type":"saveRoster","leagueId":original_id,"expectedRevision":1,"operationId":uuid(),"divisionId":division,
            "teams":[{"id":uuid(),"name":"Herons","locked":false,"playerIds":[player]}],
            "diagnostics":{"unplaced":[],"playerFacts":[{"playerId":player,"placement":"in_band","waitlisted":false,"naturalAge":10}],
                "playUp":[{"playerId":player,"kind":"requested-own-division","requested":true,"naturalAge":10,
                    "registeredDivision":division,"playedDivision":division,"heldSeat":false,
                    "ruleDivision":division,"buddyFacts":{"playerId":null,"divisionId":null}}]}}),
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
    assert!(
        copied["revision"].as_i64().unwrap() >= restored["runs"][0]["revision"].as_i64().unwrap()
    );
    let diagnostics = &restored["runs"][0]["diagnostics"];
    assert_eq!(
        diagnostics["playerFacts"][0]["playerId"],
        restored["players"][0]["id"]
    );
    assert_eq!(diagnostics["playerFacts"][0]["naturalAge"], 10);
    assert_eq!(
        diagnostics["playUp"][0]["ruleDivision"],
        restored["divisions"][0]["id"]
    );
    assert_eq!(
        diagnostics["playUp"][0]["buddyInPlayedDivision"],
        Value::Null
    );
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
fn archive_update_ends_the_previous_review_before_adding_a_replacement_in_either_uuid_order() {
    let f = Fixture::new();
    let vault = f.vault("reviews");
    let account = vault.create("Scheduler".into(), None, None).unwrap();
    let s = &account.session;
    let club = new_league(&vault, s, "Review order");
    let league = club["id"].as_str().unwrap();
    register(&vault, s, league, "Example", 0);
    let census = read(&vault, s, league);
    act(
        &vault,
        s,
        json!({"type":"saveRoster","operationId":uuid(),"leagueId":league,"expectedRevision":1,
        "divisionId":census["divisions"][0]["id"],"teams":[{"id":uuid(),"name":"Blue","locked":false,"playerIds":[census["players"][0]["id"]]}]}),
    );
    act(
        &vault,
        s,
        json!({"type":"saveSeasonSettings","operationId":uuid(),"leagueId":league,"seasonId":club["seasonId"],"expectedRevision":2,
        "settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":"2026-11-30"}}),
    );
    let stage = |revision: i64| {
        act(
            &vault,
            s,
            json!({"type":"changeSchedule","operationId":uuid(),"leagueId":league,"seasonId":club["seasonId"],"expectedRevision":revision,
        "edit":{"type":"stage","review":{"kind":"games","assignments":[],"unplaced":[],"byes":[],"findings":[]}}}),
        )
    };
    let path = f.file();
    let first = stage(3);
    export(&vault, s, league, &path);
    let initial = open(&path, PASSPHRASE).unwrap();
    let second = stage(4);
    export(&vault, s, league, &path);
    let update = open(&path, PASSPHRASE).unwrap();
    let ids = [
        "00000000-0000-4000-8000-000000000001",
        "ffffffff-ffff-4fff-8fff-ffffffffffff",
    ];
    for [old, new] in [ids, [ids[1], ids[0]]] {
        let write_order = |archive: &Archive| {
            // The two randomly assigned run UUIDs are the sole variable. Preserve every reference
            // from the two genuine saved reviews, then seal a fresh archive with its real digest.
            let raw = serde_json::to_string(&archive.records)
                .unwrap()
                .replace(first["runId"].as_str().unwrap(), old)
                .replace(second["runId"].as_str().unwrap(), new);
            let records = serde_json::from_str(&raw).unwrap();
            let file = Archive::build(
                archive.league_lineage.clone(),
                archive.source.clone(),
                records,
            )
            .unwrap();
            let bytes = encryption::encode(&file).unwrap();
            encryption::encrypt(bytes.as_slice(), File::create(&path).unwrap(), PASSPHRASE)
                .unwrap();
        };
        write_order(&initial);
        let review = preview(&vault, s, None, &path);
        let copy = confirm(&vault, s, &review, &uuid(), &[]).unwrap();
        let target = copy["leagueId"].as_str().unwrap();
        write_order(&update);
        let review = preview(&vault, s, Some(target), &path);
        confirm(
            &vault,
            s,
            &review,
            &uuid(),
            review["conflicts"].as_array().unwrap(),
        )
        .unwrap();
        export(&vault, s, target, &path);
        let result = open(&path, PASSPHRASE).unwrap();
        for (id, expected) in [(old, "superseded"), (new, "staged")] {
            let run = result.records.iter().find(|r| r.lineage == id).unwrap();
            assert!(
                matches!(&run.content,model::Content::Schedule{data:super::schedule::Entry::Run{status,..},..} if status==expected)
            );
        }
    }
}

#[test]
fn copied_profiles_can_review_a_deliberate_return_to_a_previously_received_name() {
    let f = Fixture::new();
    let a = f.vault("league-a");
    let b = f.vault("league-b");
    let admin = a.create("First operator".into(), None, None).unwrap();
    let peer = b.create("Second operator".into(), None, None).unwrap();
    let sa = &admin.session;
    let sb = &peer.session;
    let club = new_league(&a, sa, "Two administrators");
    let origin = club["id"].as_str().unwrap();
    register(&a, sa, origin, "Example", 0);
    let roster = read(&a, sa, origin);
    let team = uuid();
    act(
        &a,
        sa,
        json!({"type":"saveRoster","operationId":uuid(),"leagueId":origin,"expectedRevision":1,
        "divisionId":roster["divisions"][0]["id"],"teams":[{"id":team,"name":"Original","locked":false,"playerIds":[roster["players"][0]["id"]]}]}),
    );
    let path = f.file();
    export(&a, sa, origin, &path);
    let initial = preview(&b, sb, None, &path);
    let copy = confirm(&b, sb, &initial, &uuid(), &[]).unwrap();
    let dest = copy["leagueId"].as_str().unwrap();
    let rename = |v: &LocalVault, s: &str, l: &str, name: &str| {
        let saved = read(v, s, l);
        act(
            v,
            s,
            json!({"type":"changeTeam","operationId":uuid(),"leagueId":l,"seasonId":saved["league"]["seasonId"],"expectedRevision":saved["league"]["revision"],
          "teamId":saved["teams"][0]["id"],"edit":{"type":"rename","name":name}}),
        );
    };
    let receive = |v: &LocalVault, s: &str, l: &str, expected: &str| {
        let p = preview(v, s, Some(l), &path);
        let row = p["changes"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["kind"] == "team")
            .expect("The returned rename must be reviewed");
        assert!(row["fields"]
            .as_array()
            .unwrap()
            .iter()
            .any(|field| field["field"] == "name" && field["incoming"] == expected));
        confirm(v, s, &p, &uuid(), p["conflicts"].as_array().unwrap()).unwrap();
        assert_eq!(read(v, s, l)["teams"][0]["name"], expected);
    };
    rename(&b, sb, dest, "River");
    export(&b, sb, dest, &path);
    receive(&a, sa, origin, "River");
    rename(&a, sa, origin, "Meadow");
    export(&a, sa, origin, &path);
    receive(&b, sb, dest, "Meadow");
    rename(&b, sb, dest, "River");
    export(&b, sb, dest, &path);
    let decision = preview(&a, sa, Some(origin), &path);
    assert!(decision["conflicts"]
        .as_array()
        .unwrap()
        .contains(&json!(team)));
    assert_eq!(read(&a, sa, origin)["teams"][0]["name"], "Meadow");
    receive(&a, sa, origin, "River");
    assert!(!preview(&a, sa, Some(origin), &path)["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|row| row["kind"] == "team"));
}

#[test]
fn historical_schedule_reviews_validate_the_recorded_snapshot() {
    let id = uuid();
    let mut changes = json!({"sourceArchive":uuid(),"sourceRevision":1,"mode":"update","applied":1,"kept":0,
        "versions":[{"lineage":id,"before":null,"after":{"kind":"schedule","season":uuid(),"data":{
        "entry":"exceptions","scheduleKind":"practices","unplaced":[],"byes":[]}}}]});
    assert!(history::validate_change("importLeagueArchive", &changes).is_ok());
    changes["versions"][0]["after"]["data"]["unplaced"] = json!([{"unrecognized":"synthetic"}]);
    assert!(history::validate_change("importLeagueArchive", &changes).is_err());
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
