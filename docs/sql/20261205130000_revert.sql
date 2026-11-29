BEGIN;
LOCK TABLE public.desktop_facility_null_fields,public.desktop_record_lineages IN SHARE MODE;
DO $guard$ BEGIN
 IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_facility_projection(uuid,text,uuid,jsonb)'))
    IS DISTINCT FROM '4f50676badff0a75b08d6fca45dd1786' THEN RAISE EXCEPTION 'Unexpected facility projection. Review the rollback.'; END IF;
 IF EXISTS (SELECT FROM public.desktop_record_lineages WHERE relation_name IN ('locations','fields','field_subunits'))
    OR EXISTS (SELECT FROM public.desktop_facility_null_fields) THEN
    RAISE EXCEPTION 'Preserve the original facility metadata and identity mappings before reverting.'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.desktop_facility_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT p_current $fn$;
DROP FUNCTION public.desktop_transfer_facilities(uuid,uuid,jsonb,boolean),public.desktop_valid_registry_batch(jsonb),public.desktop_facility_kind(jsonb);
DROP TABLE public.desktop_facility_null_fields;
COMMIT;
