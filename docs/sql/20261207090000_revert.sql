BEGIN;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'cac1bf1fd57334183c7ef43f013113c1' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$            ELSIF decision->>'kind'='facility' AND decision->>'action'='add' AND item.proposal#>>'{after,data,kind}'='blackout' THEN
                PERFORM public.desktop_add_reviewed_closure(p_organization_id,(decision->>'id')::uuid,item.proposal->'after');
            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='blackout' THEN
                SELECT b.id INTO STRICT remote_id FROM public.field_blackouts b WHERE b.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'field_blackouts',b.id)=(decision->>'id')::uuid;
                PERFORM public.admin_update_field_blackout(p_organization_id,remote_id,
                  (item.proposal#>>'{after,data,blackoutFrom}')::date,(item.proposal#>>'{after,data,blackoutUntil}')::date,
                  (item.proposal#>>'{after,data,startMinutes}')::integer,(item.proposal#>>'{after,data,endMinutes}')::integer,
                  item.proposal#>>'{after,data,reason}',item.proposal#>>'{after,data,note}');
            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$,$part$            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$);
  stmt=replace(stmt,$part$    PERFORM b.id FROM public.field_blackouts b JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'field_blackouts',b.id)=(r->>'id')::uuid
        WHERE b.organization_id=p_organization_id AND r->>'kind'='facility' ORDER BY b.id FOR UPDATE OF b;
    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$,$part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f9f08a3fa377ffce9ba3123cafbd6d96' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9e69f50382427c9f923e0564f82c9e8b' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$        ELSIF NOT adoption AND ((kind='facility' AND (value->'value')#>>'{data,kind}'='blackout') OR
            (kind='history' AND incoming->>'action'='saveFacility' AND incoming#>>'{changes,after,kind}'='blackout')) AND action<>'unchanged' THEN
            label='Field closure';
            IF (kind='facility' AND action NOT IN ('add','update')) OR (kind='history' AND action<>'add') OR
               public.desktop_review_closure_edit(p_organization_id,frozen,p_family_id,row.id,value->'value',p_changes) IS NOT TRUE THEN
                blocked='Review the original closure, its ground and season in Field Management.';
            END IF;
        ELSIF kind='player' AND action='update' THEN$part$,$part$        ELSIF kind='player' AND action='update' THEN$part$);
  stmt=replace(stmt,$part$AND NOT (NOT adoption AND (coalesce(o#>>'{data,kind}'='blackout',false) OR coalesce(o->>'action'='saveFacility' AND o#>>'{changes,after,kind}'='blackout',false))
            AND public.desktop_valid_availability_batch(jsonb_build_array(o)))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3e0c7a555fbfc7a66cde6dc7d4986b3e' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DROP FUNCTION public.desktop_review_closure_edit(uuid,uuid,uuid,uuid,jsonb,jsonb), public.desktop_add_reviewed_closure(uuid,uuid,jsonb);
COMMIT;
