-- A legacy field has unspecified equipment. The weekly template records the
-- administrator's explicit answer; every game-slot writer observes it.
ALTER TABLE public.fields ADD COLUMN equipment text CHECK (equipment IN ('game','practice_only'));

CREATE FUNCTION public.check_field_game_equipment() RETURNS trigger
LANGUAGE plpgsql SET search_path='' AS $fn$
BEGIN
  IF TG_TABLE_NAME='fields' THEN
    IF NEW.equipment='practice_only' AND EXISTS(SELECT FROM public.game_slots g
      WHERE g.organization_id=NEW.organization_id AND g.field_id=NEW.id) THEN
      RAISE EXCEPTION 'Review existing game availability before selecting practice-only equipment.' USING ERRCODE='23514';
    END IF;
  ELSE
    PERFORM f.id FROM public.fields f WHERE f.organization_id=NEW.organization_id AND f.id=NEW.field_id FOR UPDATE;
    IF EXISTS(SELECT FROM public.fields f WHERE f.organization_id=NEW.organization_id AND f.id=NEW.field_id AND f.equipment='practice_only') THEN
      RAISE EXCEPTION 'Choose a field with game equipment for game availability.' USING ERRCODE='23514';
    END IF;
  END IF;
  RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION public.check_field_game_equipment() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER fields_check_game_equipment BEFORE UPDATE OF equipment ON public.fields
  FOR EACH ROW WHEN (OLD.equipment IS DISTINCT FROM NEW.equipment) EXECUTE FUNCTION public.check_field_game_equipment();
CREATE TRIGGER game_slots_check_field_equipment BEFORE INSERT OR UPDATE OF field_id,organization_id ON public.game_slots
  FOR EACH ROW EXECUTE FUNCTION public.check_field_game_equipment();

