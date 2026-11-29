-- Ordinary hosted game saves carry the review that the administrator saw, including
-- the recorded assignments, byes and shared-slot use. Keep the original simple
-- receipt contract for imported games and other run types.
DO $guard$ DECLARE target regprocedure='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'a37fb9cbe489602b4f6b4d2eefd87f3f' THEN
    RAISE EXCEPTION 'Unexpected portable scheduler receipt body'; END IF;
  EXECUTE replace(pg_get_functiondef(target),'FUNCTION public.desktop_run_receipt(','FUNCTION public.desktop_basic_run_receipt(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_basic_run_receipt(public.scheduler_runs) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_valid_game_review(doc jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT extensions.jsonb_matches_schema($schema${"type":"object","properties":{"metricTerminationReason":{"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},"warnings":{"type":"array","maxItems":1,"items":{"type":"object","required":["type","message","details"],"additionalProperties":false,"properties":{"type":{"const":"unscheduled-matchups"},"message":{"type":"string","minLength":1,"maxLength":1024},"details":{"type":"object","required":["breakdown","divisionBreakdown"],"additionalProperties":false,"properties":{"breakdown":{"type":"object","propertyNames":{"enum":["unknown-team","division-mismatch","duplicate-matchup","coach-coaches-both-teams","coach-scheduling-conflict","no-slot-available","imported-without-time"]},"minProperties":1,"maxProperties":7,"additionalProperties":{"$ref":"#/definitions/count"}},"divisionBreakdown":{"type":"object","propertyNames":{"$ref":"#/definitions/division"},"maxProperties":1000,"additionalProperties":{"$ref":"#/definitions/count"}}}}}}},"summary":{"$ref":"#/definitions/summary"},"assignments":{"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/assignment"}},"byes":{"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/bye"}},"unscheduled":{"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/unplaced"}},"sharedSlotUsage":{"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/shared"}}},"required":["summary","assignments","byes","sharedSlotUsage"],"additionalProperties":false,"definitions":{"id":{"type":"string","pattern":"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"},"division":{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001f\\u007f]*[^@\\s\\u0000-\\u001f\\u007f][^@\\u0000-\\u001f\\u007f]*$"},"clock":{"type":"string","format":"date-time","maxLength":64,"pattern":"^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?(Z|[+-]\\d{2}:\\d{2})$"},"count":{"type":"integer","minimum":0,"maximum":4294967295},"week":{"type":"integer","minimum":1,"maximum":255},"summary":{"type":"object","properties":{"totalGames":{"$ref":"#/definitions/count"},"scheduledRate":{"type":"number","minimum":0,"maximum":1},"unscheduledMatchups":{"$ref":"#/definitions/count"},"teamsWithByes":{"$ref":"#/definitions/count"}},"required":["totalGames","scheduledRate","unscheduledMatchups","teamsWithByes"],"additionalProperties":false},"assignment":{"type":"object","properties":{"division":{"$ref":"#/definitions/division"},"weekIndex":{"$ref":"#/definitions/week"},"slotId":{"$ref":"#/definitions/id"},"fieldId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"start":{"$ref":"#/definitions/clock"},"end":{"$ref":"#/definitions/clock"},"homeTeamId":{"$ref":"#/definitions/id"},"awayTeamId":{"$ref":"#/definitions/id"},"source":{"enum":["auto","manual"]}},"required":["division","weekIndex","slotId","start","end","homeTeamId","awayTeamId","source"],"additionalProperties":false},"bye":{"type":"object","properties":{"weekIndex":{"$ref":"#/definitions/week"},"division":{"$ref":"#/definitions/division"},"teamId":{"$ref":"#/definitions/id"}},"required":["weekIndex","division","teamId"],"additionalProperties":false},"unplaced":{"type":"object","properties":{"weekIndex":{"$ref":"#/definitions/week"},"division":{"$ref":"#/definitions/division"},"reason":{"enum":["unknown-team","division-mismatch","duplicate-matchup","coach-coaches-both-teams","coach-scheduling-conflict","no-slot-available","imported-without-time"]},"matchup":{"type":"object","properties":{"homeTeamId":{"$ref":"#/definitions/id"},"awayTeamId":{"$ref":"#/definitions/id"}},"required":["homeTeamId","awayTeamId"],"additionalProperties":false}},"required":["weekIndex","reason","matchup"],"additionalProperties":false},"shared":{"type":"object","properties":{"slotId":{"$ref":"#/definitions/id"},"fieldId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"weekIndex":{"$ref":"#/definitions/week"},"start":{"$ref":"#/definitions/clock"},"end":{"$ref":"#/definitions/clock"},"totalAssignments":{"$ref":"#/definitions/count"},"divisionUsage":{"type":"array","maxItems":1000,"items":{"$ref":"#/definitions/usage"}}},"required":["slotId","weekIndex","start","end","totalAssignments","divisionUsage"],"additionalProperties":false},"usage":{"type":"object","properties":{"division":{"$ref":"#/definitions/division"},"count":{"$ref":"#/definitions/count"}},"required":["division","count"],"additionalProperties":false}}}$schema$::json,doc)
$fn$;

CREATE FUNCTION public.desktop_game_review_lineages(org uuid,doc jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE entry record; mapped jsonb=doc; relation text;
BEGIN
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_game_review_lineages(org,a.v) ORDER BY a.pos),'[]') INTO mapped
      FROM jsonb_array_elements(doc) WITH ORDINALITY a(v,pos);
  ELSIF jsonb_typeof(doc)='object' THEN
    FOR entry IN SELECT * FROM jsonb_each(doc) LOOP
      relation=CASE entry.key WHEN 'homeTeamId' THEN 'teams' WHEN 'awayTeamId' THEN 'teams' WHEN 'teamId' THEN 'teams'
        WHEN 'slotId' THEN 'game_slots' WHEN 'fieldId' THEN 'fields' END;
      IF relation IS NOT NULL AND entry.value<>'null' THEN
        mapped=jsonb_set(mapped,ARRAY[entry.key],to_jsonb(public.desktop_record_lineage(org,relation,(entry.value#>>'{}')::uuid)));
      ELSIF jsonb_typeof(entry.value) IN ('array','object') THEN
        mapped=jsonb_set(mapped,ARRAY[entry.key], public.desktop_game_review_lineages(org,entry.value));
      END IF;
    END LOOP;
  END IF;
  RETURN mapped;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_game_review(jsonb),public.desktop_game_review_lineages(uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.desktop_run_receipt(r public.scheduler_runs) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE review jsonb; basic jsonb; row jsonb; family uuid; source public.scheduler_runs=r;
BEGIN
  IF r.run_type<>'game' OR NOT coalesce(r.results ?| ARRAY['assignments','byes','sharedSlotUsage'],false) THEN
    RETURN public.desktop_basic_run_receipt(r);
  END IF;
  IF r.parameters ? 'organizationId' AND r.parameters->>'organizationId' IS DISTINCT FROM r.organization_id::text THEN RETURN NULL; END IF;
  SELECT jsonb_object_agg(key,value) INTO review FROM jsonb_each(r.results)
    WHERE key IN ('summary','assignments','byes','unscheduled','sharedSlotUsage') OR (key='warnings' AND value<>'[]'::jsonb);
  IF r.metrics ? 'terminationReason' THEN
    review=jsonb_set(review,'{metricTerminationReason}',r.metrics->'terminationReason');
    source.metrics=source.metrics-'terminationReason';
  END IF;
  IF NOT public.desktop_valid_game_review(review) THEN RETURN NULL; END IF;
  IF (review#>>'{summary,totalGames}')::bigint<>jsonb_array_length(review->'assignments') OR
     (review#>>'{summary,teamsWithByes}')::bigint<>jsonb_array_length(review->'byes') OR
     (review ? 'unscheduled' AND (review#>>'{summary,unscheduledMatchups}')::bigint<>jsonb_array_length(review->'unscheduled')) THEN RETURN NULL; END IF;
  FOR row IN SELECT value FROM jsonb_array_elements((review->'assignments')||(review->'sharedSlotUsage')) LOOP
    IF NOT pg_input_is_valid(row->>'start','timestamptz') OR NOT pg_input_is_valid(row->>'end','timestamptz') THEN RETURN NULL; END IF;
    IF (row->>'start')::timestamptz>=(row->>'end')::timestamptz OR row->>'homeTeamId'=row->>'awayTeamId' THEN RETURN NULL; END IF;
    IF row ? 'divisionUsage' AND (SELECT coalesce(sum((v->>'count')::bigint),0) FROM jsonb_array_elements(row->'divisionUsage') v)<>(row->>'totalAssignments')::bigint THEN RETURN NULL; END IF;
  END LOOP;
  FOR row IN SELECT value FROM jsonb_array_elements(coalesce(review->'warnings','[]')) LOOP
    IF row->>'message' IS DISTINCT FROM (SELECT sum(v::bigint)::text||' matchup(s) could not be scheduled ('||
          string_agg(k||': '||v,', ' ORDER BY k COLLATE "C")||').'
          FROM jsonb_each_text(row#>'{details,breakdown}') parts(k,v)) OR
       (SELECT sum(v::bigint) FROM jsonb_each_text(row#>'{details,breakdown}') parts(k,v)) IS DISTINCT FROM
         (review#>>'{summary,unscheduledMatchups}')::bigint THEN RETURN NULL;
    END IF;
  END LOOP;
  source.parameters=source.parameters-'organizationId';
  source.results=source.results-ARRAY['assignments','byes','unscheduled','sharedSlotUsage','summary','warnings'];
  -- These older saves paired a client completion time with an Edge-assigned start.
  -- Their original instants remain individually meaningful, including when the second clock was ahead.
  IF r.started_at>r.completed_at THEN source.started_at=NULL; END IF;
  basic=public.desktop_basic_run_receipt(source);
  IF basic IS NULL THEN RETURN NULL; END IF;
  IF r.started_at>r.completed_at THEN
    basic=jsonb_set(basic,'{receipt,outcome,startedAt}',to_jsonb(to_char(r.started_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"')));
  END IF;
  IF r.parameters ? 'organizationId' THEN
    SELECT family_id INTO family FROM public.desktop_league_lineages WHERE organization_id=r.organization_id;
    basic=jsonb_set(basic,'{receipt,outcome,parameters,organizationId}',to_jsonb(coalesce(family,r.organization_id)));
  END IF;
  RETURN jsonb_set(basic,'{receipt,outcome,gameReview}',public.desktop_game_review_lineages(r.organization_id,review));
END $fn$;

-- A source file can include its initial bye list even when there are no game slots.
-- A subsequent hosted save replaces that list for the current season.
CREATE FUNCTION public.desktop_current_game_byes(org uuid)
RETURNS TABLE(season uuid,items jsonb,edited_at timestamptz) LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE run record; entry jsonb; division uuid;
BEGIN
  FOR run IN SELECT r.id,r.results,r.updated_at,cr.season_settings_id FROM public.current_game_runs cr
    JOIN public.scheduler_runs r ON r.id=cr.run_id AND r.organization_id=org WHERE cr.organization_id=org
    AND (r.results ? 'byes' OR NOT EXISTS(SELECT FROM public.desktop_game_transfer_runs t WHERE t.organization_id=org AND t.run_id=r.id)) LOOP
    season=public.desktop_record_lineage(org,'season_settings',run.season_settings_id); items='[]'; edited_at=run.updated_at;
    FOR entry IN SELECT value FROM jsonb_array_elements(coalesce(run.results->'byes','[]')) LOOP
      SELECT t.division_id INTO division FROM public.teams t JOIN public.divisions d ON d.id=t.division_id AND d.organization_id=org
        WHERE t.organization_id=org AND t.id=(entry->>'teamId')::uuid AND d.season_settings_id=run.season_settings_id;
      IF division IS NULL THEN RAISE EXCEPTION 'A current bye references a team outside its original season.'
        USING ERRCODE='0A000'; END IF;
      items=items||jsonb_build_array(jsonb_build_object('weekIndex',entry->'weekIndex',
        'teamId',public.desktop_record_lineage(org,'teams',(entry->>'teamId')::uuid),
        'divisionId',public.desktop_record_lineage(org,'divisions',division)));
    END LOOP;
    RETURN NEXT;
  END LOOP;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_current_game_byes(uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $guard$ DECLARE target regprocedure='public.desktop_schedule_review_rows(uuid)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'a9a5db2fd32da4efcf3896533f289190' THEN
    RAISE EXCEPTION 'Unexpected schedule review projection before adding hosted byes'; END IF;
  EXECUTE replace(pg_get_functiondef(target),'FUNCTION public.desktop_schedule_review_rows(','FUNCTION public.desktop_base_schedule_review_rows(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_base_schedule_review_rows(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.desktop_schedule_review_rows(p_org uuid)
RETURNS TABLE(relation_name text,host_id uuid,content jsonb,edited_at timestamptz)
LANGUAGE sql STABLE SET search_path='' AS $fn$
  WITH stored AS MATERIALIZED (SELECT * FROM public.desktop_base_schedule_review_rows(p_org)),
  current_byes AS MATERIALIZED (SELECT b.*,public.desktop_schedule_related_key(b.season,'games') AS id FROM public.desktop_current_game_byes(p_org) b)
  SELECT s.relation_name,s.host_id,CASE WHEN b.id IS NULL THEN s.content ELSE jsonb_set(s.content,'{data,byes}',b.items) END,
    greatest(s.edited_at,b.edited_at) FROM stored s LEFT JOIN current_byes b ON s.host_id=b.id
    AND s.content#>>'{data,entry}'='exceptions' AND s.content#>>'{data,scheduleKind}'='games'
  UNION ALL
  SELECT 'desktop_schedule_reviews',b.id,jsonb_build_object('kind','schedule','season',b.season,
    'data',jsonb_build_object('entry','exceptions','scheduleKind','games','unplaced','[]'::jsonb,'byes',b.items)),b.edited_at
    FROM current_byes b WHERE b.items<>'[]' AND NOT EXISTS(SELECT FROM stored s WHERE s.host_id=b.id);
$fn$;

CREATE FUNCTION public.desktop_touch_game_byes() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE previous_season uuid; current_season uuid;
BEGIN
  IF TG_OP<>'INSERT' AND OLD.run_type='game' THEN previous_season=coalesce(OLD.season_settings_id,OLD.season_id); END IF;
  IF TG_OP<>'DELETE' AND NEW.run_type='game' THEN current_season=coalesce(NEW.season_settings_id,NEW.season_id); END IF;
  IF previous_season IS NOT NULL AND (TG_OP='DELETE' OR (OLD.organization_id,previous_season) IS DISTINCT FROM (NEW.organization_id,current_season)) THEN
    PERFORM public.desktop_record_version_touch(OLD.organization_id,'desktop_schedule_reviews',
      public.desktop_schedule_related_key(public.desktop_record_lineage(OLD.organization_id,'season_settings',previous_season),'games'));
  END IF;
  IF current_season IS NOT NULL AND EXISTS(SELECT FROM public.current_game_runs c WHERE c.organization_id=NEW.organization_id AND c.run_id=NEW.id) THEN
    PERFORM public.desktop_record_version_touch(NEW.organization_id,'desktop_schedule_reviews',
      public.desktop_schedule_related_key(public.desktop_record_lineage(NEW.organization_id,'season_settings',current_season),'games'));
  END IF;
  RETURN NULL;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_touch_game_byes() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER capture_desktop_game_byes AFTER INSERT OR DELETE OR UPDATE OF results,run_type,status,organization_id,season_settings_id,season_id,created_at,completed_at
  ON public.scheduler_runs FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_game_byes();
