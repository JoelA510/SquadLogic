BEGIN;
LOCK TABLE public.desktop_schedule_reviews,public.desktop_tbd_origins,public.desktop_imported_history IN SHARE MODE;
DO $guard$ BEGIN
  IF EXISTS(SELECT FROM public.desktop_schedule_reviews) OR EXISTS(SELECT FROM public.desktop_tbd_origins) OR EXISTS(
    SELECT FROM public.desktop_imported_history WHERE public.desktop_schedule_review_kind(content)) THEN
    RAISE EXCEPTION 'Export the original scheduling reviews and their history before reverting'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.desktop_schedule_review_rows(p_org uuid)
RETURNS TABLE(relation_name text,host_id uuid,content jsonb,edited_at timestamptz)
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT NULL::text,NULL::uuid,NULL::jsonb,NULL::timestamptz WHERE false $fn$;
DROP FUNCTION public.desktop_transfer_schedule_reviews(uuid,uuid,jsonb,boolean);
DROP FUNCTION public.desktop_check_schedule_frame(jsonb,text,text,jsonb);
DROP FUNCTION public.desktop_valid_schedule_review_batch(jsonb);
DROP FUNCTION public.desktop_schedule_review_kind(jsonb);
CREATE OR REPLACE FUNCTION public.desktop_tbd_supported(p_org uuid) RETURNS boolean
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT NOT EXISTS(SELECT FROM public.schedule_tbd WHERE organization_id=p_org) $fn$;
DROP TRIGGER capture_desktop_tbd_group ON public.schedule_tbd;
DROP FUNCTION public.desktop_touch_tbd_group();
DROP FUNCTION public.desktop_tbd_items(uuid);
DROP FUNCTION public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean);
DROP TABLE public.desktop_tbd_origins;
DROP TABLE public.desktop_schedule_reviews;
COMMIT;
