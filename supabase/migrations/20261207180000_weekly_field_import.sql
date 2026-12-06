-- Weekly templates use physical IDs while the administrator reviews the hosted
-- league. Only data needed to identify the affected venues and windows travels.
CREATE FUNCTION public.weekly_field_context(p_org uuid,p_season uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $body$
DECLARE season public.season_settings; value jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(p_org) THEN
    RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  SELECT * INTO STRICT season FROM public.season_settings WHERE id=p_season AND organization_id=p_org;
  SELECT jsonb_build_object(
    'league',jsonb_build_object('id',p_org,'seasonId',p_season,'startDate',season.season_start,'endDate',season.season_end,'status',season.status,'timeZone',season.timezone),
    'divisions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name) ORDER BY id)
      FROM public.divisions WHERE organization_id=p_org AND season_settings_id=p_season),'[]'::jsonb),
    'locations',coalesce((SELECT jsonb_agg(jsonb_build_object('kind','location','id',id,'name',name,'lighting_available',lighting_available) ORDER BY id)
      FROM public.locations WHERE organization_id=p_org),'[]'::jsonb),
    'fields',coalesce((SELECT jsonb_agg(jsonb_build_object('kind','field','id',id,'name',name,'location_id',location_id,'surface_type',surface_type,
      'size',size,'active',active,'supports_halves',supports_halves,'priority_rating',priority_rating)||CASE WHEN equipment IS NULL THEN '{}'::jsonb
        ELSE jsonb_build_object('equipment',equipment) END ORDER BY id) FROM public.fields WHERE organization_id=p_org),'[]'::jsonb),
    'practiceSlots',coalesce((SELECT jsonb_agg(jsonb_build_object('kind','practiceSlot','id',p.id,'field_id',p.field_id,'division_id',p.division_id,
      'field_subunit_id',p.field_subunit_id,'start_time',to_char(p.start_time,'HH24:MI'),'end_time',to_char(p.end_time,'HH24:MI'),
      'capacity',p.capacity,'day_of_week',p.day_of_week,'valid_from',p.valid_from,'valid_until',p.valid_until,'label',p.label) ORDER BY p.id)
      FROM public.practice_slots p LEFT JOIN public.divisions d ON d.id=p.division_id AND d.organization_id=p_org
      WHERE p.organization_id=p_org AND (p.division_id IS NULL OR d.season_settings_id=p_season)
        AND public.availability_scope_allows(p_org,p.availability_scope_id,p_season,p.division_id IS NOT NULL,p.valid_from,p.valid_until,false)),'[]'::jsonb),
    'gameSlots',coalesce((SELECT jsonb_agg(jsonb_build_object('kind','gameSlot','id',g.id,'field_id',g.field_id,'division_id',g.division_id,
      'field_subunit_id',g.field_subunit_id,'start_time',to_char(g.start_time,'HH24:MI'),'end_time',to_char(g.end_time,'HH24:MI'),
      'capacity',g.capacity,'slot_date',g.slot_date,'week_index',g.week_index) ORDER BY g.id)
      FROM public.game_slots g LEFT JOIN public.divisions d ON d.id=g.division_id AND d.organization_id=p_org
      WHERE g.organization_id=p_org AND (g.division_id IS NULL OR d.season_settings_id=p_season)
        AND public.availability_scope_allows(p_org,g.availability_scope_id,p_season,g.division_id IS NOT NULL,g.slot_date,g.slot_date,true)),'[]'::jsonb)
  ) INTO value;
  RETURN value||jsonb_build_object('revision',encode(sha256(convert_to(value::text,'UTF8')),'hex'));
