use super::*;
use crate::local_archives::model::Content;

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
    let portable_practices =
        crate::local_archives::schedule::exception_id(season.as_str().unwrap(), "practices");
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
        .any(|row| row.lineage == game && matches!(&row.content, Content::RemovedFixture { schedule_kind, .. } if schedule_kind == "games")));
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
                archive.attachments.clone(),
                true,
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
