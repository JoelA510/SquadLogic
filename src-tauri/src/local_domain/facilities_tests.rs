use super::*;
fn op() -> String {
    Uuid::new_v4().to_string()
}
const PERSON: &str = "8485be83-323c-465b-9ccd-ed282ef42bb4";

#[test]
fn needs_actual_iana_dates_and_reopens_the_same_venue_unknown_lighting_and_utc_game() {
    let dbfile = std::env::temp_dir().join(format!("squadlogic-facility-{}.sqlite", op()));
    let mut db = Connection::open(&dbfile).unwrap();
    migrate(&mut db).unwrap();
    let first = make(&mut db, "Civil time");
    let l = &first["id"];
    let s = &first["seasonId"];
    assert!(
        first["timeZone"].is_null() && first["startDate"].is_null() && first["endDate"].is_null()
    );
    let settings = |zone: &str, rev: i64| json!({"type":"saveSeasonSettings","leagueId":l,"seasonId":s,"expectedRevision":rev,"operationId":op(),"settings":{"timeZone":zone,"startDate":"2026-03-01","endDate":"2026-11-30"}});
    assert!(dispatch(&mut db, PERSON, settings("Not/A_Zone", 0))
        .unwrap_err()
        .starts_with("INVALID"));
    call(&mut db, settings("America/Los_Angeles", 0));
    let v = call(
        &mut db,
        facility(
            l,
            s,
            1,
            json!({"kind":"location","name":"South Park","lighting_available":null}),
        ),
    );
    let f = call(
        &mut db,
        facility(
            l,
            s,
            2,
            json!({"kind":"field","name":"West","location_id":v["id"],"active":true,"supports_halves":false,"priority_rating":1}),
        ),
    );
    let game = |day: &str, time: &str| {
        facility(
            l,
            s,
            3,
            json!({"kind":"gameSlot","field_id":f["id"],"slot_date":day,"start_time":time,"end_time":"03:45","capacity":1}),
        )
    };
    for (day, time) in [
        ("2026-03-08", "02:30"),
        ("2026-11-01", "01:30"),
        ("2026-02-28", "02:00"),
    ] {
        assert!(dispatch(&mut db, PERSON, game(day, time))
            .unwrap_err()
            .starts_with("INVALID"));
    }
    let saved = call(&mut db, game("2026-03-15", "03:00"));
    drop(db);
    let mut db = Connection::open(&dbfile).unwrap();
    migrate(&mut db).unwrap();
    let after = read(&mut db, l, s);
    assert_eq!(after["locations"][0]["lighting_available"], Value::Null);
    assert_eq!(after["gameSlots"][0]["id"], saved["id"]);
    assert_eq!(after["gameSlots"][0]["start"], "2026-03-15T10:00:00Z");
    assert_eq!(after["gameSlots"][0]["end"], "2026-03-15T10:45:00Z");
    let mut short = settings("America/Los_Angeles", 4);
    short["settings"]["startDate"] = json!("2026-03-16");
    assert!(dispatch(&mut db, PERSON, short)
        .unwrap_err()
        .starts_with("INVALID"));
    assert_eq!(read(&mut db, l, s), after);
    let mut band = json!({"type":"saveDivisionAgeBand","operationId":op(),"leagueId":l,"seasonId":s,"expectedRevision":4,"divisionId":op(),"band":{"minAge":8,"maxAge":10,"genderPolicy":"girls","birthdateStart":"2016-01-01","birthdateEnd":"2018-12-31"}});
    assert!(dispatch(&mut db, PERSON, band.clone())
        .unwrap_err()
        .starts_with("NOT_FOUND"));
    // Set the eligibility window before importing players: natural ages are fixed at import.
    call(
        &mut db,
        json!({"type":"createDivision","leagueId":l,"seasonId":s,"expectedRevision":4,"operationId":op(),"name":"Juniors"}),
    );
    let opened =
        |db: &mut Connection| call(db, json!({"type":"readLeague","leagueId":l,"seasonId":s}));
    band["divisionId"] = opened(&mut db)["divisions"][0]["id"].clone();
    band["expectedRevision"] = json!(5);
    let mut reversed = band.clone();
    reversed["band"]["minAge"] = json!(11);
    assert!(dispatch(&mut db, PERSON, reversed)
        .unwrap_err()
        .starts_with("INVALID"));
    call(&mut db, band);
    let snapshot = opened(&mut db);
    assert_eq!(snapshot["divisions"][0]["birthdate_start"], "2016-01-01");
    assert_eq!(snapshot["divisions"][0]["gender_policy"], "girls");
    assert_eq!(snapshot["league"]["startDate"], "2026-03-01");
    assert_eq!(snapshot["league"]["timeZone"], "America/Los_Angeles");
    drop(db);
    std::fs::remove_file(dbfile).unwrap();
}

