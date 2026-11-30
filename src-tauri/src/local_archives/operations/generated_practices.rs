use serde_json::Value;
use std::sync::LazyLock;

static VALIDATOR: LazyLock<jsonschema::Validator> = LazyLock::new(|| {
    let schema: Value = serde_json::from_str(include_str!("practice_review.schema.json"))
        .expect("the bundled practice report schema must be JSON");
    jsonschema::draft7::options()
        .should_validate_formats(true)
        .build(&schema)
        .expect("the bundled practice report schema must compile offline")
});

pub(super) fn valid(report: &Value) -> bool {
    VALIDATOR.is_valid(report)
}

// The division keys are display names. Escape their JSON Pointer syntax so a division
// named "U10 / U12" addresses its own distribution and nothing else.
fn field_pointers(report: &Value, mut visit: impl FnMut(String)) {
    visit("/parameters/organizationId".into());
    let results = &report["results"];
    for (table, field_names) in [
        ("assignments", &["id", "teamId", "slotId"][..]),
        ("slotUtilization", &["slotId"][..]),
        ("baseSlotDistribution", &["baseSlotId"][..]),
        ("underutilizedBaseSlots", &["baseSlotId"][..]),
    ] {
        if let Some(rows) = results[table].as_array() {
            for (i, row) in rows.iter().enumerate() {
                for field in field_names {
                    if row[*field].is_string() {
                        visit(format!("/results/{table}/{i}/{field}"));
                    }
                }
            }
        }
    }
    if let Some(slots) = results["edgeEvaluation"]["slotUtilization"].as_array() {
        for i in 0..slots.len() {
            visit(format!(
                "/results/edgeEvaluation/slotUtilization/{i}/slotId"
            ));
        }
    }
    if let Some(divisions) = results["divisionBaseSlotDistribution"].as_object() {
        for (name, result) in divisions {
            let key = name.replace('~', "~0").replace('/', "~1");
            if let Some(slots) = result["baseSlots"].as_array() {
                for i in 0..slots.len() {
                    visit(format!(
                        "/results/divisionBaseSlotDistribution/{key}/baseSlots/{i}/baseSlotId"
                    ));
                }
            }
        }
    }
}

pub(super) fn references(report: &Value, accept: &mut impl FnMut(&str)) {
    field_pointers(report, |path| {
        if let Some(id) = report.pointer(&path).and_then(Value::as_str) {
            accept(id);
        }
    });
    if let Some(coaches) = report["results"]["coachLoad"].as_object() {
        for id in coaches.keys() {
            accept(id);
        }
    }
}

pub(super) fn remap(report: &mut Value, map: &impl Fn(&str) -> String) {
    let mut edits = Vec::new();
    field_pointers(report, |path| {
        if let Some(id) = report.pointer(&path).and_then(Value::as_str) {
            let next = map(id);
            if next != id {
                edits.push((path, next));
            }
        }
    });
    for (path, id) in edits {
        *report.pointer_mut(&path).expect("collected report field") = Value::String(id);
    }
    if let Some(coaches) = report
        .pointer_mut("/results/coachLoad")
        .and_then(Value::as_object_mut)
    {
        *coaches = std::mem::take(coaches)
            .into_iter()
            .map(|(id, count)| (map(&id), count))
            .collect();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use uuid::Uuid;

    #[test]
    fn preserves_counts_and_maps_only_the_original_practice_entities() {
        let org = Uuid::new_v4().to_string();
        let team = Uuid::new_v4().to_string();
        let slot = Uuid::new_v4().to_string();
        let assignment = Uuid::new_v4().to_string();
        let coach = Uuid::new_v4().to_string();
        let mut report = json!({
            "parameters":{"organizationId":org,"teamCount":1,"slotCount":1,"lockedCount":0,"timezone":"UTC","schoolDayEnd":"16:00:00"},
            "results":{"metricsArm":"core","summary":{"totalTeams":1,"assignedTeams":1,"unassignedTeams":0,"assignmentsRead":1,"assignmentsCounted":1,"assignmentRate":1,"manualFollowUpRate":0,"dateModel":"dated"},
            "assignments":[{"id":assignment,"teamId":team,"slotId":slot,"source":"manual"}],
            "divisionBaseSlotDistribution":{"U10 ~ / U12":{"totalAssigned":1,"baseSlots":[{"baseSlotId":slot,"count":1,"percentage":1}]}},
            "coachLoad":{(coach.clone()):{"assignedTeams":1,"distinctDays":1}}}
        });
        let optimizer = json!({"seedScore":0.5,"bestScore":1,"improvement":0.5,"iterations":40,"restarts":1,"elapsedMs":13,"terminationReason":"max-iterations"});
        report["optimizerMetrics"] = optimizer.clone();
        report["results"]["optimization"] = optimizer;
        report["results"]["edgeEvaluation"] = json!({"status":"ok","summary":{"totalTeams":1,"assignedTeams":1,"unassignedTeams":0,"fairnessScore":1,"assignmentRate":1,"coveragePercent":100,"dateModel":"dated"},
            "issues":[],"coachConflicts":[],"manualFollowUpResults":[],
            "slotUtilization":[{"slotId":slot,"capacity":1,"overbooked":false,"utilization":1,"assignedCount":1,"assignmentRows":1}]});
        assert!(valid(&report));
        let mut links = std::collections::BTreeSet::new();
        references(&report, &mut |id| {
            links.insert(id.to_owned());
        });
        assert_eq!(
            links,
            [org.clone(), team, slot.clone(), assignment, coach.clone()]
                .into_iter()
                .collect()
        );
        let new_slot = Uuid::new_v4().to_string();
        let new_coach = Uuid::new_v4().to_string();
        remap(&mut report, &|id| {
            if id == slot {
                new_slot.clone()
            } else if id == coach {
                new_coach.clone()
            } else {
                id.to_owned()
            }
        });
        assert_eq!(
            report["results"]["edgeEvaluation"]["slotUtilization"][0]["slotId"],
            new_slot
        );
        assert_eq!(
            report["optimizerMetrics"],
            report["results"]["optimization"]
        );
        assert_eq!(report["parameters"]["organizationId"], org);
        assert_eq!(
            report["results"]["divisionBaseSlotDistribution"]["U10 ~ / U12"]["baseSlots"][0]
                ["baseSlotId"],
            new_slot
        );
        assert_eq!(report["results"]["assignments"][0]["slotId"], new_slot);
        assert_eq!(
            report["results"]["coachLoad"][&new_coach]["assignedTeams"],
            1
        );
        assert!(report["results"]["coachLoad"].get(&coach).is_none());
        report["results"]["assignments"][0]["id"] = Value::Null;
        for method in [Value::Null, json!("repair"), json!("recommendation")] {
            report["results"]["assignments"][0]["assignedVia"] = method;
            assert!(valid(&report));
        }
        report["results"]["assignments"][0]["assignedVia"] = json!("unknown");
        assert!(!valid(&report));
        report["results"]["assignments"][0]["assignedVia"] = Value::Null;
        report["results"]["assignments"][0]["unknownColumn"] = json!("outside the report");
        assert!(!valid(&report));
    }
}
