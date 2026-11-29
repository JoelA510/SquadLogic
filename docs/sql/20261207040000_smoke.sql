DO $smoke$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM '13dd2acc62a1e638b8de4930b3eb790b' THEN RAISE EXCEPTION 'Unexpected team scheduler function body'; END IF;
  IF has_function_privilege('authenticated','public.desktop_team_report_value(uuid,jsonb,jsonb,jsonb)','EXECUTE')
    OR has_function_privilege('anon','public.desktop_team_report_schema()','EXECUTE') THEN RAISE EXCEPTION 'Unexpected roster report permissions'; END IF;
END $smoke$;
