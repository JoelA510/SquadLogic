use super::*;
const OWNER: &str = "cf50a9da-e890-4978-97fc-0569ae90352e";
fn uuid() -> String {
    Uuid::new_v4().to_string()
}
struct Workspace {
    db: Connection,
    l: Value,
    s: Value,
    rev: i64,
}
impl Workspace {
    fn new() -> Self {
        let mut db = Connection::open_in_memory().unwrap();
        migrate(&mut db).unwrap();
        let l=dispatch(&mut db,OWNER,json!({"type":"createLeague","name":"Local Staff","seasonName":"Autumn","seasonYear":2026,"operationId":uuid()})).unwrap();
        Self {
            db,
            l: l["id"].clone(),
            s: l["seasonId"].clone(),
            rev: 0,
        }
    }
    fn call(&mut self, mut r: Value) -> std::result::Result<Value, String> {
        r["leagueId"] = self.l.clone();
        r["seasonId"] = self.s.clone();
        if !matches!(
            r["type"].as_str(),
            Some("readLeague" | "readPeople" | "readPracticePreferences")
        ) {
            r["expectedRevision"] = json!(self.rev);
            if !r["type"].as_str().unwrap().starts_with("preview") {
                r["operationId"] = json!(uuid());
            }
        }
        let a = dispatch(&mut self.db, OWNER, r)?;
        if let Some(rev) = a["revision"].as_i64() {
            self.rev = rev;
        }
        Ok(a)
    }
    fn process(&mut self, import: Value) -> Value {
        let p = self
            .call(json!({"type":"previewPeople","import":import}))
            .unwrap();
        self.call(json!({"type":"applyPeople","import":import,"previewToken":p["previewToken"]}))
            .unwrap()
    }
}

