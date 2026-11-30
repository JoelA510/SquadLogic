BEGIN;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF position('admin_adopt_facility_permit' in stmt)=0 THEN
    RAISE EXCEPTION '20261207130000 is not applied to public.desktop_apply_organization_changes'; END IF;
  stmt=regexp_replace(stmt,
    '            ELSIF decision->>''kind''=''permit''.*?            ELSIF decision->>''kind''=''player'' AND decision->>''action''=''update'' THEN',
    '            ELSIF decision->>''kind''=''player'' AND decision->>''action''=''update'' THEN','s');
  stmt=replace(stmt,$part$    PERFORM fp.id FROM public.facility_permits fp JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'facility_permits',fp.id)=(r->>'id')::uuid
        WHERE fp.organization_id=p_organization_id AND r->>'kind'='permit' ORDER BY fp.id FOR UPDATE OF fp;
    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$,$part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$);
  EXECUTE stmt;
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND (prosrc LIKE '%admin_adopt_facility_permit%'
      OR prosrc LIKE '%desktop_attach_reviewed_permit_file%'))>0 THEN
    RAISE EXCEPTION 'public.desktop_apply_organization_changes kept a permit branch'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF position('desktop_review_permit_record' in stmt)=0 THEN
    RAISE EXCEPTION '20261207130000 is not applied to public.desktop_preview_organization_changes'; END IF;
  stmt=regexp_replace(stmt,
    '        ELSIF NOT adoption AND public\.desktop_permit_edit_kind.*?        ELSIF kind=''player'' AND action=''update'' THEN',
    '        ELSIF kind=''player'' AND action=''update'' THEN','s');
  stmt=replace(stmt,$part$AND NOT (NOT adoption AND public.desktop_permit_edit_kind(o))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$);
  EXECUTE stmt;
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND prosrc LIKE '%desktop_review_permit_record%')>0 THEN
    RAISE EXCEPTION 'public.desktop_preview_organization_changes kept the permit branch'; END IF;
END $change$;
-- The bucket's create rule returns to requiring the permit, and the narrow
-- rule for writing a reservation again goes with it.
DROP POLICY IF EXISTS "facility-permits staged update" ON storage.objects;
DO $policy$ BEGIN
    IF position('desktop_permit_object_stageable' in coalesce((SELECT pg_get_expr(polwithcheck, polrelid)
        FROM pg_policy WHERE polname = 'facility-permits org-admin insert'
          AND polrelid = 'storage.objects'::regclass), '')) = 0 THEN
        RAISE EXCEPTION '20261207130000 is not applied to the facility-permits insert policy'; END IF;
    ALTER POLICY "facility-permits org-admin insert" ON storage.objects
        WITH CHECK (
            bucket_id = 'facility-permits'
            AND CASE
                WHEN name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|jpeg|png)$'
                THEN public.is_org_admin(((storage.foldername(name))[1])::uuid)
                     AND NOT public.is_demo_org(((storage.foldername(name))[1])::uuid)
                     AND EXISTS (SELECT 1 FROM public.facility_permits p
                                  WHERE p.id = ((storage.foldername(name))[2])::uuid
                                    AND p.organization_id = ((storage.foldername(name))[1])::uuid)
                ELSE false
            END
        );
END $policy$;
-- The read rule returns to admitting every canonical path of an organization
-- this administrator belongs to.
DO $policy$ BEGIN
    IF position('file_path' in coalesce((SELECT pg_get_expr(polqual, polrelid) FROM pg_policy
        WHERE polname = 'facility-permits select' AND polrelid = 'storage.objects'::regclass), '')) = 0 THEN
        RAISE EXCEPTION '20261207130000 is not applied to the facility-permits select policy'; END IF;
    ALTER POLICY "facility-permits select" ON storage.objects
        USING (
            bucket_id = 'facility-permits'
            AND CASE
                WHEN name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|jpeg|png)$'
                THEN public.is_org_admin(((storage.foldername(name))[1])::uuid)
                ELSE false
            END
        );
END $policy$;
DROP TRIGGER desktop_record_detached_permit_object ON public.facility_permits;
DROP FUNCTION public.desktop_attach_reviewed_permit_file(uuid,uuid,uuid,jsonb,jsonb),
  public.desktop_permit_scope_ids(uuid,text,jsonb),
  public.desktop_review_permit_record(uuid,uuid,uuid,uuid,jsonb,jsonb),
  public.desktop_permit_edit_kind(jsonb),
  public.admin_adopt_facility_permit(uuid,uuid,text,text,date,date,text,uuid[],uuid[]),
  public.desktop_reclaim_staged_permit_objects(uuid,uuid),
  public.desktop_record_staged_permit_object(uuid,uuid,text,text),
  public.desktop_reserve_permit_object(uuid,uuid,text),
  public.desktop_permit_object_releasable(uuid,text,uuid),
  public.desktop_permit_object_stageable(text),
  public.desktop_permit_object_identity(text),
  public.desktop_record_detached_permit_object(),
  public.desktop_permit_object_extension(text);
-- The staged rows go with it. No permit points at any of their objects, by
-- construction, and the reclaim above hands them back before a revert.
DROP TABLE public.desktop_staged_permit_files, public.desktop_detached_permit_objects;
COMMIT;
