-- Preserve the original scheduling run and the recorded division or practice target for hosted TIME TBD fixtures.
CREATE FUNCTION public.desktop_valid_tbd_detail(kind text, detail jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT CASE kind
    WHEN 'game' THEN extensions.jsonb_matches_schema('{"type":"object","additionalProperties":false,"properties":{"division":{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001f\\u007f]*[^@\\s\\u0000-\\u001f\\u007f][^@\\u0000-\\u001f\\u007f]*$"}}}',detail)
    WHEN 'practice' THEN detail='{}' OR (extensions.jsonb_matches_schema('{"type":"object","additionalProperties":false,"required":["target","held"],"properties":{"target":{"type":"integer","minimum":0,"maximum":7},"held":{"type":"integer","minimum":0,"maximum":7}}}',detail)
      AND detail->'held'<=detail->'target')
    ELSE false END
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_tbd_detail(text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $guard$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_tbd_supported(uuid)'::regprocedure) IS DISTINCT FROM '99d35c0a334bbb11aa97c6e06613ffc1' THEN RAISE EXCEPTION 'Unexpected public.desktop_tbd_supported(uuid) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_tbd_supported(uuid)'::regprocedure),'FUNCTION public.desktop_tbd_supported(','FUNCTION public.desktop_prior_tbd_supported(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_prior_tbd_supported(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.desktop_tbd_supported(p_org uuid) RETURNS boolean
LANGUAGE sql STABLE SET search_path='' AS $fn$
  SELECT NOT EXISTS(SELECT FROM public.schedule_tbd t WHERE t.organization_id=p_org AND (
    NOT public.desktop_valid_tbd_detail(t.kind,t.detail) OR (t.run_id IS NOT NULL AND NOT EXISTS(
      SELECT FROM public.scheduler_runs r WHERE r.id=t.run_id AND r.organization_id=t.organization_id
        AND coalesce(r.season_settings_id,r.season_id)=t.season_settings_id AND r.run_type=t.kind))));
$fn$;
DO $guard$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_tbd_items(uuid)'::regprocedure) IS DISTINCT FROM 'abfaf335d7d729b01f2ec4e694216deb' THEN RAISE EXCEPTION 'Unexpected public.desktop_tbd_items(uuid) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_tbd_items(uuid)'::regprocedure),'FUNCTION public.desktop_tbd_items(','FUNCTION public.desktop_prior_tbd_items(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_prior_tbd_items(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.desktop_tbd_items(p_org uuid)
RETURNS TABLE(season uuid,schedule_kind text,sort_position bigint,host_id uuid,unit integer,item jsonb)
LANGUAGE sql STABLE SET search_path='' AS $fn$
  SELECT public.desktop_record_lineage(p_org,'season_settings',t.season_settings_id),CASE t.kind WHEN 'game' THEN 'games' ELSE 'practices' END,
    coalesce(o.positions[n.i]::bigint,2147483648::bigint),t.id,n.i,
    CASE WHEN o.initial_row=to_jsonb(t) AND original.payload IS NOT NULL THEN original.payload ELSE
      jsonb_build_object('id',coalesce(original.payload->>'id',CASE WHEN n.i=1 THEN t.id ELSE public.desktop_schedule_related_key(t.id,'practice-unit-'||n.i) END::text),
        'divisionId',public.desktop_record_lineage(p_org,'divisions',t.division_id),'reason',t.reason)
      || CASE WHEN t.kind='game' THEN
        jsonb_build_object('weekIndex',t.week_index,'homeTeamId',public.desktop_record_lineage(p_org,'teams',t.home_team_id),
          'awayTeamId',public.desktop_record_lineage(p_org,'teams',t.away_team_id))
        || CASE WHEN t.game_date IS NOT NULL THEN jsonb_build_object('date',t.game_date) ELSE '{}'::jsonb END
        || CASE WHEN t.external_ref IS NOT NULL THEN jsonb_build_object('externalRef',t.external_ref) ELSE '{}'::jsonb END
      ELSE jsonb_build_object('teamId',public.desktop_record_lineage(p_org,'teams',t.team_id))
        || CASE WHEN original.payload ? 'unitId' AND o.initial_row->>'team_id'=t.team_id::text THEN jsonb_build_object('unitId',original.payload->'unitId') ELSE '{}'::jsonb END
      END
      || CASE WHEN t.reason=o.initial_row->>'reason' AND (t.kind<>'practice' OR o.initial_row->>'team_id'=t.team_id::text)
        THEN coalesce(original.payload,'{}')-ARRAY['id','divisionId','reason','weekIndex','homeTeamId','awayTeamId','teamId','unitId','date','externalRef','origin'] ELSE '{}'::jsonb END
      || CASE WHEN origin.payload<>'{}' THEN jsonb_build_object('origin',origin.payload) ELSE '{}'::jsonb END
    END
  FROM public.schedule_tbd t LEFT JOIN public.desktop_tbd_origins o ON o.tbd_id=t.id AND o.organization_id=p_org
    CROSS JOIN LATERAL generate_series(1,CASE t.kind WHEN 'game' THEN 1 ELSE t.missing_count END) n(i)
    CROSS JOIN LATERAL (SELECT o.items->(n.i-1) AS payload) original
    CROSS JOIN LATERAL (SELECT jsonb_strip_nulls(jsonb_build_object(
      'runId',CASE WHEN o.tbd_id IS NOT NULL AND (t.run_id::text IS NOT DISTINCT FROM o.initial_row->>'run_id') THEN original.payload#>'{origin,runId}'
        WHEN t.run_id IS NOT NULL THEN to_jsonb(public.desktop_record_lineage(p_org,'scheduler_runs',t.run_id)) END,
      'divisionLabel',t.detail->'division','target',t.detail->'target','held',t.detail->'held')) AS payload) origin
  WHERE t.organization_id=p_org;
$fn$;
DO $guard$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean)'::regprocedure) IS DISTINCT FROM '83d6755929f993c2cb8aa4e20ed21249' THEN RAISE EXCEPTION 'Unexpected public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean)'::regprocedure),'FUNCTION public.desktop_transfer_tbd(','FUNCTION public.desktop_prior_transfer_tbd(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_prior_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.desktop_transfer_tbd(p_org uuid,host_season uuid,d jsonb,mapped jsonb,p_write boolean)
RETURNS void LANGUAGE plpgsql SET search_path='' AS $fn$
DECLARE g record; item jsonb; saved public.schedule_tbd%rowtype; game boolean=d->>'scheduleKind'='games'; source_run uuid; selected_run uuid; detail jsonb;
BEGIN
  IF EXISTS(SELECT FROM jsonb_array_elements(d->'unplaced') a GROUP BY a->>'id' HAVING count(*)>1) THEN
    RAISE EXCEPTION 'The same TIME TBD fixture appears twice.' USING ERRCODE='22023'; END IF;
  IF game AND p_write THEN SELECT run_id INTO source_run FROM public.current_game_runs WHERE organization_id=p_org AND season_settings_id=host_season; END IF;
  FOR g IN SELECT CASE WHEN game THEN (a->>'homeTeamId')||'/'||(a->>'awayTeamId')||'/'||(a->>'weekIndex') ELSE a->>'teamId' END AS booking,
    jsonb_agg(a ORDER BY ord) AS items,array_agg(ord::integer ORDER BY ord) AS positions FROM jsonb_array_elements(d->'unplaced') WITH ORDINALITY x(a,ord)
    GROUP BY 1 LOOP
    item=g.items->0;
    IF (game AND (jsonb_array_length(g.items)<>1 OR item->>'weekIndex' IS NULL OR (item->>'weekIndex')::int>255
        OR item->>'homeTeamId'=item->>'awayTeamId' OR item->>'reason' NOT IN ('unknown-team','division-mismatch','duplicate-matchup','coach-coaches-both-teams','coach-scheduling-conflict','no-slot-available','imported-without-time')
        OR length(item->>'externalRef')>40 OR btrim(item->>'externalRef')<>item->>'externalRef')) OR
        (NOT game AND (jsonb_array_length(g.items)>7 OR item->>'reason' NOT IN ('no-slot-available','no-live-date','coach-preference','practice-length','not-enough-days','not-scheduled-yet'))) THEN
        RAISE EXCEPTION 'The destination cannot represent this TIME TBD reason, week, matching key or count.' USING ERRCODE='22023'; END IF;
    IF NOT game AND EXISTS(SELECT FROM jsonb_array_elements(g.items) x WHERE x->>'reason'<>item->>'reason') THEN
      RAISE EXCEPTION 'The destination records one shortage reason per team. Review these different practice reasons before transfer.' USING ERRCODE='0A000'; END IF;
    detail=jsonb_strip_nulls(jsonb_build_object('division',item#>'{origin,divisionLabel}','target',item#>'{origin,target}','held',item#>'{origin,held}'));
    IF NOT public.desktop_valid_tbd_detail(CASE WHEN game THEN 'game' ELSE 'practice' END,detail)
      OR EXISTS(SELECT FROM jsonb_array_elements(g.items) x WHERE x->'origin' IS DISTINCT FROM item->'origin') THEN
      RAISE EXCEPTION 'The original run or shortage details differ between these units.' USING ERRCODE='22023'; END IF;
    IF p_write THEN
      selected_run=CASE WHEN item ? 'origin' THEN (mapped->>(item#>>'{origin,runId}'))::uuid ELSE source_run END;
      IF item#>>'{origin,runId}' IS NOT NULL AND NOT EXISTS(SELECT FROM public.scheduler_runs r WHERE r.id=selected_run AND r.organization_id=p_org
          AND coalesce(r.season_settings_id,r.season_id)=host_season AND r.run_type=CASE WHEN game THEN 'game' ELSE 'practice' END) THEN
        RAISE EXCEPTION 'The recorded scheduling run must be available in the same destination season.' USING ERRCODE='22023'; END IF;
      INSERT INTO public.schedule_tbd(organization_id,season_settings_id,kind,division_id,home_team_id,away_team_id,team_id,week_index,
        missing_count,reason,external_ref,game_date,run_id,detail)
      VALUES(p_org,host_season,CASE WHEN game THEN 'game' ELSE 'practice' END,(mapped->>(item->>'divisionId'))::uuid,
        CASE WHEN game THEN (mapped->>(item->>'homeTeamId'))::uuid END,CASE WHEN game THEN (mapped->>(item->>'awayTeamId'))::uuid END,
        CASE WHEN NOT game THEN (mapped->>(item->>'teamId'))::uuid END,CASE WHEN game THEN (item->>'weekIndex')::smallint END,
        CASE WHEN NOT game THEN jsonb_array_length(g.items) END,item->>'reason',item->>'externalRef',(item->>'date')::date,selected_run,detail)
      RETURNING * INTO saved;
      INSERT INTO public.desktop_tbd_origins VALUES(p_org,saved.id,to_jsonb(saved),g.items,g.positions);
    END IF;
  END LOOP;
END;
$fn$;
DO $guard$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_valid_schedule_review_batch(jsonb)'::regprocedure) IS DISTINCT FROM 'ec71ae6fd00b82f24090921cb71e3fad' THEN RAISE EXCEPTION 'Unexpected public.desktop_valid_schedule_review_batch(jsonb) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_valid_schedule_review_batch(jsonb)'::regprocedure),'FUNCTION public.desktop_valid_schedule_review_batch(','FUNCTION public.desktop_prior_valid_schedule_review_batch(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_prior_valid_schedule_review_batch(jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $schema$ BEGIN
EXECUTE replace(pg_get_functiondef('public.desktop_valid_schedule_review_batch(jsonb)'::regprocedure),$old$"absence": {"type":"object","additionalProperties":false,"properties":{"id"$old$,$new$"absence": {"type":"object","additionalProperties":false,"properties":{"origin":{"type":"object","additionalProperties":false,"minProperties":1,"properties":{"runId":{"$ref":"#/definitions/id"},"divisionLabel":{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001f\\u007f]*[^@\\s\\u0000-\\u001f\\u007f][^@\\u0000-\\u001f\\u007f]*$"},"target":{"type":"integer","minimum":0,"maximum":7},"held":{"type":"integer","minimum":0,"maximum":7}}},"id"$new$);
END $schema$;
DO $guard$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_check_schedule_frame(jsonb,text,text,jsonb)'::regprocedure) IS DISTINCT FROM 'f5e30cd4fcd6192b9d90a43c075665db' THEN RAISE EXCEPTION 'Unexpected public.desktop_check_schedule_frame(jsonb,text,text,jsonb) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_check_schedule_frame(jsonb,text,text,jsonb)'::regprocedure),'FUNCTION public.desktop_check_schedule_frame(','FUNCTION public.desktop_prior_check_schedule_frame(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_prior_check_schedule_frame(jsonb,text,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.desktop_check_schedule_frame(frame jsonb, schedule_kind text, season text, records jsonb)
RETURNS void LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE item jsonb; d text; t text; slot jsonb;
BEGIN
    FOR item IN SELECT value FROM jsonb_array_elements(coalesce(frame->'assignments','[]')) LOOP
        d=item->>'divisionId'; slot=records->(item->>'slotId');
        IF records->d->>'kind' IS DISTINCT FROM 'division' OR records->d->>'season' IS DISTINCT FROM season
            OR slot->>'kind' IS DISTINCT FROM 'facility' OR slot#>>'{data,kind}' IS DISTINCT FROM (CASE schedule_kind WHEN 'games' THEN 'gameSlot' ELSE 'practiceSlot' END)
            OR (slot->>'season' IS DISTINCT FROM season AND coalesce(slot#>>'{sharing,mode}','origin')<>'organization'
                AND NOT (coalesce(slot#>>'{sharing,mode}','origin')='selected' AND coalesce(slot#>'{sharing,seasonIds}','[]') ? season)) THEN
            RAISE EXCEPTION 'A scheduling review names a division or field slot outside its season.' USING ERRCODE='22023'; END IF;
        FOREACH t IN ARRAY (CASE WHEN schedule_kind='games' THEN ARRAY[item->>'homeTeamId',item->>'awayTeamId'] ELSE ARRAY[item->>'teamId'] END) LOOP
            IF records->t->>'kind' IS DISTINCT FROM 'team' OR records->t->>'division' IS DISTINCT FROM d THEN
                RAISE EXCEPTION 'A scheduling review names a team outside its division.' USING ERRCODE='22023'; END IF;
        END LOOP;
        IF (schedule_kind='games' AND (item->>'homeTeamId'=item->>'awayTeamId' OR (item->>'start')::timestamptz>=(item->>'end')::timestamptz))
            OR (schedule_kind='practices' AND item->>'firstDate'>item->>'lastDate') THEN
            RAISE EXCEPTION 'A scheduled assignment has inconsistent teams or dates.' USING ERRCODE='22023'; END IF;
    END LOOP;
    IF EXISTS(SELECT FROM jsonb_array_elements(coalesce(frame->'assignments','[]')) a GROUP BY a->>'id' HAVING count(*)>1) THEN
        RAISE EXCEPTION 'A scheduling review repeats a fixture.' USING ERRCODE='22023'; END IF;
    FOR item IN SELECT value FROM jsonb_array_elements(frame->'byes') LOOP
        d=item->>'divisionId'; t=item->>'teamId';
        IF schedule_kind<>'games' OR records->d->>'kind' IS DISTINCT FROM 'division' OR records->d->>'season' IS DISTINCT FROM season
          OR records->t->>'kind' IS DISTINCT FROM 'team' OR records->t->>'division' IS DISTINCT FROM d THEN
            RAISE EXCEPTION 'A bye must name a game team from this season.' USING ERRCODE='22023'; END IF;
    END LOOP;
    FOR item IN SELECT value FROM jsonb_array_elements(frame->'unplaced') LOOP
        IF item ? 'origin' AND (NOT public.desktop_valid_tbd_detail(CASE WHEN schedule_kind='games' THEN 'game' ELSE 'practice' END,
            jsonb_strip_nulls(jsonb_build_object('division',item#>'{origin,divisionLabel}','target',item#>'{origin,target}','held',item#>'{origin,held}')))
           OR (item#>>'{origin,runId}' IS NOT NULL AND (records#>>ARRAY[item#>>'{origin,runId}','kind'] IS DISTINCT FROM 'operationReceipt'
              OR records#>>ARRAY[item#>>'{origin,runId}','season'] IS DISTINCT FROM season
              OR records#>>ARRAY[item#>>'{origin,runId}','receipt','outcome','kind'] IS DISTINCT FROM 'schedulerRun'
              OR records#>>ARRAY[item#>>'{origin,runId}','receipt','outcome','scope'] IS DISTINCT FROM CASE schedule_kind WHEN 'games' THEN 'game' ELSE 'practice' END))) THEN
          RAISE EXCEPTION 'The unplaced fixture refers to an incompatible scheduling run or original details.' USING ERRCODE='22023'; END IF;
        d=item->>'divisionId';
        IF records->d->>'kind' IS DISTINCT FROM 'division' OR records->d->>'season' IS DISTINCT FROM season THEN
          RAISE EXCEPTION 'An unscheduled fixture names another season.' USING ERRCODE='22023'; END IF;
        FOREACH t IN ARRAY (CASE WHEN schedule_kind='games' THEN ARRAY[item->>'homeTeamId',item->>'awayTeamId'] ELSE ARRAY[item->>'teamId'] END) LOOP
          IF records->t->>'kind' IS DISTINCT FROM 'team' OR records->t->>'division' IS DISTINCT FROM d THEN
            RAISE EXCEPTION 'An unscheduled fixture names a team outside its division.' USING ERRCODE='22023'; END IF;
        END LOOP;
    END LOOP;
END;
$fn$;
