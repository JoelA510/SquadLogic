-- A reviewed local practice series lands in the same calendar used by the hosted
-- planner. The organization adopts the complete portfolio in one transaction.
CREATE FUNCTION public.desktop_practice_series_kind(p jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT coalesce(p->>'kind'='schedule' AND p#>>'{data,entry}'='practice',false)
$fn$;

CREATE FUNCTION public.desktop_transfer_practice_series(p_org uuid,p_family uuid,p_records jsonb,p_write boolean)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE records jsonb; item record; p jsonb; d jsonb; slot jsonb; ss text; received integer=0;
    mapped jsonb; dest uuid; slot_row public.practice_slots%rowtype;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(p_org) THEN
    RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  IF p_family IS NULL OR p_write IS NULL OR jsonb_typeof(p_records) IS DISTINCT FROM 'array' OR jsonb_array_length(p_records)>100000 THEN
    RAISE EXCEPTION 'Review the complete practice transfer' USING ERRCODE='22023'; END IF;
  SELECT jsonb_object_agg(r->>'lineage',r->'content') INTO records FROM jsonb_array_elements(p_records) r;
  IF records->p_family::text->>'kind' IS DISTINCT FROM 'league' THEN RAISE EXCEPTION 'The practices must belong to this league' USING ERRCODE='22023'; END IF;
  IF p_write THEN
    SELECT jsonb_object_agg(lineage::text,local_id::text) INTO mapped FROM public.desktop_record_lineages WHERE organization_id=p_org;
  END IF;
  FOR item IN SELECT key,value FROM jsonb_each(records) WHERE public.desktop_practice_series_kind(value) LOOP
    p=item.value; d=p->'data'; ss=p->>'season'; slot=records->(d->>'slot');
    IF p-ARRAY['kind','season','data']<>'{}' OR d-ARRAY['entry','division','team','slot','firstDate','lastDate','locked']<>'{}'
      OR jsonb_typeof(d->'locked') IS DISTINCT FROM 'boolean'
      OR (SELECT count(*) FROM jsonb_each(d) kv WHERE kv.key IN ('division','team','slot','firstDate','lastDate') AND jsonb_typeof(kv.value)='string')<>5
      OR records->ss->>'kind' IS DISTINCT FROM 'season' OR records->ss->>'league' IS DISTINCT FROM p_family::text
      OR records->(d->>'division')->>'kind' IS DISTINCT FROM 'division' OR records->(d->>'division')->>'season' IS DISTINCT FROM ss
      OR records->(d->>'team')->>'kind' IS DISTINCT FROM 'team' OR records->(d->>'team')->>'division' IS DISTINCT FROM d->>'division'
      OR slot->>'kind' IS DISTINCT FROM 'facility' OR slot#>>'{data,kind}' IS DISTINCT FROM 'practiceSlot'
      OR (slot#>>'{data,division_id}' IS NOT NULL AND slot#>>'{data,division_id}' IS DISTINCT FROM d->>'division')
      OR (slot->>'season' IS DISTINCT FROM ss AND coalesce(slot#>>'{sharing,mode}','origin')<>'organization' AND
        NOT (coalesce(slot#>>'{sharing,mode}','origin')='selected' AND coalesce(slot#>'{sharing,seasonIds}','[]'::jsonb) ? ss))
      OR d->>'firstDate' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR d->>'lastDate' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      OR NOT pg_input_is_valid(d->>'firstDate','date') OR NOT pg_input_is_valid(d->>'lastDate','date') OR d->>'firstDate'>d->>'lastDate'
      OR d->>'firstDate'<slot#>>'{data,valid_from}' OR d->>'lastDate'>slot#>>'{data,valid_until}' THEN
      RAISE EXCEPTION 'A practice needs its original team, division, weekly slot, lock setting and dates inside that slot’s availability.' USING ERRCODE='22023';
    END IF;
    IF p_write THEN
      dest=gen_random_uuid();
      SELECT * INTO STRICT slot_row FROM public.practice_slots WHERE organization_id=p_org AND id=(mapped->>(d->>'slot'))::uuid;
      INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(p_org,'practice_assignments',dest,item.key::uuid);
      INSERT INTO public.practice_assignments(id,organization_id,team_id,slot_id,practice_slot_id,field_id,day_of_week,start_time,end_time,effective_date_range,source,assigned_via)
        VALUES(dest,p_org,(mapped->>(d->>'team'))::uuid,slot_row.id,slot_row.id,slot_row.field_id,slot_row.day_of_week::text,
          slot_row.start_time::text,slot_row.end_time::text,daterange((d->>'firstDate')::date,(d->>'lastDate')::date,'[]'),'manual','manual');
      INSERT INTO public.desktop_practice_locks(organization_id,assignment_id,locked) VALUES(p_org,dest,(d->>'locked')::boolean);
    END IF;
    received=received+1;
  END LOOP;
  RETURN received;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_practice_series_kind(jsonb),public.desktop_transfer_practice_series(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;
