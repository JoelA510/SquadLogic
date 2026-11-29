-- Transfer the facility register into the same relations used by Field Management.
-- The source can distinguish an optional null from a field absent in an older file.
CREATE TABLE public.desktop_facility_null_fields (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    relation_name text NOT NULL CHECK (relation_name IN ('locations','fields','practice_slots')),
    local_id uuid NOT NULL, field_names text[] NOT NULL CHECK (
      (relation_name='practice_slots' AND field_names=ARRAY['label']) OR
      (relation_name IN ('locations','fields') AND field_names <@ ARRAY['address','effective_to','max_age'])),
    PRIMARY KEY (organization_id,relation_name,local_id)
);
ALTER TABLE public.desktop_facility_null_fields ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_facility_null_fields FROM PUBLIC,anon,authenticated,service_role;
DO $guard$ BEGIN
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_facility_projection(uuid,text,uuid,jsonb)'))
      IS DISTINCT FROM md5(' SELECT p_current ') THEN RAISE EXCEPTION 'Unexpected facility projection hook'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.desktop_facility_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $fn$
 SELECT coalesce((SELECT jsonb_set(p_current,'{data}',
     (SELECT jsonb_object_agg(k,'null'::jsonb) FROM unnest(n.field_names) k) || (p_current->'data'))
     FROM public.desktop_facility_null_fields n WHERE n.organization_id=p_org AND n.relation_name=p_relation AND n.local_id=p_id),p_current)
$fn$;

CREATE FUNCTION public.desktop_facility_kind(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
 SELECT coalesce(p->>'kind'='subfield' OR
     (p->>'kind'='facility' AND p#>>'{data,kind}' IN ('location','field')) OR
     (p->>'kind'='history' AND (p->>'action'='setSubfieldEnd' OR
       (p->>'action'='saveFacility' AND p#>>'{changes,after,kind}' IN ('location','field')))),false)
$fn$;
CREATE FUNCTION public.desktop_valid_registry_batch(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
 SELECT extensions.jsonb_matches_schema($schema$
{
  "$schema": "http://json-schema.org/draft-07/schema#", "type": "array", "maxItems": 100000,
  "items": {"oneOf":[{"$ref":"#/definitions/facility"},{"$ref":"#/definitions/subfield"},{"$ref":"#/definitions/history"}]},
  "definitions": {
    "id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},
    "date": {"type":"string","format":"date","pattern":"^\\d{4}-\\d{2}-\\d{2}$"},
    "location": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"location"},"id":{"$ref":"#/definitions/id"},"name":{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^\\u0000-\\u001f\\u007f]+$","allOf":[{"pattern":"\\S"}]},"lighting_available":{"type":["boolean","null"]},"latitude":{"anyOf":[{"type":"number","minimum":-90,"maximum":90},{"type":"null"}]},"longitude":{"anyOf":[{"type":"number","minimum":-180,"maximum":180},{"type":"null"}]},"address":{"anyOf":[{"type":"string","minLength":1,"maxLength":500,"pattern":"^[^\\u0000-\\u001f\\u007f]+$","allOf":[{"pattern":"\\S"}]},{"type":"null"}]},"effective_to":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]}},"required":["kind","id","name","lighting_available","latitude","longitude"],"allOf":[{"if":{"properties":{"latitude":{"type":"null"}}},"then":{"properties":{"longitude":{"type":"null"}}},"else":{"properties":{"longitude":{"type":"number"}}}}]},
    "field": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"field"},"id":{"$ref":"#/definitions/id"},"name":{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^\\u0000-\\u001f\\u007f]+$","allOf":[{"pattern":"\\S"}]},"location_id":{"$ref":"#/definitions/id"},"supports_halves":{"type":"boolean"},"surface_type":{"anyOf":[{"type":"string","minLength":1,"maxLength":80,"pattern":"^[^\\u0000-\\u001f\\u007f]+$","allOf":[{"pattern":"\\S"}]},{"type":"null"}]},"size":{"anyOf":[{"type":"string","minLength":1,"maxLength":80,"pattern":"^[^\\u0000-\\u001f\\u007f]+$","allOf":[{"pattern":"\\S"}]},{"type":"null"}]},"priority_rating":{"type":"integer","minimum":1,"maximum":2147483647},"active":{"type":"boolean"},"max_age":{"anyOf":[{"type":"string","minLength":1,"maxLength":80,"pattern":"^[^\\u0000-\\u001f\\u007f]+$","allOf":[{"pattern":"\\S"}]},{"type":"null"}]},"effective_to":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]}},"required":["kind","id","name","location_id","supports_halves","surface_type","size","priority_rating","active"]},
    "row": {"oneOf":[{"$ref":"#/definitions/location"},{"$ref":"#/definitions/field"}]},
    "subfield": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"subfield"},"field":{"$ref":"#/definitions/id"},"label":{"enum":["Full","Half A","Half B"]},"active":{"type":"boolean"},"effectiveTo":{"$ref":"#/definitions/date"}},"required":["kind","field","label","active"]},
    "facility": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"facility"},"data":{"$ref":"#/definitions/row"},"season":{"type":"null"}},"required":["kind","data","season"]},
    "sectionImage": {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/definitions/id"},"field_id":{"$ref":"#/definitions/id"},"label":{"enum":["Full","Half A","Half B"]},"active":{"type":"boolean"},"effective_to":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]}},"required":["id","field_id","label","active"]},
    "history": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"history"},"action":{"enum":["saveFacility","setSubfieldEnd"]},"league":{"$ref":"#/definitions/id"},"actor":{"$ref":"#/definitions/id"},"occurred":{"type":"string","format":"date-time","pattern":"^\\d{4}-\\d{2}-\\d{2}T.*(Z|[+-]\\d{2}:\\d{2})$"},"revision":{"type":"integer","minimum":1,"maximum":9007199254740991},"changes":{"type":"object"}},"required":["kind","action","league","actor","occurred","revision","changes"],"allOf":[{"if":{"properties":{"action":{"const":"saveFacility"}}},"then":{"properties":{"changes":{"type":"object","additionalProperties":false,"properties":{"seasonId":{"$ref":"#/definitions/id"},"source":{"const":"admin"},"before":{"anyOf":[{"$ref":"#/definitions/row"},{"type":"null"}]},"after":{"$ref":"#/definitions/row"}},"required":["seasonId","source","before","after"]}}},"else":{"properties":{"changes":{"type":"object","additionalProperties":false,"properties":{"seasonId":{"$ref":"#/definitions/id"},"source":{"const":"admin"},"before":{"$ref":"#/definitions/sectionImage"},"after":{"$ref":"#/definitions/sectionImage"}},"required":["seasonId","source","before","after"]}}}}]}
  }
}
$schema$::json,p)
$fn$;

