DO $change$
DECLARE fn regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '26ab56439e3ce89af02dcea6dfee146b' THEN
    RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body';
  END IF;
  stmt=replace(stmt,$part$IF EXISTS (SELECT FROM public.desktop_current_permit_files(p_organization_id) file WHERE file.sha256 IS NULL) THEN
      RAISE EXCEPTION 'Verify the current facility documents before creating this snapshot.' USING ERRCODE='SLP01';$part$,$part$IF EXISTS (SELECT FROM public.facility_permits p WHERE p.organization_id=p_organization_id AND p.file_path IS NOT NULL) THEN
      unhandled=array_append(unhandled,'facility permit attachments');$part$);
  EXECUTE stmt;
END $change$;

DO $change$
DECLARE fn regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '63b4606d87fe1e7d2baa0c50f0668442' THEN
    RAISE EXCEPTION 'Unexpected desktop_core_projection body';
  END IF;
  stmt=replace(stmt,$part$'fieldIds',coalesce(sc.fields,'[]'::jsonb)),'file',
        CASE WHEN file.sha256 IS NULL THEN NULL ELSE jsonb_build_object('name',file.file_name,'mime',file.mime,
          'byteLength',file.byte_length,'sha256',file.sha256) END),p.updated_at$part$,$part$'fieldIds',coalesce(sc.fields,'[]'::jsonb)),'file',NULL),p.updated_at$part$);
  stmt=replace(stmt,$part$) sc LEFT JOIN public.desktop_current_permit_files(p_org) file ON file.permit_id=p.id WHERE p.organization_id=p_org$part$,$part$) sc WHERE p.organization_id=p_org AND p.file_path IS NULL$part$);
  EXECUTE stmt;
END $change$;

DROP FUNCTION public.desktop_read_snapshot_permit(uuid,uuid,text);
DROP FUNCTION public.desktop_record_permit_digest(uuid,uuid,uuid,text,text);
DROP FUNCTION public.desktop_permit_files_to_verify(uuid);
DROP FUNCTION public.desktop_current_permit_files(uuid);
DROP TRIGGER desktop_clear_replaced_permit_digest ON public.facility_permits;
DROP FUNCTION public.desktop_clear_replaced_permit_digest();
DROP TABLE public.desktop_current_permit_digests;
