use super::*;
const OWNER: &str = "34938530-4ec0-4c60-b7b4-a715d955f30a";
fn uuid() -> String {
    Uuid::new_v4().to_string()
}
struct League {
    db: Connection,
    l: String,
    s: String,
    revision: i64,
    div: String,
    home: String,
    away: String,
}
impl League {
    fn send(&mut self, mut request: Value) -> std::result::Result<Value, String> {
        request["operationId"] = json!(uuid());
        request["leagueId"] = json!(self.l);
        request["seasonId"] = json!(self.s);
        request["expectedRevision"] = json!(self.revision);
        let receipt = dispatch(&mut self.db, OWNER, request)?;
        self.revision = receipt["revision"].as_i64().unwrap();
        Ok(receipt)
    }
    fn edit(&mut self, edit: Value) -> std::result::Result<Value, String> {
        self.send(json!({"type":"changeSchedule","edit":edit}))
    }
    fn facility(&mut self, record: Value) -> Value {
        self.send(json!({"type":"saveFacility","record":record}))
            .unwrap()["id"]
            .clone()
    }
    fn read(&mut self) -> Value {
        dispatch(
            &mut self.db,
            OWNER,
            json!({"type":"readSchedule","leagueId":self.l,"seasonId":self.s}),
        )
        .unwrap()
    }
    fn new() -> Self {
        let mut db = Connection::open_in_memory().unwrap();
        migrate(&mut db).unwrap();
        let l=dispatch(&mut db,OWNER,json!({"type":"createLeague","name":"Local club","seasonName":"Autumn","seasonYear":2026,"operationId":uuid()})).unwrap();
        let mut f = Self {
            db,
            l: l["id"].as_str().unwrap().into(),
            s: l["seasonId"].as_str().unwrap().into(),
            revision: 0,
            div: String::new(),
            home: uuid(),
            away: uuid(),
        };
        let rows = json!([{"first_name":"River","last_name":"Example","natural_age":10,"external_registration_id":"A","division_name":"U10","status":"active"},{"first_name":"Sky","last_name":"Example","natural_age":10,"external_registration_id":"B","division_name":"U10","status":"active"}]);
        let p=dispatch(&mut f.db,OWNER,json!({"type":"previewRegistrations","leagueId":f.l,"seasonId":f.s,"expectedRevision":0,"rows":rows})).unwrap();
        f.send(json!({"type":"applyRegistrations","rows":rows,"previewToken":p["previewToken"]}))
            .unwrap();
        let league = dispatch(
            &mut f.db,
            OWNER,
            json!({"type":"readLeague","leagueId":f.l,"seasonId":f.s}),
        )
        .unwrap();
        f.div = league["divisions"][0]["id"].as_str().unwrap().into();
        f.send(json!({"type":"saveRoster","divisionId":f.div,"teams":[{"id":f.home,"name":"River Team","locked":false,"playerIds":[league["players"][0]["id"]]},{"id":f.away,"name":"Sky Team","locked":false,"playerIds":[league["players"][1]["id"]]}]})).unwrap();
        f.send(json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":"2026-11-30"}})).unwrap();
        f
    }
    fn field(&mut self) -> Value {
        let v = self.facility(json!({"kind":"location","name":"Park","lighting_available":true}));
        self.facility(json!({"kind":"field","name":"Ground","location_id":v,"supports_halves":false,"priority_rating":1,"active":true}))
    }
}

#[test]
fn stage_only_apply_current_then_publish_score_hold_the_original_game() {
    let mut l = League::new();
    let field = l.field();
    let slot=l.facility(json!({"kind":"gameSlot","field_id":field,"slot_date":"2026-09-12","start_time":"10:00","end_time":"11:00","capacity":1,"week_index":1}));
    let second=l.facility(json!({"kind":"gameSlot","field_id":field,"slot_date":"2026-09-13","start_time":"10:00","end_time":"11:00","capacity":1,"week_index":1}));
    let gid = uuid();
    let g = json!({"id":gid,"homeTeamId":l.home,"awayTeamId":l.away,"divisionId":l.div,"weekIndex":1,"slotId":slot,"start":"2026-09-12T17:00:00Z","end":"2026-09-12T18:00:00Z","published":false,"scored":false});
    let review = json!({"kind":"games","assignments":[g],"unplaced":[],"byes":[],"findings":[]});
    let mut hollow = review.clone();
    hollow["assignments"] = json!([]);
    assert!(l
        .edit(json!({"type":"stage","review":hollow}))
        .unwrap_err()
        .contains("omits a matchup"));
    let staged = l.edit(json!({"type":"stage","review":review})).unwrap();
    assert_eq!(l.read()["games"], json!([]));
    assert_eq!(l.read()["staged"]["games"]["id"], staged["runId"]);
    l.facility(json!({"kind":"location","name":"Other Park","lighting_available":null}));
    assert!(l
        .edit(json!({"type":"apply","runId":staged["runId"]}))
        .unwrap_err()
        .starts_with("STALE"));
    let stage = l.edit(json!({"type":"stage","review":review})).unwrap();
    l.edit(json!({"type":"apply","runId":stage["runId"]}))
        .unwrap();
    assert_eq!(l.read()["games"][0]["id"], gid);
    l.edit(json!({"type":"moveGame","gameId":gid,"slotId":second}))
        .unwrap();
    l.edit(json!({"type":"publishGame","gameId":gid,"published":true}))
        .unwrap();
    assert!(l
        .edit(json!({"type":"moveGame","gameId":gid,"slotId":slot}))
        .unwrap_err()
        .starts_with("LOCKED"));
    l.edit(json!({"type":"scoreGame","gameId":gid,"homeScore":0,"awayScore":2}))
        .unwrap();
    l.edit(json!({"type":"publishGame","gameId":gid,"published":false}))
        .unwrap();
    assert!(l
        .edit(json!({"type":"moveGame","gameId":gid,"slotId":slot}))
        .unwrap_err()
        .starts_with("LOCKED"));
    let held = l.read();
    assert_eq!(
        held["games"][0]["score"],
        json!({"homeScore":0,"awayScore":2})
    );
    let mut current = held["games"][0].clone();
    current.as_object_mut().unwrap().remove("score");
    let mut r = review;
    r["assignments"] = json!([current]);
    let kept = l.edit(json!({"type":"stage","review":r})).unwrap();
    l.edit(json!({"type":"apply","runId":kept["runId"]}))
        .unwrap();
    assert_eq!(l.read()["games"], held["games"]);
    assert!(l
        .edit(json!({"type":"scoreGame","gameId":gid,"homeScore":null,"awayScore":0}))
        .is_err());
    assert!(l
        .edit(json!({"type":"scoreGame","gameId":gid,"homeScore":32768,"awayScore":0}))
        .is_err());
    l.edit(json!({"type":"scoreGame","gameId":gid,"homeScore":null,"awayScore":null}))
        .unwrap();
    assert_eq!(l.read()["games"][0]["score"], Value::Null);
    let shortage = uuid();
    let review = json!({"kind":"games","assignments":[],"unplaced":[{"id":shortage,"divisionId":l.div,"homeTeamId":l.home,"awayTeamId":l.away,"weekIndex":1,"reason":"no-slot-available"}],"byes":[],"findings":[]});
    let run = l.edit(json!({"type":"stage","review":review})).unwrap();
    l.edit(json!({"type":"apply","runId":run["runId"]}))
        .unwrap();
    l.edit(json!({"type":"moveGame","gameId":shortage,"slotId":slot}))
        .unwrap();
    let placed = l.read();
    assert_eq!(placed["games"][0]["id"], shortage);
    assert_eq!(placed["unplaced"]["games"], json!([]));
}

#[test]
fn frozen_practices_and_time_tbd_persist_and_zeros_are_not_losses() {
    let mut l = League::new();
    let field = l.field();
    let slot=l.facility(json!({"kind":"practiceSlot","field_id":field,"day_of_week":"mon","start_time":"17:00","end_time":"18:00","capacity":1}));
    let practice = uuid();
    let row = json!({"id":practice,"teamId":l.home,"divisionId":l.div,"slotId":slot,"firstDate":"2026-09-07","lastDate":"2026-11-30","locked":false});
    let mut review = json!({"kind":"practices","assignments":[row],"unplaced":[{"id":uuid(),"teamId":l.away,"divisionId":l.div,"reason":"no-slot-available"}],"byes":[],"findings":[]});
    let stage = l.edit(json!({"type":"stage","review":review})).unwrap();
    l.edit(json!({"type":"apply","runId":stage["runId"]}))
        .unwrap();
    assert_eq!(l.read()["unplaced"]["practices"][0]["teamId"], l.away);
    l.edit(json!({"type":"movePractice","practiceId":practice,"slotId":slot,"locked":true}))
        .unwrap();
    assert!(l
        .edit(json!({"type":"stage","review":review}))
        .unwrap_err()
        .contains("lock state"));
    review["assignments"][0]["locked"] = json!(true);
    review["unplaced"] = json!([]);
    assert!(l
        .edit(json!({"type":"stage","review":review}))
        .unwrap_err()
        .contains("accounted"));
    assert_eq!(l.read()["practices"][0]["locked"], true);
    let short = l.read()["unplaced"]["practices"][0]["id"].clone();
    let open=l.facility(json!({"kind":"practiceSlot","field_id":field,"day_of_week":"wed","start_time":"17:00","end_time":"18:00","capacity":1}));
    assert!(l
        .edit(json!({"type":"movePractice","practiceId":short,"slotId":open,"locked":false}))
        .unwrap_err()
        .contains("first date"));
    assert_eq!(l.read()["unplaced"]["practices"][0]["id"], short);
    l.edit(json!({"type":"movePractice","practiceId":short,"slotId":open,"locked":false,"firstDate":"2026-09-02","lastDate":"2026-11-30"})).unwrap();
    assert_eq!(l.read()["unplaced"]["practices"], json!([]));
    let change_slot = json!({"kind":"practiceSlot","id":open,"field_id":field,"day_of_week":"wed","start_time":"18:00","end_time":"19:00","capacity":1});
    assert!(l
        .send(json!({"type":"saveFacility","record":change_slot}))
        .unwrap_err()
        .starts_with("CONFLICT"));
}

#[test]
fn an_odd_round_robin_accounts_for_every_independently_registered_teams_bye() {
    let mut l = League::new();
    let third = uuid();
    let season = dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"readLeague","leagueId":l.l,"seasonId":l.s}),
    )
    .unwrap();
    let mut teams = season["teams"].as_array().unwrap().clone();
    for team in &mut teams {
        team.as_object_mut().unwrap().remove("divisionId");
    }
    teams.push(json!({"id":third,"name":"Third Team","locked":false,"playerIds":[]}));
    l.send(json!({"type":"saveRoster","divisionId":l.div,"teams":teams}))
        .unwrap();
    let participants = [&l.home, &l.away, &third];
    let mut byes = Vec::new();
    let mut unplaced = Vec::new();
    for i in 0..3 {
        byes.push(json!({"divisionId":l.div,"teamId":participants[i],"weekIndex":i+1}));
        unplaced.push(json!({"id":uuid(),"divisionId":l.div,"homeTeamId":participants[(i+1)%3],"awayTeamId":participants[(i+2)%3],"weekIndex":i+1,"reason":"no-slot-available"}));
    }
    let mut review =
        json!({"kind":"games","assignments":[],"unplaced":unplaced,"byes":byes,"findings":[]});
    let omitted = review["byes"].as_array_mut().unwrap().pop().unwrap();
    assert!(l
        .edit(json!({"type":"stage","review":review}))
        .unwrap_err()
        .contains("omits a team's bye"));
    review["byes"].as_array_mut().unwrap().push(omitted);
    let saved = l.edit(json!({"type":"stage","review":review})).unwrap();
    l.edit(json!({"type":"apply","runId":saved["runId"]}))
        .unwrap();
    // Two different kickoffs in one week are valid availability. A shared team still
    // cannot play both fixtures, including when placing one from TIME TBD.
    let field = l.field();
    let first = l.facility(json!({"kind":"gameSlot","field_id":field,"slot_date":"2026-09-12","start_time":"10:00","end_time":"11:00","capacity":1,"week_index":1}));
    let next = l.facility(json!({"kind":"gameSlot","field_id":field,"slot_date":"2026-09-13","start_time":"11:00","end_time":"12:00","capacity":1,"week_index":1}));
    let later = l.facility(json!({"kind":"gameSlot","field_id":field,"slot_date":"2026-09-19","start_time":"11:00","end_time":"12:00","capacity":1,"week_index":2}));
    l.edit(json!({"type":"moveGame","gameId":unplaced[0]["id"],"slotId":first}))
        .unwrap();
    assert!(l
        .edit(json!({"type":"moveGame","gameId":unplaced[1]["id"],"slotId":next}))
        .unwrap_err()
        .contains("twice in the same week"));
    assert_eq!(l.read()["unplaced"]["games"].as_array().unwrap().len(), 2);
    l.edit(json!({"type":"moveGame","gameId":unplaced[1]["id"],"slotId":later}))
        .unwrap();
    assert!(l
        .edit(json!({"type":"moveGame","gameId":unplaced[1]["id"],"slotId":next}))
        .unwrap_err()
        .contains("twice in the same week"));
}

