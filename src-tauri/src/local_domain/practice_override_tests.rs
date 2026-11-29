use super::*;

fn inspect(l: &mut League, change: &Value) -> std::result::Result<Value, String> {
    dispatch(
        &mut l.db,
        OWNER,
        json!({"type":"previewPracticeOverride","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"change":change}),
    )
}
fn apply(l: &mut League, change: &Value) -> std::result::Result<Value, String> {
    let p = inspect(l, change)?;
    l.send(json!({"type":"applyPracticeOverride","change":change,"previewToken":p["previewToken"]}))
}
#[test]
fn a_relocated_or_time_tbd_occurrence_changes_just_its_window_and_protects_the_released_place() {
    let mut l = League::new();
    let ground = l.field();
    let slot = |l: &mut League, day: &str| {
        l.facility(json!({"kind":"practiceSlot","day_of_week":day,"field_id":ground,"start_time":"16:00","end_time":"17:00","capacity":1}))
    };
    let (mon, tue) = (slot(&mut l, "mon"), slot(&mut l, "tue"));
    let first = uuid();
    let second = uuid();
    let row = json!({"id":first,"teamId":l.home,"divisionId":l.div,"slotId":mon,"firstDate":"2026-09-01","lastDate":"2026-11-30","locked":false});
    let shortage =
        json!({"id":second,"divisionId":l.div,"teamId":l.away,"reason":"no-slot-available"});
    let run=l.edit(json!({"type":"stage","review":{"kind":"practices","assignments":[row],"unplaced":[shortage],"byes":[],"findings":[]}})).unwrap();
    l.edit(json!({"type":"apply","runId":run["runId"]}))
        .unwrap();
    let key = uuid();
    let moved = json!({"type":"recordException","id":key,"practiceId":first,"firstDate":"2026-09-07","lastDate":"2026-09-08","kind":"relocated","slotId":tue});
    let preview = inspect(&mut l, &moved).unwrap();
    assert_eq!(preview["after"]["slotId"], tue);
    assert_eq!(l.read()["practiceExceptions"], json!([]));
    let mut drift = moved.clone();
    drift["lastDate"] = json!("2026-09-15");
    assert!(l.send(json!({"type":"applyPracticeOverride","change":drift,"previewToken":preview["previewToken"]})).unwrap_err().starts_with("STALE"));
    apply(&mut l, &moved).unwrap();
    let mut overlapping = moved.clone();
    overlapping["id"] = json!(uuid());
    assert!(inspect(&mut l, &overlapping)
        .unwrap_err()
        .starts_with("CONFLICT"));
    let mut foreign = moved.clone();
    foreign["practiceId"] = json!(uuid());
    assert!(inspect(&mut l, &foreign).is_err());
    let reserve = json!({"type":"movePractice","practiceId":second,"slotId":tue,"firstDate":"2026-09-08","lastDate":"2026-09-08","locked":false});
    assert!(l.edit(reserve).is_err());
    l.edit(json!({"type":"movePractice","practiceId":second,"slotId":mon,"firstDate":"2026-09-07","lastDate":"2026-09-07","locked":false})).unwrap();
    assert!(inspect(&mut l, &json!({"type":"withdrawException","id":key})).is_err());
    let tbd = json!({"type":"recordException","id":uuid(),"practiceId":first,"firstDate":"2026-09-14","lastDate":"2026-09-14","kind":"time_tbd","reason":"past-sunset","causeKind":"daylight"});
    apply(&mut l, &tbd).unwrap();
    let renewed = l.read();
    assert_eq!(renewed["practices"].as_array().unwrap().len(), 2);
    assert_eq!(renewed["practiceExceptions"].as_array().unwrap().len(), 2);
    assert_eq!(renewed["practiceExceptions"][1]["reason"], "past-sunset");
    l.edit(json!({"type":"movePractice","practiceId":first,"slotId":mon,"locked":true}))
        .unwrap();
    assert!(
        inspect(&mut l, &json!({"type":"withdrawException","id":tbd["id"]}))
            .unwrap_err()
            .starts_with("LOCKED")
    );
    l.edit(json!({"type":"movePractice","practiceId":first,"slotId":mon,"locked":false}))
        .unwrap();
    apply(&mut l, &json!({"type":"withdrawException","id":tbd["id"]})).unwrap();
    assert!(l.read()["practiceExceptions"][1]["withdrawnAt"].is_string());
}

#[test]
fn end_dates_follow_relocated_practices_and_an_occupied_slot_can_be_relabelled() {
    let mut l = League::new();
    let venue = l.facility(json!({"kind":"location","name":"Park","lighting_available":true}));
    let ground = |name: &str| json!({"kind":"field","name":name,"location_id":venue,"active":true,"supports_halves":false,"priority_rating":1});
    let mut west = ground("West");
    west["id"] = l.facility(west.clone());
    let mut east = ground("East");
    east["id"] = l.facility(east.clone());
    let slot = |field: &Value, day: &str| json!({"kind":"practiceSlot","field_id":field["id"],"day_of_week":day,"start_time":"16:00","end_time":"17:00","capacity":1});
    let mut monday = slot(&west, "mon");
    monday["id"] = l.facility(monday.clone());
    let tue = l.facility(slot(&east, "tue"));
    let key = uuid();
    let row = json!({"id":key,"divisionId":l.div,"teamId":l.home,"slotId":monday["id"],"firstDate":"2026-09-01","lastDate":"2026-09-30","locked":false});
    let shortage =
        json!({"id":uuid(),"divisionId":l.div,"teamId":l.away,"reason":"no-slot-available"});
    let run=l.edit(json!({"type":"stage","review":{"kind":"practices","assignments":[row],"unplaced":[shortage],"byes":[],"findings":[]}})).unwrap();
    l.edit(json!({"type":"apply","runId":run["runId"]}))
        .unwrap();
    monday["label"] = json!("Early training");
    l.facility(monday.clone());
    let facilities = super::super::facilities::read(&l.db, &l.l, &l.s, l.revision)
        .map_err(|e| e.0)
        .unwrap();
    assert_eq!(
        facilities["practiceSlots"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == monday["id"])
            .unwrap()["label"],
        "Early training"
    );
    let mov = json!({"type":"recordException","id":uuid(),"practiceId":key,"firstDate":"2026-09-28","lastDate":"2026-09-29","kind":"relocated","slotId":tue});
    apply(&mut l, &mov).unwrap();
    // West's last actual Monday is the 21st. East now has the Tuesday on the 29th.
    west["effective_to"] = json!("2026-09-21");
    l.facility(west);
    east["effective_to"] = json!("2026-09-28");
    assert!(l
        .send(json!({"type":"saveFacility","record":east}))
        .unwrap_err()
        .contains("saved practice"));
    east["effective_to"] = json!("2026-09-29");
    l.facility(east);
    assert!(
        inspect(&mut l, &json!({"type":"withdrawException","id":mov["id"]}))
            .unwrap_err()
            .contains("last available date")
    );
}

#[test]
fn the_actual_requester_cannot_approve_lighting_and_only_a_second_existing_approval_can_overlap_it()
{
    let mut l = League::new();
    let ground = l.field();
    let slot=l.facility(json!({"kind":"practiceSlot","day_of_week":"mon","field_id":ground,"start_time":"17:00","end_time":"18:00","capacity":1}));
    let key = uuid();
    let request = json!({"type":"requestLighting","id":key,"slotId":slot,"firstDate":"2026-09-01","lastDate":"2026-10-31"});
    let p = apply(&mut l, &request).unwrap();
    assert_eq!(p["after"]["status"], "requested");
    let decide = json!({"type":"decideLighting","id":key,"decision":"approve"});
    assert!(inspect(&mut l, &decide)
        .unwrap_err()
        .contains("different authorized administrator"));
    assert!(dispatch(&mut l.db,&uuid(),json!({"type":"previewPracticeOverride","leagueId":l.l,"seasonId":l.s,"expectedRevision":l.revision,"change":decide})).unwrap_err().starts_with("NOT_FOUND"));
    // The domain service receives its actor only from an already authenticated vault.
    // Exercise a separately authorized decision at this boundary, keeping the first request unchanged.
    let other = uuid();
    let make = |db: &Connection, actor: &str, league: &str, season: &str, change: Value| {
        let parsed = serde_json::from_value(change).unwrap();
        super::super::practice_overrides::apply(db, actor, league, season, &parsed, 1)
            .map_err(|e| e.0)
    };
    let approved = make(&l.db, &other, &l.l, &l.s, decide).unwrap();
    assert_eq!(approved.0["after"]["status"], "approved");
    assert_eq!(approved.0["after"]["decidedBy"], other);
    let mut another = request.clone();
    another["id"] = json!(uuid());
    apply(&mut l, &another).unwrap();
    assert!(make(
        &l.db,
        &other,
        &l.l,
        &l.s,
        json!({"type":"decideLighting","id":another["id"],"decision":"approve"})
    )
    .unwrap_err()
    .starts_with("CONFLICT"));
    apply(&mut l, &json!({"type":"withdrawLighting","id":key})).unwrap();
    assert_eq!(
        l.read()["lightingOverrides"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == key)
            .unwrap()["withdrawnBy"],
        OWNER
    );
}
