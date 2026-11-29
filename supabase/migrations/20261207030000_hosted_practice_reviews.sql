-- Keep the original practice placements and the distribution report an administrator reviewed.
CREATE FUNCTION public.desktop_valid_practice_report(doc jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT extensions.jsonb_matches_schema($schema${
  "type": "object",
  "properties": {"optimizerMetrics":{"$ref":"#/definitions/optimization"},"parameters":{"$ref":"#/definitions/params"},"results":{"$ref":"#/definitions/results"}},
  "required": ["parameters","results"],
  "additionalProperties": false,
  "definitions": {
    "id": {"type":"string","maxLength":36,"pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},
    "count": {"type":"integer","minimum":0,"maximum":2147483647},
    "share": {"type":"number","minimum":0,"maximum":1},
    "ratio": {"type":"number","minimum":0},
    "label": {"type":"string","maxLength":160,"pattern":"^[^@\\u0000-\\u001f\\u007f]{1,160}$"},
    "day": {"enum":["Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday","unknown"]},
    "time": {"type":"string","format":"date-time","maxLength":64,"pattern":"^[0-9]{4}-[0-9]{2}-[0-9]{2}T"},
    "date": {"type":"string","format":"date","pattern":"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"},
    "clock": {"type":"string","maxLength":8,"pattern":"^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$"},
    "code": {"type":"string","maxLength":160,"pattern":"^[A-Za-z0-9_.-]{1,96}$"},
    "params": {
      "type": "object",
      "properties": {
        "organizationId": {"$ref":"#/definitions/id"},
        "teamCount": {"$ref":"#/definitions/count"},
        "slotCount": {"$ref":"#/definitions/count"},
        "lockedCount": {"$ref":"#/definitions/count"},
        "timezone": {"type":"string","maxLength":160,"pattern":"^[a-zA-Z0-9_+./-]{1,160}$"},
        "schoolDayEnd": {"anyOf":[{"$ref":"#/definitions/clock"},{"type":"null"}]}
      },
      "required": ["organizationId","teamCount","slotCount","lockedCount","timezone","schoolDayEnd"],
      "additionalProperties": false
    },
    "summary": {
      "type": "object",
      "properties": {
        "totalTeams": {"$ref":"#/definitions/count"},
        "assignedTeams": {"$ref":"#/definitions/count"},
        "unassignedTeams": {"$ref":"#/definitions/count"},
        "assignmentsRead": {"$ref":"#/definitions/count"},
        "assignmentsCounted": {"$ref":"#/definitions/count"},
        "assignmentRate": {"$ref":"#/definitions/share"},
        "manualFollowUpRate": {"$ref":"#/definitions/share"},
        "dateModel": {"enum":["dated","undated"]}
      },
      "required": ["totalTeams", "assignedTeams", "unassignedTeams", "assignmentsRead", "assignmentsCounted", "assignmentRate", "manualFollowUpRate", "dateModel"],
      "additionalProperties": false
    },
    "assignment": {
      "type": "object",
      "properties": {
        "id": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
        "slotId": {"$ref":"#/definitions/id"},
        "teamId": {"$ref":"#/definitions/id"},
        "assignedVia": {"enum":[null,"auto","manual","import","locked","generated","override","manual_override","retained","repair","recommendation"]},
        "source": {"enum":["auto","manual","import","locked","generated","override","manual_override","retained"]},
        "effectiveFrom": {"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]},
        "effectiveUntil": {"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]},
        "effectiveDateRange": {
          "anyOf": [{"type": "string", "maxLength": 25, "pattern": "^[\\[(]([0-9]{4}-[0-9]{2}-[0-9]{2})?,([0-9]{4}-[0-9]{2}-[0-9]{2})?[\\])]$"}, {"type": "null"}]
        }
      },
      "required": ["teamId","slotId"],
      "additionalProperties": false
    },
    "slot": {
      "type": "object",
      "properties": {
        "slotId": {"$ref":"#/definitions/id"},
        "capacity": {"$ref":"#/definitions/count"},
        "assignedCount": {"$ref":"#/definitions/count"},
        "assignmentRows": {"$ref":"#/definitions/count"},
        "utilization": {"anyOf":[{"$ref":"#/definitions/ratio"},{"type":"null"}]},
        "overbooked": {"type":"boolean"}
      },
      "required": ["slotId","capacity","assignedCount","assignmentRows","utilization","overbooked"],
      "additionalProperties": false
    },
    "divisionCount": {
      "type": "object",
      "properties": {"division":{"$ref":"#/definitions/label"},"count":{"$ref":"#/definitions/count"},"percentage":{"$ref":"#/definitions/share"}},
      "required": ["division","count","percentage"],
      "additionalProperties": false
    },
    "baseSlot": {
      "type": "object",
      "properties": {
        "baseSlotId": {"$ref":"#/definitions/id"},
        "day": {"anyOf":[{"$ref":"#/definitions/day"},{"type":"null"}]},
        "representativeStart": {"anyOf":[{"$ref":"#/definitions/time"},{"type":"null"}]},
        "totalAssigned": {"$ref":"#/definitions/count"},
        "totalCapacity": {"$ref":"#/definitions/count"},
        "utilization": {"anyOf":[{"$ref":"#/definitions/ratio"},{"type":"null"}]},
        "divisionBreakdown": {"type":"array","maxItems":2000,"items":{"$ref":"#/definitions/divisionCount"}}
      },
      "required": ["baseSlotId","day","representativeStart","totalAssigned","totalCapacity","utilization","divisionBreakdown"],
      "additionalProperties": false
    },
    "unusedSlot": {
      "type": "object",
      "properties": {
        "baseSlotId": {"$ref":"#/definitions/id"},
        "day": {"anyOf":[{"$ref":"#/definitions/day"},{"type":"null"}]},
        "representativeStart": {"anyOf":[{"$ref":"#/definitions/time"},{"type":"null"}]},
        "totalAssigned": {"$ref":"#/definitions/count"},
        "totalCapacity": {"$ref":"#/definitions/count"},
        "utilization": {"anyOf":[{"$ref":"#/definitions/ratio"},{"type":"null"}]}
      },
      "required": ["baseSlotId","day","representativeStart","totalAssigned","totalCapacity","utilization"],
      "additionalProperties": false
    },
    "divisionBase": {
      "type": "object",
      "properties": {
        "totalAssigned": {"$ref":"#/definitions/count"},
        "baseSlots": {
          "type": "array",
          "maxItems": 20000,
          "items": {
            "type": "object",
            "properties": {"baseSlotId":{"$ref":"#/definitions/id"},"count":{"$ref":"#/definitions/count"},"percentage":{"$ref":"#/definitions/share"}},
            "required": ["baseSlotId","count","percentage"],
            "additionalProperties": false
          }
        }
      },
      "required": ["totalAssigned","baseSlots"],
      "additionalProperties": false
    },
    "divisionDay": {
      "type": "object",
      "properties": {
        "totalAssigned": {"$ref":"#/definitions/count"},
        "averageStartMinutes": {"anyOf":[{"type":"number","minimum":0,"maximum":1440},{"type":"null"}]},
        "dayBreakdown": {
          "type": "array",
          "maxItems": 8,
          "items": {
            "type": "object",
            "properties": {"day":{"$ref":"#/definitions/day"},"count":{"$ref":"#/definitions/count"},"percentage":{"$ref":"#/definitions/share"}},
            "required": ["day","count","percentage"],
            "additionalProperties": false
          }
        }
      },
      "required": ["totalAssigned","averageStartMinutes","dayBreakdown"],
      "additionalProperties": false
    },
    "optimization": {
      "type": "object",
      "properties": {
        "seedScore":{"type":"number"},"bestScore":{"type":"number"},"improvement":{"type":"number"},
        "iterations":{"$ref":"#/definitions/count"},"restarts":{"$ref":"#/definitions/count"},"elapsedMs":{"$ref":"#/definitions/ratio"},
        "terminationReason":{"enum":["cpu-cap","wall-clock-safety","time-budget","max-iterations"]}
      },
      "required":["seedScore","bestScore","improvement","iterations","restarts","elapsedMs","terminationReason"],"additionalProperties":false
    },
    "edgeEvaluation": {
      "type":"object",
      "properties":{
        "status":{"enum":["ok","attention-needed","action-required"]},
        "summary":{"type":"object","properties":{
          "dateModel":{"enum":["dated","undated"]},"totalTeams":{"$ref":"#/definitions/count"},"assignedTeams":{"$ref":"#/definitions/count"},
          "unassignedTeams":{"$ref":"#/definitions/count"},"fairnessScore":{"$ref":"#/definitions/share"},
          "assignmentRate":{"$ref":"#/definitions/share"},"coveragePercent":{"type":"number","minimum":0,"maximum":100}},
          "required":["dateModel","totalTeams","assignedTeams","unassignedTeams","fairnessScore","assignmentRate","coveragePercent"],"additionalProperties":false},
        "slotUtilization":{"type":"array","maxItems":20000,"items":{"$ref":"#/definitions/slot"}},
        "issues":{"type":"array","maxItems":0},"coachConflicts":{"type":"array","maxItems":0},
        "manualFollowUpResults":{"type":"array","maxItems":0},"timeTbd":{"type":"array","maxItems":0}
      },
      "required":["status","summary","slotUtilization","issues","coachConflicts","manualFollowUpResults"],"additionalProperties":false
    },
    "results": {
      "type": "object",
      "properties": {
        "summary": {"$ref":"#/definitions/summary"},
        "metricsArm": {"const":"core"},
        "assignments": {"type":"array","maxItems":20000,"items":{"$ref":"#/definitions/assignment"}},
        "slotUtilization": {"type":"array","maxItems":20000,"items":{"$ref":"#/definitions/slot"}},
        "baseSlotDistribution": {"type":"array","maxItems":20000,"items":{"$ref":"#/definitions/baseSlot"}},
        "underutilizedBaseSlots": {"type":"array","maxItems":20000,"items":{"$ref":"#/definitions/unusedSlot"}},
        "divisionBaseSlotDistribution": {
          "type": "object",
          "propertyNames": {"$ref":"#/definitions/label"},
          "maxProperties": 2000,
          "additionalProperties": {"$ref":"#/definitions/divisionBase"}
        },
        "divisionDayDistribution": {
          "type": "object",
          "propertyNames": {"$ref":"#/definitions/label"},
          "maxProperties": 2000,
          "additionalProperties": {"$ref":"#/definitions/divisionDay"}
        },
        "coachLoad": {
          "type": "object",
          "propertyNames": {"$ref":"#/definitions/id"},
          "maxProperties": 2000,
          "additionalProperties": {
            "type": "object",
            "properties": {"assignedTeams":{"$ref":"#/definitions/count"},"distinctDays":{"$ref":"#/definitions/count"}},
            "required": ["assignedTeams","distinctDays"],
            "additionalProperties": false
          }
        },
        "optimization": {"anyOf":[{"type":"null"},{"$ref":"#/definitions/optimization"}]},
        "edgeEvaluation": {"anyOf":[{"type":"null"},{"$ref":"#/definitions/edgeEvaluation"}]},
        "timeTbd": {"type":"array","maxItems":0},
        "unassigned": {"type":"array","maxItems":0},
        "closed_rows": {"type":"array","maxItems":0},
        "unlocked_rows": {"type":"array","maxItems":0},
        "coachConflicts": {"type":"array","maxItems":0},
        "retained_manual": {"type":"array","maxItems":0},
        "superseded_rows": {"type":"array","maxItems":0},
        "fairnessConcerns": {"type":"array","maxItems":0},
        "unassignedByReason": {"type":"array","maxItems":0},
        "dataQualityWarnings": {"type":"array","maxItems":0},
        "superseded_exceptions": {"type":"array","maxItems":0},
        "dayConcentrationAlerts": {"type":"array","maxItems":0},
        "manualFollowUpBreakdown": {"type":"array","maxItems":0}
      },
      "required": ["summary","metricsArm","assignments"],
      "additionalProperties": false
    }
  }
}$schema$,doc)
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_practice_report(jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- Only keys in the verified report's explicit identifier positions refer to entities. A
-- division is a human-readable map key even when its name happens to be "id" or "slotId".
CREATE FUNCTION public.desktop_practice_report_ids(org uuid,doc jsonb,loc text[]) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE row record; relation text; result jsonb; key text; family uuid;
BEGIN
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_practice_report_ids(org,x.v,loc||ARRAY['[]']) ORDER BY x.pos),'[]') INTO result
      FROM jsonb_array_elements(doc) WITH ORDINALITY x(v,pos);
    RETURN result;
  END IF;
  IF jsonb_typeof(doc)<>'object' THEN RETURN doc; END IF;
  result='{}';
  FOR row IN SELECT * FROM jsonb_each(doc) LOOP
    key=row.key;
    IF loc=ARRAY['results','coachLoad'] THEN
      key=public.desktop_record_lineage(org,'coaches',row.key::uuid)::text;
    END IF;
    relation=CASE WHEN loc=ARRAY['results','assignments','[]'] AND key='id' THEN 'practice_assignments'
      WHEN loc=ARRAY['results','assignments','[]'] AND key='teamId' THEN 'teams'
      WHEN key='slotId' AND loc IN (ARRAY['results','assignments','[]'],ARRAY['results','slotUtilization','[]'],ARRAY['results','edgeEvaluation','slotUtilization','[]']) THEN 'practice_slots'
      WHEN key='baseSlotId' AND loc IN (ARRAY['results','baseSlotDistribution','[]'],ARRAY['results','underutilizedBaseSlots','[]']) THEN 'practice_slots'
      WHEN key='baseSlotId' AND loc[1:2]=ARRAY['results','divisionBaseSlotDistribution'] AND loc[4:5]=ARRAY['baseSlots','[]'] THEN 'practice_slots' END;
    IF loc=ARRAY['parameters'] AND key='organizationId' THEN
      SELECT family_id INTO family FROM public.desktop_league_lineages WHERE organization_id=org;
      result=result||jsonb_build_object(key,coalesce(family,org));
    ELSIF relation IS NOT NULL THEN
      result=result||jsonb_build_object(key,public.desktop_record_lineage(org,relation,(row.value#>>'{}')::uuid));
    ELSE
      result=result||jsonb_build_object(key,public.desktop_practice_report_ids(org,row.value,loc||ARRAY[row.key]));
    END IF;
  END LOOP;
  RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_practice_report_ids(uuid,jsonb,text[]) FROM PUBLIC,anon,authenticated,service_role;

DO $guard$ DECLARE target regprocedure='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '4af81ccd071c3894f13e9836f8dc8bb6' THEN
    RAISE EXCEPTION 'Unexpected scheduler receipt before the practice report change'; END IF;
  EXECUTE replace(pg_get_functiondef(target),'FUNCTION public.desktop_run_receipt(','FUNCTION public.desktop_run_before_practice_report(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_run_before_practice_report(public.scheduler_runs) FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.desktop_run_receipt(r public.scheduler_runs) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE source public.scheduler_runs=r; doc jsonb; base jsonb;
BEGIN
  IF r.run_type<>'practice' OR NOT coalesce(r.results?'metricsArm',false) THEN RETURN public.desktop_run_before_practice_report(r); END IF;
  doc=jsonb_build_object('parameters',r.parameters,'results',r.results);
  IF r.metrics ? 'seedScore' THEN
    doc=doc||jsonb_build_object('optimizerMetrics',r.metrics);
    source.metrics='{}';
  END IF;
  IF NOT public.desktop_valid_practice_report(doc) OR r.parameters->>'organizationId' IS DISTINCT FROM r.organization_id::text THEN RETURN NULL; END IF;
  source.parameters=r.parameters-ARRAY['organizationId','timezone','schoolDayEnd','lockedCount'];
  source.results='{}';
  -- Legacy practice writers could record a server start after a client-supplied finish.
  IF r.started_at>r.completed_at THEN source.started_at=NULL; END IF;
  base=public.desktop_basic_run_receipt(source);
  IF base IS NULL THEN RETURN NULL; END IF;
  IF r.started_at>r.completed_at THEN
    base=jsonb_set(base,'{receipt,outcome,startedAt}',to_jsonb(to_char(r.started_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"')));
  END IF;
  RETURN jsonb_set(base,'{receipt,outcome,practiceReview}',public.desktop_practice_report_ids(r.organization_id,doc,ARRAY[]::text[]));
END $fn$;
