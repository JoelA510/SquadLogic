-- Receiving a facility permit and the document it has attached now.
--
-- The sender PUTs each current document while its operation is under review,
-- before the reviewed apply runs, so the permit it belongs to may not exist
-- here yet. A permit's file must live at <organization>/<permit>/<uuid>.<ext>
-- (the table's own CHECK, and admin_set_facility_permit_file reads the object
-- from exactly that path), and SQL cannot move a Storage object afterwards.
-- So the destination reserves the permit's identity when the first document
-- for it arrives, the bytes are uploaded to the folder that identity will own,
-- and the deployment reads them back and records the digest of what it
-- actually wrote. The reviewed apply attaches only a document recorded that
-- way, and only for the digest its own review named.
--
-- Until then nothing points at those bytes: the permit's own file columns are
-- untouched and the ordinary readers show the permit as it was.

CREATE TABLE public.desktop_staged_permit_files (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    operation_id uuid NOT NULL,
    sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
    -- The portable permit this document belongs to, and the identity reserved
    -- for it here. No foreign key: the permit arrives with the apply.
    lineage uuid NOT NULL,
    permit_id uuid NOT NULL,
    object_path text NOT NULL UNIQUE,
    file_name text NOT NULL,
    mime text NOT NULL CHECK (mime IN ('application/pdf', 'image/jpeg', 'image/png')),
    byte_length bigint NOT NULL CHECK (byte_length BETWEEN 1 AND 10485760),
    -- The digest of the bytes the deployment read back from the object it
    -- wrote, and the object it read them from. Null until then, and the apply
    -- attaches nothing without them.
    verified_sha256 text CHECK (verified_sha256 ~ '^[0-9a-f]{64}$'),
    verified_object_id uuid,
    verified_object_version text,
    actor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    reserved_at timestamptz NOT NULL DEFAULT now(),
    verified_at timestamptz,
    PRIMARY KEY (organization_id, operation_id, sha256),
    CONSTRAINT desktop_staged_permit_files_verified_together CHECK (
        (verified_sha256 IS NULL) = (verified_at IS NULL)
        AND (verified_sha256 IS NULL) = (verified_object_id IS NULL)
        AND (verified_sha256 IS NULL) = (verified_object_version IS NULL)),
    -- What was read back is the document the review named, or nothing is.
    CONSTRAINT desktop_staged_permit_files_verified_content CHECK (
        verified_sha256 IS NULL OR verified_sha256 = sha256),
    CONSTRAINT desktop_staged_permit_files_path_in_folder CHECK (
        object_path LIKE organization_id::text || '/' || permit_id::text || '/%'),
    CONSTRAINT desktop_staged_permit_files_name_shape CHECK (
        file_name = btrim(file_name) AND char_length(file_name) BETWEEN 1 AND 255 AND file_name !~ '[/\\]')
);
ALTER TABLE public.desktop_staged_permit_files ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_staged_permit_files FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE public.desktop_staged_permit_files IS
  'One current facility document a desktop sent for an operation under review: the permit identity reserved for it, the private object its bytes went to, what the sender said they are, and the digest the deployment read back from those bytes. The reviewed apply attaches a verified one; an unfinished transfer leaves it reclaimable. 20261207130000.';

