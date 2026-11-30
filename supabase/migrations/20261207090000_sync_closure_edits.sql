-- Ongoing closure edits use the same administrative RPC as Field Management. The
-- frozen review supplies the original register, ground, sharing rules and season.
CREATE FUNCTION public.desktop_review_closure_edit(org uuid,frozen uuid,family uuid,identity uuid,proposal jsonb,batch jsonb) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE data jsonb; changes jsonb=proposal->'changes'; current_image jsonb; records jsonb;
  resource_id uuid; origin_season text; editing_season text; frame jsonb; adding boolean; mode text;
BEGIN
  IF NOT public.desktop_valid_availability_batch(jsonb_build_array(proposal)) THEN RETURN false; END IF;
  IF proposal->>'kind'='history' THEN
    IF proposal->>'action' IS DISTINCT FROM 'saveFacility' OR proposal->>'league' IS DISTINCT FROM family::text THEN RETURN false; END IF;
    data=changes->'after'; resource_id=(data->>'id')::uuid; editing_season=changes->>'seasonId';
  ELSE
    data=proposal->'data'; resource_id=identity; editing_season=proposal->>'season';
  END IF;
  SELECT r.content INTO current_image FROM public.desktop_league_snapshot_records r
    WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=resource_id;
  adding=current_image IS NULL;
  IF adding THEN
    -- The history and its parent can arrive in either order. Only a genuinely new
    -- record with no shared predecessor can supply the missing parent.
    SELECT c->'incoming' INTO current_image FROM jsonb_array_elements(batch) c WHERE c->>'lineage'=resource_id::text
      AND c->'base'='null'::jsonb AND c#>>'{incoming,kind}'='facility' AND c#>>'{incoming,data,id}'=resource_id::text;
    IF current_image IS NULL OR public.desktop_valid_availability_batch(jsonb_build_array(current_image)) IS NOT TRUE THEN RETURN false; END IF;
  END IF;
  IF current_image#>>'{data,kind}' IS DISTINCT FROM 'blackout' OR current_image->>'kind' IS DISTINCT FROM 'facility'
     OR data->>'id' IS DISTINCT FROM resource_id::text OR data->>'kind' IS DISTINCT FROM 'blackout' THEN RETURN false; END IF;
  origin_season=current_image->>'season';
  IF proposal->>'kind'='facility' AND
    (proposal-'data' IS DISTINCT FROM current_image-'data' OR data->'scope' IS DISTINCT FROM current_image#>'{data,scope}'
      OR data->'scopeId' IS DISTINCT FROM current_image#>'{data,scopeId}') THEN RETURN false; END IF;
  IF editing_season IS DISTINCT FROM origin_season AND NOT(coalesce(current_image#>>'{sharing,mode}','origin')='organization'
    OR coalesce(current_image#>'{sharing,seasonIds}','[]'::jsonb) ? editing_season) THEN RETURN false; END IF;
  SELECT jsonb_object_agg(lineage::text,content) INTO records FROM public.desktop_league_snapshot_records
    WHERE organization_id=org AND snapshot_id=frozen AND (lineage IN ((data->>'scopeId')::uuid,origin_season::uuid,editing_season::uuid)
      OR current_image#>'{sharing,seasonIds}' ? lineage::text);
  IF adding THEN
    mode=coalesce(current_image#>>'{sharing,mode}','origin');
    IF records->origin_season->>'league' IS DISTINCT FROM family::text
       OR records->origin_season#>>'{lifecycle,status}'='completed'
       OR btrim(current_image#>>'{data,note}') IS DISTINCT FROM current_image#>>'{data,note}'
       OR public.desktop_availability_image_valid(records,current_image->'data',origin_season) IS NOT TRUE THEN RETURN false; END IF;
    IF (mode='organization' AND current_image#>'{sharing,seasonIds}'<>'[]'::jsonb) OR (mode='selected' AND
       (NOT(current_image#>'{sharing,seasonIds}' ? origin_season) OR jsonb_array_length(current_image#>'{sharing,seasonIds}')<2
        OR EXISTS(SELECT FROM jsonb_array_elements_text(current_image#>'{sharing,seasonIds}') x(id)
          WHERE records->x.id->>'kind' IS DISTINCT FROM 'season' OR records->x.id->>'league' IS DISTINCT FROM family::text))) THEN RETURN false; END IF;
  END IF;
  IF records->editing_season->>'kind' IS DISTINCT FROM 'season' OR records->editing_season->>'league' IS DISTINCT FROM family::text THEN RETURN false; END IF;
  FOR frame IN SELECT v FROM (VALUES(data),(changes->'before')) AS images(v) WHERE jsonb_typeof(v)='object' LOOP
    IF frame->>'kind' IS DISTINCT FROM 'blackout' OR frame->>'id' IS DISTINCT FROM resource_id::text
      OR frame->'scope' IS DISTINCT FROM current_image#>'{data,scope}' OR frame->'scopeId' IS DISTINCT FROM current_image#>'{data,scopeId}'
      OR btrim(frame->>'note') IS DISTINCT FROM frame->>'note'
      OR public.desktop_availability_image_valid(records,frame,origin_season) IS NOT TRUE THEN RETURN false; END IF;
  END LOOP;
  RETURN true;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_review_closure_edit(uuid,uuid,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- A seasonal closure uses the ordinary Field Management operation and an explicit
-- portable identity so later edits continue to address the same booking restriction.
CREATE FUNCTION public.desktop_add_reviewed_closure(org uuid,identity uuid,proposal jsonb) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE d jsonb=proposal->'data'; ground uuid; ss uuid; created uuid; calendar uuid;
  mode text=coalesce(proposal#>>'{sharing,mode}','origin');
BEGIN
  SELECT s.id INTO STRICT ss FROM public.season_settings s WHERE s.organization_id=org
    AND public.desktop_record_lineage(org,'season_settings',s.id)::text=proposal->>'season';
  IF d->>'scope'='location' THEN
    SELECT l.id INTO STRICT ground FROM public.locations l WHERE l.organization_id=org AND public.desktop_record_lineage(org,'locations',l.id)::text=d->>'scopeId';
  ELSE
    SELECT f.id INTO STRICT ground FROM public.fields f WHERE f.organization_id=org AND public.desktop_record_lineage(org,'fields',f.id)::text=d->>'scopeId';
  END IF;
  created=(public.admin_create_field_blackout(org,CASE WHEN d->>'scope'='location' THEN ground END,
    CASE WHEN d->>'scope'='field' THEN ground END,(d->>'blackoutFrom')::date,(d->>'blackoutUntil')::date,
    (d->>'startMinutes')::int,(d->>'endMinutes')::int,d->>'reason',d->>'note')->>'id')::uuid;
  INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(org,'field_blackouts',created,identity);
  INSERT INTO public.availability_scopes(organization_id,origin_season_id,mode) VALUES(org,ss,mode) RETURNING id INTO calendar;
  IF mode='selected' THEN
    INSERT INTO public.availability_scope_seasons(scope_id,organization_id,season_id)
      SELECT calendar,org,s.id FROM public.season_settings s WHERE s.organization_id=org AND s.id<>ss
        AND proposal#>'{sharing,seasonIds}' ? public.desktop_record_lineage(org,'season_settings',s.id)::text;
  END IF;
  UPDATE public.field_blackouts SET availability_scope_id=calendar WHERE organization_id=org AND id=created;
  INSERT INTO public.desktop_availability_origins(organization_id,relation_name,local_id,season_id) VALUES(org,'field_blackouts',created,ss);
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_add_reviewed_closure(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;

DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3e0c7a555fbfc7a66cde6dc7d4986b3e' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$,$part$AND NOT (NOT adoption AND (coalesce(o#>>'{data,kind}'='blackout',false) OR coalesce(o->>'action'='saveFacility' AND o#>>'{changes,after,kind}'='blackout',false))
            AND public.desktop_valid_availability_batch(jsonb_build_array(o)))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$);
  stmt=replace(stmt,$part$        ELSIF kind='player' AND action='update' THEN$part$,$part$        ELSIF NOT adoption AND ((kind='facility' AND (value->'value')#>>'{data,kind}'='blackout') OR
            (kind='history' AND incoming->>'action'='saveFacility' AND incoming#>>'{changes,after,kind}'='blackout')) AND action<>'unchanged' THEN
            label='Field closure';
            IF (kind='facility' AND action NOT IN ('add','update')) OR (kind='history' AND action<>'add') OR
               public.desktop_review_closure_edit(p_organization_id,frozen,p_family_id,row.id,value->'value',p_changes) IS NOT TRUE THEN
                blocked='Review the original closure, its ground and season in Field Management.';
            END IF;
        ELSIF kind='player' AND action='update' THEN$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9e69f50382427c9f923e0564f82c9e8b' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f9f08a3fa377ffce9ba3123cafbd6d96' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$,$part$    PERFORM b.id FROM public.field_blackouts b JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'field_blackouts',b.id)=(r->>'id')::uuid
        WHERE b.organization_id=p_organization_id AND r->>'kind'='facility' ORDER BY b.id FOR UPDATE OF b;
    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$);
  stmt=replace(stmt,$part$            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$,$part$            ELSIF decision->>'kind'='facility' AND decision->>'action'='add' AND item.proposal#>>'{after,data,kind}'='blackout' THEN
                PERFORM public.desktop_add_reviewed_closure(p_organization_id,(decision->>'id')::uuid,item.proposal->'after');
            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='blackout' THEN
                SELECT b.id INTO STRICT remote_id FROM public.field_blackouts b WHERE b.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'field_blackouts',b.id)=(decision->>'id')::uuid;
                PERFORM public.admin_update_field_blackout(p_organization_id,remote_id,
                  (item.proposal#>>'{after,data,blackoutFrom}')::date,(item.proposal#>>'{after,data,blackoutUntil}')::date,
                  (item.proposal#>>'{after,data,startMinutes}')::integer,(item.proposal#>>'{after,data,endMinutes}')::integer,
                  item.proposal#>>'{after,data,reason}',item.proposal#>>'{after,data,note}');
            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'cac1bf1fd57334183c7ef43f013113c1' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
