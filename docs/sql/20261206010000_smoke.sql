DO $smoke$ BEGIN
 IF NOT has_function_privilege('authenticated','public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])','EXECUTE')
  OR NOT has_function_privilege('authenticated','public.desktop_create_transfer_destination(uuid,text,text,text)','EXECUTE')
  OR has_function_privilege('anon','public.desktop_create_transfer_destination(uuid,text,text,text)','EXECUTE')
  OR has_table_privilege('authenticated','public.desktop_destination_receipts','SELECT')
  OR has_function_privilege('anon','public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)','EXECUTE')
  OR has_table_privilege('authenticated','public.desktop_sync_reviews','SELECT')
  OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_sync_reviews'::regclass) THEN
    RAISE EXCEPTION 'Reviewed transfers require the signed-in, organization-scoped RPCs'; END IF;
END $smoke$;
