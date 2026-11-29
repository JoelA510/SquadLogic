DO $smoke$
DECLARE expected text[] := ARRAY['organization_snapshot','reviewed_apply','version_restore'];
BEGIN
 IF NOT has_function_privilege('anon','public.desktop_sync_capabilities()','EXECUTE')
   OR NOT has_function_privilege('authenticated','public.desktop_sync_capabilities()','EXECUTE')
   OR NOT ((public.desktop_sync_capabilities()->'capabilities') ?& expected) THEN
    RAISE EXCEPTION 'The desktop connection probe is unavailable or its required workflows are incomplete.';
 END IF;
END $smoke$;
