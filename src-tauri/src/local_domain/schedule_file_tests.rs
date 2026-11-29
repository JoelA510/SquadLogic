use super::*;
fn preview(l: &mut League, plan: &Value) -> std::result::Result<Value, String> {
    dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"previewScheduleFile","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"plan":plan}),
    )
}
fn apply_file(l: &mut League, plan: &Value) -> Value {
    let p = preview(l, plan).unwrap();
    l.send(json!({"type":"applyScheduleFile","plan":plan,"previewToken":p["previewToken"],"confirmChanges":true})).unwrap()
}
fn game_row(l: &League, field: &Value) -> Value {
    json!({"row":2,"division":l.div,"home":l.home,"away":l.away,"field":field,"date":"2026-09-12","startTime":"10:00","endTime":"11:00","week":2,"externalRef":"match-one"})
}
fn game_plan(row: Value) -> Value {
    json!({"kind":"games","entities":[],"games":[row],"practices":[]})
}
#[test]
fn an_older_subfield_journal_reopens_and_rolls_back_unless_an_end_date_was_later_added() {
    let mut l = League::new();
    let mut plan = game_plan(game_row(&l, &json!("new:pitch")));
    plan["entities"] = json!([{"kind":"venue","key":"new:park","name":"Quiet Park"},{"kind":"field","key":"new:pitch","name":"Quiet Pitch","parent":"new:park"}]);
    let job = apply_file(&mut l, &plan);
    let job_id = job["jobId"].as_str().unwrap();
    let raw: String =
        l.db.query_row(
            "SELECT journal FROM local_schedule_file_jobs WHERE id=?",
            [job_id],
            |r| r.get(0),
        )
        .unwrap();
    let mut entries: Value = serde_json::from_str(&raw).unwrap();
    let image = entries
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|row| row["table"] == "local_field_subunits")
        .unwrap()["after"]
        .as_object_mut()
        .unwrap();
    let unit = image["id"].clone();
    assert_eq!(image.remove("effective_to"), Some(Value::Null));
    l.db.execute(
        "UPDATE local_schedule_file_jobs SET journal=? WHERE id=?",
        params![entries.to_string(), job_id],
    )
    .unwrap();
    let end = |date: Value| json!({"type":"setSubfieldEnd","subfieldId":unit,"effectiveTo":date});
    l.send(end(json!("2026-11-30"))).unwrap();
    let undo = json!({"type":"rollbackScheduleFile","jobId":job_id});
    assert!(l.send(undo.clone()).unwrap_err().contains("changed later"));
    l.send(end(Value::Null)).unwrap();
    l.send(undo).unwrap();
    assert!(l.read()["games"].as_array().unwrap().is_empty());
}

#[test]
fn overlapping_import_slots_on_the_same_ground_require_confirmation_for_distinct_teams() {
    let mut l = League::new();
    let field = l.field();
    let first = game_plan(game_row(&l, &field));
    apply_file(&mut l, &first);
    let mut second = game_plan(game_row(&l, &field));
    second["entities"] = json!([
        {"kind":"team","key":"new:north","name":"North","parent":l.div},
        {"kind":"team","key":"new:south","name":"South","parent":l.div}
    ]);
    let row = &mut second["games"][0];
    row["home"] = json!("new:north");
    row["away"] = json!("new:south");
    row["externalRef"] = json!("second-match");
    row["startTime"] = json!("10:30");
    row["endTime"] = json!("11:30");
    let report = preview(&mut l, &second).unwrap();
    assert_eq!(report["warnings"], json!([{"row":2,"code":"game-overlap"}]));
    assert!(l.send(json!({"type":"applyScheduleFile","plan":second,"previewToken":report["previewToken"],"confirmChanges":false})).unwrap_err().starts_with("CONFIRM"));
    assert_eq!(l.read()["games"].as_array().unwrap().len(), 1);
    let mut adjacent = second.clone();
    adjacent["games"][0]["startTime"] = json!("11:00");
    adjacent["games"][0]["endTime"] = json!("12:00");
    assert_eq!(preview(&mut l, &adjacent).unwrap()["warnings"], json!([]));
    let different = l.facility(json!({"kind":"location","name":"East","lighting_available":true}));
    let other = l.facility(json!({"kind":"field","location_id":different,"name":"East Ground","active":true,"supports_halves":false,"priority_rating":1}));
    let mut other_field = second.clone();
    other_field["games"][0]["field"] = other;
    assert_eq!(
        preview(&mut l, &other_field).unwrap()["warnings"],
        json!([])
    );
    apply_file(&mut l, &second);
    assert_eq!(l.read()["games"].as_array().unwrap().len(), 2);
}

