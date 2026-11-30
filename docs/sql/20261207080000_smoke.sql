DO $smoke$ BEGIN
  IF has_function_privilege('anon','public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])','EXECUTE')
    OR has_function_privilege('authenticated','public.desktop_valid_game_record(jsonb,uuid)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected game sync access'; END IF;
END $smoke$;
