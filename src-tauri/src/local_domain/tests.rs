use super::*;

#[test]
fn renamed_divisions_keep_players_and_old_import_labels_in_their_season() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let import = reviewed(
        &mut db,
        import(&league, 0, json!([player("old-id", "Example")])),
    );
    let rows = import["rows"].clone();
    dispatch(&mut db, PROFILE, import).unwrap();
    let snapshot = opened(&mut db, &league);
    let division = &snapshot["divisions"][0];
    let original_id = &division["id"];
    let rename = json!({"type":"renameDivision","operationId":uuid(),"leagueId":league["id"],"seasonId":league["seasonId"],"expectedRevision":1,"divisionId":original_id,"name":"Falcons","genderPolicy":"coed"});
    let renamed = dispatch(&mut db, PROFILE, rename.clone()).unwrap();
    assert_eq!(renamed["importAliases"], json!([division["name"]]));
    assert_eq!(dispatch(&mut db, PROFILE, rename).unwrap(), renamed);
    let pending = reviewed(
        &mut db,
        json!({"type":"applyRegistrations","operationId":uuid(),"leagueId":league["id"],"expectedRevision":2,"rows":rows}),
    );
    let result = dispatch(&mut db, PROFILE, pending).unwrap();
    assert_eq!(result["unchanged"], 1);
    let current = opened(&mut db, &league);
    assert_eq!(current["divisions"].as_array().unwrap().len(), 1);
    assert_eq!(current["divisions"][0]["id"], *original_id);
    assert_eq!(current["players"][0]["id"], snapshot["players"][0]["id"]);
    assert_eq!(current["players"][0]["division_id"], *original_id);
    assert_eq!(current["divisions"][0]["min_age"], 10);
    assert_eq!(current["divisions"][0]["max_age"], 10);
    assert_eq!(current["divisions"][0]["gender_policy"], "coed");
}

#[test]
fn a_case_only_rename_can_be_exported_with_its_previous_aliases() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let created = dispatch(
        &mut db,
        PROFILE,
        json!({"type":"createDivision","operationId":uuid(),
        "expectedRevision":0,"leagueId":league["id"],"seasonId":league["seasonId"],"name":"Élite"}),
    )
    .unwrap();
    let renamed=dispatch(&mut db,PROFILE,json!({"type":"renameDivision","operationId":uuid(),
        "expectedRevision":1,"leagueId":league["id"],"seasonId":league["seasonId"],"divisionId":created["divisionId"],"name":"élite","genderPolicy":"coed"})).unwrap();
    assert_eq!(renamed["importAliases"], json!([]));
    let mut row = player("accented-example", "Example");
    row["division_name"] = json!("Élite");
    let req = reviewed(&mut db, import(&league, 2, json!([row])));
    dispatch(&mut db, PROFILE, req).unwrap();
    let reopened = opened(&mut db, &league);
    assert_eq!(reopened["divisions"].as_array().unwrap().len(), 1);
    assert_eq!(reopened["players"][0]["division_id"], created["divisionId"]);
}

#[test]
fn editing_only_a_format_preserves_the_presence_of_numeric_overrides() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let request = reviewed(&mut db, import(&league, 0, json!([player("17", "River")])));
    dispatch(&mut db, PROFILE, request).unwrap();
    let division = opened(&mut db, &league)["divisions"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let stored = |db: &Connection| {
        let raw: Option<String> = db
            .query_row(
                "SELECT roster_limits FROM local_divisions WHERE id=?",
                [&division],
                |row| row.get(0),
            )
            .unwrap();
        raw.map(|text| serde_json::from_str::<Value>(&text).unwrap())
    };
    let limits = json!({"minRosterSize":10,"targetTeamSize":12,"maxRosterSize":14});
    let set = |revision, format: Option<&str>, format_only| {
        let mut input = limits.clone();
        if let Some(format) = format {
            input["playFormat"] = json!(format);
        }
        json!({"type":"saveDivisionRosterLimits","leagueId":league["id"],"operationId":uuid(),
            "expectedRevision":revision,"divisionId":division,"rosterLimits":input,
            "clearPlayFormat":format.is_none(),"formatOnly":format_only})
    };
    assert_eq!(stored(&db), None);
    dispatch(&mut db, PROFILE, set(1, Some("7v6"), true)).unwrap();
    dispatch(&mut db, PROFILE, set(2, Some("9v9"), true)).unwrap();
    assert_eq!(stored(&db), Some(json!({"playFormat":"9v9"})));
    let mut contradictory = set(3, Some("5v5"), true);
    contradictory["rosterLimits"]["maxRosterSize"] = json!(15);
    assert!(dispatch(&mut db, PROFILE, contradictory)
        .unwrap_err()
        .starts_with("INVALID"));
    dispatch(&mut db, PROFILE, set(3, None, true)).unwrap();
    assert_eq!(stored(&db), None);
    dispatch(&mut db, PROFILE, set(4, Some("7v7"), false)).unwrap();
    dispatch(&mut db, PROFILE, set(5, None, true)).unwrap();
    assert_eq!(stored(&db), Some(limits));
}