END $body$;
REVOKE ALL ON FUNCTION public.weekly_field_context(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.weekly_field_context(uuid,uuid) TO authenticated;

-- Cache only the result of a completed confirmation. Slots and fields retain
-- their ordinary ownership and change history. Clients can retrieve a replay
-- only through the organization-scoped operation that created it.
CREATE TABLE public.weekly_field_receipts(
 organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
 operation_id uuid NOT NULL, actor_id uuid NOT NULL, season_id uuid NOT NULL,
 request_digest text NOT NULL, receipt jsonb NOT NULL,
 PRIMARY KEY(organization_id,operation_id)
);
ALTER TABLE public.weekly_field_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.weekly_field_receipts FROM PUBLIC,anon,authenticated,service_role;


-- The outer confirmation owns the transaction and passes only the selected
-- organization's scope. Each new file identity is resolved to the real row
-- an existing creator returned before a dependent window can use it.
CREATE FUNCTION public.write_weekly_field_row(org uuid,season public.season_settings,edit jsonb,ids jsonb) RETURNS uuid
LANGUAGE plpgsql SET search_path='' AS $body$
DECLARE
 r jsonb=edit->'record'; k text=r->>'kind'; adding boolean=edit->>'newId' IS NOT NULL;
 target uuid; parent_id uuid; division uuid; found_field public.fields; park public.locations;
 existing_game public.game_slots; existing_practice public.practice_slots;
 start_at time; end_at time; start_instant timestamptz; end_instant timestamptz; day_date date; weekday public.day_of_week; scope uuid;
 clock_zone text=season.timezone; result jsonb; record_name text=r->>'name';
BEGIN
 IF org IS DISTINCT FROM season.organization_id OR auth.uid() IS NULL OR NOT public.is_org_admin(org) THEN
   RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(edit) IS DISTINCT FROM 'object' OR edit-ARRAY['line','newId','record']<>'{}' OR
   NOT(edit?&ARRAY['line','newId','record']) OR jsonb_typeof(r) IS DISTINCT FROM 'object' OR
   (edit->>'line') !~ '^[1-9][0-9]{0,5}$' OR (edit->>'line')::int<2 OR
   k IS NULL OR k NOT IN ('location','field','practiceSlot','gameSlot') OR
   num_nonnulls(edit->>'newId',r->>'id')<>1 THEN
   RAISE EXCEPTION 'Review the field template row and its identity.' USING ERRCODE='22023'; END IF;
 target=coalesce(edit->>'newId',r->>'id')::uuid;
 IF adding AND ids?target::text THEN RAISE EXCEPTION 'A new record identity was reused.' USING ERRCODE='22023'; END IF;
 IF k IN ('location','field') THEN
   IF coalesce(length(btrim(record_name)),0) NOT BETWEEN 1 AND 160 OR record_name<>btrim(record_name) THEN
     RAISE EXCEPTION 'Enter a venue or field name of up to 160 characters.' USING ERRCODE='22023'; END IF;
 END IF;
 IF k='location' THEN
   IF r-ARRAY['id','kind','name','lighting_available']<>'{}' OR jsonb_typeof(r->'lighting_available') IS DISTINCT FROM 'boolean' THEN
     RAISE EXCEPTION 'Review the venue name and lighting.' USING ERRCODE='22023'; END IF;
   IF adding THEN
     IF EXISTS(SELECT FROM public.locations l WHERE l.organization_id=org AND lower(btrim(l.name))=lower(record_name)) THEN
       RAISE EXCEPTION 'A venue with this name already exists. Reopen the preview.' USING ERRCODE='22023'; END IF;
     result=public.admin_create_location(org,record_name,NULL,(r->>'lighting_available')::boolean);
     RETURN (result->>'id')::uuid;
   END IF;
   SELECT * INTO STRICT park FROM public.locations l WHERE l.organization_id=org AND l.id=target FOR UPDATE;
   IF record_name IS DISTINCT FROM park.name THEN RAISE EXCEPTION 'Review the original venue name.' USING ERRCODE='22023'; END IF;
   IF park.lighting_available IS DISTINCT FROM (r->>'lighting_available')::boolean AND EXISTS(
      SELECT FROM public.practice_lighting_overrides o JOIN public.practice_slots p ON p.id=o.practice_slot_id AND p.organization_id=o.organization_id
      JOIN public.fields f ON f.id=p.field_id AND f.organization_id=p.organization_id
      WHERE o.organization_id=org AND f.location_id=target AND o.status IN ('requested','approved') AND o.withdrawn_at IS NULL) THEN
     RAISE EXCEPTION 'A lighting arrangement uses this venue. Review it before changing venue lighting.' USING ERRCODE='22023'; END IF;
   UPDATE public.locations SET lighting_available=(r->>'lighting_available')::boolean WHERE id=target AND organization_id=org;
 ELSIF k='field' THEN
   IF r-ARRAY['id','kind','name','location_id','surface_type','size','active','supports_halves','priority_rating','equipment']<>'{}' OR
      coalesce(r->>'equipment','') NOT IN ('game','practice_only') OR jsonb_typeof(r->'supports_halves') IS DISTINCT FROM 'boolean' OR
      coalesce(length(btrim(r->>'size')),0) NOT BETWEEN 1 AND 80 OR coalesce(length(btrim(r->>'surface_type')),0) NOT BETWEEN 1 AND 80 THEN
      RAISE EXCEPTION 'Review the field surface, size, halves and equipment.' USING ERRCODE='22023'; END IF;
   parent_id=coalesce(ids->>(r->>'location_id'),r->>'location_id')::uuid;
   SELECT * INTO STRICT park FROM public.locations l WHERE l.organization_id=org AND l.id=parent_id;
   IF adding THEN
     IF r->'active' IS DISTINCT FROM 'true'::jsonb OR r->'priority_rating' IS DISTINCT FROM '1'::jsonb THEN RAISE EXCEPTION 'A weekly template creates an active field at normal priority.' USING ERRCODE='22023'; END IF;
     IF EXISTS(SELECT FROM public.fields f WHERE f.organization_id=org AND f.location_id=parent_id AND lower(btrim(f.name))=lower(record_name)) THEN
       RAISE EXCEPTION 'A field with this name already exists at the venue.' USING ERRCODE='22023'; END IF;
     result=public.admin_create_field(org,parent_id,record_name,r->>'surface_type',r->>'size',(r->>'supports_halves')::boolean,1,true);
     target=(result->>'id')::uuid;
   ELSE
     SELECT * INTO STRICT found_field FROM public.fields f WHERE f.id=target AND f.organization_id=org FOR UPDATE;
     IF r->'active' IS DISTINCT FROM to_jsonb(found_field.active) OR r->'priority_rating' IS DISTINCT FROM to_jsonb(found_field.priority_rating) OR found_field.location_id<>parent_id OR record_name IS DISTINCT FROM found_field.name OR NOT found_field.active THEN
       RAISE EXCEPTION 'Review the active field at its original venue.' USING ERRCODE='22023'; END IF;
     IF found_field.supports_halves AND NOT (r->>'supports_halves')::boolean AND EXISTS(
       SELECT FROM public.field_subunits u WHERE u.field_id=target AND u.organization_id=org AND u.label<>'Full' AND
       (EXISTS(SELECT FROM public.practice_slots p WHERE p.organization_id=org AND p.field_subunit_id=u.id) OR
        EXISTS(SELECT FROM public.game_slots g WHERE g.organization_id=org AND g.field_subunit_id=u.id))) THEN
       RAISE EXCEPTION 'An availability window uses a half field. Review it first.' USING ERRCODE='22023'; END IF;
     PERFORM public.admin_update_field(org,target,parent_id,record_name,r->>'surface_type',r->>'size',(r->>'supports_halves')::boolean,found_field.priority_rating,found_field.active);
   END IF;
   PERFORM public.admin_set_field_equipment(org,target,r->>'equipment');
 ELSE
   IF r->>'field_subunit_id' IS NOT NULL OR coalesce(r->>'start_time','') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' OR
      coalesce(r->>'end_time','') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' OR r->>'start_time'>=r->>'end_time' OR (adding AND (r->>'capacity')::int IS DISTINCT FROM 1) THEN
      RAISE EXCEPTION 'Review the full-field window and its start and end times.' USING ERRCODE='22023'; END IF;
   parent_id=coalesce(ids->>(r->>'field_id'),r->>'field_id')::uuid;
   SELECT * INTO STRICT found_field FROM public.fields f WHERE f.organization_id=org AND f.id=parent_id AND f.active FOR UPDATE;
   SELECT * INTO STRICT park FROM public.locations l WHERE l.organization_id=org AND l.id=found_field.location_id;
   start_at=(r->>'start_time')::time; end_at=(r->>'end_time')::time; division=(r->>'division_id')::uuid;
   IF division IS NOT NULL AND NOT EXISTS(SELECT FROM public.divisions d WHERE d.id=division AND d.organization_id=org AND d.season_settings_id=season.id) THEN
     RAISE EXCEPTION 'Choose a division within the selected season.' USING ERRCODE='22023'; END IF;
   IF adding THEN
     scope=gen_random_uuid();
     INSERT INTO public.availability_scopes(id,organization_id,origin_season_id,mode) VALUES(scope,org,season.id,'origin');
   END IF;
   IF k='practiceSlot' THEN
     IF r-ARRAY['id','kind','field_id','division_id','field_subunit_id','start_time','end_time','capacity','day_of_week','valid_from','valid_until','label']<>'{}' THEN
       RAISE EXCEPTION 'Unrecognized practice availability column.' USING ERRCODE='22023'; END IF;
     weekday=(r->>'day_of_week')::public.day_of_week;
     IF adding AND num_nonnulls(r->>'valid_from',r->>'valid_until',r->>'label')>0 THEN RAISE EXCEPTION 'A weekly template cannot set dated practice metadata.' USING ERRCODE='22023'; END IF;
     IF weekday IS NULL THEN RAISE EXCEPTION 'Choose a weekday.' USING ERRCODE='22023'; END IF;
     IF EXISTS(SELECT FROM public.practice_slot_conflicts(org,parent_id,NULL,weekday,start_at,end_at,
          greatest(season.season_start,(r->>'valid_from')::date),least(season.season_end,(r->>'valid_until')::date),CASE WHEN adding THEN NULL ELSE target END,0) conflict
        JOIN public.practice_slots p ON p.organization_id=org AND p.id=conflict.slot_id
        WHERE public.availability_scope_allows(org,p.availability_scope_id,season.id,p.division_id IS NOT NULL,p.valid_from,p.valid_until,false)) THEN
       RAISE EXCEPTION 'This window overlaps existing practice availability.' USING ERRCODE='22023'; END IF;
     IF adding THEN
       IF least(found_field.effective_to,park.effective_to)<coalesce(season.season_end,'infinity'::date) THEN
         RAISE EXCEPTION 'The window extends beyond the field or venue retirement.' USING ERRCODE='22023'; END IF;
       INSERT INTO public.practice_slots(organization_id,field_id,division_id,day_of_week,start_time,end_time,capacity,availability_scope_id)
         VALUES(org,parent_id,division,weekday,start_at,end_at,1,scope) RETURNING id INTO target;
     ELSE
       SELECT * INTO STRICT existing_practice FROM public.practice_slots p WHERE p.id=target AND p.organization_id=org FOR UPDATE;
       scope=existing_practice.availability_scope_id;
       IF r->'capacity' IS DISTINCT FROM to_jsonb(existing_practice.capacity) OR
          (r->>'valid_from',r->>'valid_until',r->>'label') IS DISTINCT FROM (existing_practice.valid_from::text,existing_practice.valid_until::text,existing_practice.label) OR
          existing_practice.field_id<>parent_id OR existing_practice.day_of_week<>weekday OR existing_practice.field_subunit_id IS NOT NULL OR
          existing_practice.division_id IS DISTINCT FROM division OR
          EXISTS(SELECT FROM public.practice_assignments a WHERE a.organization_id=org AND (a.slot_id=target OR a.practice_slot_id=target)) OR
          EXISTS(SELECT FROM public.practice_exceptions e WHERE e.organization_id=org AND e.practice_slot_id=target AND e.withdrawn_at IS NULL) OR
          EXISTS(SELECT FROM public.practice_lighting_overrides o WHERE o.organization_id=org AND o.practice_slot_id=target AND o.status IN ('requested','approved') AND o.withdrawn_at IS NULL) THEN
         RAISE EXCEPTION 'Review the booked practice, dated change or lighting arrangement before changing this window.' USING ERRCODE='22023'; END IF;
       UPDATE public.practice_slots p SET start_time=start_at,end_time=end_at WHERE p.organization_id=org AND p.id=target
         RETURNING to_jsonb(p) INTO STRICT result;
       PERFORM public.record_audit_event(org,'settings.updated','practice_slot',target,
         jsonb_build_object('setting','facility.practice_slot','operation','retimed','previous',to_jsonb(existing_practice),'current',result));
     END IF;
   ELSE
     IF r-ARRAY['id','kind','field_id','division_id','field_subunit_id','start_time','end_time','capacity','slot_date','week_index']<>'{}' THEN
       RAISE EXCEPTION 'Unrecognized game availability column.' USING ERRCODE='22023'; END IF;
     day_date=(r->>'slot_date')::date;
     IF day_date IS NULL OR season.season_start IS NULL OR season.season_end IS NULL OR
       day_date NOT BETWEEN season.season_start AND season.season_end OR least(found_field.effective_to,park.effective_to)<day_date OR found_field.equipment='practice_only' THEN
       RAISE EXCEPTION 'Review season dates, field retirement and game equipment for this window.' USING ERRCODE='22023'; END IF;
     start_instant=public.desktop_unique_slot_instant(day_date+start_at,clock_zone);
     end_instant=public.desktop_unique_slot_instant(day_date+end_at,clock_zone);
     IF start_instant IS NULL OR end_instant IS NULL THEN
       RAISE EXCEPTION 'Choose an unambiguous game time in the season time zone.' USING ERRCODE='22023'; END IF;
     IF EXISTS(SELECT FROM public.game_slots g WHERE g.organization_id=org AND g.field_id=parent_id
         AND (adding OR g.id<>target) AND g.slot_date=day_date AND g.start_time<end_at AND start_at<g.end_time
         AND public.availability_scope_allows(org,g.availability_scope_id,season.id,g.division_id IS NOT NULL,g.slot_date,g.slot_date,true)) THEN
       RAISE EXCEPTION 'This game window overlaps existing availability.' USING ERRCODE='22023'; END IF;
     IF adding THEN
       IF r->>'week_index' IS NOT NULL THEN RAISE EXCEPTION 'Review the dated game window before assigning a week.' USING ERRCODE='22023'; END IF;
       INSERT INTO public.game_slots(organization_id,field_id,division_id,slot_date,start_time,end_time,start,"end",capacity,availability_scope_id)
         VALUES(org,parent_id,division,day_date,start_at,end_at,start_instant,end_instant,1,scope) RETURNING id INTO target;
     ELSE
       SELECT * INTO STRICT existing_game FROM public.game_slots g WHERE g.id=target AND g.organization_id=org FOR UPDATE;
       scope=existing_game.availability_scope_id;
       IF r->'capacity' IS DISTINCT FROM to_jsonb(existing_game.capacity) OR (r->>'week_index')::int IS DISTINCT FROM existing_game.week_index OR existing_game.field_id<>parent_id OR existing_game.slot_date IS DISTINCT FROM day_date OR existing_game.field_subunit_id IS NOT NULL OR
         existing_game.division_id IS DISTINCT FROM division OR EXISTS(SELECT FROM public.game_assignments a WHERE a.organization_id=org AND (a.game_slot_id=target OR a.slot_id=target)) THEN
         RAISE EXCEPTION 'A scheduled game or a different field uses this window. Review it before changing availability.' USING ERRCODE='22023'; END IF;
       UPDATE public.game_slots SET start_time=start_at,end_time=end_at,start=start_instant,
         "end"=end_instant WHERE id=target AND organization_id=org;
     END IF;
   END IF;
   IF NOT adding AND NOT EXISTS(SELECT FROM public.availability_scopes sc WHERE sc.organization_id=org AND sc.id=scope AND sc.origin_season_id=season.id AND sc.mode='origin') THEN
     RAISE EXCEPTION 'Review shared availability across its affected seasons before changing the window.' USING ERRCODE='22023'; END IF;
 END IF;
 PERFORM public.record_audit_event(org,'settings.updated',k,target,jsonb_build_object('setting','facility.weekly_import','line',edit->'line','seasonId',season.id,'created',adding));
 RETURN target;
END $body$;
REVOKE ALL ON FUNCTION public.write_weekly_field_row(uuid,public.season_settings,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;


-- Both entry points require the same revision and approved edit set. The
-- preview runs each ordinary writer inside a subtransaction that is rolled
-- back. Confirmation holds organization and affected-row locks until commit.
CREATE FUNCTION public.review_weekly_field_import(p_org uuid,p_season uuid,p_revision text,p_edits jsonb,
 p_operation uuid DEFAULT NULL,p_preview_token text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $body$
DECLARE confirming boolean=p_operation IS NOT NULL; season public.season_settings; previous public.weekly_field_receipts;
 ids jsonb='{}'; blocked jsonb='[]'; v jsonb; target uuid; digest text; result jsonb; current_digest text;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_org_admin(p_org) THEN
   RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
 IF p_revision IS NULL OR p_revision!~'^[0-9a-f]{64}$' OR jsonb_typeof(p_edits) IS DISTINCT FROM 'array' OR
    jsonb_array_length(p_edits) NOT BETWEEN 1 AND 10000 OR octet_length(p_edits::text)>10*1024*1024 OR confirming IS DISTINCT FROM (p_preview_token IS NOT NULL) THEN
   RAISE EXCEPTION 'Reopen a bounded weekly template review.' USING ERRCODE='22023'; END IF;
 digest=encode(sha256(convert_to(jsonb_build_array(auth.uid(),p_org,p_season,p_revision,p_edits)::text,'UTF8')),'hex');
 IF confirming THEN
   IF p_preview_token IS DISTINCT FROM digest THEN RAISE EXCEPTION 'The import changed. Preview it again.' USING ERRCODE='22023'; END IF;
   PERFORM id FROM public.organizations WHERE id=p_org FOR UPDATE;
   SELECT * INTO previous FROM public.weekly_field_receipts WHERE organization_id=p_org AND operation_id=p_operation;
   IF FOUND THEN
     IF (previous.actor_id,previous.season_id,previous.request_digest) IS DISTINCT FROM (auth.uid(),p_season,digest) THEN
       RAISE EXCEPTION 'This confirmation belongs to a different review.' USING ERRCODE='22023'; END IF;
     RETURN previous.receipt;
   END IF;
   -- Existing editors can change independent fields without taking the organization's lock.
   -- Acquire the same rows before comparing the preview version and before checking bookings.
   PERFORM id FROM public.season_settings WHERE organization_id=p_org AND id=p_season FOR UPDATE;
   PERFORM id FROM public.divisions WHERE organization_id=p_org AND season_settings_id=p_season ORDER BY id FOR SHARE;
   PERFORM id FROM public.locations WHERE organization_id=p_org ORDER BY id FOR UPDATE;
   PERFORM id FROM public.fields WHERE organization_id=p_org ORDER BY id FOR UPDATE;
   PERFORM id FROM public.practice_slots WHERE organization_id=p_org ORDER BY id FOR UPDATE;
   PERFORM id FROM public.game_slots WHERE organization_id=p_org ORDER BY id FOR UPDATE;
 END IF;
 SELECT * INTO STRICT season FROM public.season_settings WHERE id=p_season AND organization_id=p_org AND status<>'completed';
 current_digest=public.weekly_field_context(p_org,p_season)->>'revision';
 IF current_digest IS DISTINCT FROM p_revision THEN
   RAISE EXCEPTION 'Another administrator changed the fields or season. Reopen the file and review the current values.' USING ERRCODE='40001'; END IF;
 BEGIN
   FOR v IN SELECT value FROM jsonb_array_elements(p_edits) LOOP
     BEGIN
       target=public.write_weekly_field_row(p_org,season,v,ids);
       IF v->>'newId' IS NOT NULL THEN ids=ids||jsonb_build_object(v->>'newId',target); END IF;
     EXCEPTION WHEN check_violation OR unique_violation OR foreign_key_violation OR invalid_parameter_value OR invalid_text_representation OR no_data_found THEN
       IF confirming THEN RAISE EXCEPTION 'Row %: %',v->>'line',SQLERRM USING ERRCODE='22023'; END IF;
       blocked=blocked||jsonb_build_array(jsonb_build_object('line',(v->>'line')::int,'reason',SQLERRM));
     END;
   END LOOP;
   IF NOT confirming THEN RAISE EXCEPTION USING ERRCODE='P0161', MESSAGE='End of weekly field preview'; END IF;
 EXCEPTION WHEN SQLSTATE 'P0161' THEN NULL;
 END;
 IF NOT confirming THEN
   RETURN jsonb_build_object('revision',p_revision,'previewToken',CASE WHEN jsonb_array_length(blocked)=0 THEN digest END,'blocked',blocked);
 END IF;
 result=jsonb_build_object('revision',public.weekly_field_context(p_org,p_season)->>'revision','applied',jsonb_array_length(p_edits));
 INSERT INTO public.weekly_field_receipts(organization_id,operation_id,actor_id,season_id,request_digest,receipt)
   VALUES(p_org,p_operation,auth.uid(),p_season,digest,result);
 RETURN result;
END $body$;
REVOKE ALL ON FUNCTION public.review_weekly_field_import(uuid,uuid,text,jsonb,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.review_weekly_field_import(uuid,uuid,text,jsonb,uuid,text) TO authenticated;
