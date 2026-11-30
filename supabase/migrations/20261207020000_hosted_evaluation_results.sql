-- Verified organization authorship stays separate from the origin described in an exchange.
CREATE TABLE public.desktop_evaluation_origins (
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  evaluation_run_id uuid PRIMARY KEY REFERENCES public.evaluation_runs(id) ON DELETE CASCADE,
  original_actor uuid, accepted_by uuid NOT NULL
);
ALTER TABLE public.desktop_evaluation_origins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_evaluation_origins FROM PUBLIC,anon,authenticated,service_role;

-- A closed evaluation keeps its measured interval and the database creation time independently.
-- Child rows are part of the report. Refuse a report when one of those rows needs a newer reader.
CREATE FUNCTION public.desktop_valid_evaluation_outcome(doc jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT CASE WHEN extensions.jsonb_matches_schema($schema${
  "type": "object",
  "properties": {
    "kind": {"const":"hostedEvaluation"},
    "scope": {"enum":["team","practice","game","composite",null]},
    "schedulerRunId": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
    "startedAt": {"anyOf":[{"$ref":"#/definitions/time"},{"type":"null"}]},
    "updatedAt": {"$ref":"#/definitions/time"},
    "idempotencyKey": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
    "executionMs": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]},
    "severity": {"enum":["none","warnings","errors",null]},
    "summary": {"anyOf":[{"$ref":"#/definitions/summary"},{"type":"null"}]},
    "input": {"anyOf":[{"$ref":"#/definitions/input"},{"type":"null"}]},
    "autoFix": {"anyOf":[{"type":"object","properties":{},"required":[],"additionalProperties":false},{"type":"null"}]},
    "metrics": {"type":"array","maxItems":2000,"items":{"$ref":"#/definitions/metric"}}
  },
  "required": ["kind","scope","schedulerRunId","startedAt","updatedAt","idempotencyKey","executionMs","severity","summary","input","autoFix","metrics"],
  "additionalProperties": false,
  "definitions": {
    "id": {"type":"string","pattern":"^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$"},
    "time": {"type":"string","format":"date-time","maxLength":64,"pattern":"^[0-9]{4}-[0-9]{2}-[0-9]{2}T"},
    "number": {"type":"number"},
    "count": {"type":"integer","minimum":0,"maximum":4294967295},
    "code": {"type":"string","pattern":"^[a-zA-Z0-9_.-]{1,96}$"},
    "summary": {
      "type": "object",
      "properties": {
        "mode": {"const":"verify"},
        "ranIn": {"const":"browser"},
        "terminationReason": {"$ref":"#/definitions/code"},
        "daylight": {
          "type": "object",
          "properties": {
            "lockedRowsUnknown": {"$ref":"#/definitions/count"},
            "lockedRowsExamined": {"$ref":"#/definitions/count"},
            "placementsExamined": {"$ref":"#/definitions/count"},
            "litPlacementsExempt": {"$ref":"#/definitions/count"},
            "occurrencesExamined": {"$ref":"#/definitions/count"},
            "lockedRowsPastSunset": {"$ref":"#/definitions/count"},
            "placementsPastSunset": {"$ref":"#/definitions/count"},
            "lightingOverridesUnused": {"$ref":"#/definitions/count"},
            "unlitPlacementsExamined": {"$ref":"#/definitions/count"},
            "daylightUnknownPlacements": {"$ref":"#/definitions/count"},
            "occurrencesWithinDaylight": {"$ref":"#/definitions/count"},
            "daylightUnknownOccurrences": {"$ref":"#/definitions/count"},
            "undeclaredLightingPlacements": {"$ref":"#/definitions/count"},
            "lightingOverrideOccurrencesExempt": {"$ref":"#/definitions/count"},
            "lockedRowOccurrencesLightingExempt": {"$ref":"#/definitions/count"},
            "lockedRowOccurrencesLightingInProposedTbd": {"$ref":"#/definitions/count"}
          },
          "required": [],
          "additionalProperties": false
        },
        "restarts": {"$ref":"#/definitions/count"},
        "teamCount": {"$ref":"#/definitions/count"},
        "iterations": {"$ref":"#/definitions/count"},
        "lockedLoaded": {"$ref":"#/definitions/count"},
        "assignedCount": {"$ref":"#/definitions/count"},
        "verifyRefused": {"$ref":"#/definitions/count"},
        "timeTbdExcluded": {"$ref":"#/definitions/count"},
        "unassignedCount": {"$ref":"#/definitions/count"},
        "placementsProposed": {"$ref":"#/definitions/count"},
        "preferKeepBreaches": {"$ref":"#/definitions/count"},
        "approvedPreferencesLoaded": {"$ref":"#/definitions/count"},
        "issueCount": {"$ref":"#/definitions/count"},
        "errorCount": {"$ref":"#/definitions/count"},
        "warningCount": {"$ref":"#/definitions/count"},
        "practiceUnassigned": {"$ref":"#/definitions/count"},
        "performanceMs": {"$ref":"#/definitions/count"},
        "seedScore": {"$ref":"#/definitions/number"},
        "bestScore": {"$ref":"#/definitions/number"},
        "improvement": {"$ref":"#/definitions/number"},
        "fairness_index": {"$ref":"#/definitions/number"}
      },
      "required": [],
      "additionalProperties": false
    },
    "input": {
      "type": "object",
      "properties": {
        "teamCount": {"$ref":"#/definitions/count"},
        "slotCount": {"$ref":"#/definitions/count"},
        "lockedCount": {"$ref":"#/definitions/count"},
        "seed": {"type":"integer","minimum":-2147483648,"maximum":4294967295},
        "digest": {"type":"string","pattern":"^[0-9a-f]{64}$"},
        "mode": {"const":"verify"},
        "hasGames": {"type":"boolean"},
        "hasPractice": {"type":"boolean"}
      },
      "required": [],
      "additionalProperties": false
    },
    "metric": {
      "type": "object",
      "properties": {
        "id": {"$ref":"#/definitions/id"},
        "key": {"enum":["optimization_best_score","optimization_seed_score","execution_latency","combined_fairness_index","practice_coverage"]},
        "value": {"anyOf":[{"$ref":"#/definitions/number"},{"type":"null"}]},
        "thresholds": {
          "anyOf": [{"type":"object","properties":{"min":{"$ref":"#/definitions/number"},"max":{"$ref":"#/definitions/number"},"target":{"$ref":"#/definitions/number"}},"required":[],"additionalProperties":false},{"type":"null"}]
        },
        "createdAt": {"$ref":"#/definitions/time"}
      },
      "required": ["id","key","value","thresholds","createdAt"],
      "additionalProperties": false
    }
  }
}$schema$,doc) THEN
    NOT EXISTS (SELECT FROM jsonb_array_elements(doc->'metrics') m GROUP BY m->>'id' HAVING count(*)>1)
    AND NOT EXISTS (SELECT FROM jsonb_array_elements(doc->'metrics') m GROUP BY m->>'key' HAVING count(*)>1)
    ELSE false END
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_evaluation_outcome(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_evaluation_receipt(e public.evaluation_runs) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' SET timezone='UTC' AS $fn$
DECLARE report jsonb; measures jsonb;
BEGIN
  IF e.status NOT IN ('completed','completed_with_warnings','failed') OR e.completed_at IS NULL
    OR e.started_at>e.completed_at OR e.season_settings_id IS NULL
    OR NOT EXISTS(SELECT FROM public.season_settings s WHERE s.organization_id=e.organization_id AND s.id=e.season_settings_id)
    OR (e.scheduler_run_id IS NOT NULL AND NOT EXISTS(SELECT FROM public.scheduler_runs s WHERE s.organization_id=e.organization_id AND s.id=e.scheduler_run_id
          AND coalesce(s.season_settings_id,s.season_id)=e.season_settings_id))
    OR EXISTS(SELECT FROM public.evaluation_metrics m WHERE m.evaluation_run_id=e.id AND m.organization_id<>e.organization_id)
    OR EXISTS(SELECT FROM public.evaluation_findings f WHERE f.evaluation_run_id=e.id)
    OR EXISTS(SELECT FROM public.evaluation_run_events v WHERE v.evaluation_run_id=e.id)
  THEN RETURN NULL; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id',public.desktop_record_lineage(e.organization_id,'evaluation_metrics',m.id),
    'key',m.metric_key,'value',m.metric_value,'thresholds',m.thresholds,'createdAt',m.created_at)
    ORDER BY public.desktop_record_lineage(e.organization_id,'evaluation_metrics',m.id)),'[]')
    INTO measures FROM public.evaluation_metrics m WHERE m.organization_id=e.organization_id AND m.evaluation_run_id=e.id;
  report=jsonb_build_object('kind','hostedEvaluation','scope',e.scheduler_run_type,
    'schedulerRunId',public.desktop_record_lineage(e.organization_id,'scheduler_runs',e.scheduler_run_id),
    'startedAt',e.started_at,'updatedAt',e.updated_at,'idempotencyKey',e.idempotency_key,'executionMs',e.execution_time_ms,
    'severity',e.findings_severity,'summary',e.metrics_summary,'input',e.input_snapshot,'autoFix',e.auto_fix_summary,'metrics',measures);
  IF NOT public.desktop_valid_evaluation_outcome(report) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('kind','operationReceipt','season',public.desktop_record_lineage(e.organization_id,'season_settings',e.season_settings_id),
    'receipt',jsonb_build_object('operationKind','evaluation','source','hosted',
      'status',CASE e.status WHEN 'completed_with_warnings' THEN 'completedWithWarnings' ELSE e.status END,
      'createdAt',e.created_at,'completedAt',e.completed_at,'actor',CASE WHEN EXISTS(SELECT FROM public.desktop_evaluation_origins o WHERE o.organization_id=e.organization_id AND o.evaluation_run_id=e.id) THEN (SELECT o.original_actor FROM public.desktop_evaluation_origins o WHERE o.organization_id=e.organization_id AND o.evaluation_run_id=e.id) ELSE e.created_by END,'sourceLabel',NULL,'totalRows',NULL,'processedRows',NULL,
      'counts',jsonb_build_object('created',NULL,'updated',NULL,'unchanged',NULL,'unmatched',NULL,'warnings',NULL,'errors',NULL,'deleted',NULL,'restored',NULL,'blocked',NULL),
      'effectSet',jsonb_build_object('kind','unavailable','reason','sourceOnly'),'outcome',report));
