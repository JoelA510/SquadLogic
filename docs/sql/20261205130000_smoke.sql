DO $smoke$
DECLARE sig text; role_name text;
BEGIN
 FOREACH sig IN ARRAY ARRAY['public.desktop_facility_projection(uuid,text,uuid,jsonb)','public.desktop_valid_registry_batch(jsonb)',
    'public.desktop_transfer_facilities(uuid,uuid,jsonb,boolean)','public.desktop_facility_kind(jsonb)'] LOOP
    IF to_regprocedure(sig) IS NULL THEN RAISE EXCEPTION 'Facility transfer helper missing: %',sig; END IF;
    FOREACH role_name IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
       IF has_function_privilege(role_name,sig,'EXECUTE') THEN RAISE EXCEPTION 'Facility helper has a direct grant: %',sig; END IF;
    END LOOP;
 END LOOP;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_facility_null_fields'::regclass)
    OR has_table_privilege('authenticated','public.desktop_facility_null_fields','SELECT,INSERT,UPDATE,DELETE') THEN
    RAISE EXCEPTION 'Expected private facility metadata'; END IF;
END $smoke$;
