use super::*;
const OWNER: &str = "9ab30b1a-6388-4fae-8ca9-94c6b07adf32";
fn uid() -> String {
    Uuid::new_v4().to_string()
}
struct W {
    db: Connection,
    league: String,
    season: String,
    rev: i64,
}
impl W {
    fn new() -> Self {
        let mut db = Connection::open_in_memory().unwrap();
        migrate(&mut db).unwrap();
        let v=dispatch(&mut db,OWNER,json!({"type":"createLeague","name":"Tests","seasonName":"2026 autumn","seasonYear":2026,"operationId":uid()})).unwrap();
        Self {
            db,
            league: v["id"].as_str().unwrap().into(),
            season: v["seasonId"].as_str().unwrap().into(),
            rev: 0,
        }
    }
    fn cmd(&mut self, mut r: Value) -> std::result::Result<Value, String> {
        r["leagueId"] = json!(self.league);
        r["expectedRevision"] = json!(self.rev);
        if r["type"] == "previewRollover" || r["type"] == "createSeasonFrom" {
            if r["sourceSeasonId"].is_null() {
                r["sourceSeasonId"] = json!(self.season)
            }
        } else {
            if r["seasonId"].is_null() {
                r["seasonId"] = json!(self.season)
            }
        }
        if !r["type"].as_str().unwrap().starts_with("preview") {
            r["operationId"] = json!(uid());
        }
        let v = dispatch(&mut self.db, OWNER, r)?;
        self.rev = v["revision"].as_i64().unwrap();
        Ok(v)
    }
    fn open(&mut self, s: &str) -> Value {
        dispatch(
            &mut self.db,
            OWNER,
            json!({"type":"readLeague","leagueId":self.league,"seasonId":s}),
        )
        .unwrap()
    }
    fn clock(&mut self) {
        self.cmd(json!({"type":"saveSeasonSettings","settings":{"startDate":"2026-03-01","endDate":"2026-11-30","timeZone":"America/Los_Angeles"}})).unwrap();
    }
    fn start(&mut self) {
        let p = self.cmd(json!({"type":"previewActivation"})).unwrap();
        self.cmd(json!({"type":"activateSeason","previewToken":p["previewToken"]}))
            .unwrap();
    }
}
#[test]
fn selected_season_is_independent_from_activation_rollover_and_completed_write_guards() {
    let mut w = W::new();
    let s = w.season.clone();
    assert_eq!(w.open(&s)["league"]["status"], "draft");
    w.clock();
    w.cmd(json!({"type":"saveSeasonCutoff","cutoff":{"mode":"custom","month":2,"day":29}}))
        .unwrap();
    assert!(w
        .cmd(json!({"type":"saveSeasonCutoff","cutoff":{"mode":"custom","month":2,"day":30}}))
        .is_err());
    let d = w
        .cmd(json!({"type":"createDivision","name":"U10"}))
        .unwrap()["divisionId"]
        .clone();
    let b = json!({"minAge":8,"maxAge":10,"genderPolicy":"coed","birthdateStart":"2016-02-29","birthdateEnd":"2017-02-28"});
    w.cmd(json!({"type":"saveDivisionAgeBand","divisionId":d,"band":b}))
        .unwrap();
    let rows = json!([{"first_name":"River","last_name":"Example","division_name":"U10","natural_age":10,"external_registration_id":"local-1","status":"active"}]);
    let preg = w
        .cmd(json!({"type":"previewRegistrations","rows":rows}))
        .unwrap();
    w.cmd(json!({"type":"applyRegistrations","rows":rows,"previewToken":preg["previewToken"]}))
        .unwrap();
    assert!(w.cmd(json!({"type":"saveSeasonCutoff","cutoff":{"mode":"birth_year","month":null,"day":null}})).unwrap_err().starts_with("LOCKED"));
    let mut next_band = b.clone();
    next_band["birthdateStart"] = json!("2016-03-01");
    assert!(w
        .cmd(json!({"type":"saveDivisionAgeBand","divisionId":d,"band":next_band}))
        .unwrap_err()
        .starts_with("LOCKED"));
    let location=w.cmd(json!({"type":"saveFacility","record":{"kind":"location","name":"Dry park","lighting_available":null}})).unwrap()["id"].clone();
    w.cmd(json!({"type":"saveFacility","record":{"kind":"field","name":"West","location_id":location,"priority_rating":1,"supports_halves":false,"active":true}})).unwrap();
    w.start();
    let opts = json!({"seasonName":"2027 autumn","seasonYear":2027,"startDate":"2027-03-01","endDate":"2027-11-30"});
    let preview = w
        .cmd(json!({"type":"previewRollover","settings":opts}))
        .unwrap();
    assert_eq!(preview["excluded"]["players"], 1);
    assert_eq!(preview["divisions"][0]["birthdateStart"], "2017-02-28");
    assert_eq!(preview["shared"]["fields"], 1);
    let mut forgery = opts.clone();
    forgery["seasonName"] = json!("different");
    assert!(w.cmd(json!({"type":"createSeasonFrom","settings":forgery,"previewToken":preview["previewToken"]})).unwrap_err().starts_with("STALE"));
    let next=w.cmd(json!({"type":"createSeasonFrom","settings":opts,"previewToken":preview["previewToken"]})).unwrap()["seasonId"].as_str().unwrap().to_owned();
    let new = w.open(&next);
    assert_eq!(new["league"]["ageCutoffMonth"], 2);
    assert_eq!(new["league"]["ageCutoffDay"], 29);
    assert_eq!(new["league"]["status"], "draft");
    assert_ne!(new["divisions"][0]["id"], d);
    assert!(new["players"].as_array().unwrap().is_empty());
    w.cmd(json!({"type":"setActiveSeason","seasonId":next}))
        .unwrap();
    w.season = next.clone();
    let activation = w.cmd(json!({"type":"previewActivation"})).unwrap();
    assert_eq!(activation["previous"]["id"], s);
    assert_eq!(activation["target"]["id"], next);
    w.cmd(json!({"type":"setActiveSeason","seasonId":s}))
        .unwrap();
    assert_eq!(w.open(&s)["league"]["status"], "active");
    assert!(w
        .cmd(json!({"type":"activateSeason","previewToken":activation["previewToken"]}))
        .unwrap_err()
        .starts_with("STALE"));
    w.cmd(json!({"type":"setActiveSeason","seasonId":next}))
        .unwrap();
    w.start();
    w.cmd(json!({"type":"setActiveSeason","seasonId":s}))
        .unwrap();
    w.season = s.clone();
    assert_eq!(w.open(&s)["league"]["status"], "completed");
    assert!(w
        .cmd(json!({"type":"previewRegistrations","rows":rows}))
        .unwrap_err()
        .starts_with("LOCKED"));
    assert!(w
        .cmd(json!({"type":"createDivision","name":"Frozen edit"}))
        .unwrap_err()
        .starts_with("LOCKED"));
    assert!(w.cmd(json!({"type":"saveFacility","record":{"kind":"location","name":"New park","lighting_available":true}})).unwrap_err().starts_with("LOCKED"));
    assert!(w
        .cmd(json!({"type":"previewActivation"}))
        .unwrap_err()
        .starts_with("LOCKED"));
    w.cmd(json!({"type":"setActiveSeason","seasonId":next}))
        .unwrap();
    assert_eq!(w.open(&next)["league"]["status"], "active");
}
