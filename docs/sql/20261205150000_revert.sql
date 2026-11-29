BEGIN;
LOCK TABLE public.availability_scopes,public.desktop_imported_history IN SHARE MODE;
DO $check$
BEGIN
  IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_availability_projection(uuid,text,uuid,jsonb)'))
    IS DISTINCT FROM '582e091688698ec4e62d5485168b8a65' THEN RAISE EXCEPTION 'Unexpected availability projection before rollback'; END IF;
  IF EXISTS(SELECT FROM public.availability_scopes) OR EXISTS (
    SELECT FROM public.desktop_imported_history WHERE public.desktop_availability_kind(content)
  ) THEN
    RAISE EXCEPTION 'A league has saved availability or sharing history. Export and review it before reverting the availability transfer.';
  END IF;
END $check$;
CREATE OR REPLACE FUNCTION public.desktop_availability_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT p_current $fn$;
DROP FUNCTION public.desktop_transfer_availability(uuid,uuid,jsonb,boolean);
DROP FUNCTION public.desktop_availability_image_valid(jsonb,jsonb,text),public.desktop_valid_availability_batch(jsonb),public.desktop_availability_kind(jsonb);
COMMIT;