#[test]
fn blackout_notes_match_identity_shapes_and_common_facility_abbreviations() {
    for sample in [
        "r@example.test",
        "https://example.test",
        "sample.org",
        "(555) 555-0100",
        "01234",
        "S.R.F.C.",
        "e\u{0308}",
        "Динамо",
        "U.S.F.C.",
    ] {
        assert!(blackout_note::validate(sample).is_err(), "{sample}");
    }
    for sample in [
        "Rain after 6 p.m.",
        "Maintenance, e.g. mowing",
        "Ends at 5 a.m.",
    ] {
        assert!(blackout_note::validate(sample).is_ok(), "{sample}");
    }
}
fn call(db: &mut Connection, request: Value) -> Value {
    dispatch(db, PERSON, request).unwrap()
}
fn make(db: &mut Connection, name: &str) -> Value {
    call(
        db,
        json!({"type":"createLeague","operationId":op(),"name":name,"seasonName":"Autumn","seasonYear":2026}),
    )
}
fn facility(league: &Value, season: &Value, rev: i64, record: Value) -> Value {
    json!({"type":"saveFacility","operationId":op(),"leagueId":league,"seasonId":season,"expectedRevision":rev,"record":record})
}
fn read(db: &mut Connection, league: &Value, season: &Value) -> Value {
    call(
        db,
        json!({"type":"readFacilities","leagueId":league,"seasonId":season}),
    )
}