#[test]
fn importing_a_game_on_an_inactive_or_closed_field_requires_review() {
    let mut l = League::new();
    let venue = l.facility(json!({"kind":"location","name":"Meadow","lighting_available":true}));
    let mut ground = json!({"kind":"field","name":"North","location_id":venue,"active":true,"supports_halves":false,"priority_rating":1});
    let field = l.facility(ground.clone());
    for (start, end) in [("10:00", "11:00"), ("11:00", "12:00")] {
        l.facility(json!({"kind":"gameSlot","field_id":field,"slot_date":"2026-09-12","start_time":start,"end_time":end,"capacity":1,"week_index":2}));
    }
    ground["id"] = field.clone();
    ground["active"] = json!(false);
    l.facility(ground);
    l.facility(json!({"kind":"blackout","scope":"location","scopeId":venue,"blackoutFrom":"2026-09-12","blackoutUntil":"2026-09-12","allDay":false,"startMinutes":630,"endMinutes":660,"reason":"maintenance"}));
    let plan = game_plan(game_row(&l, &field));
    let proposal = preview(&mut l, &plan).unwrap();
    assert_eq!(
        proposal["warnings"],
        json!([{"row":2,"code":"inactive-field"},{"row":2,"code":"game-during-field-closure"}])
    );
    assert!(l.send(json!({"type":"applyScheduleFile","plan":plan,"previewToken":proposal["previewToken"],"confirmChanges":false})).unwrap_err().starts_with("CONFIRM"));
    assert_eq!(l.read()["games"], json!([]));
    let mut later = plan.clone();
    later["games"][0]["startTime"] = json!("11:00");
    later["games"][0]["endTime"] = json!("12:00");
    assert_eq!(
        preview(&mut l, &later).unwrap()["warnings"],
        json!([{"row":2,"code":"inactive-field"}])
    );
    let applied = apply_file(&mut l, &plan);
    assert_eq!(applied["warnings"], proposal["warnings"]);
}

