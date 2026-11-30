DO $smoke$ BEGIN
  -- The two private tables are nobody's to read directly; the three
  -- operations the deployment calls are the administrator's own, and the
  -- writers beneath them are internal.
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_staged_permit_files'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_detached_permit_objects'::regclass)
     OR has_table_privilege('authenticated','public.desktop_staged_permit_files','SELECT')
     OR has_table_privilege('anon','public.desktop_staged_permit_files','SELECT')
     OR has_table_privilege('service_role','public.desktop_staged_permit_files','SELECT')
     OR has_table_privilege('authenticated','public.desktop_detached_permit_objects','SELECT')
     OR NOT has_function_privilege('authenticated','public.desktop_reserve_permit_object(uuid,uuid,text)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.desktop_reclaim_staged_permit_objects(uuid,uuid)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_reserve_permit_object(uuid,uuid,text)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_record_staged_permit_object(uuid,uuid,text,text)','EXECUTE')
     OR has_function_privilege('authenticated','public.desktop_record_staged_permit_object(uuid,uuid,text,text)','EXECUTE')
     OR NOT has_function_privilege('service_role','public.desktop_record_staged_permit_object(uuid,uuid,text,text)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_reclaim_staged_permit_objects(uuid,uuid)','EXECUTE')
     OR has_function_privilege('authenticated','public.admin_adopt_facility_permit(uuid,uuid,text,text,date,date,text,uuid[],uuid[])','EXECUTE')
     OR has_function_privilege('authenticated','public.desktop_attach_reviewed_permit_file(uuid,uuid,uuid,jsonb,jsonb)','EXECUTE')
     OR has_function_privilege('authenticated','public.desktop_review_permit_record(uuid,uuid,uuid,uuid,jsonb,jsonb)','EXECUTE')
     OR has_function_privilege('authenticated','public.desktop_permit_scope_ids(uuid,text,jsonb)','EXECUTE')
     OR has_function_privilege('authenticated','public.desktop_permit_object_extension(text)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected received permit access'; END IF;
  -- Each operation asks the organization question before it does anything.
  IF EXISTS (SELECT FROM pg_proc WHERE oid IN ('public.desktop_reserve_permit_object(uuid,uuid,text)'::regprocedure,
        'public.desktop_reclaim_staged_permit_objects(uuid,uuid)'::regprocedure,
        'public.admin_adopt_facility_permit(uuid,uuid,text,text,date,date,text,uuid[],uuid[])'::regprocedure)
      AND prosrc NOT LIKE '%is_org_admin%') THEN
    RAISE EXCEPTION 'A received permit operation does not check organization administration'; END IF;
  -- A document is readable while a permit has it attached, while it is the
  -- reader's own upload, or while a permit has just released it.
  IF position('file_path' in coalesce((SELECT pg_get_expr(polqual, polrelid) FROM pg_policy
      WHERE polname = 'facility-permits select' AND polrelid = 'storage.objects'::regclass), '')) = 0
     OR position('storage.object.delete' in coalesce((SELECT pg_get_expr(polqual, polrelid) FROM pg_policy
      WHERE polname = 'facility-permits select' AND polrelid = 'storage.objects'::regclass), '')) = 0
     OR position('desktop_permit_object_stageable' in coalesce((SELECT pg_get_expr(polqual, polrelid) FROM pg_policy
      WHERE polname = 'facility-permits select' AND polrelid = 'storage.objects'::regclass), '')) = 0 THEN
    RAISE EXCEPTION 'The facility document read rule does not require a current attachment outside a deletion'; END IF;
  -- The private tracking table is asked about only through its fenced helper.
  IF has_table_privilege('authenticated','public.desktop_detached_permit_objects','SELECT')
     OR NOT has_function_privilege('authenticated','public.desktop_permit_object_releasable(uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_permit_object_releasable(uuid,text,uuid)','EXECUTE')
     OR (SELECT count(*) FROM pg_proc
          WHERE oid='public.desktop_permit_object_releasable(uuid,text,uuid)'::regprocedure
            AND prosecdef AND prosrc LIKE '%is_org_admin%')<>1 THEN
    RAISE EXCEPTION 'Unexpected released facility document authorization'; END IF;
  -- The apply attaches only a document whose bytes the deployment read back.
  IF (SELECT count(*) FROM pg_proc
       WHERE oid='public.desktop_attach_reviewed_permit_file(uuid,uuid,uuid,jsonb,jsonb)'::regprocedure
         AND prosrc LIKE '%verified_sha256 IS NOT NULL%')<>1 THEN
    RAISE EXCEPTION 'A reviewed attachment does not require a verified document'; END IF;
  -- And the reviewed paths reach the permit writers.
  IF NOT EXISTS (SELECT FROM pg_proc WHERE oid='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure
      AND prosrc LIKE '%desktop_review_permit_record%')
     OR NOT EXISTS (SELECT FROM pg_proc WHERE oid='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure
      AND prosrc LIKE '%admin_adopt_facility_permit%' AND prosrc LIKE '%desktop_attach_reviewed_permit_file%'
      AND prosrc LIKE '%admin_delete_facility_permit%') THEN
    RAISE EXCEPTION 'The reviewed permit branches are missing'; END IF;
  -- A reservation of an administrator's own is a place they may write, and
  -- write again; the bucket gains no wider access than that.
  IF position('desktop_permit_object_stageable' in coalesce((SELECT pg_get_expr(polwithcheck, polrelid)
      FROM pg_policy WHERE polname = 'facility-permits org-admin insert'
        AND polrelid = 'storage.objects'::regclass), '')) = 0
     OR NOT EXISTS (SELECT FROM pg_policy WHERE polname = 'facility-permits staged update'
        AND polrelid = 'storage.objects'::regclass
        AND position('desktop_permit_object_stageable' in pg_get_expr(polqual, polrelid)) > 0
        AND position('desktop_permit_object_stageable' in pg_get_expr(polwithcheck, polrelid)) > 0)
     OR NOT has_function_privilege('authenticated','public.desktop_permit_object_stageable(text)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_permit_object_stageable(text)','EXECUTE')
     OR has_function_privilege('authenticated','public.desktop_permit_object_identity(text)','EXECUTE')
     OR (SELECT count(*) FROM pg_proc WHERE oid='public.desktop_permit_object_stageable(text)'::regprocedure
          AND prosecdef AND prosrc LIKE '%is_org_admin%' AND prosrc LIKE '%is_demo_org%'
          AND prosrc LIKE '%auth.uid()%')<>1 THEN
    RAISE EXCEPTION 'Unexpected staged facility document upload access'; END IF;
  -- The apply attaches only the object version those bytes were read from.
  IF (SELECT count(*) FROM pg_proc
       WHERE oid='public.desktop_attach_reviewed_permit_file(uuid,uuid,uuid,jsonb,jsonb)'::regprocedure
         AND prosrc LIKE '%verified_object_version%'
         AND prosrc LIKE '%desktop_current_permit_digests%')<>1 THEN
    RAISE EXCEPTION 'A reviewed attachment does not bind its verified object version'; END IF;
END $smoke$;
