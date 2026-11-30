BEGIN;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  -- Applied-state check: this revert is written without a database, so the
  -- body is recognized by the branches 20261207120000 added, and the result
  -- is pinned to the exact body that preceded it.
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND prosrc LIKE '%admin_update_location%')<>1 THEN
    RAISE EXCEPTION '20261207120000 is not applied to public.desktop_apply_organization_changes'; END IF;
  stmt=replace(stmt,$part$            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='location' THEN
                SELECT l.id INTO STRICT remote_id FROM public.locations l WHERE l.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'locations',l.id)=(decision->>'id')::uuid;
                PERFORM public.admin_update_location(p_organization_id,remote_id,item.proposal#>>'{after,data,name}');
            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='field' THEN
                SELECT f.id INTO STRICT remote_id FROM public.fields f WHERE f.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'fields',f.id)=(decision->>'id')::uuid;
                PERFORM public.admin_update_field(p_organization_id,remote_id,
                  (SELECT f.location_id FROM public.fields f WHERE f.organization_id=p_organization_id AND f.id=remote_id),
                  item.proposal#>>'{after,data,name}',item.proposal#>>'{after,data,surface_type}',item.proposal#>>'{after,data,size}',
                  (item.proposal#>>'{after,data,supports_halves}')::boolean,(item.proposal#>>'{after,data,priority_rating}')::integer,
                  (item.proposal#>>'{after,data,active}')::boolean);
            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='gameSlot' THEN
                SELECT g.id INTO STRICT remote_id FROM public.game_slots g WHERE g.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'game_slots',g.id)=(decision->>'id')::uuid;
                PERFORM public.admin_update_game_slot_capacity(p_organization_id,remote_id,(item.proposal#>>'{after,data,capacity}')::smallint);
            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='practiceSlot' THEN
                SELECT ps.id INTO STRICT remote_id FROM public.practice_slots ps WHERE ps.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'practice_slots',ps.id)=(decision->>'id')::uuid;
                PERFORM public.admin_update_practice_slot(p_organization_id,remote_id,
                  (item.proposal#>>'{after,data,start_time}')::time,(item.proposal#>>'{after,data,end_time}')::time);
            ELSIF decision->>'kind'='subfield' AND decision->>'action'='update' THEN
                SELECT u.id INTO STRICT remote_id FROM public.field_subunits u WHERE u.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'field_subunits',u.id)=(decision->>'id')::uuid;
                PERFORM public.admin_retire_field_subunit(p_organization_id,remote_id,(item.proposal#>>'{after,effectiveTo}')::date,true);
            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$,$part$            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$);
  stmt=replace(stmt,$part$    PERFORM l.id FROM public.locations l JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'locations',l.id)=(r->>'id')::uuid
        WHERE l.organization_id=p_organization_id AND r->>'kind'='facility' ORDER BY l.id FOR UPDATE OF l;
    PERFORM f.id FROM public.fields f JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'fields',f.id)=(r->>'id')::uuid
        WHERE f.organization_id=p_organization_id AND r->>'kind'='facility' ORDER BY f.id FOR UPDATE OF f;
    PERFORM u.id FROM public.field_subunits u JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'field_subunits',u.id)=(r->>'id')::uuid
        WHERE u.organization_id=p_organization_id AND r->>'kind'='subfield' ORDER BY u.id FOR UPDATE OF u;
    PERFORM g.id FROM public.game_slots g JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'game_slots',g.id)=(r->>'id')::uuid
        WHERE g.organization_id=p_organization_id AND r->>'kind'='facility' ORDER BY g.id FOR UPDATE OF g;
    PERFORM ps.id FROM public.practice_slots ps JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'practice_slots',ps.id)=(r->>'id')::uuid
        WHERE ps.organization_id=p_organization_id AND r->>'kind'='facility' ORDER BY ps.id FOR UPDATE OF ps;
    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$,$part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$);
  EXECUTE stmt;
  -- The body returns to whatever assembled it before this migration, minus
  -- these branches, which is what a revert can assert in any order.
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND (prosrc LIKE '%admin_update_location%'
      OR prosrc LIKE '%admin_update_practice_slot%' OR prosrc LIKE '%admin_update_game_slot_capacity%'))>0 THEN
    RAISE EXCEPTION 'public.desktop_apply_organization_changes kept a facility edit branch'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  -- Applied-state check: this revert is written without a database, so the
  -- body is recognized by the branches 20261207120000 added, and the result
  -- is pinned to the exact body that preceded it.
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND prosrc LIKE '%desktop_review_registry_edit%')<>1 THEN
    RAISE EXCEPTION '20261207120000 is not applied to public.desktop_preview_organization_changes'; END IF;
  stmt=replace(stmt,$part$        ELSIF NOT adoption AND public.desktop_registry_edit_kind(coalesce(nullif(value->'value','null'::jsonb),current_content)) AND action<>'unchanged' THEN
            label=CASE WHEN kind='subfield' THEN 'Field section' WHEN coalesce((value->'value')#>>'{data,kind}',incoming#>>'{changes,after,kind}')='location' THEN 'Venue' ELSE 'Field' END;
            IF action NOT IN ('update','add') OR (kind='history' AND action<>'add') OR (kind<>'history' AND action<>'update') OR
               public.desktop_review_registry_edit(p_organization_id,frozen,p_family_id,row.id,coalesce(nullif(value->'value','null'::jsonb),incoming),p_changes) IS NOT TRUE THEN
                blocked='Review this venue, field or section and its season in Field Management.';
            END IF;
        ELSIF NOT adoption AND public.desktop_slot_edit_kind(coalesce(nullif(value->'value','null'::jsonb),current_content)) AND action<>'unchanged' THEN
            label=CASE WHEN coalesce((value->'value')#>>'{data,kind}',incoming#>>'{changes,after,kind}')='gameSlot' THEN 'Game slot' ELSE 'Practice slot' END;
            IF (kind='history' AND action<>'add') OR (kind<>'history' AND action<>'update') OR
               public.desktop_review_slot_edit(p_organization_id,frozen,p_family_id,row.id,coalesce(nullif(value->'value','null'::jsonb),incoming),p_changes) IS NOT TRUE THEN
                blocked='Review this slot, its ground and season in Field Management.';
            END IF;
        ELSIF kind='player' AND action='update' THEN$part$,$part$        ELSIF kind='player' AND action='update' THEN$part$);
  stmt=replace(stmt,$part$AND NOT (NOT adoption AND public.desktop_registry_edit_kind(o) AND public.desktop_valid_registry_batch(jsonb_build_array(o)))
          AND NOT (NOT adoption AND public.desktop_slot_edit_kind(o) AND public.desktop_valid_availability_batch(jsonb_build_array(o)))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$);
  EXECUTE stmt;
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND (prosrc LIKE '%desktop_review_registry_edit%'
      OR prosrc LIKE '%desktop_review_slot_edit%'))>0 THEN
    RAISE EXCEPTION 'public.desktop_preview_organization_changes kept a facility edit branch'; END IF;
END $change$;
DO $change$
DECLARE fn regprocedure; stmt text; adopted text; hosted text;
BEGIN
  adopted=$part$            INSERT INTO public.field_subunits (organization_id, field_id, label)
            SELECT v_field.organization_id, v_field.id, half.label
              FROM (VALUES ('A', 'Half A'), ('B', 'Half B')) AS half(label, adopted)
             WHERE NOT EXISTS (SELECT FROM public.field_subunits existing
                                WHERE existing.field_id = v_field.id
                                  AND existing.label IN (half.label, half.adopted))
            ON CONFLICT (field_id, label) DO NOTHING
            RETURNING label$part$;
  hosted=$part$            INSERT INTO public.field_subunits (organization_id, field_id, label)
            VALUES (v_field.organization_id, v_field.id, 'A'),
                   (v_field.organization_id, v_field.id, 'B')
            ON CONFLICT (field_id, label) DO NOTHING
            RETURNING label$part$;
  FOREACH fn IN ARRAY ARRAY['public.admin_create_field(uuid,uuid,text,text,text,boolean,integer,boolean)'::regprocedure,
      'public.admin_update_field(uuid,uuid,uuid,text,text,text,boolean,integer,boolean)'::regprocedure] LOOP
    stmt=pg_get_functiondef(fn);
    IF position(adopted in stmt)=0 THEN RAISE EXCEPTION '20261207120000 is not applied to %',fn; END IF;
    EXECUTE replace(stmt,adopted,hosted);
  END LOOP;
END $change$;
DO $change$
DECLARE fn regprocedure='public.desktop_valid_registry_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF position('"enum":["Full","A","B","Half A","Half B"]' in stmt)=0 THEN
    RAISE EXCEPTION '20261207120000 is not applied to desktop_valid_registry_batch'; END IF;
  EXECUTE replace(stmt,'"enum":["Full","A","B","Half A","Half B"]','"enum":["Full","Half A","Half B"]');
END $change$;
DO $change$
DECLARE fn regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF position($part$u.label NOT IN ('Full','Half A','Half B','A','B')$part$ in stmt)=0 THEN
    RAISE EXCEPTION '20261207120000 is not applied to desktop_begin_organization_snapshot'; END IF;
  EXECUTE replace(stmt,$part$u.label NOT IN ('Full','Half A','Half B','A','B')$part$,
    $part$u.label NOT IN ('Full','Half A','Half B')$part$);
END $change$;
DROP FUNCTION public.desktop_review_registry_edit(uuid,uuid,uuid,uuid,jsonb,jsonb),
  public.desktop_review_slot_edit(uuid,uuid,uuid,uuid,jsonb,jsonb),
  public.desktop_registry_edit_kind(jsonb),public.desktop_slot_edit_kind(jsonb),
  public.admin_update_location(uuid,uuid,text),public.admin_update_practice_slot(uuid,uuid,time,time),
  public.admin_update_game_slot_capacity(uuid,uuid,smallint),
  public.desktop_image_without(jsonb,text[]);
COMMIT;
