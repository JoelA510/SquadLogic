DO $smoke$
BEGIN
  IF NOT has_function_privilege('authenticated','public.desktop_begin_organization_snapshot(uuid)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_begin_organization_snapshot(uuid)','EXECUTE')
     OR has_function_privilege('authenticated','public.desktop_core_projection(uuid,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected facility permit snapshot grants';
  END IF;
END $smoke$;
