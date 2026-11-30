-- Ongoing field administration on a league the organization already holds: a
-- venue or field rename, a game slot's capacity, a practice slot's time and a
-- field section's last date, each reviewed through the same RPC as every other
-- desktop change and applied with the ordinary Field Management operation.
--
-- Three of those operations did not exist: a venue could only be created,
-- retired or given coordinates, and both slot helpers (ensure_practice_slot,
-- ensure_game_slot) find or make a row and never modify one. They are added
-- here, audited and administrator-only like their neighbours, so the reviewed
-- apply and Field Management share one writer per record.

-- A venue's name. Its coordinates, retirement and creation keep their own
-- operations, so this one changes nothing else.
CREATE FUNCTION public.admin_update_location(p_organization_id uuid,p_location_id uuid,p_name text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE v_name text=btrim(coalesce(p_name,'')); v_before jsonb; v_after public.locations%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR p_organization_id IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
    RAISE EXCEPTION 'Access denied: only an administrator of the organization renames a venue' USING ERRCODE='42501'; END IF;
  IF v_name='' OR length(v_name)>160 OR v_name ~ '[[:cntrl:]]' THEN
    RAISE EXCEPTION 'a venue name is required, at most 160 characters, without control characters' USING ERRCODE='22023'; END IF;
  SELECT to_jsonb(l) INTO v_before FROM public.locations l
    WHERE l.organization_id=p_organization_id AND l.id=p_location_id FOR UPDATE;
  IF v_before IS NULL THEN RAISE EXCEPTION 'that venue is not in this organization' USING ERRCODE='42501'; END IF;
  UPDATE public.locations SET name=v_name
    WHERE organization_id=p_organization_id AND id=p_location_id RETURNING * INTO v_after;
  PERFORM public.record_audit_event(p_organization_id,'settings.updated','location',p_location_id,
    jsonb_build_object('setting','facility.location','operation','renamed','previous',v_before,'current',to_jsonb(v_after)));
  RETURN to_jsonb(v_after);
END $fn$;
REVOKE ALL ON FUNCTION public.admin_update_location(uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_update_location(uuid,uuid,text) TO authenticated;
COMMENT ON FUNCTION public.admin_update_location(uuid,uuid,text) IS
  'Admin-only, signed in: renames a venue of this organization and audits it as settings.updated. Nothing else about the venue changes. 20261207120000.';

-- A weekly practice slot's window, in place, so the bookings and the reviewed
-- identity of the slot survive the change. A locked practice keeps its time.
CREATE FUNCTION public.admin_update_practice_slot(p_organization_id uuid,p_slot_id uuid,p_start_time time,p_end_time time)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET "TimeZone" TO 'UTC' AS $fn$
DECLARE v_before public.practice_slots%ROWTYPE; v_after public.practice_slots%ROWTYPE; v_clash uuid;
BEGIN
  IF auth.uid() IS NULL OR p_organization_id IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
    RAISE EXCEPTION 'Access denied: only an administrator of the organization changes a practice slot' USING ERRCODE='42501'; END IF;
  IF p_start_time IS NULL OR p_end_time IS NULL OR p_end_time<=p_start_time THEN
    RAISE EXCEPTION 'a practice slot ends after it starts' USING ERRCODE='22023'; END IF;
  SELECT * INTO v_before FROM public.practice_slots ps
    WHERE ps.organization_id=p_organization_id AND ps.id=p_slot_id FOR UPDATE;
  IF v_before.id IS NULL THEN RAISE EXCEPTION 'that practice slot is not in this organization' USING ERRCODE='42501'; END IF;
  -- A reviewed lock is the administrator's own decision that a practice stays
  -- where it is, so the slot under it does not move.
  IF EXISTS(SELECT FROM public.practice_assignments a JOIN public.desktop_practice_locks l ON l.assignment_id=a.id
      WHERE a.organization_id=p_organization_id AND a.practice_slot_id=p_slot_id AND l.locked) THEN
    RAISE EXCEPTION 'a locked practice holds this slot: unlock it before changing the time' USING ERRCODE='23514'; END IF;
  SELECT c.slot_id INTO v_clash FROM public.practice_slot_conflicts(p_organization_id,v_before.field_id,
      v_before.field_subunit_id,v_before.day_of_week,p_start_time,p_end_time,v_before.valid_from,v_before.valid_until,p_slot_id,0) c
    ORDER BY c.start_time,c.slot_id LIMIT 1;
  IF v_clash IS NOT NULL THEN
    RAISE EXCEPTION 'another practice slot on this ground already holds that time' USING ERRCODE='23505'; END IF;
  UPDATE public.practice_slots SET start_time=p_start_time,end_time=p_end_time
    WHERE organization_id=p_organization_id AND id=p_slot_id RETURNING * INTO v_after;
  PERFORM public.record_audit_event(p_organization_id,'settings.updated','practice_slot',p_slot_id,
    jsonb_build_object('setting','facility.practice_slot','operation','retimed','previous',to_jsonb(v_before),'current',to_jsonb(v_after)));
  RETURN to_jsonb(v_after);
END $fn$;
REVOKE ALL ON FUNCTION public.admin_update_practice_slot(uuid,uuid,time,time) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_update_practice_slot(uuid,uuid,time,time) TO authenticated;
COMMENT ON FUNCTION public.admin_update_practice_slot(uuid,uuid,time,time) IS
  'Admin-only, signed in: moves one practice slot''s window, keeping its id, ground, weekday, dates and division. Refused when a locked practice holds it or another slot on that ground would overlap. Audited as settings.updated. 20261207120000.';

-- A dated game slot's capacity, in place. The slot keeps its ground, date and
-- instants, so a saved game stays where it is.
CREATE FUNCTION public.admin_update_game_slot_capacity(p_organization_id uuid,p_slot_id uuid,p_capacity smallint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET "TimeZone" TO 'UTC' AS $fn$
DECLARE v_before jsonb; v_after public.game_slots%ROWTYPE; v_booked bigint;
BEGIN
  IF auth.uid() IS NULL OR p_organization_id IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
    RAISE EXCEPTION 'Access denied: only an administrator of the organization changes a game slot' USING ERRCODE='42501'; END IF;
  IF p_capacity IS NULL OR p_capacity<1 THEN
    RAISE EXCEPTION 'a game slot holds at least one game' USING ERRCODE='22023'; END IF;
  SELECT to_jsonb(g) INTO v_before FROM public.game_slots g
    WHERE g.organization_id=p_organization_id AND g.id=p_slot_id FOR UPDATE;
  IF v_before IS NULL THEN RAISE EXCEPTION 'that game slot is not in this organization' USING ERRCODE='42501'; END IF;
  SELECT count(*) INTO v_booked FROM public.game_assignments a
    WHERE a.organization_id=p_organization_id AND a.game_slot_id=p_slot_id;
  IF p_capacity<v_booked THEN
    RAISE EXCEPTION 'this slot already holds % games: move one before lowering its capacity',v_booked USING ERRCODE='23514'; END IF;
  UPDATE public.game_slots SET capacity=p_capacity
    WHERE organization_id=p_organization_id AND id=p_slot_id RETURNING * INTO v_after;
  PERFORM public.record_audit_event(p_organization_id,'settings.updated','game_slot',p_slot_id,
    jsonb_build_object('setting','facility.game_slot','operation','capacity','previous',v_before,'current',to_jsonb(v_after)));
  RETURN to_jsonb(v_after);
END $fn$;
REVOKE ALL ON FUNCTION public.admin_update_game_slot_capacity(uuid,uuid,smallint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_update_game_slot_capacity(uuid,uuid,smallint) TO authenticated;
COMMENT ON FUNCTION public.admin_update_game_slot_capacity(uuid,uuid,smallint) IS
  'Admin-only, signed in: sets one game slot''s capacity, never below the games already in it. The slot keeps its ground, date and instants. Audited as settings.updated. 20261207120000.';

-- A hosted record omits an optional value; the portable form sends the same
-- thing as an explicit null. Two images are therefore compared with both
-- forms reduced to one, and with the value under review removed. Every other
-- difference still counts, and `#>` is parenthesized before the subtraction so
-- the key is subtracted from the extracted object and not from the path.
CREATE FUNCTION public.desktop_image_without(image jsonb,keys text[]) RETURNS jsonb
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT jsonb_strip_nulls(image - keys)
$fn$;
REVOKE ALL ON FUNCTION public.desktop_image_without(jsonb,text[]) FROM PUBLIC,anon,authenticated,service_role;

-- A reviewed venue or field rename, or a field section's last date: the frozen
-- review supplies the original register, so only the one editable value may
-- differ and the record keeps its portable identity.
CREATE FUNCTION public.desktop_review_registry_edit(org uuid,frozen uuid,family uuid,identity uuid,proposal jsonb,batch jsonb)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE current_image jsonb; resource_id uuid; season text; image jsonb; frame jsonb; parent jsonb;
BEGIN
  IF NOT public.desktop_valid_registry_batch(jsonb_build_array(proposal)) THEN RETURN false; END IF;
  IF proposal->>'kind'='history' THEN
    IF proposal->>'league' IS DISTINCT FROM family::text OR proposal#>>'{changes,source}' IS DISTINCT FROM 'admin' THEN RETURN false; END IF;
    season=proposal#>>'{changes,seasonId}';
    resource_id=(coalesce(proposal#>>'{changes,after,id}',proposal#>>'{changes,after,field_id}'))::uuid;
    IF proposal->>'action'='setSubfieldEnd' THEN resource_id=(proposal#>>'{changes,after,id}')::uuid; END IF;
  ELSE
    resource_id=identity;
  END IF;
  SELECT r.content INTO current_image FROM public.desktop_league_snapshot_records r
    WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=resource_id;
  -- These are later edits of ground the organization already holds. A new
  -- venue, field or section arrives through its own initial transfer.
  IF current_image IS NULL THEN RETURN false; END IF;
  IF season IS NOT NULL AND (SELECT r.content->>'kind' FROM public.desktop_league_snapshot_records r
      WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=season::uuid) IS DISTINCT FROM 'season' THEN RETURN false; END IF;
  CASE
    -- A venue or field keeps everything but its name.
    WHEN proposal->>'kind'='facility' THEN
      image=proposal->'data';
      IF current_image->>'kind' IS DISTINCT FROM 'facility' OR image->>'id' IS DISTINCT FROM resource_id::text
         OR image->>'kind' NOT IN ('location','field') OR image->>'kind' IS DISTINCT FROM current_image#>>'{data,kind}'
         OR public.desktop_image_without(proposal,ARRAY['data']) IS DISTINCT FROM public.desktop_image_without(current_image,ARRAY['data'])
         OR public.desktop_image_without(image,ARRAY['name']) IS DISTINCT FROM public.desktop_image_without(current_image->'data',ARRAY['name'])
         OR btrim(image->>'name') IS DISTINCT FROM image->>'name' THEN RETURN false; END IF;
      RETURN true;
    -- A field section keeps everything but its last date. The ordinary
    -- operation sets a last date and never clears one, so a section whose
    -- date was removed offline is reviewed in Field Management instead.
    WHEN proposal->>'kind'='subfield' THEN
      IF current_image->>'kind' IS DISTINCT FROM 'subfield' OR proposal->>'effectiveTo' IS NULL
         OR public.desktop_image_without(proposal,ARRAY['effectiveTo'])
            IS DISTINCT FROM public.desktop_image_without(current_image,ARRAY['effectiveTo']) THEN RETURN false; END IF;
      parent=(SELECT r.content FROM public.desktop_league_snapshot_records r
        WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=(proposal->>'field')::uuid);
      IF parent#>>'{data,kind}' IS DISTINCT FROM 'field' THEN RETURN false; END IF;
      RETURN true;
    WHEN proposal->>'action'='saveFacility' THEN
      IF current_image->>'kind' IS DISTINCT FROM 'facility'
         OR proposal#>>'{changes,after,id}' IS DISTINCT FROM resource_id::text
         OR jsonb_typeof(proposal#>'{changes,before}') IS DISTINCT FROM 'object'
         OR jsonb_typeof(proposal#>'{changes,after}') IS DISTINCT FROM 'object'
         OR public.desktop_image_without(proposal#>'{changes,after}',ARRAY['name'])
            IS DISTINCT FROM public.desktop_image_without(proposal#>'{changes,before}',ARRAY['name'])
         OR proposal#>>'{changes,after,kind}' IS DISTINCT FROM current_image#>>'{data,kind}' THEN RETURN false; END IF;
      FOR frame IN SELECT v FROM (VALUES(proposal#>'{changes,before}'),(proposal#>'{changes,after}')) AS images(v) LOOP
        IF btrim(frame->>'name') IS DISTINCT FROM frame->>'name' THEN RETURN false; END IF;
        IF frame->>'kind'='field' AND (SELECT r.content#>>'{data,kind}' FROM public.desktop_league_snapshot_records r
            WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=(frame->>'location_id')::uuid)
           IS DISTINCT FROM 'location' THEN RETURN false; END IF;
      END LOOP;
      RETURN true;
    WHEN proposal->>'action'='setSubfieldEnd' THEN
      IF current_image->>'kind' IS DISTINCT FROM 'subfield' OR proposal#>>'{changes,after,effective_to}' IS NULL
         OR jsonb_typeof(proposal#>'{changes,before}') IS DISTINCT FROM 'object'
         OR jsonb_typeof(proposal#>'{changes,after}') IS DISTINCT FROM 'object'
         OR public.desktop_image_without(proposal#>'{changes,after}',ARRAY['effective_to'])
            IS DISTINCT FROM public.desktop_image_without(proposal#>'{changes,before}',ARRAY['effective_to'])
         OR proposal#>>'{changes,after,field_id}' IS DISTINCT FROM current_image->>'field'
         OR proposal#>>'{changes,after,label}' IS DISTINCT FROM current_image->>'label' THEN RETURN false; END IF;
      RETURN true;
    ELSE RETURN false;
  END CASE;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_review_registry_edit(uuid,uuid,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- A reviewed game slot capacity or practice slot window. The frozen review
-- supplies the ground, season, sharing rules and the rest of the slot.
CREATE FUNCTION public.desktop_review_slot_edit(org uuid,frozen uuid,family uuid,identity uuid,proposal jsonb,batch jsonb)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE current_image jsonb; resource_id uuid; season text; editing_season text; image jsonb; records jsonb; frame jsonb; editable text[];
BEGIN
  IF NOT public.desktop_valid_availability_batch(jsonb_build_array(proposal)) THEN RETURN false; END IF;
  IF proposal->>'kind'='history' THEN
    IF proposal->>'action' IS DISTINCT FROM 'saveFacility' OR proposal->>'league' IS DISTINCT FROM family::text
       OR proposal#>>'{changes,source}' IS DISTINCT FROM 'admin' OR proposal#>'{changes,before}'='null'::jsonb THEN RETURN false; END IF;
    image=proposal#>'{changes,after}'; resource_id=(image->>'id')::uuid; editing_season=proposal#>>'{changes,seasonId}';
  ELSE
    image=proposal->'data'; resource_id=identity; editing_season=proposal->>'season';
  END IF;
  IF image->>'kind' NOT IN ('gameSlot','practiceSlot') OR resource_id IS DISTINCT FROM
     coalesce((image->>'id')::uuid,resource_id) THEN RETURN false; END IF;
  -- The complete window travels together: a retiming that names only the
  -- end, or both ends, is the same reviewed change as one that names only
  -- the start, and apply writes the pair.
  editable=CASE image->>'kind' WHEN 'gameSlot' THEN ARRAY['capacity'] ELSE ARRAY['start_time','end_time'] END;
  SELECT r.content INTO current_image FROM public.desktop_league_snapshot_records r
    WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=resource_id;
  -- A new slot arrives through its own availability transfer; this is a later
  -- edit of one the organization already holds.
  IF current_image IS NULL OR current_image->>'kind' IS DISTINCT FROM 'facility'
     OR current_image#>>'{data,kind}' IS DISTINCT FROM image->>'kind' THEN RETURN false; END IF;
  season=current_image->>'season';
  -- The whole slot but its one editable value is the frozen one, and a
  -- current record keeps its season and sharing.
  IF public.desktop_image_without(image,editable)
     IS DISTINCT FROM public.desktop_image_without(current_image->'data',editable) THEN RETURN false; END IF;
  IF proposal->>'kind'='facility' AND public.desktop_image_without(proposal,ARRAY['data'])
     IS DISTINCT FROM public.desktop_image_without(current_image,ARRAY['data']) THEN RETURN false; END IF;
  IF editing_season IS DISTINCT FROM season AND NOT(coalesce(current_image#>>'{sharing,mode}','origin')='organization'
     OR coalesce(current_image#>'{sharing,seasonIds}','[]'::jsonb) ? editing_season) THEN RETURN false; END IF;
  SELECT jsonb_object_agg(lineage::text,content) INTO records FROM public.desktop_league_snapshot_records
    WHERE organization_id=org AND snapshot_id=frozen AND (lineage::text IN (image->>'field_id',image->>'field_subunit_id',
      image->>'division_id',season,editing_season) OR current_image#>'{sharing,seasonIds}' ? lineage::text);
  IF records->editing_season->>'kind' IS DISTINCT FROM 'season' OR records->editing_season->>'league' IS DISTINCT FROM family::text
     OR records->season->>'kind' IS DISTINCT FROM 'season' THEN RETURN false; END IF;
  FOR frame IN SELECT v FROM (VALUES(image),(proposal#>'{changes,before}')) AS images(v) WHERE jsonb_typeof(v)='object' LOOP
    IF frame->>'id' IS DISTINCT FROM resource_id::text OR frame->>'kind' IS DISTINCT FROM image->>'kind'
       OR public.desktop_image_without(frame,editable)
          IS DISTINCT FROM public.desktop_image_without(current_image->'data',editable)
       OR public.desktop_availability_image_valid(records,frame,season) IS NOT TRUE THEN RETURN false; END IF;
  END LOOP;
  RETURN true;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_review_slot_edit(uuid,uuid,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9e69f50382427c9f923e0564f82c9e8b' THEN
    RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  -- And the two places this migration extends, so a replacement that found
  -- nothing is refused rather than silently doing nothing.
  IF position($part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$ in stmt)=0
     OR position($part$        ELSIF kind='player' AND action='update' THEN$part$ in stmt)=0
     OR position('desktop_review_registry_edit' in stmt)>0 THEN
    RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  -- A later edit of ground this organization holds reaches the review.
  stmt=replace(stmt,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$,$part$AND NOT (NOT adoption AND public.desktop_registry_edit_kind(o) AND public.desktop_valid_registry_batch(jsonb_build_array(o)))
          AND NOT (NOT adoption AND public.desktop_slot_edit_kind(o) AND public.desktop_valid_availability_batch(jsonb_build_array(o)))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$);
  stmt=replace(stmt,$part$        ELSIF kind='player' AND action='update' THEN$part$,$part$        ELSIF NOT adoption AND public.desktop_registry_edit_kind(coalesce(nullif(value->'value','null'::jsonb),current_content)) AND action<>'unchanged' THEN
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
        ELSIF kind='player' AND action='update' THEN$part$);
  EXECUTE stmt;
  -- The replacement cannot be pinned by md5 here: this migration is authored
  -- without a database. Codex's pgTAP run records the new body's md5 for the
  -- next migration's guard. What it can check is that the branches arrived.
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND prosrc LIKE '%desktop_review_registry_edit%'
      AND prosrc LIKE '%desktop_review_slot_edit%')<>1 THEN
    RAISE EXCEPTION 'desktop_preview_organization_changes did not take the facility edit branches'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'cac1bf1fd57334183c7ef43f013113c1' THEN
    RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  IF position($part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$ in stmt)=0
     OR position($part$            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$ in stmt)=0
     OR position('admin_update_location' in stmt)>0 THEN
    RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  -- The ground this review touches is locked with the rest of the operation.
  stmt=replace(stmt,$part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$,$part$    PERFORM l.id FROM public.locations l JOIN jsonb_array_elements(s.review->'changes') r ON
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
    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$);
  -- Each reviewed edit is applied by the ordinary Field Management operation.
  stmt=replace(stmt,$part$            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$,$part$            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='location' THEN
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
            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$);
  EXECUTE stmt;
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND prosrc LIKE '%admin_update_location%'
      AND prosrc LIKE '%admin_update_practice_slot%' AND prosrc LIKE '%admin_update_game_slot_capacity%'
      AND prosrc LIKE '%admin_retire_field_subunit%')<>1 THEN
    RAISE EXCEPTION 'desktop_apply_organization_changes did not take the facility edit branches'; END IF;
END $change$;

-- The two kinds this migration admits, named once so the preview and its
-- tests agree on them.
CREATE FUNCTION public.desktop_registry_edit_kind(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
 SELECT coalesce(p->>'kind'='subfield' OR (p->>'kind'='facility' AND p#>>'{data,kind}' IN ('location','field')) OR
   (p->>'kind'='history' AND (p->>'action'='setSubfieldEnd' OR
     (p->>'action'='saveFacility' AND p#>>'{changes,after,kind}' IN ('location','field')))),false)
$fn$;
CREATE FUNCTION public.desktop_slot_edit_kind(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
 SELECT coalesce((p->>'kind'='facility' AND p#>>'{data,kind}' IN ('gameSlot','practiceSlot')) OR
   (p->>'kind'='history' AND p->>'action'='saveFacility' AND p#>>'{changes,after,kind}' IN ('gameSlot','practiceSlot')),false)
$fn$;
REVOKE ALL ON FUNCTION public.desktop_registry_edit_kind(jsonb),public.desktop_slot_edit_kind(jsonb)
  FROM PUBLIC,anon,authenticated,service_role;

-- A field adopted from a desktop league already carries its sections as
-- 'Full', 'Half A' and 'Half B'; the hosted writers spell the two halves 'A'
-- and 'B' and ensured them unconditionally, so renaming such a field added a
-- second pair and the next snapshot refused the result as a custom section
-- label. Each half is now ensured by what it means, so a rename creates
-- nothing, the existing sections keep their ids, labels and bookings, and a
-- field that really holds both spellings keeps both records.
DO $change$
DECLARE fn regprocedure; stmt text; before_text text; after_text text; expected text; touched int=0;
BEGIN
  before_text=$part$            INSERT INTO public.field_subunits (organization_id, field_id, label)
            VALUES (v_field.organization_id, v_field.id, 'A'),
                   (v_field.organization_id, v_field.id, 'B')
            ON CONFLICT (field_id, label) DO NOTHING
            RETURNING label$part$;
  after_text=$part$            INSERT INTO public.field_subunits (organization_id, field_id, label)
            SELECT v_field.organization_id, v_field.id, half.label
              FROM (VALUES ('A', 'Half A'), ('B', 'Half B')) AS half(label, adopted)
             WHERE NOT EXISTS (SELECT FROM public.field_subunits existing
                                WHERE existing.field_id = v_field.id
                                  AND existing.label IN (half.label, half.adopted))
            ON CONFLICT (field_id, label) DO NOTHING
            RETURNING label$part$;
  FOREACH fn IN ARRAY ARRAY['public.admin_create_field(uuid,uuid,text,text,text,boolean,integer,boolean)'::regprocedure,
      'public.admin_update_field(uuid,uuid,uuid,text,text,text,boolean,integer,boolean)'::regprocedure] LOOP
    stmt=pg_get_functiondef(fn);
    -- The body each writer has before this migration extends it.
    expected=CASE fn
      WHEN 'public.admin_create_field(uuid,uuid,text,text,text,boolean,integer,boolean)'::regprocedure
        THEN '639c21fd6628c217c95b45ac4f12393f'
      WHEN 'public.admin_update_field(uuid,uuid,uuid,text,text,text,boolean,integer,boolean)'::regprocedure
        THEN '2e70a5abedf380ef6d1095d37d757509' END;
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM expected THEN
      RAISE EXCEPTION 'Unexpected % body',fn; END IF;
    IF position(before_text in stmt)=0 THEN
      RAISE EXCEPTION 'Unexpected section step in %',fn; END IF;
    EXECUTE replace(stmt,before_text,after_text);
    IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND position(after_text in prosrc)>0)<>1 THEN
      RAISE EXCEPTION '% did not take the equivalent section step',fn; END IF;
    touched=touched+1;
  END LOOP;
  IF touched<>2 THEN RAISE EXCEPTION 'Both field writers must ensure sections by meaning'; END IF;
END $change$;

-- The transfer carries a hosted field's own section labels. 'A' and 'B' mean
-- the halves this organization already spells that way; they are neither
-- renamed nor merged with an adopted 'Half A' or 'Half B' beside them.
DO $change$
DECLARE fn regprocedure='public.desktop_valid_registry_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '6e90bd21727c16dba748527a3368689a' THEN
    RAISE EXCEPTION 'Unexpected desktop_valid_registry_batch body'; END IF;
  IF position('"enum":["Full","Half A","Half B"]' in stmt)=0 THEN
    RAISE EXCEPTION 'Unexpected field section labels in desktop_valid_registry_batch'; END IF;
  EXECUTE replace(stmt,'"enum":["Full","Half A","Half B"]','"enum":["Full","A","B","Half A","Half B"]');
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn
      AND position('"enum":["Full","A","B","Half A","Half B"]' in prosrc)>0)<>1 THEN
    RAISE EXCEPTION 'desktop_valid_registry_batch did not take the hosted section labels'; END IF;
END $change$;

-- And the snapshot itself: a hosted organization's own 'A' and 'B' sections
-- are a format this transfer carries, not a custom label it must refuse.
DO $change$
DECLARE fn regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '26ab56439e3ce89af02dcea6dfee146b' THEN
    RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body'; END IF;
  IF position($part$u.label NOT IN ('Full','Half A','Half B')$part$ in stmt)=0 THEN
    RAISE EXCEPTION 'Unexpected field section label check in desktop_begin_organization_snapshot'; END IF;
  EXECUTE replace(stmt,$part$u.label NOT IN ('Full','Half A','Half B')$part$,
    $part$u.label NOT IN ('Full','Half A','Half B','A','B')$part$);
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn
      AND position($part$u.label NOT IN ('Full','Half A','Half B','A','B')$part$ in prosrc)>0)<>1 THEN
    RAISE EXCEPTION 'desktop_begin_organization_snapshot did not take the hosted section labels'; END IF;
END $change$;
