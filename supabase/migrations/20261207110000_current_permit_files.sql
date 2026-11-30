-- Cache only an administrator's digest of the current object. Replacing or deleting the permit
-- invalidates its cache. The bytes stay in the ordinary private facility-permits bucket.
CREATE TABLE public.desktop_current_permit_digests (
  organization_id uuid NOT NULL, permit_id uuid NOT NULL, actor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  object_id uuid NOT NULL, object_version text NOT NULL, sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  PRIMARY KEY (organization_id,permit_id,actor_id),
  FOREIGN KEY (permit_id,organization_id) REFERENCES public.facility_permits(id,organization_id) ON DELETE CASCADE
);
ALTER TABLE public.desktop_current_permit_digests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_current_permit_digests FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_clear_replaced_permit_digest() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
  DELETE FROM public.desktop_current_permit_digests WHERE organization_id=OLD.organization_id AND permit_id=OLD.id;
  RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_clear_replaced_permit_digest() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER desktop_clear_replaced_permit_digest AFTER UPDATE OF file_path ON public.facility_permits
  FOR EACH ROW WHEN (OLD.file_path IS DISTINCT FROM NEW.file_path) EXECUTE FUNCTION public.desktop_clear_replaced_permit_digest();

CREATE FUNCTION public.desktop_current_permit_files(p_org uuid)
RETURNS TABLE(permit_id uuid,object_id uuid,object_version text,object_path text,file_name text,mime text,byte_length bigint,sha256 text)
LANGUAGE sql STABLE SET search_path='' AS $fn$
  SELECT p.id,o.id,identity.version,p.file_path,p.file_name,p.file_mime,p.file_size,d.sha256
    FROM public.facility_permits p LEFT JOIN storage.objects o ON o.bucket_id='facility-permits' AND o.name=p.file_path
    CROSS JOIN LATERAL (SELECT coalesce(to_jsonb(o)->>'version',o.metadata->>'eTag',o.id::text) AS version) identity
    LEFT JOIN public.desktop_current_permit_digests d ON d.organization_id=p.organization_id AND d.permit_id=p.id
      AND d.actor_id=auth.uid() AND d.object_id=o.id AND d.object_version=identity.version
    WHERE p.organization_id=p_org AND p.file_path IS NOT NULL
