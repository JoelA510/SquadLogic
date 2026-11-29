use super::*;
fn facilities(l: &mut League, s: &str) -> Value {
    dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"readFacilities","leagueId":l.l,"seasonId":s}),
    )
    .unwrap()
}
fn preview(l: &mut League, c: &Value) -> std::result::Result<Value, String> {
    dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"previewAvailabilitySharing","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"change":c}),
    )
}
fn share(l: &mut League, c: &Value) -> Value {
    let p = preview(l, c).unwrap();
    l.send(json!({"type":"applyAvailabilitySharing","change":c,"previewToken":p["previewToken"]}))
        .unwrap();
    p
}
fn add_season(l: &mut League, name: &str) {
    let result=dispatch(&mut l.db,OWNER,json!({"type":"createSeason","leagueId":l.l,"seasonName":name,"seasonYear":2026,"expectedRevision":l.revision,"operationId":uuid()})).unwrap();
    l.revision += 1;
    let created = result["seasonId"].as_str().unwrap();
    choose(l, created);
}
fn game(l: &League, slot: &Value) -> Value {
    json!({"kind":"games","assignments":[{"id":uuid(),"homeTeamId":l.home,"awayTeamId":l.away,"divisionId":l.div,"weekIndex":1,"slotId":slot,"start":"2026-09-12T17:00:00Z","end":"2026-09-12T18:00:00Z","published":false,"scored":false}],"unplaced":[],"byes":[],"findings":[]})
}
fn configure(l: &mut League, zone: &str) {
    l.send(json!({"type":"saveSeasonSettings","settings":{"timeZone":zone,"startDate":"2026-09-01","endDate":"2026-11-30"}})).unwrap();
}
fn choose(l: &mut League, season: &str) {
    l.s = season.into();
    l.send(json!({"type":"setActiveSeason"})).unwrap();
}
#[test]
fn a_peer_season_sees_only_the_actual_relocated_dates_and_the_import_preserves_their_history() {
    let mut l = League::new();
    let original = l.s.clone();
    let ground = l.field();
    let row = json!({"row":1,"division":l.div,"team":l.home,"field":ground,"day":"mon","startTime":"16:00","endTime":"17:00","capacity":1,"firstDate":"2026-09-01","lastDate":"2026-09-30"});
    let plan = json!({"kind":"practices","entities":[],"games":[],"practices":[row]});
    let token=dispatch(&mut l.db,OWNER,json!({"type":"previewScheduleFile","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"plan":plan})).unwrap();
    let job=l.send(json!({"type":"applyScheduleFile","plan":plan,"previewToken":token["previewToken"],"confirmChanges":true})).unwrap();
    let source = l.read()["practices"][0].clone();
    let mon = &source["slotId"];
    let tue=l.facility(json!({"kind":"practiceSlot","field_id":ground,"day_of_week":"tue","start_time":"16:00","end_time":"17:00","capacity":1}));
    for key in [mon, &tue] {
        share(
            &mut l,
            &json!({"kind":"practiceSlot","recordId":key,"mode":"organization","seasonIds":[]}),
        );
    }
    let change = json!({"type":"recordException","id":uuid(),"practiceId":source["id"],"firstDate":"2026-09-07","lastDate":"2026-09-08","kind":"relocated","slotId":tue});
    let token=dispatch(&mut l.db,OWNER,json!({"type":"previewPracticeOverride","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"change":change})).unwrap();
    l.send(json!({"type":"applyPracticeOverride","change":change,"previewToken":token["previewToken"]})).unwrap();
    let refusal = l
        .send(json!({"type":"rollbackScheduleFile","jobId":job["jobId"]}))
        .unwrap_err();
    assert!(refusal.contains("dated changes"), "{refusal}");
    add_season(&mut l, "Overlapping League Season");
    configure(&mut l, "America/Los_Angeles");
    let selected = l.s.clone();
    let resources = facilities(&mut l, &selected);
    let bookings = resources["otherSeasonBookings"].as_array().unwrap();
    let held = |id: &Value, day: &str| {
        bookings.iter().any(|b| {
            b["slotId"] == *id
                && b["firstDate"].as_str().unwrap() <= day
                && b["lastDate"].as_str().unwrap() >= day
        })
    };
    assert!(held(&tue, "2026-09-08"));
    assert!(!held(mon, "2026-09-07"));
    assert!(held(mon, "2026-09-14"));
    assert!(!held(&tue, "2026-09-15"));
    assert!(l.read()["practiceExceptions"]
        .as_array()
        .unwrap()
        .is_empty());
    choose(&mut l, &original);
    assert_eq!(l.read()["practiceExceptions"][0]["id"], change["id"]);
}
#[test]
fn one_dated_slot_keeps_its_clock_bookings_edit_guard_and_original_identity_in_two_seasons() {
    let mut l = League::new();
    let a = l.s.clone();
    let ground = l.field();
    let slot=l.facility(json!({"kind":"gameSlot","field_id":ground,"slot_date":"2026-09-12","start_time":"10:00","end_time":"11:00","capacity":1,"week_index":1}));
    let c = json!({"kind":"gameSlot","recordId":slot,"mode":"organization","seasonIds":[]});
    let before = facilities(&mut l, &a);
    let p = preview(&mut l, &c).unwrap();
    assert_eq!(facilities(&mut l, &a), before);
    let mut invalid = c.clone();
    invalid["mode"] = json!("selected");
    invalid["seasonIds"] = json!([a]);
    assert!(l.send(json!({"type":"applyAvailabilitySharing","change":invalid,"previewToken":p["previewToken"]})).unwrap_err().starts_with("STALE"));
    share(&mut l, &c);
    let r = game(&l, &slot);
    let staged = l.edit(json!({"type":"stage","review":r})).unwrap();
    l.edit(json!({"type":"apply","runId":staged["runId"]}))
        .unwrap();
    add_season(&mut l, "Second season");
    let b = l.s.clone();
    assert_eq!(
        facilities(&mut l, &b)["unavailableShared"][0]["reason"],
        "missing-season-settings"
    );
    configure(&mut l, "America/New_York");
    assert_eq!(
        facilities(&mut l, &b)["unavailableShared"][0]["reason"],
        "different-time-zone"
    );
    configure(&mut l, "America/Los_Angeles");
    let selected = facilities(&mut l, &b);
    assert_eq!(selected["gameSlots"][0]["id"], slot);
    assert_eq!(
        selected["gameSlots"][0]["start"],
        before["gameSlots"][0]["start"]
    );
    assert_eq!(selected["otherSeasonBookings"][0]["seasonId"], a);
    let rows = json!([{"first_name":"Brook","last_name":"Example","natural_age":10,"external_registration_id":"C","division_name":"U10","status":"active"},{"first_name":"East","last_name":"Example","natural_age":10,"external_registration_id":"D","division_name":"U10","status":"active"}]);
    let p=dispatch(&mut l.db,OWNER,json!({"type":"previewRegistrations","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"rows":rows})).unwrap();
    l.send(json!({"type":"applyRegistrations","rows":rows,"previewToken":p["previewToken"]}))
        .unwrap();
    let data = dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"readLeague","leagueId":l.l,"seasonId":b}),
    )
    .unwrap();
    l.div = data["divisions"][0]["id"].as_str().unwrap().into();
    l.home = uuid();
    l.away = uuid();
    l.send(json!({"type":"saveRoster","divisionId":l.div,"teams":[{"id":l.home,"name":"Brook","locked":false,"playerIds":[data["players"][0]["id"]]},{"id":l.away,"name":"East","locked":false,"playerIds":[data["players"][1]["id"]]}]})).unwrap();
    // The import uses the same saved slot, and must not consume the other season's capacity.
    let plan = json!({"kind":"games","entities":[],"practices":[],"games":[{"row":2,"division":l.div,"home":l.home,"away":l.away,"field":ground,"date":"2026-09-12","startTime":"10:00","endTime":"11:00","week":1,"externalRef":"second-lane"}]});
    let file_preview = |l: &mut League, plan: &Value| {
        dispatch(
            &mut l.db,
            OWNER,
            json!({"type":"previewScheduleFile","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"plan":plan}),
        )
    };
    assert!(file_preview(&mut l, &plan)
        .unwrap_err()
        .contains("another season"));
    let mixed = json!({"kind":"practices","entities":[],"games":[],"practices":[{"row":3,"division":l.div,"team":l.home,"field":ground,"day":"sat","startTime":"10:30","endTime":"11:30","capacity":2,"firstDate":"2026-09-12","lastDate":"2026-09-26"}]});
    assert!(file_preview(&mut l, &mixed)
        .unwrap_err()
        .contains("another season"));
    let mut after = mixed;
    after["practices"][0]["firstDate"] = json!("2026-09-19");
    assert_eq!(file_preview(&mut l, &after).unwrap()["created"], 1);
    // In New York this time overlaps the same physical fixture at 10:00 Pacific.
    configure(&mut l, "America/New_York");
    after["practices"][0]["firstDate"] = json!("2026-09-12");
    after["practices"][0]["startTime"] = json!("13:30");
    after["practices"][0]["endTime"] = json!("14:30");
    assert!(file_preview(&mut l, &after)
        .unwrap_err()
        .contains("another season"));
    configure(&mut l, "America/Los_Angeles");
    let new_game = game(&l, &slot);
    assert!(l
        .edit(json!({"type":"stage","review":new_game}))
        .unwrap_err()
        .contains("full"));
    let mut edit = before["gameSlots"][0].clone();
    edit.as_object_mut().unwrap().remove("start");
    edit.as_object_mut().unwrap().remove("end");
    edit["start_time"] = json!("10:15");
    let mut change = c.clone();
    change["record"] = edit.clone();
    assert!(preview(&mut l, &change)
        .unwrap_err()
        .contains("saved fixture"));
    assert!(l
        .send(json!({"type":"saveFacility","record":edit}))
        .unwrap_err()
        .contains("Review the affected seasons"));
    assert_eq!(
        l.db.query_row("SELECT count(*) FROM local_game_slots", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        1
    );
    choose(&mut l, &a);
    assert_eq!(l.read()["games"][0]["id"], r["assignments"][0]["id"]);
}

#[test]
fn selected_seasons_share_one_closure_and_releasing_it_restores_ordinary_deletion() {
    let mut l = League::new();
    let ground = l.field();
    let a = l.s.clone();
    let key=l.facility(json!({"kind":"blackout","scope":"field","scopeId":ground,"blackoutFrom":"2026-09-11","blackoutUntil":"2026-09-12","allDay":true,"reason":"weather"}));
    add_season(&mut l, "Later");
    let b = l.s.clone();
    configure(&mut l, "America/Los_Angeles");
    add_season(&mut l, "Separate");
    let c = l.s.clone();
    configure(&mut l, "America/Los_Angeles");
    choose(&mut l, &a);
    let change = json!({"kind":"blackout","recordId":key,"mode":"selected","seasonIds":[a,b]});
    let reviewed = share(&mut l, &change);
    assert_eq!(reviewed["affectedSeasons"].as_array().unwrap().len(), 2);
    assert_eq!(facilities(&mut l, &c)["closures"], json!([]));
    choose(&mut l, &b);
    let mut edit = facilities(&mut l, &b)["closures"][0].clone();
    edit["blackoutUntil"] = json!("2026-09-13");
    let mut next = change.clone();
    next["record"] = edit;
    share(&mut l, &next);
    assert_eq!(
        facilities(&mut l, &a)["closures"][0]["blackoutUntil"],
        "2026-09-13"
    );
    assert!(l
        .send(json!({"type":"removeBlackout","blackoutId":key}))
        .unwrap_err()
        .starts_with("CONFLICT"));
    let mut remove = change.clone();
    remove["seasonIds"] = json!([a]);
    share(&mut l, &remove);
    assert!(facilities(&mut l, &b)["closures"]
        .as_array()
        .unwrap()
        .is_empty());
    choose(&mut l, &a);
    l.send(json!({"type":"removeBlackout","blackoutId":key}))
        .unwrap();
    assert!(facilities(&mut l, &a)["closures"]
        .as_array()
        .unwrap()
        .is_empty());
}

#[test]
fn a_local_booking_ending_before_an_outside_series_does_not_use_capacity_on_its_dates() {
    let f = json!({"otherSeasonBookings":[{"slotId":"p","firstDate":"2026-09-21","lastDate":"2026-09-28","units":1}]});
    let own = vec![("2026-09-01".into(), "2026-09-20".into())];
    let split = availability::booking_load(&f, "p", "2026-09-01", "2026-10-01", Some("mon"), &own)
        .map_err(|e| e.0)
        .unwrap();
    assert_eq!(split, (1, 1));
    let own = vec![("2026-09-01".into(), "2026-09-21".into())];
    assert_eq!(
        availability::booking_load(&f, "p", "2026-09-01", "2026-10-01", Some("mon"), &own)
            .map_err(|e| e.0)
            .unwrap(),
        (1, 2)
    );
}
