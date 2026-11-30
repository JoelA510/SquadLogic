DO $smoke$ BEGIN
  IF NOT has_function_privilege('authenticated','public.admin_update_coach(uuid,jsonb)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.admin_update_practice_series(uuid,jsonb)','EXECUTE')
    OR has_function_privilege('anon','public.admin_update_coach(uuid,jsonb)','EXECUTE')
    OR has_function_privilege('anon','public.admin_update_practice_series(uuid,jsonb)','EXECUTE')
    OR has_function_privilege('authenticated','public.desktop_apply_coach_sync(uuid,uuid,jsonb,jsonb)','EXECUTE')
    OR has_function_privilege('authenticated','public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb)','EXECUTE')
    OR has_function_privilege('authenticated','public.desktop_apply_practice_sync(uuid,uuid,jsonb,jsonb)','EXECUTE')
    OR has_function_privilege('authenticated','public.desktop_valid_sync_practice_batch(jsonb)','EXECUTE')
    OR NOT EXISTS(SELECT FROM public.audit_actions WHERE action='coach.updated') THEN
    RAISE EXCEPTION 'The season edit writers must be signed-in and admin-scoped, and their sync wrappers private';
  END IF;
  -- The reviewed sync functions must actually carry the new branches, not just the new helpers.
  IF position('desktop_practice_sync_patch' IN
      (SELECT prosrc FROM pg_proc WHERE oid='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure))=0
    OR position('desktop_apply_practice_sync' IN
      (SELECT prosrc FROM pg_proc WHERE oid='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure))=0 THEN
    RAISE EXCEPTION 'The reviewed transfer does not route the season edits through their writers';
  END IF;
END $smoke$;