CREATE FUNCTION public.admin_set_field_equipment(p_organization_id uuid,p_field_id uuid,p_equipment text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE prior text;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
    RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  IF p_equipment IS NULL OR p_equipment NOT IN ('game','practice_only') THEN
    RAISE EXCEPTION 'Choose game equipment or practice only.' USING ERRCODE='22023'; END IF;
  SELECT equipment INTO STRICT prior FROM public.fields WHERE organization_id=p_organization_id AND id=p_field_id FOR UPDATE;
  IF prior IS DISTINCT FROM p_equipment THEN
    UPDATE public.fields SET equipment=p_equipment WHERE organization_id=p_organization_id AND id=p_field_id;
    PERFORM public.record_audit_event(p_organization_id,'settings.updated','field',p_field_id,jsonb_build_object('setting','facility.field.equipment','before',prior,'after',p_equipment));
  END IF;
END $fn$;
REVOKE ALL ON FUNCTION public.admin_set_field_equipment(uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_set_field_equipment(uuid,uuid,text) TO authenticated;

DO $change$ DECLARE fn regprocedure='public.desktop_valid_registry_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '0dcb7842a1cccfd2318467e223f99a9d' THEN RAISE EXCEPTION 'Unexpected desktop_valid_registry_batch body'; END IF;
  stmt=replace(stmt,$part$"supports_halves":{"type":"boolean"}$part$,$part$"equipment":{"enum":["game","practice_only"]},"supports_halves":{"type":"boolean"}$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '654516ec6de1b01afbc779464e9bf6d0' THEN RAISE EXCEPTION 'Unexpected updated desktop_valid_registry_batch body'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_facility_projection(uuid,text,uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '4f50676badff0a75b08d6fca45dd1786' THEN RAISE EXCEPTION 'Unexpected desktop_facility_projection body'; END IF;
  stmt=replace(stmt,$part$SELECT coalesce((SELECT jsonb_set(p_current,'{data}',
     (SELECT jsonb_object_agg(k,'null'::jsonb) FROM unnest(n.field_names) k) || (p_current->'data'))
     FROM public.desktop_facility_null_fields n WHERE n.organization_id=p_org AND n.relation_name=p_relation AND n.local_id=p_id),p_current)$part$,$part$ SELECT CASE WHEN p_relation='fields' AND f.equipment IS NOT NULL
   THEN jsonb_set(projected.content,'{data,equipment}',to_jsonb(f.equipment))
   ELSE projected.content END
 FROM (SELECT coalesce((SELECT jsonb_set(p_current,'{data}',
     (SELECT jsonb_object_agg(k,'null'::jsonb) FROM unnest(n.field_names) k) || (p_current->'data'))
     FROM public.desktop_facility_null_fields n WHERE n.organization_id=p_org AND n.relation_name=p_relation AND n.local_id=p_id),p_current) AS content) projected
 LEFT JOIN public.fields f ON p_relation='fields' AND f.organization_id=p_org AND f.id=p_id$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd8cc86c29ee5c507e560ffec541dba1d' THEN RAISE EXCEPTION 'Unexpected updated desktop_facility_projection body'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_transfer_facilities(uuid,uuid,jsonb,boolean)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'e57dc3200cb9a5b0b8f87e8b2057b45c' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_facilities body'; END IF;
  stmt=replace(stmt,$part$max_age,priority_rating,active,effective_to)$part$,$part$max_age,priority_rating,active,effective_to,equipment)$part$);
  stmt=replace(stmt,$part$(d->>'priority_rating')::integer,(d->>'active')::boolean,(d->>'effective_to')::date);$part$,$part$(d->>'priority_rating')::integer,(d->>'active')::boolean,(d->>'effective_to')::date,d->>'equipment');$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '553b4cb40656700fba5db70a2c113ea5' THEN RAISE EXCEPTION 'Unexpected updated desktop_transfer_facilities body'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_review_registry_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '36776e5425fb667e63b7e1775091d31c' THEN RAISE EXCEPTION 'Unexpected desktop_review_registry_edit body'; END IF;
  stmt=replace(stmt,$part$public.desktop_image_without(image,ARRAY['name']) IS DISTINCT FROM public.desktop_image_without(current_image->'data',ARRAY['name'])$part$,$part$public.desktop_image_without(image,ARRAY['name','equipment']) IS DISTINCT FROM public.desktop_image_without(current_image->'data',ARRAY['name','equipment'])
         OR (current_image#>>'{data,equipment}' IS NOT NULL AND image->>'equipment' IS NULL)$part$);
  stmt=replace(stmt,$part$public.desktop_image_without(proposal#>'{changes,after}',ARRAY['name'])
            IS DISTINCT FROM public.desktop_image_without(proposal#>'{changes,before}',ARRAY['name'])$part$,$part$public.desktop_image_without(proposal#>'{changes,after}',ARRAY['name','equipment'])
            IS DISTINCT FROM public.desktop_image_without(proposal#>'{changes,before}',ARRAY['name','equipment'])$part$);
  stmt=replace(stmt,$part$         OR btrim(image->>'name') IS DISTINCT FROM image->>'name' THEN RETURN false; END IF;$part$,$part$         OR btrim(image->>'name') IS DISTINCT FROM image->>'name' THEN RETURN false; END IF;
      IF image->>'equipment'='practice_only' AND EXISTS(
        SELECT FROM public.fields f JOIN public.game_slots g ON g.field_id=f.id AND g.organization_id=f.organization_id
        WHERE f.organization_id=org AND public.desktop_record_lineage(org,'fields',f.id)=resource_id) THEN RETURN false; END IF;$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '44211b2100f2eeb9687a1d984a60ba6a' THEN RAISE EXCEPTION 'Unexpected updated desktop_review_registry_edit body'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '95940b9c9b0e9b6dc76aac1cfca1729f' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$                  (item.proposal#>>'{after,data,active}')::boolean);
            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='gameSlot' THEN$part$,$part$                  (item.proposal#>>'{after,data,active}')::boolean);
                IF item.proposal#>'{before,data,equipment}' IS DISTINCT FROM item.proposal#>'{after,data,equipment}' THEN
                    PERFORM public.admin_set_field_equipment(p_organization_id,remote_id,item.proposal#>>'{after,data,equipment}');
                END IF;
            ELSIF decision->>'kind'='facility' AND decision->>'action'='update' AND item.proposal#>>'{after,data,kind}'='gameSlot' THEN$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '13cdb8dea99be7a5a367a09a34729dd5' THEN RAISE EXCEPTION 'Unexpected updated desktop_apply_organization_changes body'; END IF;
END $change$;