#[test]
fn share_grounds_across_seasons_without_mixing_slots_closures_or_history() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let summary = make(&mut db, "Local example");
    let l = &summary["id"];
    let a = &summary["seasonId"];
    let venue = facility(
        l,
        a,
        0,
        json!({"kind":"location","name":"North Park","lighting_available":false,"latitude":37.5,"longitude":-122.1}),
    );
    let v = call(&mut db, venue.clone());
    assert_eq!(call(&mut db, venue), v);
    let field = call(
        &mut db,
        facility(
            l,
            a,
            1,
            json!({"kind":"field","location_id":v["id"],"name":"West","active":true,"priority_rating":1,"supports_halves":true,"surface_type":"Grass","size":"7v7"}),
        ),
    );
    let draft = read(&mut db, l, a);
    let units = draft["fieldSubunits"].as_array().unwrap();
    assert_eq!(units.len(), 3);
    let half = units.iter().find(|u| u["label"] == "Half A").unwrap();
    let practice = json!({"kind":"practiceSlot","field_id":field["id"],"day_of_week":"sat","start_time":"09:00","end_time":"10:00","valid_from":"2026-09-01","valid_until":"2026-11-30","capacity":2,"field_subunit_id":half["id"]});
    let game = json!({"kind":"gameSlot","field_id":field["id"],"slot_date":"2026-10-10","start_time":"11:30","end_time":"12:30","capacity":1,"week_index":3});
    call(&mut db, facility(l, a, 2, practice.clone()));
    call(&mut db, facility(l, a, 3, game.clone()));
    let identifying = facility(
        l,
        a,
        4,
        json!({"kind":"blackout","scope":"location","scopeId":v["id"],"blackoutFrom":"2026-10-10","blackoutUntil":"2026-10-11","allDay":true,"reason":"other","note":"Contact helper@example.test"}),
    );
    assert!(dispatch(&mut db, PERSON, identifying)
        .unwrap_err()
        .starts_with("INVALID"));
    assert_eq!(read(&mut db, l, a)["closures"], json!([]));
    let closure = call(
        &mut db,
        facility(
            l,
            a,
            4,
            json!({"kind":"blackout","scope":"location","scopeId":v["id"],"blackoutFrom":"2026-10-10","blackoutUntil":"2026-10-11","allDay":true,"reason":"weather","note":null}),
        ),
    );
    let fall = read(&mut db, l, a);
    assert_eq!(fall["practiceSlots"][0]["field_subunit_id"], half["id"]);
    assert_eq!(fall["gameSlots"][0]["week_index"], 3);
    assert_eq!(fall["closures"][0]["reason"], "weather");
    let new = call(
        &mut db,
        json!({"type":"createSeason","leagueId":l,"expectedRevision":5,"seasonName":"Spring","seasonYear":2027,"operationId":op()}),
    );
    let b = &new["seasonId"];
    let list = call(&mut db, json!({"type":"listSeasons","leagueId":l}));
    assert_eq!(list["seasons"].as_array().unwrap().len(), 2);
    assert_eq!(list["activeSeasonId"], *a);
    call(
        &mut db,
        json!({"type":"setActiveSeason","leagueId":l,"seasonId":b,"expectedRevision":6,"operationId":op()}),
    );
    let spring = read(&mut db, l, b);
    assert_eq!(spring["locations"], fall["locations"]);
    assert_eq!(spring["fields"], fall["fields"]);
    assert_eq!(spring["fieldSubunits"], fall["fieldSubunits"]);
    assert_eq!(spring["practiceSlots"], json!([]));
    assert_eq!(spring["gameSlots"], json!([]));
    assert_eq!(spring["closures"], json!([]));
    assert!(
        dispatch(&mut db, PERSON, facility(l, a, 7, practice.clone()))
            .unwrap_err()
            .starts_with("STALE")
    );
    let mut wrong = practice.clone();
    wrong["id"] = fall["practiceSlots"][0]["id"].clone();
    assert!(dispatch(&mut db, PERSON, facility(l, b, 7, wrong))
        .unwrap_err()
        .starts_with("NOT_FOUND"));
    assert!(dispatch(&mut db,PERSON,json!({"type":"removeBlackout","leagueId":l,"seasonId":b,"expectedRevision":7,"operationId":op(),"blackoutId":closure["id"]})).unwrap_err().starts_with("NOT_FOUND"));
    let mut broken = game;
    broken["slot_date"] = json!("2026-02-29");
    assert!(dispatch(&mut db, PERSON, facility(l, b, 7, broken))
        .unwrap_err()
        .starts_with("INVALID"));
    let mut half_removed = fall["fields"][0].clone();
    half_removed["supports_halves"] = json!(false);
    assert!(dispatch(&mut db, PERSON, facility(l, b, 7, half_removed))
        .unwrap_err()
        .starts_with("CONFLICT"));
    let other = make(&mut db, "Other league");
    assert!(dispatch(
        &mut db,
        PERSON,
        facility(&other["id"], &other["seasonId"], 0, practice)
    )
    .unwrap_err()
    .starts_with("NOT_FOUND"));
    assert!(dispatch(
        &mut db,
        PERSON,
        json!({"type":"readLeague","leagueId":other["id"],"seasonId":a})
    )
    .unwrap_err()
    .starts_with("NOT_FOUND"));
    assert_eq!(
        call(
            &mut db,
            json!({"type":"readLeague","leagueId":l,"seasonId":a})
        )["league"]["seasonId"],
        *a
    );
    call(
        &mut db,
        json!({"type":"setActiveSeason","leagueId":l,"seasonId":a,"expectedRevision":7,"operationId":op()}),
    );
    let delete = json!({"type":"removeBlackout","leagueId":l,"seasonId":a,"expectedRevision":8,"blackoutId":closure["id"],"operationId":op()});
    let removed = call(&mut db, delete.clone());
    assert_eq!(call(&mut db, delete), removed);
    assert_eq!(read(&mut db, l, a)["closures"], json!([]));
    let changes: String = db
        .query_row(
            "SELECT changes FROM local_league_changes WHERE league_id=? AND revision=9",
            [l.as_str().unwrap()],
            |r| r.get(0),
        )
        .unwrap();
    let details: Value = serde_json::from_str(&changes).unwrap();
    assert_eq!(details["before"]["id"], closure["id"]);
    assert_eq!(details["after"], Value::Null);
}

