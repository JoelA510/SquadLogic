DO $smoke$ BEGIN
  IF to_regprocedure('public.desktop_transfer_practice_series(uuid,uuid,jsonb,boolean)') IS NULL
     OR has_function_privilege('authenticated','public.desktop_transfer_practice_series(uuid,uuid,jsonb,boolean)','EXECUTE')
     OR has_table_privilege('authenticated','public.desktop_practice_locks','SELECT,INSERT,UPDATE,DELETE') THEN
    RAISE EXCEPTION 'Reviewed organization transfer must mediate practice adoption'; END IF;
END $smoke$;