-- A document that stopped being a permit's attachment: the one a replacement
-- superseded, and the one a deleted permit had. Recorded so an administrator
-- can still tidy the object away afterwards, as Field Management always has.
CREATE TABLE public.desktop_detached_permit_objects (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    object_path text PRIMARY KEY,
    detached_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.desktop_detached_permit_objects ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_detached_permit_objects FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.desktop_record_detached_permit_object() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE released text = OLD.file_path;
BEGIN
    -- The two events are kept apart: NEW exists only for the update, and the
    -- comparison is between two plain values.
    IF TG_OP <> 'DELETE' THEN
        IF NEW.file_path IS NOT DISTINCT FROM OLD.file_path THEN RETURN NULL; END IF;
        -- A path that becomes an attachment again is no longer released.
        IF NEW.file_path IS NOT NULL THEN
            DELETE FROM public.desktop_detached_permit_objects WHERE object_path = NEW.file_path;
        END IF;
    END IF;
    IF released IS NOT NULL THEN
        INSERT INTO public.desktop_detached_permit_objects(organization_id, object_path)
            VALUES(OLD.organization_id, released)
          ON CONFLICT (object_path) DO UPDATE SET detached_at = now();
    END IF;
    RETURN NULL;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_record_detached_permit_object() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER desktop_record_detached_permit_object
    AFTER UPDATE OF file_path OR DELETE ON public.facility_permits
    FOR EACH ROW EXECUTE FUNCTION public.desktop_record_detached_permit_object();

-- The object a facility document path holds now: its identity and the
-- version the Storage service gives it, read the same way the current
-- document reader reads them.
CREATE FUNCTION public.desktop_permit_object_identity(p_object_path text)
RETURNS TABLE (object_id uuid, object_version text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $fn$
  SELECT o.id, coalesce(to_jsonb(o) ->> 'version', o.metadata ->> 'eTag', o.id::text)
    FROM storage.objects o
   WHERE o.bucket_id = 'facility-permits' AND o.name = p_object_path
$fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_object_identity(text) FROM PUBLIC, anon, authenticated, service_role;

-- Whether an administrator of this organization may write the object a
-- pending reservation of their own names. A reservation is made only for a
-- document the review carries, at a path in the folder of the permit that
-- review will install, so this admits the staging upload and its retry and
-- nothing else. The reservation table stays private behind it.
CREATE FUNCTION public.desktop_permit_object_stageable(p_object_path text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $fn$
  SELECT EXISTS (
    SELECT FROM public.desktop_staged_permit_files s
      JOIN public.desktop_sync_reviews r ON r.organization_id = s.organization_id
       AND r.operation_id = s.operation_id AND r.actor_id = s.actor_id
     WHERE s.object_path = p_object_path AND s.actor_id = auth.uid()
       AND public.is_org_admin(s.organization_id) AND NOT public.is_demo_org(s.organization_id)
       AND r.state = 'review' AND r.expires_at > statement_timestamp())
$fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_object_stageable(text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.desktop_permit_object_stageable(text) TO authenticated;

-- Whether an administrator of this organization may still tidy away an object
-- nothing points at: their own upload, or a document a permit has just
-- released. The tracking table stays private, so the question is asked
-- through this helper, which answers it only for an administrator of the
-- organization the object belongs to.
CREATE FUNCTION public.desktop_permit_object_releasable(p_organization_id uuid, p_object_path text, p_owner uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $fn$
  SELECT public.is_org_admin(p_organization_id)
     AND (p_owner = auth.uid()
          OR EXISTS (SELECT FROM public.desktop_detached_permit_objects d
                      WHERE d.organization_id = p_organization_id AND d.object_path = p_object_path))
$fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_object_releasable(uuid, text, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.desktop_permit_object_releasable(uuid, text, uuid) TO authenticated;

-- A facility document is read by an administrator of its organization while a
-- permit has it attached, and by the administrator whose own pending
-- reservation names it, for as long as that review is pending: writing an
-- object and reading it back are one operation from the sending session's
-- point of view, and the deployment reads those bytes back to record what it
-- actually wrote. A deletion may also reach an object nothing points at — the
-- administrator's own upload, or one a permit has just released — so that
-- Field Management tidies up after an attach that did not happen, after a
-- replacement and after a removal, exactly as it always has. Nobody else
-- reads any of it, and once the review ends the reservation's own window
-- closes with it.
DO $policy$
DECLARE rule text = pg_get_expr(polqual, polrelid) FROM pg_policy
    WHERE polname = 'facility-permits select' AND polrelid = 'storage.objects'::regclass;
BEGIN
    IF rule IS NULL OR position('is_org_admin' in rule) = 0 THEN
        RAISE EXCEPTION 'Unexpected facility-permits select policy'; END IF;
    IF position('file_path' in rule) > 0 THEN RETURN; END IF;
    ALTER POLICY "facility-permits select" ON storage.objects
        USING (
            bucket_id = 'facility-permits'
            AND CASE
                WHEN name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|jpeg|png)$'
                THEN public.is_org_admin(((storage.foldername(name))[1])::uuid)
                    AND (
                        EXISTS (
                            SELECT FROM public.facility_permits p
                             WHERE p.organization_id = ((storage.foldername(name))[1])::uuid
                               AND p.file_path = name)
                        OR public.desktop_permit_object_stageable(name)
                        OR (
                            storage.allow_any_operation(
                                ARRAY['storage.object.delete', 'storage.object.delete_many'])
                            AND public.desktop_permit_object_releasable(
                                ((storage.foldername(name))[1])::uuid, name, owner)
                        )
                    )
                ELSE false
            END
        );
END $policy$;

-- The ordinary create of a facility document requires the permit it belongs
-- to, which a reviewed transfer installs only on confirmation. A reservation
-- of this administrator's own is therefore also a place they may write, and
-- write again if the first attempt was lost. Everything else about the bucket
-- is unchanged.
DO $policy$
DECLARE rule text = pg_get_expr(polwithcheck, polrelid) FROM pg_policy
    WHERE polname = 'facility-permits org-admin insert' AND polrelid = 'storage.objects'::regclass;
BEGIN
    IF rule IS NULL OR position('facility_permits' in rule) = 0 THEN
        RAISE EXCEPTION 'Unexpected facility-permits insert policy'; END IF;
    IF position('desktop_permit_object_stageable' in rule) = 0 THEN
        ALTER POLICY "facility-permits org-admin insert" ON storage.objects
            WITH CHECK (
                bucket_id = 'facility-permits'
                AND CASE
                    WHEN name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|jpeg|png)$'
                    THEN (public.is_org_admin(((storage.foldername(name))[1])::uuid)
                          AND NOT public.is_demo_org(((storage.foldername(name))[1])::uuid)
                          AND EXISTS (SELECT 1 FROM public.facility_permits p
                                       WHERE p.id = ((storage.foldername(name))[2])::uuid
                                         AND p.organization_id = ((storage.foldername(name))[1])::uuid))
                         OR public.desktop_permit_object_stageable(name)
                    ELSE false
                END
            );
    END IF;
END $policy$;
-- The bucket has no general update rule, and gains none: a reservation of
-- this administrator's own may be written again, and nothing else may be
-- written over at all.
DROP POLICY IF EXISTS "facility-permits staged update" ON storage.objects;
CREATE POLICY "facility-permits staged update"
    ON storage.objects
    FOR UPDATE TO authenticated
    USING (bucket_id = 'facility-permits' AND public.desktop_permit_object_stageable(name))
    WITH CHECK (bucket_id = 'facility-permits' AND public.desktop_permit_object_stageable(name));

-- The extension the bucket's three types are stored under.
CREATE FUNCTION public.desktop_permit_object_extension(p_mime text) RETURNS text
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT CASE p_mime WHEN 'application/pdf' THEN 'pdf' WHEN 'image/jpeg' THEN 'jpg' WHEN 'image/png' THEN 'png' END
$fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_object_extension(text) FROM PUBLIC, anon, authenticated, service_role;

-- Reserves the place one current document will occupy, and says where to put
-- it. Only a document the caller's own operation carries as a permit's current
-- attachment is reserved, and asking twice returns the first answer, so a
-- retry after a lost reply writes the same object again.
CREATE FUNCTION public.desktop_reserve_permit_object(p_organization_id uuid, p_operation_id uuid, p_sha256 text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET timezone = 'UTC' AS $fn$
DECLARE actor uuid = auth.uid(); existing public.desktop_staged_permit_files%ROWTYPE;
    review public.desktop_sync_reviews%ROWTYPE; proposal jsonb; file jsonb; reserved uuid; extension text;
BEGIN
    IF actor IS NULL OR p_organization_id IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Organization administration access required' USING ERRCODE = '42501'; END IF;
    IF p_operation_id IS NULL OR p_sha256 IS NULL OR p_sha256 !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'Name the operation and the document''s digest' USING ERRCODE = '22023'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('desktop_permit_object:' || p_organization_id::text || p_operation_id::text, 0));
    SELECT * INTO existing FROM public.desktop_staged_permit_files
      WHERE organization_id = p_organization_id AND operation_id = p_operation_id AND sha256 = p_sha256;
    IF FOUND THEN
        IF existing.actor_id <> actor THEN
            RAISE EXCEPTION 'This operation belongs to another administrator' USING ERRCODE = '42501'; END IF;
        RETURN jsonb_build_object('organizationId', p_organization_id, 'operationId', p_operation_id,
            'sha256', existing.sha256, 'permitId', existing.permit_id, 'objectPath', existing.object_path,
            'fileName', existing.file_name, 'mime', existing.mime, 'size', existing.byte_length);
    END IF;
    SELECT * INTO review FROM public.desktop_sync_reviews
      WHERE organization_id = p_organization_id AND actor_id = actor AND operation_id = p_operation_id;
    IF NOT FOUND OR review.state <> 'review' OR review.expires_at <= statement_timestamp() THEN
        RAISE EXCEPTION 'This review is no longer pending for this operation. Start a new review.' USING ERRCODE = '40001'; END IF;
    -- The one record of this review whose *current* attachment is this
    -- document. A document named only by a history image is not staged.
    SELECT d INTO proposal FROM jsonb_array_elements(review.decisions) d
      WHERE (d #> '{after}') ->> 'kind' = 'permit' AND (d #> '{after,file}') ->> 'sha256' = p_sha256;
    IF proposal IS NULL THEN
        RAISE EXCEPTION 'This operation does not carry that document as a permit''s current attachment'
            USING ERRCODE = '22023'; END IF;
    file = proposal #> '{after,file}';
    extension = public.desktop_permit_object_extension(file ->> 'mime');
    IF extension IS NULL OR (file ->> 'byteLength')::bigint NOT BETWEEN 1 AND 10485760
       OR btrim(coalesce(file ->> 'name', '')) = '' OR char_length(btrim(file ->> 'name')) > 255
       OR btrim(file ->> 'name') ~ '[/\\]' THEN
        RAISE EXCEPTION 'That document''s recorded type, size or name is unusable' USING ERRCODE = '22023'; END IF;
    -- The identity this permit has here: the one it already has, or a new one
    -- reserved now and kept for the apply.
    -- A permit made in Field Management is its own identity and has no stored
    -- mapping, so the permit is looked for first and the mapping second.
    SELECT fp.id INTO reserved FROM public.facility_permits fp
      WHERE fp.organization_id = p_organization_id
        AND public.desktop_record_lineage(p_organization_id, 'facility_permits', fp.id) = (proposal ->> 'lineage')::uuid;
    IF reserved IS NULL THEN
        SELECT local_id INTO reserved FROM public.desktop_record_lineages
          WHERE organization_id = p_organization_id AND relation_name = 'facility_permits'
            AND lineage = (proposal ->> 'lineage')::uuid;
    END IF;
    IF reserved IS NULL THEN
        reserved = gen_random_uuid();
        INSERT INTO public.desktop_record_lineages(organization_id, relation_name, local_id, lineage)
            VALUES(p_organization_id, 'facility_permits', reserved, (proposal ->> 'lineage')::uuid);
    END IF;
    INSERT INTO public.desktop_staged_permit_files(organization_id, operation_id, sha256, lineage, permit_id,
        object_path, file_name, mime, byte_length, actor_id)
      VALUES(p_organization_id, p_operation_id, p_sha256, (proposal ->> 'lineage')::uuid, reserved,
        p_organization_id::text || '/' || reserved::text || '/' || gen_random_uuid()::text || '.' || extension,
        btrim(file ->> 'name'), file ->> 'mime', (file ->> 'byteLength')::bigint, actor)
      RETURNING * INTO existing;
    RETURN jsonb_build_object('organizationId', p_organization_id, 'operationId', p_operation_id,
        'sha256', existing.sha256, 'permitId', existing.permit_id, 'objectPath', existing.object_path,
        'fileName', existing.file_name, 'mime', existing.mime, 'size', existing.byte_length);
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_reserve_permit_object(uuid, uuid, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.desktop_reserve_permit_object(uuid, uuid, text) TO authenticated;

-- Records the digest the deployment read back from the object it wrote.
--
-- Only the deployment may say what it read: this is granted to the service
-- role alone, so the digest a reviewed apply trusts is never a caller's
-- assertion. The administrator's own authorization was established when their
-- session made the reservation, and that reservation is all this names — the
-- organization, the operation and the digest it was made for.
CREATE FUNCTION public.desktop_record_staged_permit_object(p_organization_id uuid, p_operation_id uuid,
    p_sha256 text, p_content_sha256 text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET timezone = 'UTC' AS $fn$
DECLARE staged public.desktop_staged_permit_files%ROWTYPE; recorded jsonb; held uuid; version text;
BEGIN
    IF p_organization_id IS NULL OR p_operation_id IS NULL OR p_sha256 IS NULL THEN
        RAISE EXCEPTION 'Name the organization, the operation and the document' USING ERRCODE = '22023'; END IF;
    -- The reservation names its own administrator; nothing here reads a
    -- session, and nothing outside this organization and operation is touched.
    SELECT * INTO staged FROM public.desktop_staged_permit_files
      WHERE organization_id = p_organization_id AND operation_id = p_operation_id AND sha256 = p_sha256
      FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'That document was not reserved for this operation' USING ERRCODE = 'P0002'; END IF;
    IF NOT EXISTS (SELECT FROM public.desktop_sync_reviews r
                    WHERE r.organization_id = staged.organization_id AND r.operation_id = staged.operation_id
                      AND r.actor_id = staged.actor_id AND r.state = 'review'
                      AND r.expires_at > statement_timestamp()) THEN
        RAISE EXCEPTION 'This review is no longer pending for this operation. Start a new review.'
            USING ERRCODE = '40001'; END IF;
    IF p_content_sha256 IS DISTINCT FROM staged.sha256 THEN
        RAISE EXCEPTION 'The stored bytes are not the document this operation reserved' USING ERRCODE = '22023'; END IF;
    SELECT o.metadata INTO recorded FROM storage.objects o
      WHERE o.bucket_id = 'facility-permits' AND o.name = staged.object_path;
    IF NOT FOUND OR recorded ->> 'mimetype' IS DISTINCT FROM staged.mime
       OR (recorded ->> 'size') IS DISTINCT FROM staged.byte_length::text THEN
        RAISE EXCEPTION 'The uploaded object is not the document this operation reserved' USING ERRCODE = '22023'; END IF;
    -- The version these bytes were read from, so a later write over the same
    -- path cannot pass as verified.
    SELECT i.object_id, i.object_version INTO held, version
      FROM public.desktop_permit_object_identity(staged.object_path) i;
    UPDATE public.desktop_staged_permit_files
       SET verified_sha256 = p_content_sha256, verified_at = now(),
           verified_object_id = held, verified_object_version = version
     WHERE organization_id = p_organization_id AND operation_id = p_operation_id AND sha256 = p_sha256;
    RETURN jsonb_build_object('organizationId', p_organization_id, 'operationId', p_operation_id,
        'sha256', staged.sha256, 'mime', staged.mime, 'size', staged.byte_length);
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_record_staged_permit_object(uuid, uuid, text, text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.desktop_record_staged_permit_object(uuid, uuid, text, text) TO service_role;
COMMENT ON FUNCTION public.desktop_record_staged_permit_object(uuid, uuid, text, text) IS
  'The deployment''s own record of the bytes it read back from a staged facility document: the service role alone may call it, so the digest a reviewed apply trusts has the deployment''s provenance and not a caller''s. 20261207130000.';

-- What is no longer wanted: every staged document of an operation that was
-- cancelled, has expired or no longer has a review, and every document a
-- permit has released, so long as no permit points at it now. The rows go and
-- the caller removes the objects it is given; a repeat returns nothing more.
-- Field Management removes a replaced document as soon as it replaces it, so
-- this is what tidies the ones a reviewed transfer superseded.
CREATE FUNCTION public.desktop_reclaim_staged_permit_objects(p_organization_id uuid, p_operation_id uuid DEFAULT NULL)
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

-- A permit this organization receives, created at the identity its documents
-- were reserved against. Everything else is admin_create_facility_permit's
-- contract: the same shapes, the same scope rules, the same audit.
CREATE FUNCTION public.admin_adopt_facility_permit(p_organization_id uuid, p_permit_id uuid, p_issuer text,
    p_permit_number text, p_valid_from date, p_valid_to date, p_notes text, p_location_ids uuid[], p_field_ids uuid[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public SET timezone = 'UTC' AS $fn$
DECLARE v_issuer text = btrim(coalesce(p_issuer, ''));
    v_number text = nullif(btrim(coalesce(p_permit_number, '')), '');
    v_notes text = nullif(btrim(coalesce(p_notes, '')), '');
    v_locations uuid[] = ARRAY(SELECT DISTINCT x FROM unnest(coalesce(p_location_ids, ARRAY[]::uuid[])) x WHERE x IS NOT NULL);
    v_fields uuid[] = ARRAY(SELECT DISTINCT x FROM unnest(coalesce(p_field_ids, ARRAY[]::uuid[])) x WHERE x IS NOT NULL);
BEGIN
    IF p_organization_id IS NULL OR p_permit_id IS NULL THEN
        RAISE EXCEPTION 'p_organization_id and p_permit_id are required' USING ERRCODE = '23502'; END IF;
    IF NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Access denied: caller is not an admin of organization %', p_organization_id
            USING ERRCODE = '42501'; END IF;
    IF p_valid_from IS NULL OR p_valid_to IS NULL OR p_valid_to < p_valid_from THEN
        RAISE EXCEPTION 'a permit is valid from a day through a later day' USING ERRCODE = '22023'; END IF;
    IF v_issuer = '' OR char_length(v_issuer) > 200 THEN
        RAISE EXCEPTION 'the issuer is 1 to 200 characters' USING ERRCODE = '22023'; END IF;
    IF cardinality(v_locations) + cardinality(v_fields) NOT BETWEEN 1 AND 200 THEN
        RAISE EXCEPTION 'a permit covers 1 to 200 venues and fields' USING ERRCODE = '22023'; END IF;
    IF EXISTS (SELECT FROM unnest(v_locations) x WHERE NOT EXISTS (
            SELECT FROM public.locations l WHERE l.id = x AND l.organization_id = p_organization_id))
       OR EXISTS (SELECT FROM unnest(v_fields) x WHERE NOT EXISTS (
            SELECT FROM public.fields f WHERE f.id = x AND f.organization_id = p_organization_id)) THEN
        RAISE EXCEPTION 'a permit covers only this organization''s own venues and fields' USING ERRCODE = '22023'; END IF;
    INSERT INTO public.facility_permits(id, organization_id, issuer, permit_number, valid_from, valid_to, notes, created_by)
        VALUES(p_permit_id, p_organization_id, v_issuer, v_number, p_valid_from, p_valid_to, v_notes, auth.uid());
    INSERT INTO public.facility_permit_scopes(organization_id, permit_id, location_id, field_id)
      SELECT p_organization_id, p_permit_id, x, NULL FROM unnest(v_locations) x
      UNION ALL
      SELECT p_organization_id, p_permit_id, NULL, x FROM unnest(v_fields) x;
    PERFORM public.record_audit_event(p_organization_id, 'settings.updated', 'facility_permit', p_permit_id,
        jsonb_build_object('setting', 'facility.permit', 'operation', 'received',
            'current', public.facility_permit_json(p_permit_id, public.org_local_today(p_organization_id))));
    RETURN public.facility_permit_json(p_permit_id, public.org_local_today(p_organization_id));
END $fn$;
REVOKE ALL ON FUNCTION public.admin_adopt_facility_permit(uuid, uuid, text, text, date, date, text, uuid[], uuid[])
    FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON FUNCTION public.admin_adopt_facility_permit(uuid, uuid, text, text, date, date, text, uuid[], uuid[]) IS
  'Internal (the reviewed desktop apply calls it as its owner): creates a received permit at the identity its documents were reserved against, with its venue and field scopes, audited as settings.updated. 20261207130000.';

-- A reviewed permit: its own record, and the history of saving it or of
-- setting its file. The frozen review supplies what the organization holds
-- now, so a document only arrives as a permit's current attachment and the
-- reviewed coverage is this organization's own ground.
CREATE FUNCTION public.desktop_review_permit_record(org uuid, frozen uuid, family uuid, identity uuid,
    proposal jsonb, batch jsonb)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE current_image jsonb; metadata jsonb; file jsonb; resource_id uuid; season text; frame jsonb;
    scope text; expected text;
BEGIN
    IF proposal ->> 'kind' = 'history' THEN
        IF proposal ->> 'league' IS DISTINCT FROM family::text
           OR proposal ->> 'action' NOT IN ('saveFacilityPermit', 'setFacilityPermitFile')
           OR jsonb_typeof(proposal #> '{changes,after}') IS DISTINCT FROM 'object' THEN RETURN false; END IF;
        season = proposal #>> '{changes,seasonId}';
        resource_id = (proposal #>> '{changes,after,id}')::uuid;
        IF season IS NOT NULL AND (SELECT r.content ->> 'kind' FROM public.desktop_league_snapshot_records r
             WHERE r.organization_id = org AND r.snapshot_id = frozen AND r.lineage = season::uuid)
           IS DISTINCT FROM 'season' THEN RETURN false; END IF;
        -- Both images describe the same permit.
        FOR frame IN SELECT v FROM (VALUES(proposal #> '{changes,before}'), (proposal #> '{changes,after}')) AS images(v)
            WHERE jsonb_typeof(v) = 'object' LOOP
            IF (frame ->> 'id')::uuid IS DISTINCT FROM resource_id THEN RETURN false; END IF;
        END LOOP;
        RETURN resource_id IS NOT NULL;
    END IF;
    IF proposal ->> 'kind' IS DISTINCT FROM 'permit' THEN RETURN false; END IF;
    metadata = proposal -> 'metadata';
    file = nullif(proposal -> 'file', 'null'::jsonb);
    IF (metadata ->> 'id')::uuid IS DISTINCT FROM identity THEN RETURN false; END IF;
    SELECT r.content INTO current_image FROM public.desktop_league_snapshot_records r
      WHERE r.organization_id = org AND r.snapshot_id = frozen AND r.lineage = identity;
    -- A permit this organization already holds keeps its document unless the
    -- review brings another: a reviewed change never empties one.
    IF current_image IS NOT NULL THEN
        IF current_image ->> 'kind' IS DISTINCT FROM 'permit' THEN RETURN false; END IF;
        IF file IS NULL AND nullif(current_image -> 'file', 'null'::jsonb) IS NOT NULL THEN RETURN false; END IF;
    END IF;
    IF file IS NOT NULL AND (public.desktop_permit_object_extension(file ->> 'mime') IS NULL
        OR (file ->> 'sha256') !~ '^[0-9a-f]{64}$'
        OR (file ->> 'byteLength')::bigint NOT BETWEEN 1 AND 10485760
        OR btrim(coalesce(file ->> 'name', '')) = '' OR char_length(btrim(file ->> 'name')) > 255
        OR btrim(file ->> 'name') ~ '[/\\]') THEN RETURN false; END IF;
    -- Its coverage is ground this organization holds, named portably.
    IF jsonb_typeof(metadata -> 'locationIds') IS DISTINCT FROM 'array'
       OR jsonb_typeof(metadata -> 'fieldIds') IS DISTINCT FROM 'array'
       OR jsonb_array_length(metadata -> 'locationIds') + jsonb_array_length(metadata -> 'fieldIds') NOT BETWEEN 1 AND 200 THEN
        RETURN false; END IF;
    FOREACH scope IN ARRAY ARRAY['locationIds', 'fieldIds'] LOOP
        -- The kind each list must name, held in a value of its own: a bare
        -- CASE is not an expression this comparison accepts.
        expected = CASE scope WHEN 'locationIds' THEN 'location' ELSE 'field' END;
        IF EXISTS (SELECT FROM jsonb_array_elements_text(metadata -> scope) x(id)
                    WHERE (SELECT r.content #>> '{data,kind}' FROM public.desktop_league_snapshot_records r
                            WHERE r.organization_id = org AND r.snapshot_id = frozen AND r.lineage = x.id::uuid)
                      IS DISTINCT FROM expected) THEN
            RETURN false; END IF;
    END LOOP;
    RETURN btrim(coalesce(metadata ->> 'issuer', '')) <> ''
       AND (metadata ->> 'validFrom') <= (metadata ->> 'validTo');
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_review_permit_record(uuid, uuid, uuid, uuid, jsonb, jsonb)
    FROM PUBLIC, anon, authenticated, service_role;

-- The ground a received permit covers, in this organization's own keys. A
-- venue or field this organization made itself has an ordinary identity and
-- needs no stored mapping, so each one is resolved by the same canonical
-- lineage the snapshot showed the sender. Every requested one must resolve:
-- a permit's coverage is never quietly shortened.
CREATE FUNCTION public.desktop_permit_scope_ids(p_organization_id uuid, p_relation text, p_lineages jsonb)
RETURNS uuid[] LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $fn$
DECLARE wanted uuid[]; found uuid[];
BEGIN
    SELECT coalesce(array_agg(DISTINCT x.id::uuid), ARRAY[]::uuid[]) INTO wanted
      FROM jsonb_array_elements_text(coalesce(p_lineages, '[]'::jsonb)) x(id);
    IF cardinality(wanted) = 0 THEN RETURN ARRAY[]::uuid[]; END IF;
    IF p_relation = 'locations' THEN
        SELECT coalesce(array_agg(l.id ORDER BY l.id), ARRAY[]::uuid[]) INTO found
          FROM public.locations l
         WHERE l.organization_id = p_organization_id
           AND public.desktop_record_lineage(p_organization_id, 'locations', l.id) = ANY(wanted);
    ELSIF p_relation = 'fields' THEN
        SELECT coalesce(array_agg(f.id ORDER BY f.id), ARRAY[]::uuid[]) INTO found
          FROM public.fields f
         WHERE f.organization_id = p_organization_id
           AND public.desktop_record_lineage(p_organization_id, 'fields', f.id) = ANY(wanted);
    ELSE
        RAISE EXCEPTION 'A permit covers venues and fields' USING ERRCODE = '22023';
    END IF;
    IF cardinality(found) <> cardinality(wanted) THEN
        RAISE EXCEPTION 'A venue or field this permit covers is not one of this organization''s own'
            USING ERRCODE = '22023'; END IF;
    RETURN found;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_scope_ids(uuid, text, jsonb) FROM PUBLIC, anon, authenticated, service_role;

-- Attaches the document a reviewed permit now has, from the staged object the
-- deployment verified. A document the permit already holds is left alone, so a
-- review that changes only the dates or the coverage reuses it.
CREATE FUNCTION public.desktop_attach_reviewed_permit_file(p_organization_id uuid, p_operation_id uuid,
    p_permit_id uuid, p_file jsonb, p_current jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET timezone = 'UTC' AS $fn$
DECLARE staged public.desktop_staged_permit_files%ROWTYPE; held uuid; version text;
BEGIN
    IF p_file IS NULL OR p_file = 'null'::jsonb THEN RETURN; END IF;
    -- The same bytes the permit already has: nothing to attach, nothing to
    -- supersede.
    IF p_current IS NOT NULL AND (p_current -> 'file') IS NOT DISTINCT FROM p_file THEN RETURN; END IF;
    SELECT * INTO staged FROM public.desktop_staged_permit_files s
      WHERE s.organization_id = p_organization_id AND s.operation_id = p_operation_id
        AND s.sha256 = p_file ->> 'sha256' AND s.permit_id = p_permit_id
        AND s.verified_sha256 IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'This document''s bytes have not arrived for this operation. Send them again.'
            USING ERRCODE = '40001'; END IF;
    IF staged.mime IS DISTINCT FROM p_file ->> 'mime'
       OR staged.byte_length IS DISTINCT FROM (p_file ->> 'byteLength')::bigint THEN
        RAISE EXCEPTION 'This document is not the one the review recorded' USING ERRCODE = '22023'; END IF;
    -- The object must still be the one those bytes were read from.
    SELECT i.object_id, i.object_version INTO held, version
      FROM public.desktop_permit_object_identity(staged.object_path) i;
    IF held IS DISTINCT FROM staged.verified_object_id
       OR version IS DISTINCT FROM staged.verified_object_version THEN
        RAISE EXCEPTION 'This document changed after it was sent. Send it again.' USING ERRCODE = '40001'; END IF;
    PERFORM public.admin_set_facility_permit_file(p_organization_id, p_permit_id, staged.object_path, staged.file_name);
    -- The deployment has read these bytes, so this administrator's view of the
    -- organization's current documents is ready for the next download.
    INSERT INTO public.desktop_current_permit_digests(organization_id, permit_id, actor_id,
            object_id, object_version, sha256)
        VALUES(p_organization_id, p_permit_id, staged.actor_id, held, version, staged.verified_sha256)
      ON CONFLICT (organization_id, permit_id, actor_id) DO UPDATE
        SET object_id = excluded.object_id, object_version = excluded.object_version,
            sha256 = excluded.sha256;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_attach_reviewed_permit_file(uuid, uuid, uuid, jsonb, jsonb)
    FROM PUBLIC, anon, authenticated, service_role;

-- The kinds this migration admits, named once so the preview and its tests
-- agree on them.
CREATE FUNCTION public.desktop_permit_edit_kind(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
 SELECT coalesce(p->>'kind'='permit' OR (p->>'kind'='history'
   AND p->>'action' IN ('saveFacilityPermit','setFacilityPermitFile')),false)
$fn$;
REVOKE ALL ON FUNCTION public.desktop_permit_edit_kind(jsonb) FROM PUBLIC, anon, authenticated, service_role;

DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '95d3fa15e17aa83f220deb391b40eb3c' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  -- A permit and its history reach the review of an organization this league
  -- is already connected to.
  stmt=replace(stmt,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$,$part$AND NOT (NOT adoption AND public.desktop_permit_edit_kind(o))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE$part$);
  stmt=replace(stmt,$part$        ELSIF kind='player' AND action='update' THEN$part$,$part$        ELSIF NOT adoption AND public.desktop_permit_edit_kind(coalesce(nullif(value->'value','null'::jsonb),current_content)) AND action<>'unchanged' THEN
            label='Facility permit';
            IF (kind='history' AND action<>'add') OR (kind<>'history' AND action NOT IN ('add','update','remove')) OR
               (action<>'remove' AND public.desktop_review_permit_record(p_organization_id,frozen,p_family_id,row.id,
                  coalesce(nullif(value->'value','null'::jsonb),incoming),p_changes) IS NOT TRUE) THEN
                blocked='Review this permit, its document and the venues and fields it covers in Field Management.';
            END IF;
        ELSIF kind='player' AND action='update' THEN$part$);
  EXECUTE stmt;
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND prosrc LIKE '%desktop_review_permit_record%')<>1 THEN
    RAISE EXCEPTION 'desktop_preview_organization_changes did not take the permit branch'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'e49f63d29e541f886dff27c2f8edc192' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  -- The permits this review touches are locked with the rest of the operation.
  stmt=replace(stmt,$part$    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$,$part$    PERFORM fp.id FROM public.facility_permits fp JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'facility_permits',fp.id)=(r->>'id')::uuid
        WHERE fp.organization_id=p_organization_id AND r->>'kind'='permit' ORDER BY fp.id FOR UPDATE OF fp;
    PERFORM p.id FROM public.players p JOIN jsonb_array_elements(s.review->'changes')$part$);
  -- A received permit is created at the identity its document was reserved
  -- against, kept up to date through the ordinary writer, and removed by it.
  stmt=replace(stmt,$part$            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$,$part$            ELSIF decision->>'kind'='permit' AND decision->>'action' IN ('add','update') THEN
                -- The permit this organization holds under that identity, however it came to
                -- hold it: one made in Field Management has no stored mapping and is its own
                -- identity. Failing that, the identity its document was reserved against.
                SELECT fp.id INTO remote_id FROM public.facility_permits fp WHERE fp.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'facility_permits',fp.id)=(decision->>'id')::uuid;
                IF remote_id IS NULL THEN
                    SELECT m.local_id INTO remote_id FROM public.desktop_record_lineages m
                      WHERE m.organization_id=p_organization_id AND m.relation_name='facility_permits'
                        AND m.lineage=(decision->>'id')::uuid;
                END IF;
                IF remote_id IS NULL THEN
                    remote_id=gen_random_uuid();
                    INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage)
                        VALUES(p_organization_id,'facility_permits',remote_id,(decision->>'id')::uuid);
                END IF;
                IF EXISTS(SELECT FROM public.facility_permits fp WHERE fp.organization_id=p_organization_id AND fp.id=remote_id) THEN
                    PERFORM public.admin_update_facility_permit(p_organization_id,remote_id,
                      item.proposal#>>'{after,metadata,issuer}',item.proposal#>>'{after,metadata,permitNumber}',
                      (item.proposal#>>'{after,metadata,validFrom}')::date,(item.proposal#>>'{after,metadata,validTo}')::date,
                      item.proposal#>>'{after,metadata,notes}',
                      public.desktop_permit_scope_ids(p_organization_id,'locations',item.proposal#>'{after,metadata,locationIds}'),
                      public.desktop_permit_scope_ids(p_organization_id,'fields',item.proposal#>'{after,metadata,fieldIds}'));
                ELSE
                    PERFORM public.admin_adopt_facility_permit(p_organization_id,remote_id,
                      item.proposal#>>'{after,metadata,issuer}',item.proposal#>>'{after,metadata,permitNumber}',
                      (item.proposal#>>'{after,metadata,validFrom}')::date,(item.proposal#>>'{after,metadata,validTo}')::date,
                      item.proposal#>>'{after,metadata,notes}',
                      public.desktop_permit_scope_ids(p_organization_id,'locations',item.proposal#>'{after,metadata,locationIds}'),
                      public.desktop_permit_scope_ids(p_organization_id,'fields',item.proposal#>'{after,metadata,fieldIds}'));
                END IF;
                PERFORM public.desktop_attach_reviewed_permit_file(p_organization_id,p_operation_id,remote_id,
                  item.proposal#>'{after,file}',item.proposal->'before');
            ELSIF decision->>'kind'='permit' AND decision->>'action'='remove' THEN
                SELECT fp.id INTO STRICT remote_id FROM public.facility_permits fp WHERE fp.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'facility_permits',fp.id)=(decision->>'id')::uuid;
                PERFORM public.admin_delete_facility_permit(p_organization_id,remote_id);
            ELSIF decision->>'kind'='player' AND decision->>'action'='update' THEN$part$);
  EXECUTE stmt;
  IF (SELECT count(*) FROM pg_proc WHERE oid=fn AND prosrc LIKE '%admin_adopt_facility_permit%'
      AND prosrc LIKE '%desktop_attach_reviewed_permit_file%')<>1 THEN
    RAISE EXCEPTION 'desktop_apply_organization_changes did not take the permit branches'; END IF;
END $change$;