#[test]
fn field_equipment_survives_older_forms_and_keeps_existing_game_availability_intact() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = make(&mut db, "Equipment");
    let (l, s) = (&league["id"], &league["seasonId"]);
    let venue = call(
        &mut db,
        facility(
            l,
            s,
            0,
            json!({"kind":"location","name":"Park","lighting_available":false}),
        ),
    );
    let mut record = json!({"kind":"field","name":"South","location_id":venue["id"],"supports_halves":false,"priority_rating":1,"active":true});
    let saved = call(&mut db, facility(l, s, 1, record.clone()));
    assert!(read(&mut db, l, s)["fields"][0].get("equipment").is_none());
    record["id"] = saved["id"].clone();
    record["equipment"] = json!("practice_only");
    call(&mut db, facility(l, s, 2, record.clone()));
    record.as_object_mut().unwrap().remove("equipment");
    record["name"] = json!("North");
    call(&mut db, facility(l, s, 3, record.clone()));
    assert_eq!(
        read(&mut db, l, s)["fields"][0]["equipment"],
        "practice_only"
    );
    let game = json!({"kind":"gameSlot","field_id":saved["id"],"slot_date":"2027-04-03","start_time":"09:00","end_time":"10:00","capacity":1});
    assert!(dispatch(&mut db, PERSON, facility(l, s, 4, game.clone()))
        .unwrap_err()
        .contains("practice-only equipment"));
    record["equipment"] = json!("game");
    call(&mut db, facility(l, s, 4, record.clone()));
    let slot = call(&mut db, facility(l, s, 5, game));
    record["equipment"] = json!("practice_only");
    assert!(dispatch(&mut db, PERSON, facility(l, s, 6, record))
        .unwrap_err()
        .contains("game availability"));
    let final_state = read(&mut db, l, s);
    assert_eq!(final_state["gameSlots"][0]["id"], slot["id"]);
    assert_eq!(final_state["fields"][0]["equipment"], "game");
}

#[test]
fn weekly_template_previews_without_writes_and_replays_one_atomic_batch_with_row_history() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = make(&mut db, "Weekly fields");
    let (l, s) = (&league["id"], &league["seasonId"]);
    let venue = op();
    let field = op();
    let slot = op();
    let edits = json!([
        {"line":2,"newId":venue,"record":{"kind":"location","name":"Park","lighting_available":true}},
        {"line":2,"newId":field,"record":{"kind":"field","name":"East","location_id":venue,"active":true,"priority_rating":1,"supports_halves":false,"equipment":"practice_only"}},
        {"line":2,"newId":slot,"record":{"kind":"practiceSlot","field_id":field,"start_time":"09:00","end_time":"10:00","capacity":1,"day_of_week":"mon"}}]);
    let mut request = json!({"type":"previewFieldTemplate","leagueId":l,"seasonId":s,"expectedRevision":0,"edits":edits});
    let mut bad = request.clone();
    bad["edits"][2]["record"] = json!({"kind":"gameSlot","field_id":field,"slot_date":"2027-09-04","start_time":"09:00","end_time":"10:00","capacity":1});
    let rejected = call(&mut db, bad);
    assert_eq!(rejected["blocked"][0]["line"], 2);
    assert!(rejected["previewToken"].is_null());
    let preview = call(&mut db, request.clone());
    assert!(preview["blocked"].as_array().unwrap().is_empty());
    assert!(read(&mut db, l, s)["locations"]
        .as_array()
        .unwrap()
        .is_empty());
    request["type"] = json!("applyFieldTemplate");
    request["operationId"] = json!(op());
    request["previewToken"] = preview["previewToken"].clone();
    let mut changed = request.clone();
    changed["edits"][1]["record"]["name"] = json!("West");
    assert!(dispatch(&mut db, PERSON, changed)
        .unwrap_err()
        .contains("Review it again"));
    let receipt = call(&mut db, request.clone());
    assert_eq!(receipt, json!({"revision":3,"applied":3}));
    assert_eq!(call(&mut db, request.clone()), receipt);
    request["operationId"] = json!(op());
    assert!(dispatch(&mut db, PERSON, request)
        .unwrap_err()
        .starts_with("STALE"));
    let saved = read(&mut db, l, s);
    assert_eq!(saved["fields"][0]["id"], field);
    assert_eq!(saved["practiceSlots"][0]["field_id"], field);
    let count:i64=db.query_row("SELECT count(*) FROM local_league_changes WHERE league_id=? AND json_extract(request,'$.type')='saveFacility'",[l.as_str().unwrap()],|r|r.get(0)).unwrap();
    assert_eq!(count, 3);
}

