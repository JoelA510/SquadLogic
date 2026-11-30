DO $smoke$ BEGIN
  -- The reviewers are internal; the three ordinary operations this migration
  -- adds are the administrator's, like every other admin_ function, and are
  -- closed to an anonymous caller.
  IF to_regprocedure('public.desktop_review_registry_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)') IS NULL OR
     to_regprocedure('public.desktop_review_slot_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)') IS NULL OR
     has_function_privilege('authenticated','public.desktop_review_registry_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)','EXECUTE') OR
     has_function_privilege('authenticated','public.desktop_review_slot_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)','EXECUTE') OR
     has_function_privilege('authenticated','public.desktop_registry_edit_kind(jsonb)','EXECUTE') OR
     has_function_privilege('authenticated','public.desktop_slot_edit_kind(jsonb)','EXECUTE') OR
     has_function_privilege('authenticated','public.desktop_image_without(jsonb,text[])','EXECUTE') OR
     NOT has_function_privilege('authenticated','public.admin_update_location(uuid,uuid,text)','EXECUTE') OR
     NOT has_function_privilege('authenticated','public.admin_update_practice_slot(uuid,uuid,time,time)','EXECUTE') OR
     NOT has_function_privilege('authenticated','public.admin_update_game_slot_capacity(uuid,uuid,smallint)','EXECUTE') OR
     has_function_privilege('anon','public.admin_update_location(uuid,uuid,text)','EXECUTE') OR
     has_function_privilege('anon','public.admin_update_practice_slot(uuid,uuid,time,time)','EXECUTE') OR
     has_function_privilege('anon','public.admin_update_game_slot_capacity(uuid,uuid,smallint)','EXECUTE') OR
     has_function_privilege('anon','public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected facility edit access'; END IF;
  -- Each ordinary operation audits what it changed.
  IF NOT EXISTS (SELECT FROM pg_proc WHERE oid='public.admin_update_location(uuid,uuid,text)'::regprocedure
      AND prosrc LIKE '%record_audit_event%')
     OR NOT EXISTS (SELECT FROM pg_proc WHERE oid='public.admin_update_practice_slot(uuid,uuid,time,time)'::regprocedure
      AND prosrc LIKE '%record_audit_event%')
     OR NOT EXISTS (SELECT FROM pg_proc WHERE oid='public.admin_update_game_slot_capacity(uuid,uuid,smallint)'::regprocedure
      AND prosrc LIKE '%record_audit_event%') THEN
    RAISE EXCEPTION 'A facility edit operation does not audit its change'; END IF;
  -- And the reviewed paths reach them.
  IF NOT EXISTS (SELECT FROM pg_proc WHERE oid='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure
      AND prosrc LIKE '%desktop_review_registry_edit%' AND prosrc LIKE '%desktop_review_slot_edit%')
     OR NOT EXISTS (SELECT FROM pg_proc WHERE oid='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure
      AND prosrc LIKE '%admin_update_location%' AND prosrc LIKE '%admin_update_practice_slot%'
      AND prosrc LIKE '%admin_update_game_slot_capacity%' AND prosrc LIKE '%admin_retire_field_subunit%') THEN
    RAISE EXCEPTION 'The reviewed facility edit branches are missing'; END IF;
END $smoke$;
