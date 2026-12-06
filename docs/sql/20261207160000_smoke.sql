DO $smoke$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_registration_kind(jsonb)'::regprocedure) IS DISTINCT FROM '7d5ba9ed95ab27ead08c8fc1f4dd57cd' THEN RAISE EXCEPTION 'Unexpected desktop_registration_kind body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM 'af196bf153bf9e826a77e0c9232abae5' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_registration_history_graph(jsonb,jsonb)'::regprocedure) IS DISTINCT FROM '458b07042767ca0496b659a474354a15' THEN RAISE EXCEPTION 'Unexpected desktop_registration_history_graph body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_player_sync_patch(jsonb,jsonb)'::regprocedure) IS DISTINCT FROM 'd5588f5063990c6755609cdeda599918' THEN RAISE EXCEPTION 'Unexpected desktop_player_sync_patch body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_apply_player_sync(uuid,uuid,jsonb,jsonb)'::regprocedure) IS DISTINCT FROM '39880df71abca6adb5f38073f9c26a56' THEN RAISE EXCEPTION 'Unexpected desktop_apply_player_sync body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure) IS DISTINCT FROM '7cf61b2fa1c46e6dec84557c9791cbeb' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure) IS DISTINCT FROM '95940b9c9b0e9b6dc76aac1cfca1729f' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  IF has_function_privilege('authenticated','public.desktop_apply_player_sync(uuid,uuid,jsonb,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected player sync privilege'; END IF;
END $smoke$;
