-- Published before login. Only protocol versions and the names of installed workflows
-- are public. Data access and changes still use the member's organization-scoped RPCs.
CREATE FUNCTION public.desktop_sync_capabilities() RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $body$
  WITH required(feature, signatures) AS (VALUES
    ('organization_snapshot',ARRAY['public.desktop_begin_organization_snapshot(uuid)',
      'public.desktop_read_organization_snapshot(uuid,uuid,uuid,integer)']),
    ('reviewed_apply',ARRAY['public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)',
      'public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])',
      'public.desktop_cancel_organization_changes(uuid,uuid,uuid)']),
    ('version_restore',ARRAY['public.preview_league_record_restore(uuid,bigint,text)',
      'public.apply_league_record_restore(uuid,bigint,text,bigint,uuid)'])
  )
  SELECT jsonb_build_object('product','SquadLogic','protocolVersion',1,'snapshotSchemaVersion',1,
    'archiveSchemaVersion',16,'capabilities',coalesce(jsonb_agg(feature ORDER BY feature),'[]'::jsonb))
  FROM required WHERE NOT EXISTS(SELECT FROM unnest(signatures) sig
    WHERE NOT coalesce(has_function_privilege('authenticated',to_regprocedure(sig),'EXECUTE'),false));
$body$;
REVOKE ALL ON FUNCTION public.desktop_sync_capabilities() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_sync_capabilities() TO anon,authenticated;