#[test]
fn play_format_survives_older_size_edits_until_explicitly_cleared() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let import = reviewed(&mut db, import(&league, 0, json!([player("17", "River")])));
    dispatch(&mut db, PROFILE, import).unwrap();
    let division = opened(&mut db, &league)["divisions"][0]["id"].clone();
    let limits = json!({"minRosterSize":5,"targetTeamSize":8,"maxRosterSize":14});
    let mut set = json!({"type":"saveDivisionRosterLimits","operationId":uuid(),"leagueId":league["id"],"expectedRevision":1,"divisionId":division,"rosterLimits":limits});
    set["rosterLimits"]["playFormat"] = json!("7v7");
    dispatch(&mut db, PROFILE, set.clone()).unwrap();
    let mut older = set.clone();
    older["operationId"] = json!(uuid());
    older["expectedRevision"] = json!(2);
    older["rosterLimits"] = limits.clone();
    assert_eq!(
        dispatch(&mut db, PROFILE, older.clone()).unwrap()["rosterLimits"]["playFormat"],
        "7v7"
    );
    older["operationId"] = json!(uuid());
    older["expectedRevision"] = json!(3);
    older["clearPlayFormat"] = json!(true);
    dispatch(&mut db, PROFILE, older).unwrap();
    assert_eq!(
        opened(&mut db, &league)["divisions"][0]["rosterLimits"],
        limits
    );
    assert!(validate_portable_limits(&json!({"playFormat":"9v9"})).is_ok());
    assert!(validate_portable_limits(&json!({"playFormat":"   "})).is_err());
    assert!(validate_portable_limits(&json!({"playFormat":null})).is_err());
    assert!(validate_portable_limits(&json!({"playFormat":"9v9","maxRosterSize":18})).is_err());
}

#[test]
fn saving_division_rules_keeps_each_division_separate_and_checks_retries() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let l = create(&mut db);
    let req = reviewed(&mut db, import(&l, 0, json!([player("17", "River")])));
    dispatch(&mut db, PROFILE, req).unwrap();
    let original = opened(&mut db, &l);
    let division = &original["divisions"][0];
    assert_eq!(division["rosterLimits"]["maxRosterSize"], 14);
    let limits = json!({"minRosterSize":10,"maxRosterSize":12,"targetTeamSize":12});
    let req = json!({"type":"saveDivisionRosterLimits","operationId":uuid(),"leagueId":l["id"],"expectedRevision":1,"divisionId":division["id"],"rosterLimits":limits});
    let mut invalid = req.clone();
    invalid["rosterLimits"]["minRosterSize"] = json!(13);
    assert!(dispatch(&mut db, PROFILE, invalid)
        .unwrap_err()
        .starts_with("INVALID"));
    let mut foreign = req.clone();
    foreign["divisionId"] = json!(uuid());
    assert!(dispatch(&mut db, PROFILE, foreign)
        .unwrap_err()
        .starts_with("NOT_FOUND"));
    assert_eq!(opened(&mut db, &l), original);
    let result = dispatch(&mut db, PROFILE, req.clone()).unwrap();
    assert_eq!(
        result,
        json!({"divisionId":division["id"],"revision":2,"rosterLimits":limits})
    );
    assert_eq!(dispatch(&mut db, PROFILE, req.clone()).unwrap(), result);
    assert_eq!(opened(&mut db, &l)["divisions"][0]["rosterLimits"], limits);
    let mut stale = req;
    stale["operationId"] = json!(uuid());
    assert!(dispatch(&mut db, PROFILE, stale)
        .unwrap_err()
        .starts_with("STALE"));
}

