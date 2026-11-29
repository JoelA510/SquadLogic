DO $smoke$ BEGIN
  IF has_function_privilege('authenticated','public.desktop_transfer_evaluations(uuid,uuid,jsonb,boolean)','EXECUTE')
    OR has_table_privilege('authenticated','public.desktop_evaluation_origins','SELECT')
    OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_evaluation_origins'::regclass)
    OR public.desktop_valid_evaluation_outcome('{"notes":"unrecognized"}') THEN RAISE EXCEPTION 'Unexpected shared evaluation transfer contract'; END IF;
END $smoke$;
