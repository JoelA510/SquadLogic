use serde_json::Value;
use std::sync::LazyLock;
use uuid::Uuid;

static SCHEMA: LazyLock<Value> = LazyLock::new(|| {
    serde_json::from_str(include_str!("team_review.schema.json"))
        .expect("the bundled team review schema must be JSON")
});
static VALIDATOR: LazyLock<jsonschema::Validator> = LazyLock::new(|| {
    jsonschema::draft7::options()
        .should_validate_formats(true)
        .build(&SCHEMA)
        .expect("the bundled team review schema must compile offline")
});

pub(super) fn valid(report: &Value) -> bool {
    VALIDATOR.is_valid(report)
}

// Read only entity positions declared by the bundled schema. In particular, a division
// name or external registration identifier can look like a UUID without referring to a row.
fn identifiers(value: &Value, shape: &Value, path: &str, visit: &mut impl FnMut(&str, &str)) {
    if value.is_null() {
        return;
    }
    if let Some(name) = shape["$ref"]
        .as_str()
        .and_then(|r| r.strip_prefix("#/definitions/"))
    {
        identifiers(value, &SCHEMA["definitions"][name], path, visit);
    } else if let Some(choices) = shape["anyOf"].as_array() {
        // These report fields are nullable. The first branch describes the non-null value.
        identifiers(value, &choices[0], path, visit);
    } else if shape["x-squadlogic-relation"].is_string() {
        if let Some(id) = value.as_str().filter(|v| Uuid::parse_str(v).is_ok()) {
            visit(path, id);
        }
    } else if let Some(items) = value.as_array() {
        for (i, item) in items.iter().enumerate() {
            identifiers(item, &shape["items"], &format!("{path}/{i}"), visit);
        }
    } else if let Some(fields) = value.as_object() {
        for (key, item) in fields {
            let field = shape["properties"]
                .get(key)
                .unwrap_or(&shape["additionalProperties"]);
            let key = key.replace('~', "~0").replace('/', "~1");
            identifiers(item, field, &format!("{path}/{key}"), visit);
        }
    }
}

pub(super) fn references(report: &Value, visit: &mut impl FnMut(&str)) {
    identifiers(report, &SCHEMA, "", &mut |_, id| visit(id));
}

pub(super) fn remap(report: &mut Value, map: &impl Fn(&str) -> String) {
    let mut edits = Vec::new();
    identifiers(report, &SCHEMA, "", &mut |path, id| {
        let mapped = map(id);
        if mapped != id {
            edits.push((path.to_owned(), mapped));
        }
    });
    for (path, mapped) in edits {
        *report.pointer_mut(&path).expect("collected identifier") = Value::String(mapped);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn report_maps_the_roster_and_keeps_the_registration_number_and_division_key() {
        let team = Uuid::new_v4().to_string();
        let player = Uuid::new_v4().to_string();
        let new_player = Uuid::new_v4().to_string();
        let key = "U10 / U12 ~ afternoon";
        let mut report = json!({
            "parameters":{"source":"team_analysis_review","selectedProgramId":key,"divisionConfigs":{(key):{"id":key}}},
            "metrics":{"progress":100,"assignedPlayers":1,"generatedTeams":1},
            "results":{"teams":[{"id":team,"generatorId":"East-1"}],"team_players":[{"team_id":team,"player_id":player,"role":"player","source":"auto"}],
                "teamsByDivision":{(key):[{"id":team,"players":[{"id":player,"external_registration_id":player}]}]}}
        });
        assert!(valid(&report));
        let mut ids = std::collections::BTreeSet::new();
        references(&report, &mut |id| {
            ids.insert(id.to_owned());
        });
        assert_eq!(ids, [team, player.clone()].into_iter().collect());
        remap(&mut report, &|id| {
            if id == player {
                new_player.clone()
            } else {
                id.to_owned()
            }
        });
        assert_eq!(
            report["results"]["teamsByDivision"][key][0]["players"][0]["id"],
            new_player
        );
        assert_eq!(
            report["results"]["teamsByDivision"][key][0]["players"][0]["external_registration_id"],
            player
        );
        assert_eq!(
            report["results"]["team_players"][0]["player_id"],
            new_player
        );
        assert_eq!(report["results"]["teams"][0]["generatorId"], "East-1");
        report["results"]["teamsByDivision"][key][0]["players"][0]["unrecognizedAttribute"] =
            json!(1);
        assert!(!valid(&report));
    }
}