#[test]
fn practice_preferences_preview_the_exact_replaced_rules_and_only_an_admin_decision_makes_an_imported_must(
) {
    let mut w = Workspace::new();
    let rows = json!([{"fullName":"A Coach","email":"a@example.test","canCoachMultipleTeams":true},{"fullName":"B Coach","email":"b@example.test","canCoachMultipleTeams":true}]);
    w.process(json!({"kind":"coaches","rows":rows}));
    let coaches = w.call(json!({"type":"readPeople"})).unwrap()["coaches"].clone();
    let (a, b) = (&coaches[0]["id"], &coaches[1]["id"]);
    let div = w
        .call(json!({"type":"createDivision","name":"U12"}))
        .unwrap()["divisionId"]
        .clone();
    let (t, u) = (uuid(), uuid());
    w.call(json!({"type":"saveRoster","divisionId":div,"teams":[{"id":t,"name":"River","locked":false,"playerIds":[],"leadCoachId":a,"assistantCoachIds":[b]},{"id":u,"name":"Plain","locked":false,"playerIds":[],"leadCoachId":a}]})).unwrap();
    let rule = |t: &str, c: &Value| json!({"id":uuid(),"coachId":c,"teamId":t,"level":"must","weekdays":["MON"],"effectiveFrom":"2026-06-09"});
    let preview = |w: &mut Workspace, change: &Value| {
        w.call(json!({"type":"previewPracticePreferences","change":change}))
    };
    let commit = |w: &mut Workspace, change: &Value| {
        let p = preview(w, change).unwrap();
        w.call(json!({"type":"applyPracticePreferences","change":change,"previewToken":p["previewToken"]})).unwrap()
    };
    let (admin, old, other) = (rule(&t, a), rule(&t, b), rule(&u, a));
    let manual = commit(&mut w, &json!({"type":"add","rule":admin}));
    assert_eq!(manual["changes"][0]["after"]["level"], "must");
    let imported = json!({"type":"import","rules":[old,other]});
    let p = preview(&mut w, &imported).unwrap();
    assert_eq!(p["changes"].as_array().unwrap().len(), 2);
    assert_eq!(
        w.call(json!({"type":"readPracticePreferences"})).unwrap()["rules"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    let mut forged = imported.clone();
    forged["rules"][0]["weekdays"] = json!(["TUE"]);
    assert!(w.call(json!({"type":"applyPracticePreferences","change":forged,"previewToken":p["previewToken"]})).unwrap_err().starts_with("STALE"));
    let added = commit(&mut w, &imported);
    assert!(added["changes"]
        .as_array()
        .unwrap()
        .iter()
        .all(|v| v["after"]["mustDecision"] == "pending" && v["after"]["level"] == "prefer"));
    commit(
        &mut w,
        &json!({"type":"decideMust","id":old["id"],"decision":"accept"}),
    );
    let replacement = rule(&t, b);
    let rerun = json!({"type":"import","rules":[replacement]});
    let again = preview(&mut w, &rerun).unwrap();
    let changed = again["changes"].as_array().unwrap();
    assert_eq!(changed.len(), 2);
    assert!(changed.iter().any(|v| v["id"] == old["id"]
        && v["before"]["level"] == "must"
        && v["after"]["status"] == "replaced"));
    assert!(changed
        .iter()
        .any(|v| v["id"] == replacement["id"] && v["after"]["mustDecision"] == "pending"));
    let mut unsafe_input = rerun.clone();
    unsafe_input["rules"][0]["privateNote"] = json!("Do not store");
    assert!(preview(&mut w, &unsafe_input).is_err());
    let mut wrong = rule(&u, b);
    assert!(preview(&mut w, &json!({"type":"add","rule":wrong}))
        .unwrap_err()
        .contains("current lead or assistant"));
    wrong["teamId"] = json!(t);
    wrong["venueIds"] = json!([uuid()]);
    assert!(preview(&mut w, &json!({"type":"add","rule":wrong}))
        .unwrap_err()
        .contains("outside this league"));
    commit(&mut w, &rerun);
    commit(
        &mut w,
        &json!({"type":"decideMust","id":replacement["id"],"decision":"keep_prefer"}),
    );
    let mut edited = replacement.clone();
    edited["level"] = json!("must");
    edited["weekdays"] = json!(["TUE", "THU"]);
    let edit = commit(&mut w, &json!({"type":"edit","rule":edited}));
    assert_eq!(edit["changes"][0]["after"]["mustDecision"], "accepted");
    commit(&mut w, &json!({"type":"remove","id":replacement["id"]}));
    assert!(preview(&mut w, &json!({"type":"edit","rule":edited})).is_err());
    let records = w.call(json!({"type":"readPracticePreferences"})).unwrap();
    assert_eq!(
        records["rules"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|v| v["status"] == "in_force")
            .count(),
        2
    );
    let other_season = uuid();
    assert!(dispatch(
        &mut w.db,
        OWNER,
        json!({"type":"readPracticePreferences","leagueId":w.l,"seasonId":other_season})
    )
    .is_err());
}
#[test]
fn private_coach_and_evaluation_records_are_scoped_previewed_and_counted() {
    let mut f = Workspace::new();
    let rows = json!([{"first_name":"River","last_name":"Example","external_registration_id":"001","division_name":"U10","natural_age":10,"status":"active"}]);
    let p = f
        .call(json!({"type":"previewRegistrations","rows":rows}))
        .unwrap();
    f.call(json!({"type":"applyRegistrations","rows":rows,"previewToken":p["previewToken"]}))
        .unwrap();
    let people = json!({"kind":"coaches","rows":[{"fullName":"North Example","email":"coach@example.test","childRegistrationIds":["001","999"],"canCoachMultipleTeams":false}]});
    let p = f
        .call(json!({"type":"previewPeople","import":people}))
        .unwrap();
    assert_eq!(p["created"], 1);
    assert_eq!(p["warnings"][0]["code"], "unmatched-child");
    assert_eq!(
        f.call(json!({"type":"readPeople"})).unwrap()["coaches"],
        json!([])
    );
    let mut changed = people.clone();
    changed["rows"][0]["fullName"] = json!("Different");
    assert!(f
        .call(json!({"type":"applyPeople","import":changed,"previewToken":p["previewToken"]}))
        .unwrap_err()
        .starts_with("STALE"));
    f.process(people.clone());
    let coaches = f.call(json!({"type":"readPeople"})).unwrap()["coaches"].clone();
    assert_eq!(coaches[0]["childPlayerIds"].as_array().unwrap().len(), 1);
    let coach = &coaches[0]["id"];
    let snapshot = f.call(json!({"type":"readLeague"})).unwrap();
    let child = &snapshot["players"][0]["id"];
    let div = &snapshot["divisions"][0]["id"];
    let a = uuid();
    let b = uuid();
    f.call(json!({"type":"saveRoster","divisionId":div,"teams":[{"id":a,"name":"North","locked":false,"playerIds":[child],"leadCoachId":coach},{"id":b,"name":"South","locked":false,"playerIds":[]}]})).unwrap();
    assert!(f.call(json!({"type":"setTeamCoaches","assignment":{"teamId":b,"leadCoachId":coach,"assistantCoachIds":[]}})).unwrap_err().starts_with("CONFLICT"));
    let update = json!({"kind":"coaches","rows":[{"fullName":"North Renamed","email":"COACH@example.test","canCoachMultipleTeams":true}]});
    let p = f
        .call(json!({"type":"previewPeople","import":update}))
        .unwrap();
    assert_eq!(p["changes"][0]["previousActor"], OWNER);
    assert_eq!(p["changes"][0]["id"], *coach);
    f.process(update);
    f.call(json!({"type":"setTeamCoaches","assignment":{"teamId":b,"leadCoachId":null,"assistantCoachIds":[coach]}})).unwrap();
    let read = f.call(json!({"type":"readLeague"})).unwrap();
    assert_eq!(read["teams"][0]["leadCoachId"], *coach);
    assert_eq!(read["teams"][1]["assistantCoachIds"], json!([coach]));
    for change in [
        json!({"status":"inactive"}),
        json!({"canCoachMultipleTeams":false}),
    ] {
        let mut row = json!({"fullName":"North Renamed","email":"coach@example.test"});
        row.as_object_mut()
            .unwrap()
            .extend(change.as_object().unwrap().clone());
        assert!(f
            .call(json!({"type":"previewPeople","import":{"kind":"coaches","rows":[row]}}))
            .unwrap_err()
            .starts_with("CONFLICT"));
    }
    assert_eq!(read["coaches"][0]["childPlayerIds"], json!([child]));
    assert!(read["coaches"][0].get("email").is_none());
    f.call(json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":"2026-11-30"}})).unwrap();
    let venue=f.call(json!({"type":"saveFacility","record":{"kind":"location","name":"Practice Park","lighting_available":true}})).unwrap()["id"].clone();
    let field=f.call(json!({"type":"saveFacility","record":{"kind":"field","location_id":venue,"name":"West","active":true,"supports_halves":false,"priority_rating":1}})).unwrap()["id"].clone();
    let game_slot=f.call(json!({"type":"saveFacility","record":{"kind":"gameSlot","field_id":field,"slot_date":"2026-09-12","start_time":"10:00","end_time":"11:00","week_index":1,"capacity":1}})).unwrap()["id"].clone();
    let games = json!({"kind":"games","assignments":[{"id":uuid(),"divisionId":div,"homeTeamId":a,"awayTeamId":b,"slotId":game_slot,"weekIndex":1,"start":"2026-09-12T17:00:00Z","end":"2026-09-12T18:00:00Z","scored":false,"published":false}],"unplaced":[],"findings":[],"byes":[]});
    assert!(f
        .call(json!({"type":"changeSchedule","edit":{"type":"stage","review":games}}))
        .unwrap_err()
        .contains("both opponents"));
    f.call(json!({"type":"setTeamCoaches","assignment":{"teamId":b,"leadCoachId":null,"assistantCoachIds":[]}})).unwrap();
    f.call(json!({"type":"changeSchedule","edit":{"type":"stage","review":games}}))
        .unwrap();
    f.process(json!({"kind":"coaches","rows":[{"fullName":"North Renamed","email":"coach@example.test","canCoachMultipleTeams":false}]}));
    f.call(json!({"type":"setTeamCoaches","assignment":{"teamId":a,"leadCoachId":null,"assistantCoachIds":[]}})).unwrap();
    f.process(json!({"kind":"coaches","rows":[{"fullName":"North Renamed","email":"coach@example.test","status":"inactive"}]}));
    let eval = json!({"kind":"evaluations","rows":[{"registrationId":"001","yearsPlayed":0,"skillTier":"advanced","rating":4},{"registrationId":"999","rating":5}]});
    let result = f.process(eval.clone());
    assert_eq!(result["updated"], 1);
    assert_eq!(result["unmatched"], 1);
    let repeat = f.process(eval);
    assert_eq!(repeat["unchanged"], 1);
    let record = f.call(json!({"type":"readLeague"})).unwrap()["players"][0].clone();
    assert_eq!(record["years_played"], 0);
    assert_eq!(record["rating"], 4);
    assert_eq!(record["skill_tier"], "advanced");
    let secondary=dispatch(&mut f.db,OWNER,json!({"type":"createSeason","leagueId":f.l,"expectedRevision":f.rev,"operationId":uuid(),"seasonName":"Spring","seasonYear":2027})).unwrap();
    let another = dispatch(
        &mut f.db,
        OWNER,
        json!({"type":"readPeople","leagueId":f.l,"seasonId":secondary["seasonId"]}),
    )
    .unwrap();
    assert_eq!(another["coaches"], json!([]));
    let isolation = dispatch(
        &mut f.db,
        &uuid(),
        json!({"type":"readPeople","leagueId":f.l,"seasonId":f.s}),
    )
    .unwrap_err();
    assert!(isolation.starts_with("NOT_FOUND"));
}

#[test]
fn enrollment_status_survives_reimport_and_only_an_existing_seat_or_reviewed_promotion_may_be_saved(
) {
    let mut w = Workspace::new();
    let rows = json!([{"first_name":"Child","last_name":"Example","external_registration_id":"A","division_name":"U10","natural_age":9,"mutual_buddy_code":"pair","status":"active"},{"first_name":"Buddy","last_name":"Example","external_registration_id":"B","division_name":"U10","natural_age":9,"mutual_buddy_code":"pair","status":"waitlist"},{"first_name":"Other","last_name":"Example","external_registration_id":"C","division_name":"U10","natural_age":9,"status":"active"}]);
    let preview = w
        .call(json!({"type":"previewRegistrations","rows":rows}))
        .unwrap();
    w.call(json!({"type":"applyRegistrations","rows":rows,"previewToken":preview["previewToken"]}))
        .unwrap();
    w.process(json!({"kind":"coaches","rows":[{"fullName":"Coach Example","email":"roster@example.test","childRegistrationIds":["A"],"canCoachMultipleTeams":false}]}));
    let snapshot = w.call(json!({"type":"readLeague"})).unwrap();
    let p = |key: &str| {
        snapshot["players"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["external_registration_id"] == key)
            .unwrap()["id"]
            .clone()
    };
    let (child, buddy, other) = (p("A"), p("B"), p("C"));
    let coach = &snapshot["coaches"][0]["id"];
    let div = &snapshot["divisions"][0]["id"];
    for state in ["inactive", "pending"] {
        w.call(json!({"type":"setPlayerStatus","playerId":other,"status":state}))
            .unwrap();
        let existing = w
            .call(json!({"type":"previewRegistrations","rows":rows}))
            .unwrap();
        assert_eq!(existing["unchanged"], 3);
        let mut wrong = rows.clone();
        wrong[0]["status"] = json!(state);
        assert!(w
            .call(json!({"type":"previewRegistrations","rows":wrong}))
            .is_err());
    }
    let team = uuid();
    let team_b = uuid();
    let mut save = json!({"type":"saveRoster","divisionId":div,"teams":[{"id":team,"name":"River","locked":false,"playerIds":[child,buddy],"leadCoachId":coach},{"id":team_b,"name":"Hill","locked":false,"playerIds":[]}]});
    assert!(w.call(save.clone()).unwrap_err().contains("not an active"));
    let mut wrong = save.clone();
    wrong["waitlistPromotions"] = json!([{"playerId":buddy,"childId":other,"coachId":coach}]);
    assert!(w.call(wrong).is_err());
    save["waitlistPromotions"] = json!([{"playerId":buddy,"childId":child,"coachId":coach}]);
    w.call(save.clone()).unwrap();
    let reopened = w.call(json!({"type":"readLeague"})).unwrap();
    assert_eq!(
        reopened["players"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["id"] == buddy)
            .unwrap()["status"],
        "active"
    );
    assert_eq!(
        reopened["runs"][0]["diagnostics"]["waitlistExceptions"][0]["childId"],
        child
    );
    save.as_object_mut().unwrap().remove("waitlistPromotions");
    for state in ["waitlist", "pending", "inactive"] {
        w.call(json!({"type":"setPlayerStatus","playerId":buddy,"status":state}))
            .unwrap();
        w.call(save.clone()).unwrap();
        let mut moved = save.clone();
        moved["teams"][0]["playerIds"] = json!([child]);
        moved["teams"][1]["playerIds"] = json!([buddy]);
        assert!(w.call(moved).unwrap_err().contains("not an active"));
    }
    let mut mark_waiting = rows.clone();
    mark_waiting[2]["status"] = json!("waitlist");
    let changed = w
        .call(json!({"type":"previewRegistrations","rows":mark_waiting}))
        .unwrap();
    assert_eq!(changed["updated"], 2);
    assert!(w
        .call(json!({"type":"setPlayerStatus","playerId":uuid(),"status":"inactive"}))
        .unwrap_err()
        .starts_with("NOT_FOUND"));
}

#[test]
fn a_waitlist_promotion_identifies_the_same_two_registration_records() {
    for (child_request, buddy_request, codes, third_first, third_request, accepted) in [
        (
            "Missing Example",
            "Missing Again",
            ["", "", ""],
            "Other",
            "",
            false,
        ),
        (
            "Other Example",
            "Child Example",
            ["", "", ""],
            "Other",
            "",
            false,
        ),
        (
            "Buddy Example",
            "Nope Example",
            ["", "", ""],
            "Other",
            "",
            false,
        ),
        (
            "Buddy Example",
            "Child Example",
            ["", "", ""],
            "Buddy",
            "Child Example",
            false,
        ),
        ("", "", ["PAIR", "pair", "Pair"], "Other", "", false),
        ("", "", ["PAIR", "pair", ""], "Other", "", true),
        (" b ", " a ", ["", "", ""], "Other", "", true),
        (
            "Buddy Example",
            "Child Example",
            ["", "", ""],
            "Buddy",
            "",
            true,
        ),
        (
            "Example, Bud",
            "Child Example",
            ["", "", ""],
            "Other",
            "",
            true,
        ),
    ] {
        let mut w = Workspace::new();
        let mut rows = json!([
            {"first_name":"Child","last_name":"Exámple","external_registration_id":"A","division_name":"U10","status":"active"},
            {"first_name":"Buddy","preferred_name":"Bud","last_name":"Example","external_registration_id":"B","division_name":"U10","status":"waitlist"},
            {"first_name":third_first,"last_name":"Example","external_registration_id":"C","division_name":"U10","status":"active"}
        ]);
        for (ix, request) in [child_request, buddy_request, third_request]
            .iter()
            .enumerate()
        {
            if !request.is_empty() {
                rows[ix]["buddy_request"] = json!(request);
            }
            if !codes[ix].is_empty() {
                rows[ix]["mutual_buddy_code"] = json!(codes[ix]);
            }
        }
        let p = w
            .call(json!({"type":"previewRegistrations","rows":rows}))
            .unwrap();
        w.call(json!({"type":"applyRegistrations","rows":rows,"previewToken":p["previewToken"]}))
            .unwrap();
        w.process(json!({"kind":"coaches","rows":[{"fullName":"Coach Example","email":"pair@example.test","childRegistrationIds":["A"],"canCoachMultipleTeams":false}]}));
        let snap = w.call(json!({"type":"readLeague"})).unwrap();
        let key = |id: &str| {
            snap["players"]
                .as_array()
                .unwrap()
                .iter()
                .find(|p| p["external_registration_id"] == id)
                .unwrap()["id"]
                .clone()
        };
        let (child, buddy) = (key("A"), key("B"));
        let coach = &snap["coaches"][0]["id"];
        let save = json!({"type":"saveRoster","divisionId":snap["divisions"][0]["id"],"teams":[{"id":uuid(),"name":"River","locked":false,"playerIds":[child,buddy],"leadCoachId":coach}],"waitlistPromotions":[{"playerId":buddy,"childId":child,"coachId":coach}]});
        let result = w.call(save);
        assert_eq!(
            result.is_ok(),
            accepted,
            "{child_request:?}, {buddy_request:?}, {codes:?}: {result:?}"
        );
        let after = w.call(json!({"type":"readLeague"})).unwrap();
        let stored = after["players"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["id"] == buddy)
            .unwrap();
        assert_eq!(
            stored["status"],
            if accepted { "active" } else { "waitlist" }
        );
        assert_eq!(
            after["runs"].as_array().unwrap().len(),
            usize::from(accepted)
        );
        if !accepted {
            assert_eq!(after["league"]["revision"], snap["league"]["revision"]);
        }
    }
}

#[test]
fn assign_player_division_uses_existing_season_player_and_replays_the_same_receipt() {
    let mut w = Workspace::new();
    let rows = json!([
        {"first_name":"Same","last_name":"Name","natural_age":8,"status":"active"},
        {"first_name":"Same","last_name":"Name","natural_age":10,"status":"active"}]);
    let preview = w
        .call(json!({"type":"previewRegistrations","rows":rows}))
        .unwrap();
    w.call(json!({"type":"applyRegistrations","rows":rows,"previewToken":preview["previewToken"]}))
        .unwrap();
    let division = w
        .call(json!({"type":"createDivision","name":"U10"}))
        .unwrap()["divisionId"]
        .clone();
    let initial = w.call(json!({"type":"readLeague"})).unwrap();
    let target = initial["players"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["natural_age"] == 10)
        .unwrap()["id"]
        .clone();
    let op = uuid();
    let req = json!({"type":"setPlayerDivision","leagueId":w.l,"seasonId":w.s,
        "expectedRevision":w.rev,"playerId":target,"divisionId":division,"operationId":op});
    let foreign = dispatch(&mut w.db, OWNER, json!({"type":"createLeague","name":"Other","seasonName":"Fall","seasonYear":2026,"operationId":uuid()})).unwrap();
    let foreign_division = dispatch(&mut w.db, OWNER, json!({"type":"createDivision","leagueId":foreign["id"],"seasonId":foreign["seasonId"],"expectedRevision":0,"operationId":uuid(),"name":"U10"})).unwrap();
    let mut crossed = req.clone();
    crossed["divisionId"] = foreign_division["divisionId"].clone();
    assert!(dispatch(&mut w.db, OWNER, crossed.clone()).is_err());
    crossed["seasonId"] = foreign["seasonId"].clone();
    assert!(dispatch(&mut w.db, OWNER, crossed).is_err());
    let mut wrong = req.clone();
    wrong["divisionId"] = json!(uuid());
    assert!(dispatch(&mut w.db, OWNER, wrong).is_err());
    let mut stale = req.clone();
    stale["expectedRevision"] = json!(w.rev - 1);
    assert!(dispatch(&mut w.db, OWNER, stale).is_err());
    let receipt = dispatch(&mut w.db, OWNER, req.clone()).unwrap();
    assert_eq!(
        receipt,
        json!({"id":target,"divisionId":division,"revision":w.rev+1})
    );
    assert_eq!(dispatch(&mut w.db, OWNER, req).unwrap(), receipt);
    w.rev = receipt["revision"].as_i64().unwrap();
    let after = w.call(json!({"type":"readLeague"})).unwrap();
    assert_eq!(after["players"].as_array().unwrap().len(), 2);
    for player in after["players"].as_array().unwrap() {
        if player["id"] == target {
            assert_eq!(player["division_id"], division);
        } else {
            assert!(player["division_id"].is_null());
        }
    }
    let history: String =
        w.db.query_row(
            "SELECT changes FROM local_league_changes WHERE operation_id=?",
            [&op],
            |r| r.get(0),
        )
        .unwrap();
    let audit: Value = serde_json::from_str(&history).unwrap();
    assert_eq!(audit["playerId"], target);
    assert_eq!(audit["after"]["divisionId"], division);
    assert!(w
        .call(json!({"type":"setPlayerDivision","divisionId":division,"playerId":target}))
        .is_err());
}

#[test]
fn one_age_exception_is_reversible_and_survives_registration_reimport() {
    let mut w = Workspace::new();
    let rows = json!([{"first_name":"Same","last_name":"Name","external_registration_id":"ONE","natural_age":8,"division_name":"U10","status":"active"},
                    {"first_name":"Same","last_name":"Name","external_registration_id":"TWO","natural_age":8,"division_name":"U10","status":"active"}]);
    let import = |w: &mut Workspace, rows: &Value| {
        let preview = w
            .call(json!({"type":"previewRegistrations","rows":rows}))
            .unwrap();
        w.call(
            json!({"type":"applyRegistrations","rows":rows,"previewToken":preview["previewToken"]}),
        )
        .unwrap();
    };
    import(&mut w, &rows);
    let state = w.call(json!({"type":"readLeague"})).unwrap();
    let division = state["divisions"][0]["id"].clone();
    let one = state["players"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["external_registration_id"] == "ONE")
        .unwrap()["id"]
        .clone();
    let toggle =
        json!({"type":"setPlayerAgeException","playerId":one,"divisionId":division,"enabled":true});
    let mut wrong = toggle.clone();
    wrong["divisionId"] = json!(uuid());
    assert!(w.call(wrong).is_err());
    w.call(toggle.clone()).unwrap();
    import(&mut w, &rows);
    let state = w.call(json!({"type":"readLeague"})).unwrap();
    let players = state["players"].as_array().unwrap();
    assert!(players
        .iter()
        .any(|p| p["id"] == one && p["ageExceptionDivisionId"] == division));
    assert!(players
        .iter()
        .any(|p| p["id"] != one && p.get("ageExceptionDivisionId").is_none()));
    let mut removed = toggle;
    removed["enabled"] = json!(false);
    w.call(removed).unwrap();
    assert!(w.call(json!({"type":"readLeague"})).unwrap()["players"]
        .as_array()
        .unwrap()
        .iter()
        .all(|p| p.get("ageExceptionDivisionId").is_none()));
}
