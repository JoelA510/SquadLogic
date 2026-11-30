DO $smoke$ BEGIN
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_current_permit_digests'::regclass)
    OR has_table_privilege('authenticated','public.desktop_current_permit_digests','INSERT')
    OR has_function_privilege('anon','public.desktop_read_snapshot_permit(uuid,uuid,text)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.desktop_permit_files_to_verify(uuid)','EXECUTE') THEN
   RAISE EXCEPTION 'Unexpected current permit file privileges';
 END IF;
END $smoke$;