const PROFILE: &str = "64024d88-6281-4318-b652-ce80129e5ff8";

#[test]
fn a_player_preview_cannot_authorize_another_season_in_the_same_league_at_the_same_revision() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let spring=dispatch(&mut db,PROFILE,json!({"type":"createSeason","leagueId":league["id"],"expectedRevision":0,"operationId":uuid(),"seasonName":"Spring","seasonYear":2027})).unwrap();
    let rows = json!([player("001", "River")]);
    let typed: Vec<registrations::Player> = serde_json::from_value(rows.clone()).unwrap();
    let digest = |season: &Value| {
        registrations::review_token(
            PROFILE,
            league["id"].as_str().unwrap(),
            season.as_str().unwrap(),
            1,
            &typed,
        )
        .map_err(|e| e.0)
        .unwrap()
    };
    assert_ne!(digest(&league["seasonId"]), digest(&spring["seasonId"]));
    let p=dispatch(&mut db,PROFILE,json!({"type":"previewRegistrations","leagueId":league["id"],"seasonId":league["seasonId"],"expectedRevision":1,"rows":rows})).unwrap();
    let req = json!({"type":"applyRegistrations","leagueId":league["id"],"seasonId":spring["seasonId"],"expectedRevision":1,"operationId":uuid(),"previewToken":p["previewToken"],"rows":rows});
    assert!(dispatch(&mut db, PROFILE, req)
        .unwrap_err()
        .starts_with("STALE"));
    assert!(opened(&mut db, &league)["players"]
        .as_array()
        .unwrap()
        .is_empty());
}

#[test]
fn only_an_explicit_team_edit_unlocks_or_renames_and_stale_form_data_cannot_erase_it() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let l = create(&mut db);
    let request = reviewed(&mut db, import(&l, 0, json!([player("15", "River")])));
    dispatch(&mut db, PROFILE, request).unwrap();
    let prior = opened(&mut db, &l);
    let div = &prior["divisions"][0]["id"];
    let member = &prior["players"][0]["id"];
    let team = uuid();
    let roster = |rev, locked, name: &str| json!({"type":"saveRoster","leagueId":l["id"],"expectedRevision":rev,"operationId":uuid(),"divisionId":div,"teams":[{"id":team,"name":name,"locked":locked,"playerIds":[member]}]});
    let edit = |rev, update: Value| json!({"type":"changeTeam","leagueId":l["id"],"seasonId":l["seasonId"],"expectedRevision":rev,"operationId":uuid(),"teamId":team,"edit":update});
    dispatch(&mut db, PROFILE, roster(1, true, "Team One")).unwrap();
    assert!(dispatch(
        &mut db,
        PROFILE,
        edit(2, json!({"type":"rename","name":"River"}))
    )
    .unwrap_err()
    .starts_with("LOCKED"));
    assert!(dispatch(&mut db, PROFILE, roster(2, false, "Team One"))
        .unwrap_err()
        .starts_with("LOCKED"));
    let unlock = edit(2, json!({"type":"lock","locked":false}));
    assert!(dispatch(&mut db, &uuid(), unlock.clone())
        .unwrap_err()
        .starts_with("NOT_FOUND"));
    let ack = dispatch(&mut db, PROFILE, unlock.clone()).unwrap();
    assert_eq!(dispatch(&mut db, PROFILE, unlock).unwrap(), ack);
    assert!(dispatch(
        &mut db,
        PROFILE,
        edit(2, json!({"type":"rename","name":"River"}))
    )
    .unwrap_err()
    .starts_with("STALE"));
    dispatch(
        &mut db,
        PROFILE,
        edit(3, json!({"type":"rename","name":"River"})),
    )
    .unwrap();
    assert!(dispatch(&mut db, PROFILE, roster(4, false, "Team One"))
        .unwrap_err()
        .starts_with("CONFLICT"));
    let current = opened(&mut db, &l);
    assert_eq!(current["teams"][0]["name"], "River");
    assert_eq!(current["teams"][0]["playerIds"], json!([member]));
    assert_eq!(current["runs"][0]["teams"][0]["name"], "Team One");
    let audit: String = db
        .query_row(
            "SELECT changes FROM local_league_changes WHERE league_id=? AND revision=4",
            [l["id"].as_str().unwrap()],
            |r| r.get(0),
        )
        .unwrap();
    let audit: Value = serde_json::from_str(&audit).unwrap();
    assert_eq!(audit["action"], "team.renamed");
    assert_eq!(audit["before"]["name"], "Team One");
    assert_eq!(audit["after"]["name"], "River");
}

