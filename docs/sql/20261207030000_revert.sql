BEGIN;
DO $undo$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM 'fc833e87dbc236ce8ddad9762660b77e' THEN RAISE EXCEPTION 'Unexpected practice scheduler function body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_before_practice_report(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM '4af81ccd071c3894f13e9836f8dc8bb6' THEN RAISE EXCEPTION 'Unexpected practice scheduler function body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_run_before_practice_report(public.scheduler_runs)'::regprocedure),'FUNCTION public.desktop_run_before_practice_report(','FUNCTION public.desktop_run_receipt(');
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM '4af81ccd071c3894f13e9836f8dc8bb6' THEN RAISE EXCEPTION 'Unexpected practice scheduler function body'; END IF;
END $undo$;
DROP FUNCTION public.desktop_run_before_practice_report(public.scheduler_runs),public.desktop_practice_report_ids(uuid,jsonb,text[]),public.desktop_valid_practice_report(jsonb);
COMMIT;
