BEGIN;
DO $undo$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM '13dd2acc62a1e638b8de4930b3eb790b' THEN RAISE EXCEPTION 'Unexpected team scheduler function body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_before_team_report(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM 'fc833e87dbc236ce8ddad9762660b77e' THEN RAISE EXCEPTION 'Unexpected team scheduler function body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_run_before_team_report(public.scheduler_runs)'::regprocedure),'FUNCTION public.desktop_run_before_team_report(','FUNCTION public.desktop_run_receipt(');
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM 'fc833e87dbc236ce8ddad9762660b77e' THEN RAISE EXCEPTION 'Unexpected team scheduler function body'; END IF;
END $undo$;
DROP FUNCTION public.desktop_run_before_team_report(public.scheduler_runs),public.desktop_team_report_value(uuid,jsonb,jsonb,jsonb),public.desktop_team_report_schema();
COMMIT;
