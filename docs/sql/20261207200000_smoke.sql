DO $smoke$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM '9d47eb4e77685480689d67bcf5913abe' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_registration_projection(uuid,text,uuid,jsonb)'::regprocedure) IS DISTINCT FROM '3acea0124e795f806d055d6c37c7add7' THEN RAISE EXCEPTION 'Unexpected desktop_registration_projection body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean)'::regprocedure) IS DISTINCT FROM '89ff36ba6f4809733528cedb6e0d9c25' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_registrations body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_division_sync_patch(jsonb,jsonb)'::regprocedure) IS DISTINCT FROM 'd56be65d496dd72e7cf0e23d28668d4c' THEN RAISE EXCEPTION 'Unexpected desktop_division_sync_patch body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb)'::regprocedure) IS DISTINCT FROM 'de0207ebb54891b9afb4c0bb21f0e579' THEN RAISE EXCEPTION 'Unexpected desktop_apply_division_sync body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure) IS DISTINCT FROM '5f6d25321f1dc2dd91bdb47e27baa3ae' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  IF has_function_privilege('authenticated','public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected division sync privilege'; END IF;
END $smoke$;
