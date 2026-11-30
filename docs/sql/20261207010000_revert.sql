BEGIN;
DO $change$ DECLARE fn regprocedure='public.desktop_check_registration_graph(uuid,jsonb)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '74183e60c67dc9b56ed1dce7a855bbb2' THEN RAISE EXCEPTION 'Unexpected desktop_check_registration_graph body'; END IF;
  EXECUTE replace(pg_get_functiondef(fn),$part$((p#>>'{receipt,processedRows}')::bigint>(p#>>'{receipt,totalRows}')::bigint AND NOT coalesce(
                 p#>>'{receipt,source}'='hosted' AND p#>>'{receipt,totalRows}'='0'
                 AND p#>'{receipt,outcome,registrationReview,finalize,total_promoted_rows}'=p#>'{receipt,processedRows}',false))$part$,$part$(p#>>'{receipt,processedRows}')::bigint>(p#>>'{receipt,totalRows}')::bigint$part$);
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'c34c979911b7c55bb5f828a2b20adff6' THEN RAISE EXCEPTION 'Unexpected updated desktop_check_registration_graph body'; END IF;
END $change$;
DO $restore$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM 'c906fd412a474fbacc0f2d5454357d91' THEN RAISE EXCEPTION 'Unexpected desktop_registration_valid_batch body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM '4de549cf3cf5f92c0a1d8bf2d44f87b7' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure),'FUNCTION public.desktop_before_web_job_registration_valid_batch(','FUNCTION public.desktop_registration_valid_batch(');
END $restore$;
DROP FUNCTION public.desktop_before_web_job_registration_valid_batch(jsonb);
DO $change$ DECLARE fn regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '5e239a97f4cbeadbf40104ed05330e74' THEN RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body'; END IF;
  stmt=replace(stmt,$part$    IF EXISTS(SELECT FROM public.import_jobs j WHERE j.organization_id=p_organization_id AND public.desktop_hosted_registration_receipt(j) IS NULL) THEN unhandled=array_append(unhandled,'unavailable or unfinished import receipts'); END IF;
    IF cardinality(unhandled)>0$part$,$part$    IF cardinality(unhandled)>0$part$);
  stmt=replace(stmt,$part$      'import_application_records'$part$,$part$      'import_jobs','import_application_records'$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7ae1470a62489784812b74b18da1edb1' THEN RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body'; END IF;
END $change$;
DO $restore$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_core_projection(uuid,uuid)'::regprocedure) IS DISTINCT FROM '230e22bc609595e4ebb23d35a9736a01' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_before_web_job_core_projection(uuid,uuid)'::regprocedure) IS DISTINCT FROM '75b54e76fdb2a4c8afb4d8dff5628742' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_core_projection body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_before_web_job_core_projection(uuid,uuid)'::regprocedure),'FUNCTION public.desktop_before_web_job_core_projection(','FUNCTION public.desktop_core_projection(');
END $restore$;
DROP FUNCTION public.desktop_before_web_job_core_projection(uuid,uuid);
DROP FUNCTION public.desktop_hosted_registration_receipt(public.import_jobs);
DROP FUNCTION public.desktop_valid_registration_review(jsonb);
COMMIT;
