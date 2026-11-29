BEGIN;
DO $revert$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_tbd_supported(uuid)'::regprocedure) IS DISTINCT FROM '551535d94082db29a93c5edade48c3b9' THEN RAISE EXCEPTION 'Unexpected public.desktop_tbd_supported(uuid) body'; END IF;
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_prior_tbd_supported(uuid)'::regprocedure) IS DISTINCT FROM '99d35c0a334bbb11aa97c6e06613ffc1' THEN RAISE EXCEPTION 'Unexpected public.desktop_prior_tbd_supported(uuid) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_prior_tbd_supported(uuid)'::regprocedure),'FUNCTION public.desktop_prior_tbd_supported(','FUNCTION public.desktop_tbd_supported(');
END $revert$;
DROP FUNCTION public.desktop_prior_tbd_supported(uuid);
DO $revert$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_tbd_items(uuid)'::regprocedure) IS DISTINCT FROM '788951e1341d4162fe561993e971ba7e' THEN RAISE EXCEPTION 'Unexpected public.desktop_tbd_items(uuid) body'; END IF;
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_prior_tbd_items(uuid)'::regprocedure) IS DISTINCT FROM 'abfaf335d7d729b01f2ec4e694216deb' THEN RAISE EXCEPTION 'Unexpected public.desktop_prior_tbd_items(uuid) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_prior_tbd_items(uuid)'::regprocedure),'FUNCTION public.desktop_prior_tbd_items(','FUNCTION public.desktop_tbd_items(');
END $revert$;
DROP FUNCTION public.desktop_prior_tbd_items(uuid);
DO $revert$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean)'::regprocedure) IS DISTINCT FROM '882a0fefa586c3488b1fe1d7f6066b85' THEN RAISE EXCEPTION 'Unexpected public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean) body'; END IF;
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_prior_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean)'::regprocedure) IS DISTINCT FROM '83d6755929f993c2cb8aa4e20ed21249' THEN RAISE EXCEPTION 'Unexpected public.desktop_prior_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_prior_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean)'::regprocedure),'FUNCTION public.desktop_prior_transfer_tbd(','FUNCTION public.desktop_transfer_tbd(');
END $revert$;
DROP FUNCTION public.desktop_prior_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean);
DO $revert$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_valid_schedule_review_batch(jsonb)'::regprocedure) IS DISTINCT FROM 'a1e310d50632ac24a6919bace3dfab93' THEN RAISE EXCEPTION 'Unexpected public.desktop_valid_schedule_review_batch(jsonb) body'; END IF;
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_prior_valid_schedule_review_batch(jsonb)'::regprocedure) IS DISTINCT FROM 'ec71ae6fd00b82f24090921cb71e3fad' THEN RAISE EXCEPTION 'Unexpected public.desktop_prior_valid_schedule_review_batch(jsonb) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_prior_valid_schedule_review_batch(jsonb)'::regprocedure),'FUNCTION public.desktop_prior_valid_schedule_review_batch(','FUNCTION public.desktop_valid_schedule_review_batch(');
END $revert$;
DROP FUNCTION public.desktop_prior_valid_schedule_review_batch(jsonb);
DO $revert$ BEGIN
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_check_schedule_frame(jsonb,text,text,jsonb)'::regprocedure) IS DISTINCT FROM '476f9b203f3df702d8f18f7bbfc6f836' THEN RAISE EXCEPTION 'Unexpected public.desktop_check_schedule_frame(jsonb,text,text,jsonb) body'; END IF;
IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_prior_check_schedule_frame(jsonb,text,text,jsonb)'::regprocedure) IS DISTINCT FROM 'f5e30cd4fcd6192b9d90a43c075665db' THEN RAISE EXCEPTION 'Unexpected public.desktop_prior_check_schedule_frame(jsonb,text,text,jsonb) body'; END IF;
EXECUTE replace(pg_get_functiondef('public.desktop_prior_check_schedule_frame(jsonb,text,text,jsonb)'::regprocedure),'FUNCTION public.desktop_prior_check_schedule_frame(','FUNCTION public.desktop_check_schedule_frame(');
END $revert$;
DROP FUNCTION public.desktop_prior_check_schedule_frame(jsonb,text,text,jsonb);
DROP FUNCTION public.desktop_valid_tbd_detail(text,jsonb);
COMMIT;