CREATE FUNCTION public.desktop_transfer_facilities(p_org uuid,p_family uuid,p_records jsonb,p_write boolean)
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $fn$
DECLARE actor uuid=auth.uid(); records jsonb; batch jsonb; n integer; entry record; p jsonb; d jsonb; c jsonb; v jsonb;
  ids jsonb; dest uuid; relation_name text; nulls text[]; actual jsonb;
BEGIN
 IF actor IS NULL OR NOT public.is_org_admin(p_org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
 IF p_family IS NULL OR p_write IS NULL OR jsonb_typeof(p_records) IS DISTINCT FROM 'array' OR jsonb_array_length(p_records)>100000 THEN
    RAISE EXCEPTION 'Review a complete facility transfer' USING ERRCODE='22023'; END IF;
 SELECT jsonb_object_agg(r->>'lineage',r->'content'),jsonb_agg(r->'content') FILTER (WHERE public.desktop_facility_kind(r->'content'))
    INTO records,batch FROM jsonb_array_elements(p_records) r;
 IF records->p_family::text->>'kind' IS DISTINCT FROM 'league' THEN RAISE EXCEPTION 'A facility transfer must name its league' USING ERRCODE='22023'; END IF;
 IF batch IS NULL THEN RETURN 0; END IF;
 IF NOT public.desktop_valid_registry_batch(batch) THEN RAISE EXCEPTION 'The facility transfer includes an invalid field or history image' USING ERRCODE='22023'; END IF;
 n=jsonb_array_length(batch);
 FOR entry IN SELECT key,value FROM jsonb_each(records) x WHERE public.desktop_facility_kind(x.value) LOOP
    p=entry.value; d=p->'data'; c=p->'changes';
    IF p->>'kind'='facility' THEN
      IF d->>'id' IS DISTINCT FROM entry.key OR
         (d->>'kind'='field' AND (records->(d->>'location_id')->>'kind' IS DISTINCT FROM 'facility'
            OR records->(d->>'location_id')#>>'{data,kind}' IS DISTINCT FROM 'location')) THEN
         RAISE EXCEPTION 'A field or venue has an inconsistent identity or parent' USING ERRCODE='22023'; END IF;
    ELSIF p->>'kind'='subfield' THEN
      actual=records->(p->>'field')->'data';
      IF records->(p->>'field')->>'kind' IS DISTINCT FROM 'facility' OR actual->>'kind' IS DISTINCT FROM 'field' OR (p->>'active')::boolean IS DISTINCT FROM
         (p->>'label'='Full' OR (actual->>'supports_halves')::boolean) THEN
         RAISE EXCEPTION 'A field section has an inconsistent parent or activity setting' USING ERRCODE='22023'; END IF;
    ELSE
      IF p->>'league' IS DISTINCT FROM p_family::text OR records->(c->>'seasonId')->>'kind' IS DISTINCT FROM 'season' THEN
         RAISE EXCEPTION 'Facility history must refer to its league and season' USING ERRCODE='22023'; END IF;
      IF p->>'action'='setSubfieldEnd' THEN
        v=c->'after'; actual=records->(v->>'id');
        IF actual->>'kind' IS DISTINCT FROM 'subfield' OR (v-'effective_to') IS DISTINCT FROM ((c->'before')-'effective_to')
           OR actual->>'field' IS DISTINCT FROM v->>'field_id' OR actual->>'label' IS DISTINCT FROM v->>'label' THEN
           RAISE EXCEPTION 'The section retirement history names different ground' USING ERRCODE='22023'; END IF;
      ELSE
        FOR v IN SELECT value FROM jsonb_array_elements(jsonb_build_array(c->'before',c->'after')) WHERE value<>'null' LOOP
          IF v->>'id' IS DISTINCT FROM c#>>'{after,id}' OR records->(v->>'id')->>'kind' IS DISTINCT FROM 'facility'
             OR records->(v->>'id')#>>'{data,kind}' IS DISTINCT FROM v->>'kind' OR (v->>'kind'='field' AND
             (records->(v->>'location_id')->>'kind' IS DISTINCT FROM 'facility' OR records->(v->>'location_id')#>>'{data,kind}' IS DISTINCT FROM 'location')) THEN
             RAISE EXCEPTION 'The venue or field history names unavailable ground' USING ERRCODE='22023'; END IF;
        END LOOP;
      END IF;
    END IF;
 END LOOP;
 IF EXISTS (SELECT FROM jsonb_array_elements(batch) x WHERE x->>'kind'='subfield' GROUP BY x->>'field',x->>'label' HAVING count(*)>1) THEN
    RAISE EXCEPTION 'A field contains duplicate sections' USING ERRCODE='22023'; END IF;
 IF NOT p_write THEN RETURN n; END IF;
 PERFORM id FROM public.organizations WHERE id=p_org FOR UPDATE;
 IF NOT EXISTS(SELECT FROM public.desktop_league_lineages WHERE organization_id=p_org AND family_id=p_family AND adopted)
   OR EXISTS (SELECT FROM public.locations WHERE organization_id=p_org) OR EXISTS (SELECT FROM public.fields WHERE organization_id=p_org) THEN
    RAISE EXCEPTION 'Initial facility transfer requires an empty destination register' USING ERRCODE='40001'; END IF;
 INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage)
 SELECT p_org,CASE WHEN x.value->>'kind'='subfield' THEN 'field_subunits' WHEN x.value#>>'{data,kind}'='location' THEN 'locations' ELSE 'fields' END,
    gen_random_uuid(),x.key::uuid FROM jsonb_each(records) x WHERE public.desktop_facility_kind(x.value) AND x.value->>'kind'<>'history';
 SELECT jsonb_object_agg(lineage::text,to_jsonb(local_id)) INTO ids FROM public.desktop_record_lineages WHERE organization_id=p_org;
 FOR entry IN SELECT key,value FROM jsonb_each(records) x WHERE public.desktop_facility_kind(x.value)
    ORDER BY CASE x.value#>>'{data,kind}' WHEN 'location' THEN 0 WHEN 'field' THEN 1 ELSE 2 END, x.key LOOP
    p=entry.value; d=p->'data'; dest=(ids->>entry.key)::uuid;
    CASE p->>'kind'
      WHEN 'facility' THEN
        IF d->>'kind'='location' THEN
          relation_name='locations';
          INSERT INTO public.locations(id,organization_id,name,lighting_available,latitude,longitude,address,effective_to)
             VALUES(dest,p_org,d->>'name',(d->>'lighting_available')::boolean,(d->>'latitude')::numeric,(d->>'longitude')::numeric,d->>'address',(d->>'effective_to')::date);
        ELSE
          relation_name='fields';
          INSERT INTO public.fields(id,organization_id,location_id,name,surface_type,size,supports_halves,max_age,priority_rating,active,effective_to)
             VALUES(dest,p_org,(ids->>(d->>'location_id'))::uuid,d->>'name',d->>'surface_type',d->>'size',(d->>'supports_halves')::boolean,
             d->>'max_age',(d->>'priority_rating')::integer,(d->>'active')::boolean,(d->>'effective_to')::date);
        END IF;
        SELECT array_agg(k) INTO nulls FROM unnest(ARRAY['address','effective_to','max_age']) k WHERE d->k='null'::jsonb;
        IF nulls IS NOT NULL THEN INSERT INTO public.desktop_facility_null_fields VALUES(p_org,relation_name,dest,nulls); END IF;
      WHEN 'subfield' THEN
        INSERT INTO public.field_subunits(id,organization_id,field_id,label,effective_to)
           VALUES(dest,p_org,(ids->>(p->>'field'))::uuid,p->>'label',(p->>'effectiveTo')::date);
      WHEN 'history' THEN INSERT INTO public.desktop_imported_history(organization_id,id,content,accepted_by) VALUES(p_org,entry.key::uuid,p,actor);
    END CASE;
 END LOOP;
 RETURN n;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_facility_kind(jsonb),public.desktop_valid_registry_batch(jsonb),
    public.desktop_transfer_facilities(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;