fn uuid() -> String {
    Uuid::new_v4().to_string()
}

fn create(db: &mut Connection) -> Value {
    dispatch(db,PROFILE,json!({"type":"createLeague","operationId":uuid(),"name":"Practice League","seasonName":"Autumn","seasonYear":2026})).unwrap()
}

fn player(reg: &str, name: &str) -> Value {
    json!({"first_name":name,"last_name":"Example","external_registration_id":reg,"division_name":"U10","status":"active","natural_age":10})
}

fn opened(db: &mut Connection, league: &Value) -> Value {
    dispatch(
        db,
        PROFILE,
        json!({"type":"readLeague","leagueId":league["id"]}),
    )
    .unwrap()
}

fn import(league: &Value, rev: i64, rows: Value) -> Value {
    json!({"type":"applyRegistrations","operationId":uuid(),"leagueId":league["id"],"expectedRevision":rev,"rows":rows,"previewToken":"unreviewed"})
}

fn preview(db: &mut Connection, request: &Value) -> std::result::Result<Value, String> {
    dispatch(
        db,
        PROFILE,
        json!({"type":"previewRegistrations","leagueId":request["leagueId"],
        "expectedRevision":request["expectedRevision"],"rows":request["rows"]}),
    )
}

fn reviewed(db: &mut Connection, mut request: Value) -> Value {
    request["previewToken"] = preview(db, &request).unwrap()["previewToken"].clone();
    request
}

#[test]
fn cold_reopen_keeps_independent_leagues_ids_runs_members_and_the_once_only_receipt() {
    let file = std::env::temp_dir().join(format!("squadlogic-domain-{}.db", uuid()));
    let mut db = Connection::open(&file).unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let other = create(&mut db);
    let apply = import(
        &league,
        0,
        json!([player("001", "River"), player("002", "Sky")]),
    );
    let apply = reviewed(&mut db, apply);
    let ack = dispatch(&mut db, PROFILE, apply.clone()).unwrap();
    assert_eq!(
        ack,
        json!({"revision":1,"created":2,"updated":0,"unchanged":0})
    );
    let first = opened(&mut db, &league);
    let ids: Vec<_> = first["players"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["id"].clone())
        .collect();
    let team = json!({"id":uuid(),"name":"U10 Team 01","locked":true,"playerIds":[ids[0]]});
    let second = json!({"id":uuid(),"name":"U10 Team 02","locked":false,"playerIds":[ids[1]]});
    let save = json!({"type":"saveRoster","operationId":uuid(),"leagueId":league["id"],"expectedRevision":1,
        "divisionId":first["divisions"][0]["id"],"teams":[team,second]});
    let roster_ack = dispatch(&mut db, PROFILE, save.clone()).unwrap();
    drop(db);
    let mut db = Connection::open(&file).unwrap();
    migrate(&mut db).unwrap();
    assert_eq!(dispatch(&mut db, PROFILE, apply.clone()).unwrap(), ack);
    assert_eq!(
        dispatch(&mut db, PROFILE, save.clone()).unwrap(),
        roster_ack
    );
    let saved = opened(&mut db, &league);
    assert_eq!(saved["league"]["revision"], 2);
    assert_eq!(saved["runs"][0]["id"], roster_ack["runId"]);
    assert_eq!(saved["teams"][0]["id"], team["id"]);
    assert_eq!(saved["teams"][0]["playerIds"], team["playerIds"]);
    assert_eq!(opened(&mut db, &other)["players"], json!([]));
    assert_eq!(
        dispatch(&mut db, &uuid(), json!({"type":"listLeagues"})).unwrap(),
        json!([])
    );
    assert!(dispatch(
        &mut db,
        &uuid(),
        json!({"type":"readLeague","leagueId":league["id"]})
    )
    .unwrap_err()
    .starts_with("NOT_FOUND"));
    let mut changed = save;
    changed["operationId"] = json!(uuid());
    changed["expectedRevision"] = json!(2);
    changed["teams"][0]["playerIds"] = json!([]);
    assert!(dispatch(&mut db, PROFILE, changed)
        .unwrap_err()
        .starts_with("LOCKED"));
    let mut reused = apply;
    reused["rows"][0]["last_name"] = json!("Other");
    assert!(dispatch(&mut db, PROFILE, reused)
        .unwrap_err()
        .starts_with("CONFLICT"));
    assert_eq!(opened(&mut db, &league), saved);
    drop(db);
    std::fs::remove_file(file).unwrap();
}

