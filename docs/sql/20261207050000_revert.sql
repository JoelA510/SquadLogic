BEGIN;
LOCK TABLE public.desktop_publication_origins IN SHARE MODE;
DO $$ BEGIN IF EXISTS(SELECT FROM public.desktop_publication_origins) THEN RAISE EXCEPTION 'Export and review the transferred publications before reverting'; END IF; END $$;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '24113ea4ebf144fd9dd01071761415ae' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$(public.desktop_evaluation_kind(item.proposal->'after') OR item.proposal->'after'->>'kind'='publication')$part$,$part$public.desktop_evaluation_kind(item.proposal->'after')$part$);
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_publications(p_organization_id,s.family_id,portfolio,true);$part$,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,s.family_id,portfolio,true);$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '2995bf6c8eeac8bb5975dd1174887369' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7b4195eb0ed5fc62ac55bdafb3376efb' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$(public.desktop_evaluation_kind(incoming) OR incoming->>'kind'='publication')$part$,$part$public.desktop_evaluation_kind(incoming)$part$);
  stmt=replace(stmt,$part$(public.desktop_evaluation_kind(o) OR o->>'kind'='publication')$part$,$part$public.desktop_evaluation_kind(o)$part$);
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_publications(p_organization_id,p_family_id,portfolio,false);$part$,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,p_family_id,portfolio,false);$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'bde1d81a376fcb70ebee3d831dffa49e' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '192650f900b5624ceae6eb5c9d7d4b52' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
  stmt=replace(stmt,$part$public.desktop_publication_projection(p_org,b.id,jsonb_build_object('kind','publication','season',NULL,'baseline',jsonb_build_object(
      'originVersion',b.baseline_version,'recordedBy',b.recorded_by,'recordedAt',b.recorded_at,
      'document',jsonb_build_object('version',b.document_version,'snapshotId',b.snapshot_id,'label',b.label,'channel',b.channel,'publishedAt',b.published_at,'publishedBy',b.published_by,'notes',b.notes,'columns',b.export_columns,'rows',b.export_rows,'digest',b.digest),
      'teamIds',coalesce((SELECT jsonb_object_agg(t.id::text,public.desktop_record_lineage(p_org,'teams',t.id)) FROM public.teams t
          WHERE t.organization_id=p_org AND t.id::text IN (SELECT r->>'Team ID' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb),
      'fieldIds',coalesce((SELECT jsonb_object_agg(f.id::text,public.desktop_record_lineage(p_org,'fields',f.id)) FROM public.fields f
          WHERE f.organization_id=p_org AND f.id::text IN (SELECT r->>'Field' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb))))$part$,$part$jsonb_build_object('kind','publication','season',NULL,'baseline',jsonb_build_object(
      'originVersion',b.baseline_version,'recordedBy',b.recorded_by,'recordedAt',b.recorded_at,
      'document',jsonb_build_object('version',b.document_version,'snapshotId',b.snapshot_id,'label',b.label,'channel',b.channel,'publishedAt',b.published_at,'publishedBy',b.published_by,'notes',b.notes,'columns',b.export_columns,'rows',b.export_rows,'digest',b.digest),
      'teamIds',coalesce((SELECT jsonb_object_agg(t.id::text,public.desktop_record_lineage(p_org,'teams',t.id)) FROM public.teams t
          WHERE t.organization_id=p_org AND t.id::text IN (SELECT r->>'Team ID' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb),
      'fieldIds',coalesce((SELECT jsonb_object_agg(f.id::text,public.desktop_record_lineage(p_org,'fields',f.id)) FROM public.fields f
          WHERE f.organization_id=p_org AND f.id::text IN (SELECT r->>'Field' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb)))$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3e8e77d4f0ad132e24638a1c412d7bca' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
END $change$;
DROP FUNCTION public.desktop_publication_projection(uuid,uuid,jsonb),public.desktop_transfer_publications(uuid,uuid,jsonb,boolean),public.desktop_publication_digest(jsonb);
DROP FUNCTION public.desktop_publication_comparison_ids(uuid,uuid);
DROP TABLE public.desktop_publication_origins;
COMMIT;
