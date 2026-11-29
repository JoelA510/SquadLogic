DO $smoke$ BEGIN
  IF has_table_privilege('authenticated','public.desktop_tbd_origins','SELECT,INSERT,UPDATE,DELETE')
    OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_tbd_origins'::regclass)
    OR has_function_privilege('authenticated','public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean)','EXECUTE')
    OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_schedule_reviews'::regclass)
    OR has_table_privilege('authenticated','public.desktop_schedule_reviews','SELECT,INSERT,UPDATE,DELETE')
    OR has_function_privilege('authenticated','public.desktop_transfer_schedule_reviews(uuid,uuid,jsonb,boolean)','EXECUTE')
    OR has_function_privilege('anon','public.desktop_schedule_review_rows(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Scheduling review transfer must remain private to the organization commands'; END IF;
END $smoke$;
