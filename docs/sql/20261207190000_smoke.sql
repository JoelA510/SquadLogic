DO $smoke$ BEGIN
 IF to_regprocedure('public.desktop_receive_weekly_fields(uuid,uuid,jsonb,boolean)') IS NULL
    OR has_function_privilege('authenticated','public.desktop_receive_weekly_fields(uuid,uuid,jsonb,boolean)','execute')
    OR has_function_privilege('anon','public.desktop_new_weekly_fields(uuid,uuid,jsonb)','execute')
    OR has_function_privilege('authenticated','public.desktop_receive_weekly_edit(uuid,uuid,uuid,uuid,jsonb,boolean,jsonb)','execute')
    OR has_function_privilege('authenticated','public.desktop_receive_weekly_shape(uuid,uuid,uuid,jsonb,boolean)','execute')
    OR has_function_privilege('anon','public.desktop_weekly_shape_batch(jsonb)','execute')
    OR (SELECT position('desktop_receive_weekly_fields' IN prosrc)=0 FROM pg_proc WHERE oid='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure)
    OR (SELECT position('desktop_receive_weekly_fields' IN prosrc)=0 FROM pg_proc WHERE oid='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure) THEN
    RAISE EXCEPTION 'Unexpected weekly field sync configuration'; END IF;
END $smoke$;