#[test]
fn imports_preserve_existing_identity_and_reject_stale_or_unallowlisted_changes_atomically() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let mut first = player("001", "River");
    first["years_played"] = json!(2);
    let first = reviewed(&mut db, import(&league, 0, json!([first])));
    dispatch(&mut db, PROFILE, first).unwrap();
    let before = opened(&mut db, &league);
    let req = import(&league, 1, json!([player("001", "Riley")]));
    let proposal = preview(&mut db, &req).unwrap();
    assert_eq!(proposal["created"], 0);
    assert_eq!(proposal["updated"], 1);
    assert_eq!(
        proposal["changes"][0]["fields"],
        json!([{"field":"first_name","before":"River","after":"Riley"}])
    );
    assert_eq!(proposal["changes"][0]["previousActor"], PROFILE);
    assert!(proposal["changes"][0]["previousAt"]
        .as_str()
        .unwrap()
        .ends_with('Z'));
    assert_eq!(opened(&mut db, &league), before);
    let mut req = reviewed(&mut db, req);
    req["rows"][0]["first_name"] = json!("Different edit");
    assert!(dispatch(&mut db, PROFILE, req.clone())
        .unwrap_err()
        .starts_with("STALE"));
    req["rows"][0]["first_name"] = json!("Riley");
    assert_eq!(dispatch(&mut db, PROFILE, req).unwrap()["updated"], 1);
    let after = opened(&mut db, &league);
    assert_eq!(after["players"][0]["id"], before["players"][0]["id"]);
    assert_eq!(after["players"][0]["years_played"], 2);
    assert_eq!(after["players"][0]["first_name"], "Riley");
    let identical = preview(
        &mut db,
        &import(&league, 2, json!([player("001", "Riley")])),
    )
    .unwrap();
    assert_eq!(identical["unchanged"], 1);
    assert_eq!(identical["updated"], 0);
    assert_eq!(identical["changes"], json!([]));
    let stale = import(&league, 1, json!([player("002", "Sky")]));
    assert!(dispatch(&mut db, PROFILE, stale)
        .unwrap_err()
        .starts_with("STALE"));
    let mut raw = player("raw", "Blocked");
    raw["date_of_birth"] = json!("2016-01-01");
    let rejected = import(&league, 2, json!([player("new", "First"), raw]));
    assert!(dispatch(&mut db, PROFILE, rejected)
        .unwrap_err()
        .starts_with("INVALID"));
    let mut invalid = player("bad", "Bad");
    invalid["natural_age"] = json!(99);
    assert!(preview(
        &mut db,
        &import(&league, 2, json!([player("new", "First"), invalid]))
    )
    .unwrap_err()
    .starts_with("INVALID"));
    assert_eq!(opened(&mut db, &league), after);
    assert_eq!(
        db.query_row::<i64, _, _>(
            "SELECT COUNT(*) FROM local_league_changes WHERE sync_state='pending'",
            [],
            |r| r.get(0)
        )
        .unwrap(),
        3
    );
}

#[test]
fn no_registration_id_inserts_per_file_and_replays_once_after_a_lost_response() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let l = create(&mut db);
    let mut row = player("ignored", "Repeat");
    row["external_registration_id"] = Value::Null;
    let req = reviewed(&mut db, import(&l, 0, json!([row])));
    let first = dispatch(&mut db, PROFILE, req.clone()).unwrap();
    assert_eq!(dispatch(&mut db, PROFILE, req).unwrap(), first);
    let next = reviewed(&mut db, import(&l, 1, json!([row])));
    assert_eq!(dispatch(&mut db, PROFILE, next).unwrap()["created"], 1);
    let saved = opened(&mut db, &l);
    let players = saved["players"].as_array().unwrap();
    assert_eq!(players.len(), 2);
    assert_ne!(players[0]["id"], players[1]["id"]);
}

