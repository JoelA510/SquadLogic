-- Revert 20261207150000_reclaim_permit_objects.sql.
--
-- Both functions go back to the bodies 20261207130000 gave them. Records of
-- objects not yet removed stay where they are: the earlier reclaim hands
-- them back and forgets them, as it always did.
BEGIN;
CREATE OR REPLACE FUNCTION public.desktop_reclaim_staged_permit_objects(p_organization_id uuid, p_operation_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET timezone = 'UTC' AS $fn$
DECLARE paths jsonb;
BEGIN
    IF auth.uid() IS NULL OR p_organization_id IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Organization administration access required' USING ERRCODE = '42501'; END IF;
    WITH gone AS (
        DELETE FROM public.desktop_staged_permit_files s
         WHERE s.organization_id = p_organization_id
           AND (p_operation_id IS NULL OR s.operation_id = p_operation_id)
           AND NOT EXISTS (SELECT FROM public.facility_permits p
                            WHERE p.organization_id = s.organization_id AND p.file_path = s.object_path)
           AND NOT EXISTS (SELECT FROM public.desktop_sync_reviews r
                            WHERE r.organization_id = s.organization_id AND r.operation_id = s.operation_id
                              AND r.actor_id = s.actor_id AND r.state = 'review'
                              AND r.expires_at > statement_timestamp())
        RETURNING s.object_path),
    released AS (
        DELETE FROM public.desktop_detached_permit_objects d
         WHERE d.organization_id = p_organization_id
           AND NOT EXISTS (SELECT FROM public.facility_permits p
                            WHERE p.organization_id = d.organization_id AND p.file_path = d.object_path)
        RETURNING d.object_path)
    SELECT coalesce(jsonb_agg(object_path ORDER BY object_path), '[]'::jsonb) INTO paths
      FROM (SELECT object_path FROM gone UNION SELECT object_path FROM released) every;
    RETURN jsonb_build_object('organizationId', p_organization_id, 'objectPaths', paths);
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_reclaim_staged_permit_objects(uuid, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.desktop_reclaim_staged_permit_objects(uuid, uuid) TO authenticated;
COMMENT ON FUNCTION public.desktop_reclaim_staged_permit_objects(uuid, uuid) IS NULL;
CREATE OR REPLACE FUNCTION public.desktop_permit_object_releasable(p_organization_id uuid, p_object_path text, p_owner uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $fn$
  SELECT public.is_org_admin(p_organization_id)
     AND (p_owner = auth.uid()
          OR EXISTS (SELECT FROM public.desktop_detached_permit_objects d
                      WHERE d.organization_id = p_organization_id AND d.object_path = p_object_path))
$fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_object_releasable(uuid, text, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.desktop_permit_object_releasable(uuid, text, uuid) TO authenticated;
COMMIT;
