DO $smoke$ BEGIN

  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_valid_registry_batch(jsonb)'::regprocedure) IS DISTINCT FROM '654516ec6de1b01afbc779464e9bf6d0' THEN RAISE EXCEPTION 'Unexpected desktop_valid_registry_batch body'; END IF;

  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_facility_projection(uuid,text,uuid,jsonb)'::regprocedure) IS DISTINCT FROM 'd8cc86c29ee5c507e560ffec541dba1d' THEN RAISE EXCEPTION 'Unexpected desktop_facility_projection body'; END IF;

  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_transfer_facilities(uuid,uuid,jsonb,boolean)'::regprocedure) IS DISTINCT FROM '553b4cb40656700fba5db70a2c113ea5' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_facilities body'; END IF;

  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_review_registry_edit(uuid,uuid,uuid,uuid,jsonb,jsonb)'::regprocedure) IS DISTINCT FROM '44211b2100f2eeb9687a1d984a60ba6a' THEN RAISE EXCEPTION 'Unexpected desktop_review_registry_edit body'; END IF;

  IF NOT EXISTS(SELECT FROM pg_proc WHERE oid='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure AND strpos(prosrc,$feature$PERFORM public.admin_set_field_equipment(p_organization_id,remote_id,item.proposal#>>'{after,data,equipment}')$feature$)>0) THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;

  IF has_function_privilege('anon','public.admin_set_field_equipment(uuid,uuid,text)','execute') THEN RAISE EXCEPTION 'Unexpected anonymous field edit privilege'; END IF;

END $smoke$;