#[test]
fn file_game_preview_apply_reimport_rollback_and_score_are_scoped_and_atomic() {
    let mut l = League::new();
    let field = l.field();
    let plan = game_plan(game_row(&l, &field));
    let p = preview(&mut l, &plan).unwrap();
    assert_eq!(p["created"], 1);
    assert_eq!(p["slots"], 1);
    assert_eq!(l.read()["games"], json!([]));
    let token = &p["previewToken"];
    let mut wrong = plan.clone();
    wrong["games"][0]["endTime"] = json!("11:15");
    assert!(l.send(json!({"type":"applyScheduleFile","plan":wrong,"previewToken":token,"confirmChanges":true})).unwrap_err().starts_with("STALE"));
    let op = uuid();
    let request = json!({"type":"applyScheduleFile","plan":plan,"leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"operationId":op,"previewToken":token,"confirmChanges":false});
    let applied = dispatch(&mut l.db, OWNER, request.clone()).unwrap();
    assert_eq!(applied, dispatch(&mut l.db, OWNER, request).unwrap());
    l.revision = applied["revision"].as_i64().unwrap();
    let game = l.read()["games"][0].clone();
    assert_eq!(game["imported"], true);
    assert_eq!(game["externalRef"], "match-one");
    assert_eq!(game["start"], "2026-09-12T17:00:00Z");
    assert_eq!(preview(&mut l, &plan).unwrap()["unchanged"], 1);
    let mut changed = plan.clone();
    changed["games"][0]["date"] = json!("2026-09-13");
    let next = preview(&mut l, &changed).unwrap();
    assert_eq!(next["updated"], 1);
    assert_eq!(next["changes"][0]["previousActor"], OWNER);
    assert!(l.send(json!({"type":"applyScheduleFile","plan":changed,"previewToken":next["previewToken"],"confirmChanges":false})).unwrap_err().starts_with("CONFIRM"));
    assert_eq!(l.read()["games"][0]["start"], game["start"]);
    let second = apply_file(&mut l, &changed);
    l.edit(json!({"type":"scoreGame","gameId":game["id"],"homeScore":0,"awayScore":2}))
        .unwrap();
    assert!(l
        .send(json!({"type":"rollbackScheduleFile","jobId":second["jobId"]}))
        .unwrap_err()
        .contains("scored"));
    assert_eq!(
        l.read()["games"][0]["score"],
        json!({"homeScore":0,"awayScore":2})
    );
    let mut third = game_plan(game_row(&l, &field));
    third["games"][0]["date"] = json!("2026-09-20");
    third["games"][0]["week"] = json!(3);
    third["games"][0]["externalRef"] = json!("match-three");
    let job = apply_file(&mut l, &third);
    l.facility(json!({"kind":"location","name":"Later park","lighting_available":null}));
    l.send(json!({"type":"rollbackScheduleFile","jobId":job["jobId"]}))
        .unwrap();
    let after = l.read();
    assert_eq!(after["games"].as_array().unwrap().len(), 1);
    assert_eq!(
        after["games"][0]["score"],
        json!({"homeScore":0,"awayScore":2})
    );
    let history = dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"readScheduleFiles","leagueId":l.l,"seasonId":l.s}),
    )
    .unwrap();
    assert_eq!(history["jobs"][0]["status"], "rolledBack");
    assert!(dispatch(
        &mut l.db,
        &uuid(),
        json!({"type":"readScheduleFiles","leagueId":l.l,"seasonId":l.s})
    )
    .is_err());
}
#[test]
fn imported_outside_dated_match_is_preserved_in_review_and_may_be_explicitly_placed() {
    let mut l = League::new();
    let field = l.field();
    let mut p = game_plan(game_row(&l, &field));
    let g = &mut p["games"][0];
    g["away"] = json!("new:visitor");
    g["field"] = Value::Null;
    g["startTime"] = Value::Null;
    g["endTime"] = Value::Null;
    p["entities"] =
        json!([{"kind":"outside","key":"new:visitor","name":"Visitors","parent":l.div}]);
    let result = apply_file(&mut l, &p);
    assert_eq!(result["unplaced"], 1);
    let short = l.read()["unplaced"]["games"][0].clone();
    assert_eq!(short["date"], "2026-09-12");
    let snap = dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"readLeague","leagueId":l.l,"seasonId":l.s}),
    )
    .unwrap();
    assert_eq!(snap["teams"].as_array().unwrap().len(), 2);
    assert_eq!(snap["externalTeams"][0]["id"], short["awayTeamId"]);
    let ordinary = json!({"id":uuid(),"divisionId":l.div,"homeTeamId":l.home,"awayTeamId":l.away,"weekIndex":1,"reason":"no-slot-available"});
    let review =
        json!({"kind":"games","assignments":[],"unplaced":[ordinary],"byes":[],"findings":[]});
    assert!(l
        .edit(json!({"type":"stage","review":review}))
        .unwrap_err()
        .starts_with("LOCKED"));
    let mut accepted = review;
    accepted["unplaced"]
        .as_array_mut()
        .unwrap()
        .push(short.clone());
    let stage = l.edit(json!({"type":"stage","review":accepted})).unwrap();
    l.edit(json!({"type":"apply","runId":stage["runId"]}))
        .unwrap();
    assert_eq!(l.read()["unplaced"]["games"][1]["date"], "2026-09-12");
    let slot=l.facility(json!({"kind":"gameSlot","field_id":field,"slot_date":"2026-09-13","start_time":"10:00","end_time":"11:00","capacity":1,"week_index":2}));
    l.edit(json!({"type":"moveGame","gameId":short["id"],"slotId":slot}))
        .unwrap();
    assert_eq!(l.read()["games"][0]["id"], short["id"]);
    assert_eq!(l.read()["games"][0]["externalRef"], "match-one");
}
#[test]
fn practice_file_distinguishes_placed_open_duplicate_and_conflicting_supply_and_rolls_back() {
    let mut l = League::new();
    let field = l.field();
    let row = json!({"row":2,"division":l.div,"team":l.home,"field":field,"subunit":null,"day":"mon","startTime":"16:00","endTime":"17:00","capacity":1,"firstDate":"2026-09-01","lastDate":"2026-10-30"});
    let mut open = row.clone();
    open["row"] = json!(3);
    open["day"] = json!("wed");
    open["team"] = Value::Null;
    open["division"] = Value::Null;
    let plan = json!({"kind":"practices","entities":[],"practices":[row,open],"games":[]});
    let predicted = preview(&mut l, &plan).unwrap();
    assert_eq!(predicted["created"], 1);
    assert_eq!(predicted["open"], 1);
    assert!(l.read()["practices"].as_array().unwrap().is_empty());
    let first = apply_file(&mut l, &plan);
    assert_eq!(l.read()["practices"].as_array().unwrap().len(), 1);
    assert_eq!(preview(&mut l, &plan).unwrap()["unchanged"], 1);
    let mut overlap = plan.clone();
    overlap["practices"][0]["startTime"] = json!("16:15");
    let p = preview(&mut l, &overlap).unwrap();
    assert_eq!(p["refused"], 1);
    assert_eq!(p["warnings"][0]["code"], "slot-overlaps-another");
    let mut bad = plan.clone();
    bad["practices"][1]["field"] = json!(uuid());
    assert!(preview(&mut l, &bad).is_err());
    l.send(json!({"type":"rollbackScheduleFile","jobId":first["jobId"]}))
        .unwrap();
    assert_eq!(l.read()["practices"], json!([]));
    let f = dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"readFacilities","leagueId":l.l,"seasonId":l.s}),
    )
    .unwrap();
    assert_eq!(f["practiceSlots"], json!([]));
}

