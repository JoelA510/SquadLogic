BEGIN;
LOCK TABLE public.desktop_hosted_run_origins IN SHARE MODE;
DO $$ BEGIN IF EXISTS(SELECT FROM public.desktop_hosted_run_origins) THEN RAISE EXCEPTION 'Export the accepted scheduling reports before rollback'; END IF; END $$;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'abb226931de12c10c145e2618deaa7c5' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$(public.desktop_evaluation_kind(item.proposal->'after') OR public.desktop_hosted_run_kind(item.proposal->'after') OR item.proposal->'after'->>'kind'='fixtureSource')$part$,$part$public.desktop_evaluation_kind(item.proposal->'after')$part$);
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_hosted_runs(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_games(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_fixture_sources(p_organization_id,s.family_id,portfolio,true);$part$,$part$PERFORM public.desktop_transfer_games(p_organization_id,s.family_id,portfolio,true);$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '24113ea4ebf144fd9dd01071761415ae' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f3dd36d7ec01e7b6a12ddef59b19a4ed' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$(public.desktop_evaluation_kind(incoming) OR public.desktop_hosted_run_kind(incoming) OR incoming->>'kind'='fixtureSource')$part$,$part$public.desktop_evaluation_kind(incoming)$part$);
  stmt=replace(stmt,$part$(public.desktop_evaluation_kind(o) OR public.desktop_hosted_run_kind(o) OR o->>'kind'='fixtureSource')$part$,$part$public.desktop_evaluation_kind(o)$part$);
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_hosted_runs(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_games(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_fixture_sources(p_organization_id,p_family_id,portfolio,false);$part$,$part$PERFORM public.desktop_transfer_games(p_organization_id,p_family_id,portfolio,false);$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7b4195eb0ed5fc62ac55bdafb3376efb' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_transfer_games(uuid,uuid,jsonb,boolean)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'ccd1d5dd8954198dcafe42fc55b089a4' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_games body'; END IF;
  stmt=replace(stmt,$part$host_season=(mapped->>season)::uuid;
        SELECT (mapped->>(link.value->>'run'))::uuid INTO holder FROM jsonb_each(records) link
          WHERE link.value->>'kind'='fixtureSource' AND link.value->>'fixture'=row_data.key;
        holder=coalesce(holder,(runs->>season)::uuid);$part$,$part$host_season=(mapped->>season)::uuid; holder=(runs->>season)::uuid;$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f5e28e8c02c1de145d0c78b2d99048c7' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_games body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7076783c56e6491b5d91123d6f1aaabc' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
  stmt=replace(stmt,$part$public.desktop_received_run_actor(r::public.scheduler_runs,public.desktop_run_receipt(r::public.scheduler_runs))),r.updated_at$part$,$part$public.desktop_run_receipt(r::public.scheduler_runs)),r.updated_at$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '192650f900b5624ceae6eb5c9d7d4b52' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_game_review_lineages(uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9fb4aaa7df62acde211a709e8438a55f' THEN RAISE EXCEPTION 'Unexpected desktop_game_review_lineages body'; END IF;
  stmt=replace(stmt,$part$
BEGIN
  RETURN public.desktop_game_review_lineages(org,doc,NULL::jsonb);
END $part$,$part$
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
END $part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '2300a9781698dbd5849254a77a6346f8' THEN RAISE EXCEPTION 'Unexpected desktop_game_review_lineages body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_practice_report_ids(uuid,jsonb,text[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'abe560cf120b575ae44325acbc203c1d' THEN RAISE EXCEPTION 'Unexpected desktop_practice_report_ids body'; END IF;
  stmt=replace(stmt,$part$
BEGIN
  RETURN public.desktop_practice_report_ids(org,doc,loc,NULL::jsonb);
END $part$,$part$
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
END $part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'ac6f4b2013d1dd0c808e2dbcf5a680b5' THEN RAISE EXCEPTION 'Unexpected desktop_practice_report_ids body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_team_report_value(uuid,jsonb,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd2efc83fbe9118f47a2cd0a902028819' THEN RAISE EXCEPTION 'Unexpected desktop_team_report_value body'; END IF;
  stmt=replace(stmt,$part$
BEGIN
  RETURN public.desktop_team_report_value(org,doc,shape,defs,NULL::jsonb);
END $part$,$part$
DECLARE child jsonb; result jsonb; field record; relation text; id uuid; family uuid; n text;
BEGIN
  IF doc='null'::jsonb THEN RETURN doc; END IF;
  IF shape ? '$ref' THEN
    n=substr(shape->>'$ref',15);
    RETURN public.desktop_team_report_value(org,doc,defs->n,defs);
  END IF;
  IF shape ? 'anyOf' THEN
    RETURN public.desktop_team_report_value(org,doc,shape#>'{anyOf,0}',defs);
  END IF;
  relation=shape->>'x-squadlogic-relation';
  IF relation IS NOT NULL THEN
    IF shape ? 'x-squadlogic-generator' AND NOT pg_input_is_valid(doc#>>'{}','uuid') THEN RETURN doc; END IF;
    id=(doc#>>'{}')::uuid;
    IF relation='organizations' THEN
      IF id<>org THEN RAISE EXCEPTION 'The saved team review names another organization.' USING ERRCODE='22023'; END IF;
      SELECT family_id INTO family FROM public.desktop_league_lineages WHERE organization_id=org;
      RETURN to_jsonb(coalesce(family,org));
    END IF;
    RETURN to_jsonb(public.desktop_record_lineage(org,relation,id));
  END IF;
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_team_report_value(org,a.v,shape->'items',defs) ORDER BY a.ord),'[]')
      INTO result FROM jsonb_array_elements(doc) WITH ORDINALITY a(v,ord);
    RETURN result;
  END IF;
  IF jsonb_typeof(doc)='object' THEN
    result='{}';
    FOR field IN SELECT * FROM jsonb_each(doc) LOOP
      child=coalesce(shape->'properties'->field.key,shape->'additionalProperties');
      IF jsonb_typeof(child) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'The report contains an unrecognized field.' USING ERRCODE='22023'; END IF;
      result=result||jsonb_build_object(field.key,public.desktop_team_report_value(org,field.value,child,defs));
    END LOOP;
    RETURN result;
  END IF;
  RETURN doc;
END $part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '657d3d05b715c609241be24903b03ba8' THEN RAISE EXCEPTION 'Unexpected desktop_team_report_value body'; END IF;
END $change$;
DROP FUNCTION public.desktop_team_report_value(uuid,jsonb,jsonb,jsonb,jsonb),
  public.desktop_practice_report_ids(uuid,jsonb,text[],jsonb),
  public.desktop_game_review_lineages(uuid,jsonb,jsonb),
  public.desktop_transfer_hosted_runs(uuid,uuid,jsonb,boolean),
  public.desktop_transfer_fixture_sources(uuid,uuid,jsonb,boolean),
  public.desktop_hosted_run_kind(jsonb),
  public.desktop_received_run_actor(public.scheduler_runs,jsonb),
  public.desktop_translate_league_ref(uuid,text,uuid,jsonb,boolean);
DROP TABLE public.desktop_hosted_run_origins;
DO $rollback$ DECLARE fn regprocedure='public.rollback_game_import_job(uuid)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'a3fcb0151025d96f11c4c8a7b9dd2ea5' THEN RAISE EXCEPTION 'Unexpected game rollback definition'; END IF;
  EXECUTE replace(pg_get_functiondef(fn),$before$AND NOT EXISTS (SELECT 1 FROM public.desktop_imported_roster_runs roster WHERE roster.run_id = sr.id)
       AND NOT EXISTS (SELECT 1 FROM public.desktop_hosted_run_origins origin WHERE origin.run_id = sr.id)$before$,$after$AND NOT EXISTS (SELECT 1 FROM public.desktop_imported_roster_runs roster WHERE roster.run_id = sr.id)$after$);
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b1ed6c6ae7ad6f878ad7c6163a24ab0d' THEN RAISE EXCEPTION 'The two game rollback passes disagree'; END IF;
END $rollback$;
COMMIT;
