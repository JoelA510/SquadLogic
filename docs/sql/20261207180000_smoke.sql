DO $smoke$ BEGIN
 IF NOT has_function_privilege('authenticated','public.review_weekly_field_import(uuid,uuid,text,jsonb,uuid,text)','execute') OR
    has_function_privilege('anon','public.weekly_field_context(uuid,uuid)','execute') OR
    has_function_privilege('authenticated','public.write_weekly_field_row(uuid,public.season_settings,jsonb,jsonb)','execute') OR
    has_table_privilege('authenticated','public.weekly_field_receipts','insert') OR
    NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.weekly_field_receipts'::regclass) THEN
    RAISE EXCEPTION 'Unexpected weekly field import privileges'; END IF;
END $smoke$;
