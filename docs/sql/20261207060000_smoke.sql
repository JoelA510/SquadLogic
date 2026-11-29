DO $smoke$ BEGIN
  IF has_table_privilege('authenticated','public.desktop_hosted_run_origins','SELECT') OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_hosted_run_origins'::regclass)
    OR has_function_privilege('anon','public.desktop_transfer_hosted_runs(uuid,uuid,jsonb,boolean)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected scheduler transfer access'; END IF;
END $smoke$;