END
$fn$;
REVOKE ALL ON FUNCTION public.desktop_evaluation_receipt(public.evaluation_runs) FROM PUBLIC,anon,authenticated,service_role;
-- Changing a child measurement changes the version of its parent report.
CREATE TRIGGER capture_desktop_evaluation_metrics AFTER INSERT OR UPDATE OR DELETE ON public.evaluation_metrics
FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','evaluation_runs','evaluation_run_id');
CREATE TRIGGER capture_desktop_evaluation_findings AFTER INSERT OR UPDATE OR DELETE ON public.evaluation_findings
FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','evaluation_runs','evaluation_run_id');
CREATE TRIGGER capture_desktop_evaluation_events AFTER INSERT OR UPDATE OR DELETE ON public.evaluation_run_events
FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','evaluation_runs','evaluation_run_id');

CREATE FUNCTION public.desktop_evaluation_kind(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT coalesce(p->>'kind'='operationReceipt' AND p#>>'{receipt,outcome,kind}'='hostedEvaluation',false)
$fn$;
REVOKE ALL ON FUNCTION public.desktop_evaluation_kind(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_transfer_evaluations(p_org uuid,p_family uuid,records jsonb,p_write boolean)
RETURNS integer LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE item record; p jsonb; r jsonb; d jsonb; metric jsonb; dest uuid; child uuid; season uuid; scheduler uuid;
        source_id uuid; accepted uuid=auth.uid(); count_reports integer=0;
BEGIN
  IF accepted IS NULL OR NOT public.is_org_admin(p_org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  IF p_family IS NULL OR p_write IS NULL OR jsonb_typeof(records) IS DISTINCT FROM 'array' OR jsonb_array_length(records)>100000 THEN
    RAISE EXCEPTION 'Review a complete first-transfer batch.' USING ERRCODE='22023'; END IF;
  IF p_write AND NOT EXISTS(SELECT FROM public.desktop_league_lineages WHERE organization_id=p_org AND family_id=p_family AND adopted) THEN
    RAISE EXCEPTION 'This organization has not adopted the reviewed league.' USING ERRCODE='22023'; END IF;
  FOR item IN SELECT v->>'lineage' id,v->'content' content FROM jsonb_array_elements(records) v WHERE public.desktop_evaluation_kind(v->'content') LOOP
    p=item.content; r=p->'receipt'; d=r->'outcome';
    IF NOT public.desktop_valid_evaluation_outcome(d) OR NOT pg_input_is_valid(item.id,'uuid')
      OR NOT (r ?& ARRAY['operationKind','source','status','createdAt','completedAt','actor','sourceLabel','totalRows','processedRows','effectSet','counts','outcome'])
      OR r-ARRAY['operationKind','source','status','createdAt','completedAt','actor','sourceLabel','totalRows','processedRows','effectSet','counts','outcome']<>'{}'
      OR p-ARRAY['kind','season','receipt']<>'{}'
      OR r->>'operationKind' IS DISTINCT FROM 'evaluation' OR r->>'source' IS DISTINCT FROM 'hosted'
      OR coalesce(r->>'status','') NOT IN ('completed','completedWithWarnings','failed')
      OR r->'sourceLabel' IS DISTINCT FROM 'null'::jsonb OR r->'totalRows' IS DISTINCT FROM 'null'::jsonb OR r->'processedRows' IS DISTINCT FROM 'null'::jsonb
      OR r->'effectSet' IS DISTINCT FROM '{"kind":"unavailable","reason":"sourceOnly"}'::jsonb
      OR r->'counts' IS DISTINCT FROM '{"created":null,"updated":null,"unchanged":null,"unmatched":null,"warnings":null,"errors":null,"deleted":null,"restored":null,"blocked":null}'::jsonb
      OR EXISTS (
        SELECT FROM (VALUES (r->>'createdAt'),(r->>'completedAt')) stamp(value)
        WHERE value IS NULL OR value !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})$'
          OR NOT pg_input_is_valid(value,'timestamptz'))
      OR (r->>'actor' IS NOT NULL AND NOT pg_input_is_valid(r->>'actor','uuid'))
      OR NOT EXISTS(SELECT FROM jsonb_array_elements(records) s WHERE s->>'lineage'=p->>'season' AND s#>>'{content,kind}'='season' AND s#>>'{content,league}'=p_family::text)
      OR (d->>'schedulerRunId' IS NOT NULL AND NOT EXISTS(SELECT FROM jsonb_array_elements(records) s WHERE s->>'lineage'=d->>'schedulerRunId'
        AND s#>>'{content,season}'=p->>'season' AND (s#>>'{content,kind}'='rosterRun' OR s#>>'{content,receipt,operationKind}'='scheduler')))
    THEN RAISE EXCEPTION 'Review the evaluation, its original season and its scheduling run.' USING ERRCODE='22023'; END IF;
    IF (d->>'startedAt')::timestamptz>(r->>'completedAt')::timestamptz THEN RAISE EXCEPTION 'The evaluation ends before it starts.' USING ERRCODE='22023'; END IF;
    count_reports=count_reports+1;
    IF NOT p_write THEN CONTINUE; END IF;
    SELECT m.local_id INTO STRICT season FROM public.desktop_record_lineages m WHERE m.organization_id=p_org AND m.relation_name='season_settings' AND m.lineage=(p->>'season')::uuid;
    SELECT m.local_id INTO scheduler FROM public.desktop_record_lineages m WHERE m.organization_id=p_org AND m.relation_name='scheduler_runs' AND m.lineage=(d->>'schedulerRunId')::uuid;
    IF d->>'schedulerRunId' IS NOT NULL AND scheduler IS NULL THEN RAISE EXCEPTION 'The referenced scheduling run has not been transferred.' USING ERRCODE='22023'; END IF;
    source_id=item.id::uuid; dest=gen_random_uuid();
    INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(p_org,'evaluation_runs',dest,source_id);
    INSERT INTO public.evaluation_runs(id,organization_id,season_settings_id,scheduler_run_id,scheduler_run_type,status,findings_severity,
      metrics_summary,input_snapshot,auto_fix_summary,created_by,started_at,completed_at,created_at,updated_at,execution_time_ms,idempotency_key)
    VALUES(dest,p_org,season,scheduler,d->>'scope',CASE r->>'status' WHEN 'completedWithWarnings' THEN 'completed_with_warnings' ELSE r->>'status' END,
      d->>'severity',nullif(d->'summary','null'),nullif(d->'input','null'),nullif(d->'autoFix','null'),accepted,(d->>'startedAt')::timestamptz,
      (r->>'completedAt')::timestamptz,(r->>'createdAt')::timestamptz,(d->>'updatedAt')::timestamptz,(d->>'executionMs')::integer,(d->>'idempotencyKey')::uuid);
    INSERT INTO public.desktop_evaluation_origins VALUES(p_org,dest,(r->>'actor')::uuid,accepted);
    FOR metric IN SELECT value FROM jsonb_array_elements(d->'metrics') LOOP
      child=gen_random_uuid();
      INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(p_org,'evaluation_metrics',child,(metric->>'id')::uuid);
      INSERT INTO public.evaluation_metrics(id,organization_id,evaluation_run_id,metric_key,metric_value,thresholds,created_at)
      VALUES(child,p_org,dest,metric->>'key',(metric->>'value')::numeric,nullif(metric->'thresholds','null'),(metric->>'createdAt')::timestamptz);
    END LOOP;
  END LOOP;
  RETURN count_reports;
END
$fn$;
REVOKE ALL ON FUNCTION public.desktop_transfer_evaluations(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

DO $change$
DECLARE target regprocedure='public.desktop_record_lineage(uuid,text,uuid)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'd6541c39fe0819c52456b840429910c1' THEN RAISE EXCEPTION 'Unexpected original desktop_record_lineage body'; END IF;
  definition=replace(definition,$fragment$AND r.local_id=$3),$3)$fragment$,$fragment$AND r.local_id=$3),CASE WHEN $2='evaluation_runs' THEN public.desktop_schedule_related_key($3,'hosted-evaluation') ELSE $3 END)$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'd87c086e4d589939074d4b45e9ceeca5' THEN RAISE EXCEPTION 'Unexpected resulting desktop_record_lineage body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '230e22bc609595e4ebb23d35a9736a01' THEN RAISE EXCEPTION 'Unexpected original desktop_core_projection body'; END IF;
  definition=replace(definition,$fragment$    SELECT * FROM public.desktop_schedule_review_rows(p_org)$fragment$,$fragment$    SELECT 'evaluation_runs',e.id,public.desktop_evaluation_receipt(e),e.updated_at FROM public.evaluation_runs e WHERE e.organization_id=p_org
    UNION ALL
    SELECT * FROM public.desktop_schedule_review_rows(p_org)$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '3e8e77d4f0ad132e24638a1c412d7bca' THEN RAISE EXCEPTION 'Unexpected resulting desktop_core_projection body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '5e239a97f4cbeadbf40104ed05330e74' THEN RAISE EXCEPTION 'Unexpected original desktop_begin_organization_snapshot body'; END IF;
  definition=replace(definition,$fragment$'player_buddies','evaluation_runs','schedule_evaluations'$fragment$,$fragment$'player_buddies','schedule_evaluations'$fragment$);
  definition=replace(definition,$fragment$    IF cardinality(unhandled)>0$fragment$,$fragment$    IF EXISTS(SELECT FROM public.evaluation_runs e WHERE e.organization_id=p_organization_id AND public.desktop_evaluation_receipt(e) IS NULL)
      OR EXISTS(SELECT FROM (SELECT organization_id,evaluation_run_id FROM public.evaluation_metrics WHERE organization_id=p_organization_id
        UNION ALL SELECT organization_id,evaluation_run_id FROM public.evaluation_findings WHERE organization_id=p_organization_id
        UNION ALL SELECT organization_id,evaluation_run_id FROM public.evaluation_run_events WHERE organization_id=p_organization_id) c
        WHERE NOT EXISTS(SELECT FROM public.evaluation_runs e WHERE e.organization_id=c.organization_id AND e.id=c.evaluation_run_id))
      THEN unhandled=array_append(unhandled,'unavailable or unfinished evaluation reports'); END IF;
    IF cardinality(unhandled)>0$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '9c152baf92c55ea7ff3908b74f7c99ea' THEN RAISE EXCEPTION 'Unexpected resulting desktop_begin_organization_snapshot body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '0fa1db68369e64ce1db7b4402d5a6002' THEN RAISE EXCEPTION 'Unexpected original desktop_preview_organization_changes body'; END IF;
  definition=replace(definition,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,p_family_id,portfolio,false);$fragment$,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_evaluations(p_organization_id,p_family_id,portfolio,false);$fragment$);
  definition=replace(definition,$fragment$public.desktop_schedule_review_kind(o)$fragment$,$fragment$public.desktop_schedule_review_kind(o) OR public.desktop_evaluation_kind(o)$fragment$);
  definition=replace(definition,$fragment$public.desktop_schedule_review_kind(incoming)$fragment$,$fragment$public.desktop_schedule_review_kind(incoming) OR public.desktop_evaluation_kind(incoming)$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'bde1d81a376fcb70ebee3d831dffa49e' THEN RAISE EXCEPTION 'Unexpected resulting desktop_preview_organization_changes body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '12ea25d468d40642532d7b2afe5ff8e1' THEN RAISE EXCEPTION 'Unexpected original desktop_apply_organization_changes body'; END IF;
  definition=replace(definition,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,s.family_id,portfolio,true);$fragment$,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_evaluations(p_organization_id,s.family_id,portfolio,true);$fragment$);
  definition=replace(definition,$fragment$public.desktop_schedule_review_kind(item.proposal->'after')$fragment$,$fragment$public.desktop_schedule_review_kind(item.proposal->'after') OR public.desktop_evaluation_kind(item.proposal->'after')$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '2995bf6c8eeac8bb5975dd1174887369' THEN RAISE EXCEPTION 'Unexpected resulting desktop_apply_organization_changes body'; END IF;
END
$change$;