#[test]
fn an_explicit_full_field_shares_ground_with_either_half() {
    let field = uuid();
    let units = json!({"fieldSubunits":[{"id":"a","label":"Half A"},{"id":"b","label":"Half B"},{"id":"f","label":"Full"}]});
    let slot = |id: &str| json!({"field_id":field,"field_subunit_id":id});
    assert!(matches!(
        validation::same_ground(&units, &slot("a"), &slot("f")),
        Ok(true)
    ));
    assert!(matches!(
        validation::same_ground(&units, &slot("a"), &slot("b")),
        Ok(false)
    ));
}

#[test]
fn retired_field_keeps_saved_practice_and_rejects_new_placements() {
    let mut l = League::new();
    let field = l.field();
    let slot = l.facility(json!({"kind":"practiceSlot","field_id":field,"day_of_week":"mon","start_time":"17:00","end_time":"18:00","capacity":2}));
    let practice = json!({"id":uuid(),"teamId":l.home,"divisionId":l.div,"slotId":slot,"firstDate":"2026-09-07","lastDate":"2026-11-30","locked":false});
    let short =
        json!({"id":uuid(),"teamId":l.away,"divisionId":l.div,"reason":"no-slot-available"});
    let review = json!({"kind":"practices","assignments":[practice],"unplaced":[short],"byes":[],"findings":[]});
    let saved = l.edit(json!({"type":"stage","review":review})).unwrap();
    l.edit(json!({"type":"apply","runId":saved["runId"]}))
        .unwrap();
    let facilities = dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"readFacilities","leagueId":l.l,"seasonId":l.s}),
    )
    .unwrap();
    let mut retired = facilities["fields"][0].clone();
    retired["active"] = json!(false);
    l.facility(retired);
    l.edit(json!({"type":"stage","review":review})).unwrap();
    let mut extra = practice.clone();
    extra["id"] = short["id"].clone();
    extra["teamId"] = short["teamId"].clone();
    let new_review = json!({"kind":"practices","assignments":[practice,extra],"unplaced":[],"byes":[],"findings":[]});
    assert!(l
        .edit(json!({"type":"stage","review":new_review}))
        .unwrap_err()
        .contains("active field"));
    assert!(l.edit(json!({"type":"movePractice","practiceId":short["id"],"slotId":slot,"locked":false,"firstDate":"2026-09-07","lastDate":"2026-11-30"})).unwrap_err().contains("active field"));
    l.edit(json!({"type":"movePractice","practiceId":practice["id"],"slotId":slot,"locked":false,"lastDate":"2026-11-23"})).unwrap();
    assert_eq!(l.read()["practices"][0]["lastDate"], "2026-11-23");
}
