BEGIN;
DO $restore$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM 'c906fd412a474fbacc0f2d5454357d91' THEN RAISE EXCEPTION 'Unexpected desktop_registration_valid_batch body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM '4de549cf3cf5f92c0a1d8bf2d44f87b7' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure),'FUNCTION public.desktop_before_web_job_registration_valid_batch(','FUNCTION public.desktop_registration_valid_batch(');
END $restore$;
DROP FUNCTION public.desktop_before_web_job_registration_valid_batch(jsonb);
DO $restore$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_begin_organization_snapshot(uuid)'::regprocedure) IS DISTINCT FROM '5e239a97f4cbeadbf40104ed05330e74' THEN RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_before_web_job_begin_organization_snapshot(uuid)'::regprocedure) IS DISTINCT FROM '7ae1470a62489784812b74b18da1edb1' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_begin_organization_snapshot body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_before_web_job_begin_organization_snapshot(uuid)'::regprocedure),'FUNCTION public.desktop_before_web_job_begin_organization_snapshot(','FUNCTION public.desktop_begin_organization_snapshot(');
END $restore$;
DROP FUNCTION public.desktop_before_web_job_begin_organization_snapshot(uuid);
DO $restore$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_core_projection(uuid,uuid)'::regprocedure) IS DISTINCT FROM '230e22bc609595e4ebb23d35a9736a01' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_before_web_job_core_projection(uuid,uuid)'::regprocedure) IS DISTINCT FROM '75b54e76fdb2a4c8afb4d8dff5628742' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_core_projection body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_before_web_job_core_projection(uuid,uuid)'::regprocedure),'FUNCTION public.desktop_before_web_job_core_projection(','FUNCTION public.desktop_core_projection(');
END $restore$;
DROP FUNCTION public.desktop_before_web_job_core_projection(uuid,uuid);
DROP FUNCTION public.desktop_hosted_registration_receipt(public.import_jobs);
DROP FUNCTION public.desktop_valid_registration_review(jsonb);
COMMIT;