#[test]
fn saved_run_restores_placement_reasons_and_refuses_a_foreign_diagnostic() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let l = create(&mut db);
    let mut held = player("002", "Waitlisted");
    held["status"] = json!("waitlist");
    let req = reviewed(
        &mut db,
        import(&l, 0, json!([player("001", "River"), held])),
    );
    dispatch(&mut db, PROFILE, req).unwrap();
    let snapshot = opened(&mut db, &l);
    let players = snapshot["players"].as_array().unwrap();
    let active = players.iter().find(|p| p["status"] == "active").unwrap();
    let held = players.iter().find(|p| p["status"] == "waitlist").unwrap();
    let div = &snapshot["divisions"][0]["id"];
    let mut req = json!({"type":"saveRoster","operationId":uuid(),"leagueId":l["id"],"expectedRevision":1,"divisionId":div,
    "teams":[{"id":uuid(),"name":"Team","locked":false,"playerIds":[active["id"]]}],
    "diagnostics":{"unplaced":[{"reason":"waitlisted","playerIds":[held["id"]]}],"playUp":[
      {"playerId":held["id"],"kind":"requested-own-division","requested":true,"naturalAge":10,"registeredDivision":div,"playedDivision":div,"heldSeat":false}
    ]}});
    let mut wrong = req.clone();
    wrong["diagnostics"]["unplaced"][0]["playerIds"][0] = json!(uuid());
    assert!(dispatch(&mut db, PROFILE, wrong)
        .unwrap_err()
        .starts_with("INVALID"));
    assert_eq!(opened(&mut db, &l)["runs"], json!([]));
    dispatch(&mut db, PROFILE, req.clone()).unwrap();
    let history = opened(&mut db, &l);
    let reason = &history["runs"][0]["diagnostics"];
    assert_eq!(
        reason["unplaced"][0]["players"][0]["name"],
        "Waitlisted Example"
    );
    assert_eq!(reason["playUp"][0]["playedDivisionName"], "U10");
    req["operationId"] = json!(uuid());
    req["expectedRevision"] = json!(2);
    req["diagnostics"]["playUp"][0]["date_of_birth"] = json!("2016-01-01");
    assert!(dispatch(&mut db, PROFILE, req)
        .unwrap_err()
        .starts_with("INVALID"));
    assert_eq!(opened(&mut db, &l), history);
}

#[test]
fn an_existing_waitlisted_player_retains_only_the_original_seat_after_a_registration_import() {
    let mut db = Connection::open_in_memory().unwrap();
    migrate(&mut db).unwrap();
    let league = create(&mut db);
    let seed = reviewed(
        &mut db,
        import(
            &league,
            0,
            json!([player("1", "River"), player("2", "East")]),
        ),
    );
    dispatch(&mut db, PROFILE, seed).unwrap();
    let snapshot = opened(&mut db, &league);
    let id = |snap: &Value, key: &str| {
        snap["players"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["external_registration_id"] == key)
            .unwrap()["id"]
            .clone()
    };
    let a = uuid();
    let b = uuid();
    let incumbent = id(&snapshot, "1");
    let east = id(&snapshot, "2");
    let mut save = json!({"type":"saveRoster","leagueId":league["id"],"expectedRevision":1,"operationId":uuid(),"divisionId":snapshot["divisions"][0]["id"],"teams":[{"id":a,"name":"Park","locked":false,"playerIds":[incumbent]},{"id":b,"name":"Hill","locked":false,"playerIds":[east]}]});
    dispatch(&mut db, PROFILE, save.clone()).unwrap();
    let mut wait = player("1", "River");
    wait["status"] = json!("waitlist");
    let mut unseated = player("4", "Unseated");
    unseated["status"] = json!("waitlist");
    let change = reviewed(
        &mut db,
        import(&league, 2, json!([wait, player("3", "Late"), unseated])),
    );
    dispatch(&mut db, PROFILE, change).unwrap();
    let next = opened(&mut db, &league);
    save["operationId"] = json!(uuid());
    save["expectedRevision"] = json!(3);
    save["teams"][1]["playerIds"] = json!([east, id(&next, "3")]);
    let mut moved = save.clone();
    moved["teams"][0]["playerIds"] = json!([]);
    moved["teams"][1]["playerIds"] = json!([east, incumbent, id(&next, "3")]);
    assert!(dispatch(&mut db, PROFILE, moved)
        .unwrap_err()
        .starts_with("INVALID"));
    let mut added = save.clone();
    added["teams"][0]["playerIds"] = json!([incumbent, id(&next, "4")]);
    assert!(dispatch(&mut db, PROFILE, added).is_err());
    dispatch(&mut db, PROFILE, save).unwrap();
    let persisted = opened(&mut db, &league);
    assert_eq!(
        persisted["teams"]
            .as_array()
            .unwrap()
            .iter()
            .find(|t| t["id"] == a)
            .unwrap()["playerIds"],
        json!([incumbent])
    );
    assert_eq!(
        persisted["players"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["id"] == incumbent)
            .unwrap()["status"],
        "waitlist"
    );
}