#[test]
fn weekly_template_keeps_existing_names_windows_and_retirement_dates() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = make(&mut db, "Protected grounds");
    let (l, s) = (&league["id"], &league["seasonId"]);
    let venue = json!({"kind":"location","name":"Park","lighting_available":true,"effective_to":"2027-10-01"});
    let park = call(&mut db, facility(l, s, 0, venue.clone()));
    let ground = call(
        &mut db,
        facility(
            l,
            s,
            1,
            json!({"kind":"field","name":"North","location_id":park["id"],"supports_halves":false,"priority_rating":1,"active":true}),
        ),
    );
    let lesson = json!({"kind":"practiceSlot","field_id":ground["id"],"day_of_week":"sat","start_time":"09:00","end_time":"10:00","capacity":1,"valid_until":"2027-09-30"});
    call(&mut db, facility(l, s, 2, lesson.clone()));
    let division = call(
        &mut db,
        json!({"type":"createDivision","leagueId":l,"seasonId":s,"expectedRevision":3,"operationId":op(),"name":"Another division"}),
    );
    let mut other_division = lesson.clone();
    other_division["division_id"] = division["divisionId"].clone();
    let review = |record: Value| json!({"type":"previewFieldTemplate","leagueId":l,"seasonId":s,"expectedRevision":4,"edits":[{"line":2,"newId":op(),"record":record}]});
    for (record, reason) in [
        (venue, "already exists"),
        (lesson.clone(), "overlaps"),
        (other_division, "overlaps"),
        (
            {
                let mut later = lesson;
                later["valid_until"] = Value::Null;
                later
            },
            "retirement",
        ),
    ] {
        let preview = call(&mut db, review(record));
        assert!(
            preview["blocked"][0]["reason"]
                .as_str()
                .unwrap_or("")
                .contains(reason),
            "{preview}"
        );
        assert!(preview["previewToken"].is_null());
    }
    let intact = read(&mut db, l, s);
    assert_eq!(intact["practiceSlots"].as_array().unwrap().len(), 1);
    assert_eq!(intact["locations"][0]["effective_to"], "2027-10-01");
}

#[test]
fn weekly_practice_retime_checks_shared_mondays_and_keeps_date_limits() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = make(&mut db, "Bounded practices");
    let (l, s) = (&league["id"], &league["seasonId"]);
    let park = call(
        &mut db,
        facility(l, s, 0, json!({"kind":"location","name":"Park"})),
    );
    let ground = call(
        &mut db,
        facility(
            l,
            s,
            1,
            json!({"kind":"field","name":"East","location_id":park["id"],"active":true,"supports_halves":false,"priority_rating":1}),
        ),
    );
    let slot = |time: &str, end: &str, from: &str, until: &str| json!({"kind":"practiceSlot","field_id":ground["id"],"start_time":time,"end_time":end,"day_of_week":"mon","capacity":1,"valid_from":from,"valid_until":until});
    let mut early = slot("09:00", "10:00", "2027-04-01", "2027-04-10");
    let saved = call(&mut db, facility(l, s, 2, early.clone()));
    call(
        &mut db,
        facility(l, s, 3, slot("12:00", "13:00", "2027-04-09", "2027-04-30")),
    );
    call(
        &mut db,
        facility(l, s, 4, slot("15:00", "16:00", "2027-04-05", "2027-04-05")),
    );
    early["id"] = saved["id"].clone();
    let review = |record: &Value| json!({"type":"previewFieldTemplate","leagueId":l,"seasonId":s,"expectedRevision":5,"edits":[{"line":2,"newId":null,"record":record}]});
    early["start_time"] = json!("15:10");
    early["end_time"] = json!("15:50");
    assert!(call(&mut db, review(&early))["blocked"][0]["reason"]
        .as_str()
        .unwrap()
        .contains("overlap"));
    early["start_time"] = json!("12:10");
    early["end_time"] = json!("12:50");
    let mut request = review(&early);
    let preview = call(&mut db, request.clone());
    assert!(
        preview["blocked"].as_array().unwrap().is_empty(),
        "{preview}"
    );
    request["type"] = json!("applyFieldTemplate");
    request["operationId"] = json!(op());
    request["previewToken"] = preview["previewToken"].clone();
    call(&mut db, request);
    let facilities = read(&mut db, l, s);
    let moved = facilities["practiceSlots"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == saved["id"])
        .unwrap();
    assert_eq!(moved["start_time"], "12:10");
    assert_eq!(moved["valid_until"], "2027-04-10");
}
