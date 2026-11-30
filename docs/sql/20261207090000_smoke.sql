DO $smoke$ BEGIN
  IF to_regprocedure('public.desktop_review_closure_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)') IS NULL OR
     has_function_privilege('authenticated','public.desktop_review_closure_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)','EXECUTE') OR
     has_function_privilege('authenticated','public.desktop_add_reviewed_closure(uuid,uuid,jsonb)','EXECUTE') OR
     has_function_privilege('anon','public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected closure review access'; END IF;
END $smoke$;