#[test]
fn persists_the_reviewed_buddy_name_and_played_division_and_refuses_foreign_buddies() {
    let path = std::env::temp_dir().join(format!("squadlogic-reviewed-buddy-{}.sqlite", uuid()));
    let mut db = Connection::open(&path).unwrap();
    migrate(&mut db).unwrap();
    let l = create(&mut db);
    let r = reviewed(
        &mut db,
        import(&l, 0, json!([player("1", "River"), player("2", "Sky")])),
    );
    dispatch(&mut db, PROFILE, r).unwrap();
    let snap = opened(&mut db, &l);
    let one = &snap["players"][0];
    let two = &snap["players"][1];
    let div = &snap["divisions"][0]["id"];
    let entry = json!({"playerId":one["id"],"kind":"play-up","requested":false,"ageExceptionApplied":true,"naturalAge":8,"registeredDivision":div,"playedDivision":div,"heldSeat":false,"buddyFacts":{"playerId":two["id"],"divisionId":div}});
    let mut save = json!({"type":"saveRoster","operationId":uuid(),"leagueId":l["id"],"expectedRevision":1,"divisionId":div,"teams":[{"id":uuid(),"name":"Team","locked":false,"playerIds":[one["id"],two["id"]]}],"diagnostics":{"unplaced":[],"playUp":[entry]}});
    save["diagnostics"]["playerFacts"] = json!([{"playerId":one["id"],"placement":"play_up","waitlisted":false,"naturalAge":8},{"playerId":two["id"],"placement":"unknown","waitlisted":false,"naturalAge":null}]);
    let mut missing = save.clone();
    missing["diagnostics"]["playerFacts"]
        .as_array_mut()
        .unwrap()
        .pop();
    assert!(dispatch(&mut db, PROFILE, missing).is_err());
    let mut foreign = save.clone();
    foreign["diagnostics"]["playUp"][0]["buddyFacts"]["playerId"] = json!(uuid());
    assert!(dispatch(&mut db, PROFILE, foreign).is_err());
    let mut wrong = save.clone();
    wrong["diagnostics"]["playUp"][0]["buddyFacts"]["divisionId"] = json!(uuid());
    assert!(dispatch(&mut db, PROFILE, wrong).is_err());
    dispatch(&mut db, PROFILE, save.clone()).unwrap();
    drop(db);
    let mut db = Connection::open(&path).unwrap();
    migrate(&mut db).unwrap();
    let historical = opened(&mut db, &l)["runs"][0]["diagnostics"]["playUp"][0].clone();
    assert_eq!(historical["ageExceptionApplied"], true);
    assert_eq!(historical["buddyId"], two["id"]);
    assert_eq!(
        historical["buddyName"],
        format!("{} Example", two["first_name"].as_str().unwrap())
    );
    assert_eq!(historical["buddyDivision"], *div);
    assert_eq!(historical["buddyDivisionName"], "U10");
    assert_eq!(historical["buddyInPlayedDivision"], true);
    save["operationId"] = json!(uuid());
    save["expectedRevision"] = json!(2);
    save["diagnostics"]["playUp"][0]["buddyFacts"] = json!({"playerId":null,"divisionId":null});
    dispatch(&mut db, PROFILE, save).unwrap();
    assert_eq!(
        opened(&mut db, &l)["runs"][0]["diagnostics"]["playUp"][0].get("buddyId"),
        Some(&Value::Null)
    );
    drop(db);
    std::fs::remove_file(path).unwrap();
}
