-- Only properties that a weekly file can actually change use the weekly writer.
-- Capacity changes, section edits and ordinary renames retain their original operations.
CREATE FUNCTION public.desktop_weekly_window_edit(old_data jsonb,new_data jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT CASE WHEN jsonb_typeof(old_data) IS DISTINCT FROM 'object' OR jsonb_typeof(new_data) IS DISTINCT FROM 'object' THEN false ELSE coalesce(old_data->>'kind'=new_data->>'kind' AND new_data->>'id'=old_data->>'id' AND CASE new_data->>'kind'
 WHEN 'location' THEN old_data->'lighting_available' IS DISTINCT FROM new_data->'lighting_available' AND
    old_data-'lighting_available'=new_data-'lighting_available'
 WHEN 'field' THEN (old_data-ARRAY['surface_type','size','supports_halves','equipment'])=(new_data-ARRAY['surface_type','size','supports_halves','equipment']) AND
    old_data<>new_data
 WHEN 'practiceSlot' THEN old_data->>'field_subunit_id' IS NULL AND old_data<>new_data AND old_data-ARRAY['start_time','end_time']=new_data-ARRAY['start_time','end_time']
 WHEN 'gameSlot' THEN old_data->>'field_subunit_id' IS NULL AND old_data<>new_data AND old_data-ARRAY['start_time','end_time']=new_data-ARRAY['start_time','end_time']
 ELSE false END,false) END
$$;
REVOKE ALL ON FUNCTION public.desktop_weekly_window_edit(jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_receive_weekly_edit(org uuid,family uuid,frozen uuid,identity uuid,proposal jsonb,confirming boolean,batch jsonb) RETURNS text
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE image jsonb; resource jsonb; before_image jsonb; k text; relation text; target uuid; item_id uuid; ss public.season_settings;
 season_ref text; facility_id uuid; division_key uuid; entry jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_org_admin(org) OR NOT EXISTS(SELECT FROM public.desktop_league_lineages l WHERE l.organization_id=org AND l.family_id=family)
   THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
 BEGIN
   IF proposal->>'kind'='history' THEN
     image=proposal#>'{changes,after}'; before_image=proposal#>'{changes,before}'; item_id=(image->>'id')::uuid;
     season_ref=proposal#>>'{changes,seasonId}';
     IF proposal->>'league' IS DISTINCT FROM family::text OR proposal->>'action' IS DISTINCT FROM 'saveFacility'
       OR NOT EXISTS(SELECT FROM public.season_settings season WHERE season.organization_id=org AND
             public.desktop_record_lineage(org,'season_settings',season.id)::text=season_ref)
       OR proposal#>>'{changes,source}' IS DISTINCT FROM 'admin' OR NOT public.desktop_weekly_window_edit(before_image,image) THEN
       RAISE EXCEPTION 'Review the source of the field change history.' USING ERRCODE='22023'; END IF;
   ELSE
     image=proposal->'data'; item_id=identity; season_ref=proposal->>'season';
   END IF;
   SELECT r.content INTO STRICT resource FROM public.desktop_league_snapshot_records r WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=item_id;
   k=image->>'kind';
   IF item_id::text IS DISTINCT FROM image->>'id' OR resource->>'kind' IS DISTINCT FROM 'facility' OR resource#>>'{data,kind}' IS DISTINCT FROM k
     OR (k IN ('gameSlot','practiceSlot') AND resource->>'season' IS DISTINCT FROM season_ref) THEN
     RAISE EXCEPTION 'Review the original field and season.' USING ERRCODE='22023'; END IF;
   IF proposal->>'kind'='history' THEN
     SELECT a INTO entry FROM jsonb_array_elements(batch) a WHERE a->>'lineage'=item_id::text;
     IF confirming THEN
       -- A retained conflict may have left the reviewed change unapplied.
       IF resource->'data' IS DISTINCT FROM coalesce(entry#>'{incoming,data}',image) THEN RETURN 'The organization kept a different field change.'; END IF;
     ELSE
       IF EXISTS(
         WITH images AS (
           SELECT a->'incoming' h,(a#>>'{incoming,revision}')::bigint rev FROM jsonb_array_elements(batch) a
           WHERE a#>>'{incoming,kind}'='history' AND a#>>'{incoming,action}'='saveFacility' AND a#>>'{incoming,changes,after,id}'=item_id::text
             AND NOT EXISTS(SELECT FROM public.desktop_league_snapshot_records prior_event WHERE prior_event.organization_id=org AND prior_event.snapshot_id=frozen AND prior_event.lineage=(a->>'lineage')::uuid)
         ), ordered AS (
           SELECT h,rev,lag(h#>'{changes,after}',1,coalesce(entry#>'{base,data}',resource->'data')) OVER w AS predecessor,
             lead(rev) OVER w AS following FROM images WINDOW w AS (ORDER BY rev)
         ) SELECT FROM ordered x WHERE x.h#>'{changes,before}' IS DISTINCT FROM x.predecessor OR x.following=x.rev OR
             (x.following IS NULL AND x.h#>'{changes,after}' IS DISTINCT FROM coalesce(entry#>'{incoming,data}',resource->'data'))
       ) THEN RETURN 'Review the matching field change and its history in revision order.'; END IF;
     END IF;
     RETURN NULL;
   END IF;
   IF resource-'data' IS DISTINCT FROM proposal-'data' OR NOT public.desktop_weekly_window_edit(resource->'data',image) THEN
     RAISE EXCEPTION 'Review the original field values and ownership.' USING ERRCODE='22023'; END IF;
   -- Equipment is an independent setting on legacy fields as well as fields from templates.
   IF k='field' AND (resource->'data')-'equipment'=image-'equipment' THEN
      SELECT f.id INTO STRICT target FROM public.fields f WHERE f.organization_id=org AND public.desktop_record_lineage(org,'fields',f.id)=item_id;
      PERFORM public.admin_set_field_equipment(org,target,image->>'equipment');
      IF confirming THEN RETURN NULL; END IF;
      RAISE EXCEPTION USING ERRCODE='P0163',MESSAGE='End of equipment preview';
   END IF;
   SELECT s.* INTO STRICT ss FROM public.season_settings s WHERE s.organization_id=org AND s.status<>'completed'
      AND (season_ref IS NULL OR public.desktop_record_lineage(org,'season_settings',s.id)::text=season_ref)
      ORDER BY (s.status='active') DESC,s.id LIMIT 1;
   IF k='location' THEN
      SELECT l.id INTO STRICT target FROM public.locations l WHERE l.organization_id=org AND public.desktop_record_lineage(org,'locations',l.id)=item_id;
      image=image-ARRAY['latitude','longitude','address','effective_to'];
   ELSIF k='field' THEN
      SELECT f.id,f.location_id INTO STRICT target,facility_id FROM public.fields f WHERE f.organization_id=org AND public.desktop_record_lineage(org,'fields',f.id)=item_id;
      image=jsonb_set(image-ARRAY['effective_to','max_age'],'{location_id}',to_jsonb(facility_id));
   ELSE
      relation=CASE k WHEN 'gameSlot' THEN 'game_slots' WHEN 'practiceSlot' THEN 'practice_slots' END;
      IF relation IS NULL THEN RAISE EXCEPTION 'Choose a game or practice window.' USING ERRCODE='22023'; END IF;
      EXECUTE format('SELECT id,field_id,division_id FROM public.%I WHERE organization_id=$1 AND public.desktop_record_lineage($1,$2,id)=$3',relation)
       INTO STRICT target,facility_id,division_key USING org,relation,item_id;
      image=image||jsonb_build_object('field_id',facility_id,'division_id',division_key);
   END IF;
   -- Legacy practice windows predate availability scopes. Their existing
   -- edit operation permits a time change while retaining the dated window.
   IF k='practiceSlot' AND EXISTS(SELECT FROM public.practice_slots p WHERE p.organization_id=org AND p.id=target AND p.availability_scope_id IS NULL) THEN
      IF EXISTS(SELECT FROM public.practice_assignments a WHERE a.organization_id=org AND target IN (a.slot_id,a.practice_slot_id))
         OR EXISTS(SELECT FROM public.practice_exceptions e WHERE e.organization_id=org AND e.practice_slot_id=target AND e.withdrawn_at IS NULL)
         OR EXISTS(SELECT FROM public.practice_lighting_overrides o WHERE o.organization_id=org AND o.practice_slot_id=target AND o.status IN ('requested','approved') AND o.withdrawn_at IS NULL) THEN
         RAISE EXCEPTION 'Review the booked practice, dated change or lighting arrangement before changing this window.' USING ERRCODE='22023'; END IF;
      PERFORM public.admin_update_practice_slot(org,target,(image->>'start_time')::time,(image->>'end_time')::time);
   ELSE
      PERFORM public.write_weekly_field_row(org,ss,jsonb_build_object('line',2,'newId',null,'record',jsonb_set(image,'{id}',to_jsonb(target))),'{}');
   END IF;
   IF NOT confirming THEN RAISE EXCEPTION USING ERRCODE='P0163',MESSAGE='End of field edit preview'; END IF;
 EXCEPTION WHEN SQLSTATE 'P0163' THEN NULL;
 WHEN invalid_parameter_value OR check_violation OR unique_violation OR foreign_key_violation OR no_data_found THEN
    IF confirming THEN RAISE; END IF;
    IF SQLSTATE='22023' THEN RETURN SQLERRM; END IF;
    RETURN 'Review the field, its bookings and its original season before sharing.';
 END;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.desktop_receive_weekly_edit(uuid,uuid,uuid,uuid,jsonb,boolean,jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- Return the new portable field records together with their dependent section and
-- creation history. Existing fixtures, earlier history and independent updates
-- stay in their normal organization review paths.
CREATE FUNCTION public.desktop_new_weekly_fields(org uuid,frozen uuid,changes jsonb) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $$
 WITH fresh AS MATERIALIZED (
   SELECT a->>'lineage' id,a->'incoming' p FROM jsonb_array_elements(changes) a
   WHERE a->'base'='null' AND a->'incoming'<>'null' AND NOT EXISTS(
     SELECT FROM public.desktop_league_snapshot_records r WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=(a->>'lineage')::uuid)
 ), grounds AS MATERIALIZED (
   SELECT * FROM fresh WHERE p->>'kind'='facility' AND p#>>'{data,kind}' IN ('location','field','gameSlot','practiceSlot')
 )
 SELECT coalesce(jsonb_object_agg(id,p),'{}') FROM (
   SELECT id,p FROM grounds
   UNION ALL SELECT f.id,f.p FROM fresh f JOIN grounds g ON g.id=f.p->>'field'
     WHERE f.p->>'kind'='subfield' AND g.p#>>'{data,kind}'='field'
   UNION ALL SELECT f.id,f.p FROM fresh f JOIN grounds g ON g.id=f.p#>>'{changes,after,id}'
     WHERE f.p->>'kind'='history' AND f.p->>'action'='saveFacility'
 ) picked
$$;
REVOKE ALL ON FUNCTION public.desktop_new_weekly_fields(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- Run the same facility writers for a preview and a confirmation, including the
-- snapshot that the next device will read. A declined batch leaves no writes.
CREATE FUNCTION public.desktop_receive_weekly_fields(org uuid,family uuid,items jsonb,confirming boolean) RETURNS text
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE row record; p jsonb; d jsonb; k text; target uuid; relation text; physical uuid;
 season public.season_settings; season_ref text; field_ref text; div_ref text;
 local_ids jsonb='{}'; frame uuid; entries jsonb; resource jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_org_admin(org) OR NOT EXISTS(
   SELECT FROM public.desktop_league_lineages l WHERE l.organization_id=org AND l.family_id=family) THEN
   RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
 IF items='{}' THEN RETURN NULL; END IF;
 BEGIN
   IF (SELECT count(*) FROM jsonb_each(items))>10000 THEN RAISE EXCEPTION 'Split the new fields into smaller transfers.' USING ERRCODE='22023'; END IF;
   SELECT jsonb_agg(value) INTO entries FROM jsonb_each(items) WHERE public.desktop_facility_kind(value);
   IF entries IS NOT NULL AND public.desktop_valid_registry_batch(entries) IS NOT TRUE THEN
     RAISE EXCEPTION 'Review the venue, field or section values before sharing.' USING ERRCODE='22023'; END IF;
   SELECT jsonb_agg(value) INTO entries FROM jsonb_each(items) WHERE public.desktop_availability_kind(value);
   IF entries IS NOT NULL AND public.desktop_valid_availability_batch(entries) IS NOT TRUE THEN
     RAISE EXCEPTION 'Review the proposed window and its history before sharing.' USING ERRCODE='22023'; END IF;
   -- A new field may have been edited before its first sync. In revision order
   -- every event must begin where the previous one ended, and the last event
   -- must describe the image that the reviewer will accept.
   IF EXISTS(
     WITH history AS (
       SELECT v, v#>>'{changes,after,id}' AS entity, (v->>'revision')::bigint AS rev
       FROM jsonb_each(items) a(id,v) WHERE v->>'kind'='history'
     ), ordered AS (
       SELECT *, lag(v#>'{changes,after}',1,'null'::jsonb) OVER entity_order AS previous,
         lead(rev) OVER entity_order AS following
       FROM history WINDOW entity_order AS (PARTITION BY entity ORDER BY rev)
     )
     SELECT FROM ordered h WHERE
       h.v#>'{changes,before}' IS DISTINCT FROM h.previous OR h.following=h.rev OR
       h.v#>>'{changes,after,kind}' IS DISTINCT FROM (items->h.entity)#>>'{data,kind}' OR
       (h.following IS NULL AND h.v#>'{changes,after}' IS DISTINCT FROM (items->h.entity)->'data')
   ) THEN RAISE EXCEPTION 'Review the field history from creation through its current values.' USING ERRCODE='22023'; END IF;
   -- Lock the current league while resolving physical identities. Different
   -- organizations may have used the very same portable identifiers.
   PERFORM id FROM public.organizations WHERE id=org FOR UPDATE;
   FOR row IN SELECT key,value FROM jsonb_each(items) ORDER BY CASE
     WHEN value#>>'{data,kind}'='location' THEN 0 WHEN value#>>'{data,kind}'='field' THEN 1
     WHEN value->>'kind'='subfield' THEN 2 WHEN value->>'kind'='facility' THEN 3 ELSE 4 END,key LOOP
     p=row.value; target=row.key::uuid; d=p->'data'; k=d->>'kind';
     IF p->>'kind'='history' THEN
       resource=items->(p#>>'{changes,after,id}');
       IF p->>'league' IS DISTINCT FROM family::text OR resource IS NULL
          OR p#>>'{changes,source}' IS DISTINCT FROM 'admin'
          OR (resource->>'season' IS NOT NULL AND resource->>'season' IS DISTINCT FROM p#>>'{changes,seasonId}')
          OR NOT EXISTS(SELECT FROM public.season_settings ss WHERE ss.organization_id=org AND ss.status<>'completed'
              AND public.desktop_record_lineage(org,'season_settings',ss.id)::text=p#>>'{changes,seasonId}') THEN
         RAISE EXCEPTION 'Review the creation history and its original season.' USING ERRCODE='22023'; END IF;
       INSERT INTO public.desktop_imported_history(organization_id,id,content,accepted_by) VALUES(org,target,p,auth.uid());
       CONTINUE;
     END IF;
     IF p->>'kind'='subfield' THEN
       field_ref=local_ids->>(p->>'field');
       IF field_ref IS NULL OR p->>'label' NOT IN ('Full','Half A','Half B') OR (p->>'active')::boolean IS DISTINCT FROM true
          OR p->>'effectiveTo' IS NOT NULL OR (p->>'label'<>'Full' AND items->(p->>'field')#>'{data,supports_halves}' IS DISTINCT FROM 'true'::jsonb) THEN
         RAISE EXCEPTION 'Review the status and dated changes on the new field section.' USING ERRCODE='22023'; END IF;
       SELECT u.id INTO physical FROM public.field_subunits u WHERE u.organization_id=org AND u.field_id=field_ref::uuid AND u.label=p->>'label';
       IF physical IS NULL AND p->>'label' IN ('Half A','Half B') THEN
         UPDATE public.field_subunits SET label=p->>'label' WHERE organization_id=org AND field_id=field_ref::uuid AND label=right(p->>'label',1) RETURNING id INTO physical;
       END IF;
       IF physical IS NULL THEN
         INSERT INTO public.field_subunits(organization_id,field_id,label) VALUES(org,field_ref::uuid,p->>'label') RETURNING id INTO physical;
       END IF;
       relation='field_subunits';
     ELSE
       IF d->>'id' IS DISTINCT FROM row.key OR p?'sharing' THEN
         RAISE EXCEPTION 'Review the original field identity and availability sharing.' USING ERRCODE='22023'; END IF;
       season_ref=coalesce(p->>'season',(SELECT h#>>'{changes,seasonId}' FROM jsonb_each(items) t(id,h)
          WHERE h->>'kind'='history' AND h#>>'{changes,after,id}'=row.key ORDER BY id LIMIT 1));
       SELECT ss.* INTO STRICT season FROM public.season_settings ss WHERE ss.organization_id=org AND ss.status<>'completed'
         AND (season_ref IS NULL OR public.desktop_record_lineage(org,'season_settings',ss.id)::text=season_ref)
         ORDER BY (ss.status='active') DESC,ss.id LIMIT 1;
       IF k='location' THEN
          relation='locations';
          IF num_nonnulls(d->>'address',d->>'latitude',d->>'longitude',d->>'effective_to')<>0 THEN
             RAISE EXCEPTION 'Review the new venue address, coordinates and retirement in Field Management.' USING ERRCODE='22023'; END IF;
          d=d-ARRAY['latitude','longitude','address','effective_to'];
       ELSIF k='field' THEN
          relation='fields';
          IF num_nonnulls(d->>'max_age',d->>'effective_to')<>0 THEN
             RAISE EXCEPTION 'Review field age limits and retirement in Field Management.' USING ERRCODE='22023'; END IF;
          SELECT l.id INTO physical FROM public.locations l WHERE l.organization_id=org AND public.desktop_record_lineage(org,'locations',l.id)::text=d->>'location_id';
          IF physical IS NULL THEN RAISE EXCEPTION 'Review the original venue before adding its field.' USING ERRCODE='22023'; END IF;
          d=jsonb_set(d-ARRAY['max_age','effective_to'],'{location_id}',to_jsonb(physical));
       ELSE
          relation=CASE k WHEN 'practiceSlot' THEN 'practice_slots' WHEN 'gameSlot' THEN 'game_slots' END;
          IF relation IS NULL OR season_ref IS NULL THEN RAISE EXCEPTION 'Review the window in its original season.' USING ERRCODE='22023'; END IF;
          SELECT f.id INTO STRICT physical FROM public.fields f WHERE f.organization_id=org AND public.desktop_record_lineage(org,'fields',f.id)::text=d->>'field_id';
          d=jsonb_set(d,'{field_id}',to_jsonb(physical)); div_ref=d->>'division_id';
          IF div_ref IS NOT NULL THEN
            SELECT v.id INTO STRICT physical FROM public.divisions v WHERE v.organization_id=org AND v.season_settings_id=season.id
              AND public.desktop_record_lineage(org,'divisions',v.id)::text=div_ref;
            d=jsonb_set(d,'{division_id}',to_jsonb(physical));
          END IF;
       END IF;
       physical=public.write_weekly_field_row(org,season,jsonb_build_object('line',2,'newId',target,'record',d-'id'),'{}');
       IF relation IN ('practice_slots','game_slots') THEN
         INSERT INTO public.desktop_availability_origins(organization_id,relation_name,local_id,season_id) VALUES(org,relation,physical,season.id);
       END IF;
       INSERT INTO public.desktop_facility_null_fields(organization_id,relation_name,local_id,field_names)
         SELECT org,relation,physical,array_agg(n) FROM unnest(ARRAY['address','max_age','effective_to','label']) n
         WHERE (p->'data')->n='null' GROUP BY true::boolean;
     END IF;
     INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(org,relation,physical,target);
     local_ids=local_ids||jsonb_build_object(target,physical);
   END LOOP;
   frame=(public.desktop_begin_organization_snapshot(org)->>'snapshotId')::uuid;
   IF EXISTS(SELECT FROM jsonb_each(items) i LEFT JOIN public.desktop_league_snapshot_records r ON r.organization_id=org AND r.snapshot_id=frame AND r.lineage=i.key::uuid
      WHERE r.content IS DISTINCT FROM i.value) OR EXISTS(SELECT FROM public.field_subunits u JOIN jsonb_each(items) i ON i.value#>>'{data,kind}'='field'
      AND u.field_id=(local_ids->>i.key)::uuid WHERE u.organization_id=org AND NOT EXISTS(SELECT FROM jsonb_each(items) v
         WHERE v.value->>'kind'='subfield' AND (local_ids->>v.key)::uuid=u.id)) THEN
     RAISE EXCEPTION 'The shared league cannot reproduce the complete field and its reviewed windows. Review it in Field Management.' USING ERRCODE='22023'; END IF;
   IF NOT confirming THEN RAISE EXCEPTION USING ERRCODE='P0162', MESSAGE='End of new field review'; END IF;
 EXCEPTION WHEN SQLSTATE 'P0162' THEN NULL;
 WHEN invalid_parameter_value OR check_violation OR unique_violation OR foreign_key_violation OR no_data_found THEN
   IF confirming THEN RAISE; END IF;
   IF SQLSTATE='22023' THEN RETURN SQLERRM; END IF;
   RETURN 'A facility identity, name or booking changed. Review the affected fields before sharing.';
 END;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.desktop_receive_weekly_fields(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

-- Keep an existing field's halves and their portable identities in the same
-- review. The field controls whether its two sections are active.
CREATE FUNCTION public.desktop_weekly_shape_batch(edits jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 WITH rows AS MATERIALIZED (SELECT e,e->'base' b,e->'incoming' p FROM jsonb_array_elements(edits) e),
 fields AS (SELECT e FROM rows WHERE b#>>'{data,kind}'='field' AND p#>>'{data,kind}'='field'
     AND b#>'{data,supports_halves}' IS DISTINCT FROM p#>'{data,supports_halves}')
 SELECT coalesce(jsonb_object_agg(x->>'lineage',x),'{}') FROM (
   SELECT e x FROM fields UNION ALL SELECT r.e FROM rows r JOIN fields f ON f.e->>'lineage'=r.p->>'field' WHERE r.p->>'kind'='subfield'
 ) members
$$;
REVOKE ALL ON FUNCTION public.desktop_weekly_shape_batch(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_receive_weekly_shape(org uuid,family uuid,frozen uuid,items jsonb,confirming boolean) RETURNS text
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE f record; part record; p jsonb; previous jsonb; old_part jsonb; outgoing jsonb; ground uuid; physical uuid; frame uuid;
 enabled boolean; labels text[]; reason text;
BEGIN
 IF items='{}' THEN RETURN NULL; END IF;
 IF auth.uid() IS NULL OR NOT public.is_org_admin(org) OR NOT EXISTS(SELECT FROM public.desktop_league_lineages l WHERE l.organization_id=org AND l.family_id=family)
   THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
 BEGIN
   FOR f IN SELECT key,value FROM jsonb_each(items) WHERE value#>>'{incoming,data,kind}'='field' ORDER BY key LOOP
      outgoing=f.value->'incoming'; enabled=(outgoing#>>'{data,supports_halves}')::boolean;
      SELECT r.content INTO STRICT previous FROM public.desktop_league_snapshot_records r WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=f.key::uuid;
      SELECT array_agg(e#>>'{incoming,label}' ORDER BY e#>>'{incoming,label}') INTO labels FROM jsonb_each(items) t(id,e) WHERE e#>>'{incoming,field}'=f.key;
      IF labels IS DISTINCT FROM ARRAY['Half A','Half B'] OR previous#>'{data,supports_halves}'=to_jsonb(enabled) THEN
         RAISE EXCEPTION 'Review the existing field together with both of its changed half sections.' USING ERRCODE='22023'; END IF;
      reason=public.desktop_receive_weekly_edit(org,family,frozen,f.key::uuid,outgoing,true,'[]');
      IF reason IS NOT NULL THEN RAISE EXCEPTION '%',reason USING ERRCODE='22023'; END IF;
      SELECT g.id INTO STRICT ground FROM public.fields g WHERE g.organization_id=org AND public.desktop_record_lineage(org,'fields',g.id)=f.key::uuid;
      FOR part IN SELECT key,value FROM jsonb_each(items) WHERE value#>>'{incoming,field}'=f.key ORDER BY key LOOP
        p=part.value->'incoming';
        SELECT r.content INTO old_part FROM public.desktop_league_snapshot_records r WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=part.key::uuid;
        IF p->'active' IS DISTINCT FROM to_jsonb(enabled) OR (old_part IS NOT NULL AND old_part-'active' IS DISTINCT FROM p-'active')
           OR (old_part IS NULL AND (NOT enabled OR part.value->'base' IS DISTINCT FROM 'null'::jsonb OR p-ARRAY['kind','field','label','active']<>'{}')) THEN
           RAISE EXCEPTION 'Review the original half sections and any dated changes.' USING ERRCODE='22023'; END IF;
        SELECT u.id INTO STRICT physical FROM public.field_subunits u WHERE u.organization_id=org AND u.field_id=ground AND u.label IN (p->>'label',right(p->>'label',1));
        IF old_part IS NULL THEN
          IF EXISTS(SELECT FROM public.desktop_league_snapshot_records r WHERE r.organization_id=org AND r.snapshot_id=frozen AND r.lineage=public.desktop_record_lineage(org,'field_subunits',physical)) THEN
             RAISE EXCEPTION 'A field half already exists with a different identity.' USING ERRCODE='22023'; END IF;
          UPDATE public.field_subunits SET label=p->>'label' WHERE organization_id=org AND id=physical AND label<>p->>'label';
          INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(org,'field_subunits',physical,part.key::uuid);
        ELSIF public.desktop_record_lineage(org,'field_subunits',physical)<>part.key::uuid THEN
          RAISE EXCEPTION 'Review which existing field half this change belongs to.' USING ERRCODE='22023'; END IF;
      END LOOP;
   END LOOP;
   frame=(public.desktop_begin_organization_snapshot(org)->>'snapshotId')::uuid;
   IF EXISTS(SELECT FROM jsonb_each(items) i LEFT JOIN public.desktop_league_snapshot_records r ON r.organization_id=org AND r.snapshot_id=frame AND r.lineage=i.key::uuid
      WHERE r.content IS DISTINCT FROM i.value->'incoming') THEN RAISE EXCEPTION 'The receiving field does not match its reviewed sections.' USING ERRCODE='22023'; END IF;
   IF NOT confirming THEN RAISE EXCEPTION USING ERRCODE='P0164',MESSAGE='End of section review'; END IF;
 EXCEPTION WHEN SQLSTATE 'P0164' THEN NULL;
 WHEN invalid_parameter_value OR check_violation OR unique_violation OR foreign_key_violation OR no_data_found OR too_many_rows THEN
   IF confirming THEN RAISE; END IF;
   IF SQLSTATE='22023' THEN RETURN SQLERRM; END IF;
   RETURN 'Review both section identities and bookings before sharing this field.';
 END;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.desktop_receive_weekly_shape(uuid,uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

DO $patch$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7cf61b2fa1c46e6dec84557c9791cbeb' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$old$review jsonb; portfolio jsonb;$old$,$new$review jsonb; portfolio jsonb; weekly_adds jsonb; weekly_hold text; shape jsonb; shape_hold jsonb;$new$);
  stmt=replace(stmt,$old$    frozen=(snap->>'snapshotId')::uuid;$old$,$new$    frozen=(snap->>'snapshotId')::uuid;
    IF NOT adoption THEN
      shape=public.desktop_weekly_shape_batch(p_changes);
      SELECT coalesce(jsonb_object_agg(g.ground,public.desktop_receive_weekly_shape(p_organization_id,p_family_id,frozen,g.records,false)),'{}') INTO shape_hold
      FROM (SELECT coalesce(e#>>'{incoming,field}',id) ground,jsonb_object_agg(id,e) records FROM jsonb_each(shape) parts(id,e) GROUP BY 1) g;
      weekly_adds=public.desktop_new_weekly_fields(p_organization_id,frozen,p_changes);
      weekly_hold=public.desktop_receive_weekly_fields(p_organization_id,p_family_id,weekly_adds,false);
    END IF;$new$);
  stmt=replace(stmt,$old$        ELSIF NOT adoption AND public.desktop_registry_edit_kind($old$,$new$        ELSIF NOT adoption AND action IN ('add','update') AND shape?row.id::text THEN
            label='Field and half sections'; blocked=shape_hold->>coalesce(shape->(row.id::text)#>>'{incoming,field}',row.id::text);
        ELSIF NOT adoption AND action='add' AND weekly_adds?row.id::text THEN
            label=CASE kind WHEN 'history' THEN 'New field history' WHEN 'subfield' THEN 'New field section' ELSE 'New field or availability' END;
            blocked=weekly_hold;
        ELSIF NOT adoption AND ((kind='facility' AND action='update' AND public.desktop_weekly_window_edit(current_content->'data',value#>'{value,data}'))
          OR (kind='history' AND action='add' AND incoming->>'action'='saveFacility' AND public.desktop_weekly_window_edit(incoming#>'{changes,before}',incoming#>'{changes,after}'))) THEN
            label=CASE WHEN kind='history' THEN 'Field update history' WHEN incoming#>>'{data,kind}'='practiceSlot' THEN 'Practice slot' WHEN incoming#>>'{data,kind}'='gameSlot' THEN 'Game slot' ELSE 'Field or availability update' END;
            blocked=public.desktop_receive_weekly_edit(p_organization_id,p_family_id,frozen,row.id,value->'value',false,p_changes);
        ELSIF NOT adoption AND public.desktop_registry_edit_kind($new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b13e085b3f813501a78915de6007ec37' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '13cdb8dea99be7a5a367a09a34729dd5' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$old$portfolio jsonb; adoption_snapshot uuid;$old$,$new$portfolio jsonb; adoption_snapshot uuid; weekly_adds jsonb='{}'; weekly_request jsonb; weekly_history_snapshot uuid; shape jsonb='{}'; held_shape jsonb='{}'; accepted_shape jsonb='{}';$new$);
  stmt=replace(stmt,$old$    SELECT coalesce(max(revision),0) INTO prior_history$old$,$new$    IF NOT s.adopt_family AND EXISTS(SELECT FROM jsonb_array_elements(s.decisions) d WHERE public.desktop_weekly_window_edit(d#>'{before,data}',d#>'{after,data}')) THEN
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
    SELECT coalesce(max(revision),0) INTO prior_history$new$);
  stmt=replace(stmt,$old$    FOR item IN SELECT r.decision,d.proposal$old$,$new$    IF accepted_shape<>'{}' THEN PERFORM public.desktop_receive_weekly_shape(p_organization_id,s.family_id,adoption_snapshot,accepted_shape,true); END IF;
    IF weekly_adds<>'{}' THEN PERFORM public.desktop_receive_weekly_fields(p_organization_id,s.family_id,weekly_adds,true); END IF;
    FOR item IN SELECT r.decision,d.proposal$new$);
  stmt=replace(stmt,$old$ORDER BY CASE WHEN NOT s.adopt_family AND d.proposal#>>'{after,action}'='setPlayerDivision' THEN 1 ELSE 0 END,r.pos LOOP$old$,$new$ORDER BY CASE WHEN NOT s.adopt_family AND d.proposal#>>'{after,action}'='saveFacility' AND public.desktop_weekly_window_edit(d.proposal#>'{after,changes,before}',d.proposal#>'{after,changes,after}') THEN 2
              WHEN NOT s.adopt_family AND d.proposal#>>'{after,action}'='setPlayerDivision' THEN 1 ELSE 0 END,r.pos LOOP$new$);
  stmt=replace(stmt,$old$            IF s.adopt_family AND decision->>'kind'='league' THEN$old$,$new$            IF shape?(decision->>'id') THEN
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
            ELSIF s.adopt_family AND decision->>'kind'='league' THEN$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '498629a9ce19652c6f19fa727595a49e' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;
