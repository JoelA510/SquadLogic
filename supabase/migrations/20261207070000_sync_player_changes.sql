-- Translate the portable record into exactly the patch the ordinary player editor accepts.
CREATE FUNCTION public.desktop_player_sync_patch(prior jsonb,proposal jsonb) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE before_attrs jsonb=prior->'attributes'; after_attrs jsonb=proposal->'attributes'; patch jsonb='{}';
BEGIN
  IF prior->>'kind' IS DISTINCT FROM 'player' OR proposal->>'kind' IS DISTINCT FROM 'player' OR
    (prior-ARRAY['modifiedBy','modifiedAt','rating','attributes']) IS DISTINCT FROM (proposal-ARRAY['modifiedBy','modifiedAt','rating','attributes'])
    OR (before_attrs-'status') IS DISTINCT FROM (after_attrs-'status')
    OR NOT public.desktop_registration_valid_batch(jsonb_build_array(proposal)) THEN RETURN NULL; END IF;
  IF prior->'rating' IS DISTINCT FROM proposal->'rating' THEN
    IF proposal->'rating' IS NULL OR jsonb_typeof(proposal->'rating')<>'number' THEN RETURN NULL; END IF;
    patch=patch||jsonb_build_object('rating',proposal->'rating');
  END IF;
  IF before_attrs->'status' IS DISTINCT FROM after_attrs->'status' THEN
    IF coalesce(after_attrs->>'status','') NOT IN ('active','pending','inactive','waitlist') THEN RETURN NULL; END IF;
    patch=patch||jsonb_build_object('status',after_attrs->'status');
  END IF;
  RETURN patch;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_player_sync_patch(jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_apply_player_sync(org uuid,identity uuid,prior jsonb,proposal jsonb) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE patch jsonb; target uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  patch=public.desktop_player_sync_patch(prior,proposal);
  IF patch IS NULL OR patch='{}' THEN RAISE EXCEPTION 'Review the supported player changes before confirming.' USING ERRCODE='22023'; END IF;
  SELECT p.id INTO STRICT target FROM public.players p JOIN public.season_settings s ON s.organization_id=p.organization_id AND s.id=p.season_settings_id
    WHERE p.organization_id=org AND public.desktop_record_lineage(org,'players',p.id)=identity AND
       public.desktop_record_lineage(org,'season_settings',s.id)::text=proposal->>'season' AND s.status<>'completed'
    FOR UPDATE OF p;
  PERFORM public.admin_update_player(target,patch);
  -- Existing origin metadata preserves unknown answers, omitted columns and the requested division.
  -- For a first hosted-origin edit its current image already contains the ordinary full attribute set.
  INSERT INTO public.desktop_registration_origins(organization_id,relation_name,local_id,original_actor,original_time,requested_division)
    VALUES(org,'players',target,(proposal->>'modifiedBy')::uuid,proposal->>'modifiedAt',proposal#>>'{attributes,division_name}')
    ON CONFLICT(organization_id,relation_name,local_id) DO UPDATE SET original_actor=excluded.original_actor,original_time=excluded.original_time;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_apply_player_sync(uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f3dd36d7ec01e7b6a12ddef59b19a4ed' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$,$part$AND NOT (NOT adoption AND (o->>'kind'='player' OR (o->>'kind'='history' AND o->>'action'='setPlayerStatus'))
            AND public.desktop_registration_valid_batch(jsonb_build_array(o)))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$);
  stmt=replace(stmt,$part$        value=public.desktop_merge_fields(original,current_content,incoming);$part$,$part$        IF NOT adoption AND kind='player' AND num_nonnulls(original,current_content,incoming)=3 THEN
            -- Concurrent attribution changes alone do not overwrite a different administrator's field.
            value=public.desktop_merge_fields(original-ARRAY['modifiedBy','modifiedAt'],current_content-ARRAY['modifiedBy','modifiedAt'],incoming-ARRAY['modifiedBy','modifiedAt']);
            IF value->'value' IS NOT DISTINCT FROM current_content-ARRAY['modifiedBy','modifiedAt'] THEN
                value=jsonb_set(value,'{value}',current_content);
            ELSE
                value=jsonb_set(value,'{value}',(value->'value')||jsonb_build_object('modifiedBy',incoming->'modifiedBy','modifiedAt',incoming->'modifiedAt'));
            END IF;
        ELSE
            value=public.desktop_merge_fields(original,current_content,incoming);
        END IF;$part$);
  stmt=replace(stmt,$part$        ELSIF kind='history' AND action<>'unchanged' THEN$part$,$part$        ELSIF kind='player' AND action='update' THEN
            IF coalesce(public.desktop_player_sync_patch(current_content,value->'value'),'{}')='{}' THEN
                blocked='Review changes to this player through the matching registration operation.';
            ELSIF NOT EXISTS(SELECT FROM public.players p JOIN public.season_settings ss ON ss.id=p.season_settings_id AND ss.organization_id=p.organization_id
                WHERE p.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'players',p.id)=row.id AND ss.status<>'completed') THEN
                blocked='The player must belong to an editable season.';
            END IF;
        ELSIF kind='history' AND action='add' AND incoming->>'action'='setPlayerStatus' THEN
            label='Desktop enrollment history';
            IF incoming->>'league' IS DISTINCT FROM p_family_id::text OR
              NOT EXISTS(SELECT FROM public.players p WHERE p.organization_id=p_organization_id
                AND public.desktop_record_lineage(p_organization_id,'players',p.id)::text=incoming#>>'{changes,playerId}'
                AND public.desktop_record_lineage(p_organization_id,'season_settings',p.season_settings_id)::text=incoming#>>'{changes,seasonId}') THEN
                blocked='The enrollment history must name its original player and season.';
            END IF;
        ELSIF kind='history' AND action<>'unchanged' THEN$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f1e02f3fccbaa52f7cc509901bba3ed1' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'abb226931de12c10c145e2618deaa7c5' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$    PERFORM t.id FROM public.teams t$part$,$part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes') ch ON
      public.desktop_record_lineage(p_organization_id,'players',p.id)=(ch->>'id')::uuid
      WHERE p.organization_id=p_organization_id AND ch->>'kind'='player' ORDER BY p.id FOR UPDATE OF p;
    PERFORM t.id FROM public.teams t$part$);
  stmt=replace(stmt,$part$            ELSIF decision->>'kind'='team' AND decision->>'action'='update' THEN$part$,$part$            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN
                PERFORM public.desktop_apply_player_sync(p_organization_id,(decision->>'id')::uuid,item.proposal->'before',item.proposal->'after');
            ELSIF decision->>'kind'='team' AND decision->>'action'='update' THEN$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '6e7e430304213648e858e021790e50a6' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
