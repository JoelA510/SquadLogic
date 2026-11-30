DO $change$
DECLARE fn regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b277e8b3ad038131898e6923538b1360' THEN
    RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body';
  END IF;
  stmt=replace(stmt,$part$    -- An unsupported attachment or scope must refuse the whole snapshot.
    IF EXISTS (SELECT FROM public.facility_permits p WHERE p.organization_id=p_organization_id AND p.file_path IS NOT NULL) THEN
      unhandled=array_append(unhandled,'facility permit attachments');
    END IF;
    IF EXISTS (SELECT FROM public.facility_permits p WHERE p.organization_id=p_organization_id AND (
        p.issuer ~ '[[:cntrl:]]' OR p.permit_number ~ '[[:cntrl:]]' OR translate(p.notes,chr(9)||chr(10)||chr(13),'') ~ '[[:cntrl:]]'
        OR p.valid_from::text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR p.valid_to::text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        OR (SELECT count(*) FROM public.facility_permit_scopes ps WHERE ps.organization_id=p.organization_id AND ps.permit_id=p.id) NOT BETWEEN 1 AND 200
        OR EXISTS (SELECT FROM public.facility_permit_scopes ps WHERE ps.permit_id=p.id AND (
          (ps.field_id IS NOT NULL AND NOT EXISTS (SELECT FROM public.fields f WHERE f.id=ps.field_id AND f.organization_id=p.organization_id))
          OR (ps.location_id IS NOT NULL AND NOT EXISTS (SELECT FROM public.locations venue WHERE venue.id=ps.location_id AND venue.organization_id=p.organization_id)))))) THEN
      unhandled=array_append(unhandled,'facility permit details or venue and field scopes');
    END IF;
    FOREACH t IN ARRAY ARRAY['field_blackout_windows',$part$,$part$    FOREACH t IN ARRAY ARRAY['field_blackout_windows',$part$);
  stmt=replace(stmt,$part$    FOREACH t IN ARRAY ARRAY['field_blackout_windows',
$part$,$part$    FOREACH t IN ARRAY ARRAY['field_blackout_windows',
      'facility_permits',
$part$);
  EXECUTE stmt;
END $change$;

DO $change$
DECLARE fn regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f149090f344ef91093dadcdcbec9d0c6' THEN
    RAISE EXCEPTION 'Unexpected desktop_core_projection body';
  END IF;
  stmt=replace(stmt,$part$    SELECT 'facility_permits',p.id,jsonb_build_object('kind','permit','metadata',jsonb_build_object(
        'id',public.desktop_record_lineage(p_org,'facility_permits',p.id),'issuer',p.issuer,
        'permitNumber',p.permit_number,'validFrom',p.valid_from,'validTo',p.valid_to,'notes',p.notes,
        'locationIds',coalesce(sc.locations,'[]'::jsonb),'fieldIds',coalesce(sc.fields,'[]'::jsonb)),'file',NULL),p.updated_at
      FROM public.facility_permits p CROSS JOIN LATERAL (
        SELECT jsonb_agg(target ORDER BY target) FILTER (WHERE kind='locations') AS locations,
               jsonb_agg(target ORDER BY target) FILTER (WHERE kind='fields') AS fields
        FROM (SELECT CASE WHEN s.field_id IS NULL THEN 'locations' ELSE 'fields' END AS kind,
              CASE WHEN s.field_id IS NULL THEN public.desktop_record_lineage(p_org,'locations',s.location_id)
                   ELSE public.desktop_record_lineage(p_org,'fields',s.field_id) END AS target
              FROM public.facility_permit_scopes s WHERE s.organization_id=p_org AND s.permit_id=p.id) scopes
      ) sc WHERE p.organization_id=p_org AND p.file_path IS NULL
    UNION ALL
    SELECT 'players',p.id,jsonb_build_object$part$,$part$    SELECT 'players',p.id,jsonb_build_object$part$);
  EXECUTE stmt;
END $change$;
