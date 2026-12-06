DO $patch$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '498629a9ce19652c6f19fa727595a49e' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$old$            IF shape?(decision->>'id') THEN
                IF NOT accepted_shape?(decision->>'id') THEN kept=kept+1; CONTINUE; END IF;
            ELSIF weekly_adds?(decision->>'id') THEN
                -- Already written and compared to its portable image as one dependent batch.
                NULL;
            ELSIF NOT s.adopt_family AND decision->>'kind'='facility' AND public.desktop_weekly_window_edit(item.proposal#>'{before,data}',item.proposal#>'{after,data}') THEN
                PERFORM public.desktop_receive_weekly_edit(p_organization_id,s.family_id,adoption_snapshot,(decision->>'id')::uuid,item.proposal->'after',true,'[]');
            ELSIF NOT s.adopt_family AND decision->>'kind'='history' AND item.proposal#>>'{after,action}'='saveFacility'
                AND public.desktop_weekly_window_edit(item.proposal#>'{after,changes,before}',item.proposal#>'{after,changes,after}') THEN
                weekly_history_snapshot=coalesce(weekly_history_snapshot,(public.desktop_begin_organization_snapshot(p_organization_id)->>'snapshotId')::uuid);
                IF public.desktop_receive_weekly_edit(p_organization_id,s.family_id,weekly_history_snapshot,(decision->>'id')::uuid,item.proposal->'after',true,
                    (SELECT coalesce(jsonb_agg(jsonb_build_object('lineage',d->'lineage','incoming',d->'after')),'[]') FROM jsonb_array_elements(s.decisions) d
                     WHERE d->>'lineage'=item.proposal#>>'{after,changes,after,id}')) IS NOT NULL THEN
                    kept=kept+1; CONTINUE;
                END IF;
                INSERT INTO public.desktop_imported_history(organization_id,id,content,accepted_by) VALUES(p_organization_id,(decision->>'id')::uuid,item.proposal->'after',actor);
            ELSIF s.adopt_family AND decision->>'kind'='league' THEN$old$,$new$            IF s.adopt_family AND decision->>'kind'='league' THEN$new$);
  stmt=replace(stmt,$old$ORDER BY CASE WHEN NOT s.adopt_family AND d.proposal#>>'{after,action}'='saveFacility' AND public.desktop_weekly_window_edit(d.proposal#>'{after,changes,before}',d.proposal#>'{after,changes,after}') THEN 2
              WHEN NOT s.adopt_family AND d.proposal#>>'{after,action}'='setPlayerDivision' THEN 1 ELSE 0 END,r.pos LOOP$old$,$new$ORDER BY CASE WHEN NOT s.adopt_family AND d.proposal#>>'{after,action}'='setPlayerDivision' THEN 1 ELSE 0 END,r.pos LOOP$new$);
  stmt=replace(stmt,$old$    IF accepted_shape<>'{}' THEN PERFORM public.desktop_receive_weekly_shape(p_organization_id,s.family_id,adoption_snapshot,accepted_shape,true); END IF;
    IF weekly_adds<>'{}' THEN PERFORM public.desktop_receive_weekly_fields(p_organization_id,s.family_id,weekly_adds,true); END IF;
    FOR item IN SELECT r.decision,d.proposal$old$,$new$    FOR item IN SELECT r.decision,d.proposal$new$);
  stmt=replace(stmt,$old$    IF NOT s.adopt_family AND EXISTS(SELECT FROM jsonb_array_elements(s.decisions) d WHERE public.desktop_weekly_window_edit(d#>'{before,data}',d#>'{after,data}')) THEN
        SELECT public.desktop_weekly_shape_batch(jsonb_agg(jsonb_build_object('lineage',d->'lineage','base',d->'before','incoming',d->'after'))) INTO shape FROM jsonb_array_elements(s.decisions) d;
        SELECT coalesce(jsonb_object_agg(coalesce(shape->(r->>'id')#>>'{incoming,field}',r->>'id'),true),'{}') INTO held_shape
          FROM jsonb_array_elements(s.review->'changes') r WHERE shape?(r->>'id') AND (r->>'blockedReason' IS NOT NULL OR ((r->>'conflict')::boolean AND NOT (r->>'id')::uuid=ANY(selected)));
        SELECT coalesce(jsonb_object_agg(id,e),'{}') INTO accepted_shape FROM jsonb_each(shape) parts(id,e)
          WHERE NOT held_shape?coalesce(e#>>'{incoming,field}',id);
        adoption_snapshot=(public.desktop_begin_organization_snapshot(p_organization_id)->>'snapshotId')::uuid;
    END IF;
    IF NOT s.adopt_family AND EXISTS(SELECT FROM jsonb_array_elements(s.review->'changes') r WHERE r->>'action'='add'
       AND r->>'blockedReason' IS NULL AND r->>'kind' IN ('facility','subfield','history')) THEN
        SELECT jsonb_agg(jsonb_build_object('lineage',d->'lineage','base',d->'before','incoming',d->'after'))
          INTO weekly_request FROM jsonb_array_elements(s.decisions) WITH ORDINALITY picked(d,n)
          JOIN jsonb_array_elements(s.review->'changes') WITH ORDINALITY review(r,n) USING(n)
          WHERE r->>'action'='add' AND r->>'blockedReason' IS NULL AND (NOT (r->>'conflict')::boolean OR (r->>'id')::uuid=ANY(selected));
        adoption_snapshot=coalesce(adoption_snapshot,(public.desktop_begin_organization_snapshot(p_organization_id)->>'snapshotId')::uuid);
        weekly_adds=public.desktop_new_weekly_fields(p_organization_id,adoption_snapshot,coalesce(weekly_request,'[]'));
    END IF;
    SELECT coalesce(max(revision),0) INTO prior_history$old$,$new$    SELECT coalesce(max(revision),0) INTO prior_history$new$);
  stmt=replace(stmt,$old$portfolio jsonb; adoption_snapshot uuid; weekly_adds jsonb='{}'; weekly_request jsonb; weekly_history_snapshot uuid; shape jsonb='{}'; held_shape jsonb='{}'; accepted_shape jsonb='{}';$old$,$new$portfolio jsonb; adoption_snapshot uuid;$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '13cdb8dea99be7a5a367a09a34729dd5' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b13e085b3f813501a78915de6007ec37' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$old$        ELSIF NOT adoption AND action IN ('add','update') AND shape?row.id::text THEN
            label='Field and half sections'; blocked=shape_hold->>coalesce(shape->(row.id::text)#>>'{incoming,field}',row.id::text);
        ELSIF NOT adoption AND action='add' AND weekly_adds?row.id::text THEN
            label=CASE kind WHEN 'history' THEN 'New field history' WHEN 'subfield' THEN 'New field section' ELSE 'New field or availability' END;
            blocked=weekly_hold;
        ELSIF NOT adoption AND ((kind='facility' AND action='update' AND public.desktop_weekly_window_edit(current_content->'data',value#>'{value,data}'))
          OR (kind='history' AND action='add' AND incoming->>'action'='saveFacility' AND public.desktop_weekly_window_edit(incoming#>'{changes,before}',incoming#>'{changes,after}'))) THEN
            label=CASE WHEN kind='history' THEN 'Field update history' WHEN incoming#>>'{data,kind}'='practiceSlot' THEN 'Practice slot' WHEN incoming#>>'{data,kind}'='gameSlot' THEN 'Game slot' ELSE 'Field or availability update' END;
            blocked=public.desktop_receive_weekly_edit(p_organization_id,p_family_id,frozen,row.id,value->'value',false,p_changes);
        ELSIF NOT adoption AND public.desktop_registry_edit_kind($old$,$new$        ELSIF NOT adoption AND public.desktop_registry_edit_kind($new$);
  stmt=replace(stmt,$old$    frozen=(snap->>'snapshotId')::uuid;
    IF NOT adoption THEN
      shape=public.desktop_weekly_shape_batch(p_changes);
      SELECT coalesce(jsonb_object_agg(g.ground,public.desktop_receive_weekly_shape(p_organization_id,p_family_id,frozen,g.records,false)),'{}') INTO shape_hold
      FROM (SELECT coalesce(e#>>'{incoming,field}',id) ground,jsonb_object_agg(id,e) records FROM jsonb_each(shape) parts(id,e) GROUP BY 1) g;
      weekly_adds=public.desktop_new_weekly_fields(p_organization_id,frozen,p_changes);
      weekly_hold=public.desktop_receive_weekly_fields(p_organization_id,p_family_id,weekly_adds,false);
    END IF;$old$,$new$    frozen=(snap->>'snapshotId')::uuid;$new$);
  stmt=replace(stmt,$old$review jsonb; portfolio jsonb; weekly_adds jsonb; weekly_hold text; shape jsonb; shape_hold jsonb;$old$,$new$review jsonb; portfolio jsonb;$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7cf61b2fa1c46e6dec84557c9791cbeb' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DROP FUNCTION public.desktop_receive_weekly_fields(uuid,uuid,jsonb,boolean);
DROP FUNCTION public.desktop_new_weekly_fields(uuid,uuid,jsonb);
DROP FUNCTION public.desktop_receive_weekly_shape(uuid,uuid,uuid,jsonb,boolean);
DROP FUNCTION public.desktop_weekly_shape_batch(jsonb);
DROP FUNCTION public.desktop_receive_weekly_edit(uuid,uuid,uuid,uuid,jsonb,boolean,jsonb);
DROP FUNCTION public.desktop_weekly_window_edit(jsonb,jsonb);