$fn$;
REVOKE ALL ON FUNCTION public.desktop_current_permit_files(uuid) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_permit_files_to_verify(p_organization_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
    RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501';
  END IF;
  RETURN (SELECT coalesce(jsonb_agg(to_jsonb(f) ORDER BY f.permit_id),'[]') FROM (
    SELECT permit_id,object_id,object_version,object_path,file_name,mime,byte_length
      FROM public.desktop_current_permit_files(p_organization_id) WHERE sha256 IS NULL ORDER BY permit_id LIMIT 4) f);
END $fn$;

CREATE FUNCTION public.desktop_record_permit_digest(p_organization_id uuid,p_permit_id uuid,p_object_id uuid,p_object_version text,p_sha256 text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
    RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501';
  END IF;
  IF p_sha256 IS NULL OR p_sha256 !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Invalid document digest' USING ERRCODE='22023'; END IF;
  PERFORM 1 FROM public.facility_permits p WHERE p.organization_id=p_organization_id AND p.id=p_permit_id FOR SHARE;
  IF NOT FOUND OR NOT EXISTS (SELECT FROM public.desktop_current_permit_files(p_organization_id) f WHERE f.permit_id=p_permit_id
      AND f.object_id=p_object_id AND f.object_version=p_object_version) THEN
    RAISE EXCEPTION 'This facility document changed. Restart the review.' USING ERRCODE='40001';
  END IF;
  INSERT INTO public.desktop_current_permit_digests(organization_id,permit_id,actor_id,object_id,object_version,sha256)
    VALUES(p_organization_id,p_permit_id,auth.uid(),p_object_id,p_object_version,p_sha256)
    ON CONFLICT (organization_id,permit_id,actor_id) DO UPDATE SET object_id=excluded.object_id,
      object_version=excluded.object_version,sha256=excluded.sha256;
END $fn$;

CREATE FUNCTION public.desktop_read_snapshot_permit(p_organization_id uuid,p_snapshot_id uuid,p_sha256 text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $fn$
DECLARE file jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
    RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501';
  END IF;
  SELECT jsonb_build_object('object_path',f.object_path,'mime',f.mime,'byte_length',f.byte_length,'sha256',f.sha256)
    INTO file FROM public.desktop_league_snapshots s JOIN public.desktop_league_snapshot_records r
      ON r.snapshot_id=s.id AND r.organization_id=s.organization_id
    JOIN public.desktop_current_permit_files(p_organization_id) f ON f.sha256=p_sha256 AND
      r.lineage=public.desktop_record_lineage(p_organization_id,'facility_permits',f.permit_id)
    WHERE s.id=p_snapshot_id AND s.organization_id=p_organization_id AND s.actor_id=auth.uid() AND s.expires_at>statement_timestamp()
      AND r.content->>'kind'='permit' AND r.content#>>'{file,sha256}'=p_sha256 AND r.content#>>'{file,mime}'=f.mime
      AND r.content#>>'{file,byteLength}'=f.byte_length::text ORDER BY f.permit_id LIMIT 1;
  -- PT409 is this read's own code: PostgREST reports a raised exception as HTTP 500, and the
  -- transfer function maps only this code to a recoverable "start a new download".
  IF file IS NULL THEN RAISE EXCEPTION 'The facility document or its review has changed. Start a new download.' USING ERRCODE='PT409'; END IF;
  RETURN file;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_files_to_verify(uuid),public.desktop_record_permit_digest(uuid,uuid,uuid,text,text),
  public.desktop_read_snapshot_permit(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_permit_files_to_verify(uuid),public.desktop_record_permit_digest(uuid,uuid,uuid,text,text),
  public.desktop_read_snapshot_permit(uuid,uuid,text) TO authenticated;

DO $change$
DECLARE fn regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f149090f344ef91093dadcdcbec9d0c6' THEN
    RAISE EXCEPTION 'Unexpected desktop_core_projection body';
  END IF;
  stmt=replace(stmt,$part$'fieldIds',coalesce(sc.fields,'[]'::jsonb)),'file',NULL),p.updated_at$part$,$part$'fieldIds',coalesce(sc.fields,'[]'::jsonb)),'file',
        CASE WHEN file.sha256 IS NULL THEN NULL ELSE jsonb_build_object('name',file.file_name,'mime',file.mime,
          'byteLength',file.byte_length,'sha256',file.sha256) END),p.updated_at$part$);
  stmt=replace(stmt,$part$) sc WHERE p.organization_id=p_org AND p.file_path IS NULL$part$,$part$) sc LEFT JOIN public.desktop_current_permit_files(p_org) file ON file.permit_id=p.id WHERE p.organization_id=p_org$part$);
  EXECUTE stmt;
END $change$;

DO $change$
DECLARE fn regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; stmt text=pg_get_functiondef(fn);
BEGIN
  IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b277e8b3ad038131898e6923538b1360' THEN
    RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body';
  END IF;
  stmt=replace(stmt,$part$IF EXISTS (SELECT FROM public.facility_permits p WHERE p.organization_id=p_organization_id AND p.file_path IS NOT NULL) THEN
      unhandled=array_append(unhandled,'facility permit attachments');$part$,$part$IF EXISTS (SELECT FROM public.desktop_current_permit_files(p_organization_id) file WHERE file.sha256 IS NULL) THEN
      RAISE EXCEPTION 'Verify the current facility documents before creating this snapshot.' USING ERRCODE='SLP01';$part$);
  EXECUTE stmt;
END $change$;