#[test]
fn same_week_doubleheader_without_external_ids_is_stable_and_foreign_journal_images_are_rejected() {
    let mut l = League::new();
    let field = l.field();
    let mut one = game_row(&l, &field);
    one["externalRef"] = Value::Null;
    let mut two = one.clone();
    two["startTime"] = json!("13:00");
    two["endTime"] = json!("14:00");
    two["row"] = json!(3);
    let plan = json!({"kind":"games","entities":[],"games":[one,two],"practices":[]});
    let job = apply_file(&mut l, &plan);
    assert_eq!(job["created"], 2);
    assert_eq!(preview(&mut l, &plan).unwrap()["unchanged"], 2);
    let raw: String =
        l.db.query_row(
            "SELECT journal FROM local_schedule_file_jobs WHERE id=?",
            [job["jobId"].as_str().unwrap()],
            |r| r.get(0),
        )
        .unwrap();
    let journal: Value = serde_json::from_str(&raw).unwrap();
    validate_portable_schedule_journal(&l.db, &l.l, &l.s, &journal).unwrap();
    let mut altered = journal.clone();
    let image = altered
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|x| x["table"] == "local_games")
        .unwrap();
    image["after"]["season_id"] = json!(uuid());
    assert!(validate_portable_schedule_journal(&l.db, &l.l, &l.s, &altered).is_err());
    let mut late = two;
    late["externalRef"] = Value::Null;
    late["startTime"] = json!("14:00");
    late["endTime"] = json!("15:00");
    assert!(preview(&mut l, &game_plan(late))
        .unwrap_err()
        .contains("Several saved games"));
    l.send(json!({"type":"rollbackScheduleFile","jobId":job["jobId"]}))
        .unwrap();
    assert_eq!(l.read()["games"], json!([]));
}
