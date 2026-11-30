DO $smoke$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=coalesce(
    to_regprocedure('public.desktop_run_before_team_report(public.scheduler_runs)'),
    'public.desktop_run_receipt(public.scheduler_runs)'::regprocedure)) IS DISTINCT FROM '6e35a311fb31f17a6bd5d91b83ccc741' THEN RAISE EXCEPTION 'Unexpected practice scheduler function body'; END IF;
  IF has_function_privilege('authenticated','public.desktop_practice_report_ids(uuid,jsonb,text[])','EXECUTE')
    OR has_function_privilege('anon','public.desktop_valid_practice_report(jsonb)','EXECUTE')
    OR public.desktop_valid_practice_report('{}') THEN RAISE EXCEPTION 'Unexpected practice scheduler report contract'; END IF;
END $smoke$;
