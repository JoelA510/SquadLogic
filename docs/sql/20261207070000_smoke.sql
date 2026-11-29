DO $smoke$ BEGIN
  IF has_function_privilege('authenticated','public.desktop_apply_player_sync(uuid,uuid,jsonb,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected player sync privilege'; END IF;
END $smoke$;
