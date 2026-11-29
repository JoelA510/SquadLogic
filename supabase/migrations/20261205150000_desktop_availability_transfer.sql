-- Preserve the original season, selected grants and physical field section.
CREATE FUNCTION public.desktop_availability_kind(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $function$
 SELECT coalesce((p->>'kind'='facility' AND p#>>'{data,kind}' IN ('gameSlot','practiceSlot','blackout')) OR
   (p->>'kind'='history' AND (p->>'action'='applyAvailabilitySharing' OR (p->>'action'='saveFacility' AND
       p#>>'{changes,after,kind}' IN ('gameSlot','practiceSlot','blackout')))),false);
$function$;

CREATE FUNCTION public.desktop_valid_availability_batch(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $function$
 SELECT extensions.jsonb_matches_schema($schema$
{
  "$schema":"http://json-schema.org/draft-07/schema#", "type":"array","maxItems":100000,
  "items":{"oneOf":[{"$ref":"#/definitions/current"},{"$ref":"#/definitions/saved"},{"$ref":"#/definitions/changed"}]},
  "definitions":{
    "id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},
    "date": {"type":"string","format":"date","pattern":"^\\d{4}-\\d{2}-\\d{2}$"},
    "time": {"type":"string","pattern":"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"},
    "label": {"type":"string","maxLength":160,"minLength":1,"pattern":"^[^\\u0000-\\u001f\\u007f]+$","allOf":[{"pattern":"\\S"}]},
    "row": {"oneOf":[{"$ref":"#/definitions/practice"},{"$ref":"#/definitions/game"},{"$ref":"#/definitions/closure"}]},
    "practice": {"type":"object","properties":{"kind":{"const":"practiceSlot"},"id":{"$ref":"#/definitions/id"},"field_id":{"$ref":"#/definitions/id"},"field_subunit_id":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"division_id":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"start_time":{"$ref":"#/definitions/time"},"end_time":{"$ref":"#/definitions/time"},"capacity":{"type":"integer","minimum":1,"maximum":32767},"day_of_week":{"enum":["mon","tue","wed","thu","fri","sat","sun"]},"valid_from":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]},"valid_until":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]},"label":{"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]}},"required":["kind","id","field_id","field_subunit_id","division_id","start_time","end_time","capacity","day_of_week","valid_from","valid_until"],"additionalProperties":false},
    "game": {"type":"object","properties":{"kind":{"const":"gameSlot"},"id":{"$ref":"#/definitions/id"},"field_id":{"$ref":"#/definitions/id"},"field_subunit_id":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"division_id":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"start_time":{"$ref":"#/definitions/time"},"end_time":{"$ref":"#/definitions/time"},"capacity":{"type":"integer","minimum":1,"maximum":32767},"slot_date":{"$ref":"#/definitions/date"},"week_index":{"anyOf":[{"type":"integer","minimum":1,"maximum":32767},{"type":"null"}]}},"required":["kind","id","field_id","field_subunit_id","division_id","start_time","end_time","capacity","slot_date","week_index"],"additionalProperties":false},
    "closure": {"type":"object","properties":{"kind":{"const":"blackout"},"id":{"$ref":"#/definitions/id"},"scope":{"enum":["location","field"]},"scopeId":{"$ref":"#/definitions/id"},"blackoutFrom":{"$ref":"#/definitions/date"},"blackoutUntil":{"$ref":"#/definitions/date"},"allDay":{"type":"boolean"},"startMinutes":{"anyOf":[{"type":"integer","minimum":0,"maximum":1439},{"type":"null"}]},"endMinutes":{"anyOf":[{"type":"integer","minimum":1,"maximum":1440},{"type":"null"}]},"reason":{"enum":["maintenance","weather","event","permit","closed","other"]},"note":{"anyOf":[{"type":"string","minLength":1,"maxLength":200,"pattern":"^[^\\u0000-\\u001f\\u007f]+$"},{"type":"null"}]}},"required":["kind","id","scope","scopeId","blackoutFrom","blackoutUntil","allDay","startMinutes","endMinutes","reason","note"],"additionalProperties":false},
    "membership": {"type":"object","properties":{"mode":{"enum":["selected","organization"]},"seasons":{"type":"array","items":{"type":"object","properties":{"id":{"$ref":"#/definitions/id"},"name":{"$ref":"#/definitions/label"},"status":{"enum":["draft","active","completed"]}},"required":["id","name","status"],"additionalProperties":false},"maxItems":10000}},"required":["mode","seasons"],"additionalProperties":false},
    "sharing": {"type":"object","properties":{"mode":{"enum":["selected","organization"]},"seasonIds":{"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":10000,"uniqueItems":true}},"required":["mode","seasonIds"],"additionalProperties":false},
    "current": {"type":"object","properties":{"kind":{"const":"facility"},"data":{"$ref":"#/definitions/row"},"season":{"$ref":"#/definitions/id"},"sharing":{"$ref":"#/definitions/sharing"}},"required":["kind","data","season"],"additionalProperties":false},
    "saved": {"type":"object","properties":{"kind":{"const":"history"},"action":{"const":"saveFacility"},"league":{"$ref":"#/definitions/id"},"actor":{"$ref":"#/definitions/id"},"occurred":{"type":"string","format":"date-time","pattern":"^\\d{4}-\\d{2}-\\d{2}T.*(Z|[+-]\\d{2}:\\d{2})$"},"revision":{"type":"integer","minimum":1,"maximum":9007199254740991},"changes":{"type":"object","properties":{"seasonId":{"$ref":"#/definitions/id"},"source":{"const":"admin"},"before":{"anyOf":[{"$ref":"#/definitions/row"},{"type":"null"}]},"after":{"$ref":"#/definitions/row"}},"required":["seasonId","source","before","after"],"additionalProperties":false}},"required":["kind","action","league","actor","occurred","revision","changes"],"additionalProperties":false},
    "changed": {"type":"object","properties":{"kind":{"const":"history"},"action":{"const":"applyAvailabilitySharing"},"league":{"$ref":"#/definitions/id"},"actor":{"$ref":"#/definitions/id"},"occurred":{"type":"string","format":"date-time","pattern":"^\\d{4}-\\d{2}-\\d{2}T.*(Z|[+-]\\d{2}:\\d{2})$"},"revision":{"type":"integer","minimum":1,"maximum":9007199254740991},"changes":{"type":"object","properties":{"action":{"const":"facility.sharing_changed"},"seasonId":{"$ref":"#/definitions/id"},"before":{"$ref":"#/definitions/membership"},"after":{"$ref":"#/definitions/membership"},"previousRecord":{"$ref":"#/definitions/row"},"record":{"$ref":"#/definitions/row"},"affectedSeasons":{"type":"array","items":{"type":"object","properties":{"id":{"$ref":"#/definitions/id"},"name":{"$ref":"#/definitions/label"},"status":{"enum":["draft","active","completed"]},"wasShared":{"type":"boolean"},"willBeShared":{"type":"boolean"},"unavailableReason":{"anyOf":[{"enum":["reserved-division","missing-season-settings","different-time-zone","outside-season-dates"]},{"type":"null"}]}},"required":["id","name","status","wasShared","willBeShared","unavailableReason"],"additionalProperties":false},"maxItems":10000}},"required":["action","seasonId","before","after","previousRecord","record","affectedSeasons"],"additionalProperties":false}},"required":["kind","action","league","actor","occurred","revision","changes"],"additionalProperties":false}
  }
}
$schema$::json,p);
$function$;

-- Current records and every archived before/after image use the same reference and clock checks.
CREATE FUNCTION public.desktop_availability_image_valid(records jsonb,d jsonb,season text)
RETURNS boolean LANGUAGE plpgsql STABLE SET search_path='' AS $function$
DECLARE zone text=records->season#>>'{settings,timeZone}'; note text=d->>'note';
BEGIN
 IF records->season->>'kind' IS DISTINCT FROM 'season' THEN RETURN false; END IF;
 IF d->>'kind'='blackout' THEN
   IF records->(d->>'scopeId')->>'kind' IS DISTINCT FROM 'facility' OR
      records->(d->>'scopeId')#>>'{data,kind}' IS DISTINCT FROM d->>'scope' OR d->>'blackoutFrom'>d->>'blackoutUntil' THEN RETURN false; END IF;
   IF (d->>'allDay')::boolean THEN
      IF (d->>'startMinutes') IS NOT NULL OR (d->>'endMinutes') IS NOT NULL THEN RETURN false; END IF;
   ELSIF d->>'startMinutes' IS NULL OR d->>'endMinutes' IS NULL OR (d->>'startMinutes')::int >= (d->>'endMinutes')::int THEN RETURN false;
   END IF;
   IF note IS NOT NULL AND (btrim(note)='' OR note ~ '[[:cntrl:]]' OR
      note ~* '[A-Z0-9._%+-]+@[A-Z0-9.-]+|[A-Z][A-Z0-9+.-]*://|\m[A-Z0-9-]+\.(com|net|org|edu|gov|io|co|us|uk|info|biz)\M|[0-9]{5,}|(\([0-9]{3}\)|\m[0-9]{3})[ .-]?[0-9]{3}[ .-]?[0-9]{4}\M' OR
      EXISTS (SELECT FROM regexp_split_to_table(note,'[^A-Za-z.]+') token WHERE token ~ '([A-Za-z]\.){2,}' AND lower(token) NOT IN ('a.m.','p.m.','e.g.','i.e.','etc.','u.s.','no.')) OR
      EXISTS (SELECT FROM regexp_split_to_table(note,'') c WHERE ascii(c)>127 AND c ~ '[[:alpha:]]')) THEN RETURN false; END IF;
   RETURN true;
 END IF;
 IF records->(d->>'field_id')->>'kind' IS DISTINCT FROM 'facility' OR records->(d->>'field_id')#>>'{data,kind}' IS DISTINCT FROM 'field' OR
   (d->>'field_subunit_id' IS NOT NULL AND (records->(d->>'field_subunit_id')->>'kind' IS DISTINCT FROM 'subfield' OR
    records->(d->>'field_subunit_id')->>'field' IS DISTINCT FROM d->>'field_id')) OR
   (d->>'division_id' IS NOT NULL AND NOT public.desktop_registration_ref(records,d->>'division_id','division',season)) OR
   d->>'start_time'>=d->>'end_time' THEN RETURN false; END IF;
 IF d->>'kind'='practiceSlot' THEN RETURN coalesce(d->>'valid_from'<=d->>'valid_until',true); END IF;
 IF zone IS NULL OR NOT EXISTS(SELECT FROM pg_timezone_names WHERE name=zone) THEN RETURN false; END IF;
 RETURN public.desktop_unique_slot_instant((d->>'slot_date')::date+(d->>'start_time')::time,zone) <
        public.desktop_unique_slot_instant((d->>'slot_date')::date+(d->>'end_time')::time,zone);
END;
$function$;

DO $check$ BEGIN
 IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_availability_projection(uuid,text,uuid,jsonb)'))
    IS DISTINCT FROM md5(' SELECT p_current ') THEN RAISE EXCEPTION 'Unexpected availability projection'; END IF;
END $check$;
CREATE OR REPLACE FUNCTION public.desktop_availability_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $function$
DECLARE scope uuid; section uuid; lighting_season uuid; calendar public.availability_scopes%rowtype; seasons jsonb; result jsonb=p_current;
BEGIN
 CASE p_relation
  WHEN 'practice_lighting_overrides' THEN
    SELECT public.desktop_record_lineage(p_org,'season_settings',o.origin_season_id) INTO lighting_season FROM public.practice_lighting_overrides o
      WHERE o.organization_id=p_org AND o.id=p_id;
    IF lighting_season IS NULL THEN RETURN result; END IF;
    RETURN jsonb_set(jsonb_set(result,'{season}',to_jsonb(lighting_season)),'{data,originSeasonId}',to_jsonb(lighting_season));
  WHEN 'game_slots' THEN SELECT availability_scope_id,field_subunit_id INTO scope,section FROM public.game_slots WHERE organization_id=p_org AND id=p_id;
    result=jsonb_set(result,'{data,field_subunit_id}',coalesce(to_jsonb(public.desktop_record_lineage(p_org,'field_subunits',section)),'null'::jsonb));
  WHEN 'practice_slots' THEN SELECT availability_scope_id INTO scope FROM public.practice_slots WHERE organization_id=p_org AND id=p_id;
  WHEN 'field_blackouts' THEN SELECT availability_scope_id INTO scope FROM public.field_blackouts WHERE organization_id=p_org AND id=p_id;
  ELSE RETURN result;
 END CASE;
 IF scope IS NULL THEN RETURN result; END IF;
 SELECT * INTO STRICT calendar FROM public.availability_scopes WHERE organization_id=p_org AND id=scope;
 result=jsonb_set(result-'sharing','{season}',to_jsonb(public.desktop_record_lineage(p_org,'season_settings',calendar.origin_season_id)));
 IF calendar.mode='origin' THEN RETURN result; END IF;
 IF calendar.mode='selected' THEN
   SELECT jsonb_agg(s.id ORDER BY s.id) INTO seasons FROM (
      SELECT public.desktop_record_lineage(p_org,'season_settings',calendar.origin_season_id) AS id
      UNION SELECT public.desktop_record_lineage(p_org,'season_settings',m.season_id) FROM public.availability_scope_seasons m
        WHERE m.scope_id=scope AND m.organization_id=p_org) s;
 ELSE seasons='[]'; END IF;
 RETURN result||jsonb_build_object('sharing',jsonb_build_object('mode',calendar.mode,'seasonIds',seasons));
END;
$function$;


CREATE FUNCTION public.desktop_transfer_availability(p_org uuid,p_family uuid,p_records jsonb,p_write boolean) RETURNS integer
LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $function$
DECLARE actor uuid=auth.uid(); records jsonb; batch jsonb; item record; p jsonb; d jsonb; c jsonb; img jsonb;
    resource jsonb; season text; base_season text; mode text; ids jsonb; relation text;
    dest uuid; scope uuid; ss uuid; zone text; n integer;
BEGIN
 IF actor IS NULL OR NOT public.is_org_admin(p_org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
 IF p_family IS NULL OR p_write IS NULL OR jsonb_typeof(p_records) IS DISTINCT FROM 'array' OR jsonb_array_length(p_records)>100000 THEN
   RAISE EXCEPTION 'Review a complete availability transfer' USING ERRCODE='22023'; END IF;
 SELECT jsonb_object_agg(r->>'lineage',r->'content'),jsonb_agg(r->'content') FILTER (WHERE public.desktop_availability_kind(r->'content'))
    INTO records,batch FROM jsonb_array_elements(p_records) r;
 IF records->p_family::text->>'kind' IS DISTINCT FROM 'league' THEN RAISE EXCEPTION 'The availability must belong to this league' USING ERRCODE='22023'; END IF;
 IF batch IS NULL THEN RETURN 0; END IF;
 IF NOT public.desktop_valid_availability_batch(batch) THEN RAISE EXCEPTION 'A slot, closure or its history contains an unsupported field or value.' USING ERRCODE='22023'; END IF;
 n=jsonb_array_length(batch);
 FOR item IN SELECT * FROM jsonb_each(records) WHERE public.desktop_availability_kind(value) LOOP
   p=item.value; d=p->'data'; c=p->'changes';
   IF p->>'kind'='facility' THEN
     season=p->>'season'; mode=coalesce(p#>>'{sharing,mode}','origin');
     IF d->>'id' IS DISTINCT FROM item.key OR records->season->>'league' IS DISTINCT FROM p_family::text OR
        public.desktop_availability_image_valid(records,d,season) IS NOT TRUE THEN
       RAISE EXCEPTION 'Check the slot or closure’s season, ground, local times and facility note.' USING ERRCODE='22023'; END IF;
     IF mode='organization' AND p#>'{sharing,seasonIds}'<>'[]'::jsonb OR mode='selected' AND
        (NOT(p#>'{sharing,seasonIds}' ? season) OR jsonb_array_length(p#>'{sharing,seasonIds}')<2 OR EXISTS(
         SELECT FROM jsonb_array_elements_text(p#>'{sharing,seasonIds}') m(id)
         WHERE records->m.id->>'kind' IS DISTINCT FROM 'season' OR records->m.id->>'league' IS DISTINCT FROM p_family::text)) THEN
       RAISE EXCEPTION 'Choose existing league seasons including the original season of this availability.' USING ERRCODE='22023'; END IF;
   ELSE
     season=c->>'seasonId';
     IF p->>'league' IS DISTINCT FROM p_family::text OR records->season->>'kind' IS DISTINCT FROM 'season' OR records->season->>'league' IS DISTINCT FROM p_family::text THEN
        RAISE EXCEPTION 'Availability history must belong to this league and season.' USING ERRCODE='22023'; END IF;
     resource=records->coalesce(c#>>'{record,id}',c#>>'{after,id}');
     base_season=resource->>'season';
     IF resource->>'kind' IS DISTINCT FROM 'facility' OR base_season IS NULL THEN RAISE EXCEPTION 'Availability history needs its original resource.' USING ERRCODE='22023'; END IF;
     FOR img IN SELECT v FROM (VALUES(c->'previousRecord'),(c->'record'),(CASE WHEN p->>'action'='saveFacility' THEN c->'before' END),
       (CASE WHEN p->>'action'='saveFacility' THEN c->'after' END)) a(v) WHERE jsonb_typeof(v)='object' LOOP
       IF img->>'id' IS DISTINCT FROM resource#>>'{data,id}' OR img->>'kind' IS DISTINCT FROM resource#>>'{data,kind}' OR
          public.desktop_availability_image_valid(records,img,base_season) IS NOT TRUE THEN RAISE EXCEPTION 'A historical availability image has inconsistent ground, time or identity.' USING ERRCODE='22023'; END IF;
     END LOOP;
     IF p->>'action'='applyAvailabilitySharing' AND EXISTS(
       SELECT FROM (VALUES(c#>'{before,seasons}'),(c#>'{after,seasons}'),(c->'affectedSeasons')) sets(v)
       WHERE EXISTS(SELECT FROM jsonb_array_elements(v) a(m) WHERE records->(m->>'id')->>'kind' IS DISTINCT FROM 'season' OR records->(m->>'id')->>'league' IS DISTINCT FROM p_family::text)
         OR jsonb_array_length(v)<>(SELECT count(DISTINCT m->>'id') FROM jsonb_array_elements(v) a(m))) THEN
       RAISE EXCEPTION 'The sharing history names an unknown or repeated season.' USING ERRCODE='22023'; END IF;
   END IF;
 END LOOP;
 IF NOT p_write THEN RETURN n; END IF;
 PERFORM id FROM public.organizations WHERE id=p_org FOR UPDATE;
 IF NOT EXISTS(SELECT FROM public.desktop_league_lineages WHERE organization_id=p_org AND family_id=p_family AND adopted) OR
    EXISTS(SELECT FROM public.practice_slots WHERE organization_id=p_org) OR EXISTS(SELECT FROM public.game_slots WHERE organization_id=p_org) OR
    EXISTS(SELECT FROM public.field_blackouts WHERE organization_id=p_org) THEN
   RAISE EXCEPTION 'The destination already has field availability. Review its changes before transferring.' USING ERRCODE='40001'; END IF;
 INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage)
 SELECT p_org,CASE x.value#>>'{data,kind}' WHEN 'gameSlot' THEN 'game_slots' WHEN 'practiceSlot' THEN 'practice_slots' ELSE 'field_blackouts' END,
   gen_random_uuid(),x.key::uuid FROM jsonb_each(records) x WHERE x.value->>'kind'='facility' AND public.desktop_availability_kind(x.value);
 SELECT jsonb_object_agg(lineage::text,to_jsonb(local_id)) INTO ids FROM public.desktop_record_lineages WHERE organization_id=p_org;
 FOR item IN SELECT * FROM jsonb_each(records) WHERE public.desktop_availability_kind(value) ORDER BY key LOOP
   p=item.value; d=p->'data';
   IF p->>'kind'='history' THEN INSERT INTO public.desktop_imported_history(organization_id,id,content,accepted_by) VALUES(p_org,item.key::uuid,p,actor); CONTINUE; END IF;
   season=p->>'season'; ss=(ids->>season)::uuid; zone=records->season#>>'{settings,timeZone}'; dest=(ids->>item.key)::uuid;
   mode=coalesce(p#>>'{sharing,mode}','origin'); scope=gen_random_uuid();
   INSERT INTO public.availability_scopes(id,organization_id,origin_season_id,mode) VALUES(scope,p_org,ss,mode);
   IF mode='selected' THEN
     INSERT INTO public.availability_scope_seasons(scope_id,organization_id,season_id)
     SELECT scope,p_org,(ids->>m.id)::uuid FROM jsonb_array_elements_text(p#>'{sharing,seasonIds}') m(id) WHERE m.id<>season;
   END IF;
   CASE d->>'kind'
     WHEN 'practiceSlot' THEN
       relation='practice_slots';
       INSERT INTO public.practice_slots(id,organization_id,field_id,field_subunit_id,division_id,day_of_week,start_time,end_time,capacity,valid_from,valid_until,label,availability_scope_id)
       VALUES(dest,p_org,(ids->>(d->>'field_id'))::uuid,(ids->>(d->>'field_subunit_id'))::uuid,(ids->>(d->>'division_id'))::uuid,
         (d->>'day_of_week')::public.day_of_week,(d->>'start_time')::time,(d->>'end_time')::time,(d->>'capacity')::int2,(d->>'valid_from')::date,(d->>'valid_until')::date,d->>'label',scope);
       IF d->'label'='null'::jsonb THEN INSERT INTO public.desktop_facility_null_fields VALUES(p_org,relation,dest,ARRAY['label']); END IF;
     WHEN 'gameSlot' THEN
       relation='game_slots';
       INSERT INTO public.game_slots(id,organization_id,field_id,field_subunit_id,division_id,slot_date,start_time,end_time,start,"end",week_index,capacity,availability_scope_id)
       VALUES(dest,p_org,(ids->>(d->>'field_id'))::uuid,(ids->>(d->>'field_subunit_id'))::uuid,(ids->>(d->>'division_id'))::uuid,(d->>'slot_date')::date,
         (d->>'start_time')::time,(d->>'end_time')::time,public.desktop_unique_slot_instant((d->>'slot_date')::date+(d->>'start_time')::time,zone),
         public.desktop_unique_slot_instant((d->>'slot_date')::date+(d->>'end_time')::time,zone),(d->>'week_index')::int2,(d->>'capacity')::int2,scope);
     WHEN 'blackout' THEN
       relation='field_blackouts';
       INSERT INTO public.field_blackouts(id,organization_id,location_id,field_id,blackout_from,blackout_until,start_minutes,end_minutes,reason,note,created_by,availability_scope_id)
       VALUES(dest,p_org,CASE WHEN d->>'scope'='location' THEN (ids->>(d->>'scopeId'))::uuid END,CASE WHEN d->>'scope'='field' THEN (ids->>(d->>'scopeId'))::uuid END,
         (d->>'blackoutFrom')::date,(d->>'blackoutUntil')::date,(d->>'startMinutes')::int,(d->>'endMinutes')::int,d->>'reason',d->>'note',actor,scope);
   END CASE;
   INSERT INTO public.desktop_availability_origins(organization_id,relation_name,local_id,season_id) VALUES(p_org,relation,dest,ss);
 END LOOP;
 RETURN n;
END;
$function$;
REVOKE ALL ON FUNCTION public.desktop_transfer_availability(uuid,uuid,jsonb,boolean),public.desktop_availability_kind(jsonb),
  public.desktop_valid_availability_batch(jsonb),public.desktop_availability_image_valid(jsonb,jsonb,text) FROM PUBLIC,anon,authenticated,service_role;
