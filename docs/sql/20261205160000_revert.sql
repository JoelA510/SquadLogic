BEGIN;
LOCK TABLE public.desktop_practice_locks IN SHARE MODE;
DO $guard$ BEGIN
  IF EXISTS(SELECT FROM public.desktop_practice_locks) THEN RAISE EXCEPTION 'Preserve transferred practice series and their locks before reverting'; END IF;
END $guard$;
DROP FUNCTION public.desktop_transfer_practice_series(uuid,uuid,jsonb,boolean);
DROP FUNCTION public.desktop_practice_series_kind(jsonb);
COMMIT;
