-- Removing the facility documents nothing points at any more.
--
-- 20261207130000 recorded which objects are no longer wanted — a staged
-- document whose review ended without attaching it, and a document a permit
-- released — and its reclaim function handed their paths back while deleting
-- that record in the same statement. Two things followed. The bucket's rule
-- lets an administrator remove an object they do not own only while that
-- record exists, so the removal the paths were handed back for could no
-- longer reach a released document somebody else had uploaded. And a removal
-- that failed for any reason had nothing left to be retried from.
--
-- The record now outlives the object. The function forgets a record only once
-- its object is gone from Storage, and hands back the ones still there. The
-- caller removes what it is given and asks again; the second answer is what
-- remains. A removal that did not happen is simply offered again next time.

CREATE OR REPLACE FUNCTION public.desktop_reclaim_staged_permit_objects(p_organization_id uuid, p_operation_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET timezone = 'UTC' AS $fn$
DECLARE paths jsonb;
BEGIN
    IF auth.uid() IS NULL OR p_organization_id IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Organization administration access required' USING ERRCODE = '42501'; END IF;
    -- One caller at a time for an organization, so two tidying sessions do not
    -- hand the same objects out and then disagree about what is left.
    PERFORM pg_advisory_xact_lock(hashtextextended('desktop_permit_reclaim:' || p_organization_id::text, 0));
    -- What is already gone needs no record.
    DELETE FROM public.desktop_staged_permit_files s
     WHERE s.organization_id = p_organization_id
       AND (p_operation_id IS NULL OR s.operation_id = p_operation_id)
       AND NOT EXISTS (SELECT FROM public.facility_permits p
                        WHERE p.organization_id = s.organization_id AND p.file_path = s.object_path)
       AND NOT EXISTS (SELECT FROM public.desktop_sync_reviews r
                        WHERE r.organization_id = s.organization_id AND r.operation_id = s.operation_id
                          AND r.actor_id = s.actor_id AND r.state = 'review'
                          AND r.expires_at > statement_timestamp())
       AND NOT EXISTS (SELECT FROM storage.objects o
                        WHERE o.bucket_id = 'facility-permits' AND o.name = s.object_path);
    DELETE FROM public.desktop_detached_permit_objects d
     WHERE d.organization_id = p_organization_id
       AND NOT EXISTS (SELECT FROM public.facility_permits p
                        WHERE p.organization_id = d.organization_id AND p.file_path = d.object_path)
       AND NOT EXISTS (SELECT FROM storage.objects o
                        WHERE o.bucket_id = 'facility-permits' AND o.name = d.object_path);
    -- What is still there and no longer wanted, a bounded number at a time.
    SELECT coalesce(jsonb_agg(object_path ORDER BY object_path), '[]'::jsonb) INTO paths
      FROM (
        SELECT object_path FROM (
            SELECT s.object_path FROM public.desktop_staged_permit_files s
             WHERE s.organization_id = p_organization_id
               AND (p_operation_id IS NULL OR s.operation_id = p_operation_id)
               AND NOT EXISTS (SELECT FROM public.facility_permits p
                                WHERE p.organization_id = s.organization_id AND p.file_path = s.object_path)
               AND NOT EXISTS (SELECT FROM public.desktop_sync_reviews r
                                WHERE r.organization_id = s.organization_id AND r.operation_id = s.operation_id
                                  AND r.actor_id = s.actor_id AND r.state = 'review'
                                  AND r.expires_at > statement_timestamp())
            UNION
            SELECT d.object_path FROM public.desktop_detached_permit_objects d
             WHERE d.organization_id = p_organization_id
               AND NOT EXISTS (SELECT FROM public.facility_permits p
                                WHERE p.organization_id = d.organization_id AND p.file_path = d.object_path)
        ) unwanted
        ORDER BY object_path LIMIT 100
      ) batch;
    RETURN jsonb_build_object('organizationId', p_organization_id, 'objectPaths', paths);
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_reclaim_staged_permit_objects(uuid, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.desktop_reclaim_staged_permit_objects(uuid, uuid) TO authenticated;
COMMENT ON FUNCTION public.desktop_reclaim_staged_permit_objects(uuid, uuid) IS
  'The facility documents of an organization that nothing points at any more and that Storage still holds, at most a hundred at a time. A record is forgotten only once its object is gone, so the caller removes what it is given and asks again, and a removal that did not happen is offered again. 20261207150000.';

-- An administrator may also tidy away a staged document that was never
-- attached and whose review is over, whoever uploaded it: otherwise an upload
-- abandoned by an administrator who has since left could never be removed.
CREATE OR REPLACE FUNCTION public.desktop_permit_object_releasable(p_organization_id uuid, p_object_path text, p_owner uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $fn$
  SELECT public.is_org_admin(p_organization_id)
     AND (p_owner = auth.uid()
          OR EXISTS (SELECT FROM public.desktop_detached_permit_objects d
                      WHERE d.organization_id = p_organization_id AND d.object_path = p_object_path)
          OR EXISTS (SELECT FROM public.desktop_staged_permit_files s
                      WHERE s.organization_id = p_organization_id AND s.object_path = p_object_path
                        AND NOT EXISTS (SELECT FROM public.facility_permits p
                                         WHERE p.organization_id = s.organization_id
                                           AND p.file_path = s.object_path)
                        AND NOT EXISTS (SELECT FROM public.desktop_sync_reviews r
                                         WHERE r.organization_id = s.organization_id
                                           AND r.operation_id = s.operation_id
                                           AND r.actor_id = s.actor_id AND r.state = 'review'
                                           AND r.expires_at > statement_timestamp())))
$fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_object_releasable(uuid, text, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.desktop_permit_object_releasable(uuid, text, uuid) TO authenticated;
