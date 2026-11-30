-- Receiving a facility permit end to end: the ordinary preview of a permit an
-- organization does not hold, its document sent and verified, the confirmed
-- apply, what an independent administrator then reads through the ordinary
-- permit reader, a review that reuses the document it already has, a
-- replacement, and a removal.
BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(16);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() org,gen_random_uuid() season,gen_random_uuid() park,gen_random_uuid() permit_lineage,
       gen_random_uuid() first_op,gen_random_uuid() reuse_op,gen_random_uuid() replace_op,gen_random_uuid() remove_op \gset
\set first_digest 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
\set next_digest 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Receiving league','receive-install-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,season_start,season_end,timezone)
  VALUES(:'season',:'org','Autumn','active',2027,'2027-09-01','2027-11-20','UTC');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','Riverside Park');
-- The portable identifiers this organization uses, read as the fixture owner:
-- desktop_record_lineage is internal.
SELECT public.desktop_record_lineage(:'org','locations',:'park') AS park_lineage \gset

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
CREATE FUNCTION pg_temp.propose(org uuid,op uuid,rev text,lineage uuid,prior jsonb,incoming jsonb) RETURNS jsonb LANGUAGE sql VOLATILE AS $fn$
 SELECT public.desktop_preview_organization_changes(org,op,org,rev::bigint,jsonb_build_array(jsonb_build_object('lineage',lineage,'base',prior,'incoming',incoming)))
$fn$;
CREATE FUNCTION pg_temp.permit(lineage uuid,park text,digest text,valid_to text,name text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $fn$
 SELECT jsonb_build_object('kind','permit','metadata',jsonb_build_object('id',lineage,'issuer','City of Riverside',
   'permitNumber','RIV-2027-4','validFrom','2027-09-01','validTo',valid_to,'notes',NULL,
   'locationIds',jsonb_build_array(park),'fieldIds',jsonb_build_array()),
   'file',CASE WHEN digest IS NULL THEN NULL ELSE jsonb_build_object('name',name,'mime','application/pdf',
     'byteLength',2048,'sha256',digest) END)
$fn$;

-- ── The permit this organization does not hold yet ─────────────────────────
SELECT public.desktop_begin_organization_snapshot(:'org') frame \gset
SELECT pg_temp.propose(:'org',:'first_op',:'frame'::jsonb->>'revision',:'permit_lineage',NULL,
  pg_temp.permit(:'permit_lineage',:'park_lineage',:'first_digest','2027-11-20','Riverside 2027.pdf')) review \gset
SELECT is(:'review'::jsonb#>>'{changes,0,label}','Facility permit','a permit reaches the ordinary review');
SELECT ok(:'review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'review'::jsonb#>>'{changes,0,action}'='add',
  'and is reviewed as an addition, with nothing to resolve');
-- Its document is sent while the review is pending.
SELECT public.desktop_reserve_permit_object(:'org',:'first_op',:'first_digest') AS first_place \gset
RESET ROLE;
INSERT INTO storage.objects(bucket_id,name,owner,metadata)
  VALUES('facility-permits',:'first_place'::jsonb->>'objectPath',:'alice','{"size": 2048, "mimetype": "application/pdf"}');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE service_role;
SELECT is(public.desktop_record_staged_permit_object(:'org',:'first_op',:'first_digest',:'first_digest')->>'sha256',
  :'first_digest','the deployment records the digest of the bytes it wrote');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT is((SELECT count(*) FROM public.facility_permits WHERE organization_id=:'org'),0::bigint,
  'nothing is installed before the confirmation');
SELECT public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'first_op','{}') receipt \gset
SELECT is((SELECT jsonb_build_array(id::text,issuer,permit_number,file_path,file_name,file_mime,file_size)
    FROM public.facility_permits WHERE organization_id=:'org'),
  jsonb_build_array(:'first_place'::jsonb->>'permitId','City of Riverside','RIV-2027-4',
    :'first_place'::jsonb->>'objectPath','Riverside 2027.pdf','application/pdf',2048),
  'the confirmed apply installs the permit at its reserved identity with that document attached');
SELECT is((SELECT count(*) FROM public.facility_permit_scopes WHERE organization_id=:'org' AND location_id=:'park'),1::bigint,
  'and the venue it covers is this organization''s own');
SELECT is(public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'first_op','{}'),
  :'receipt'::jsonb,'a repeated confirmation returns the first receipt');

-- ── What another administrator reads, through the ordinary reader ──────────
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT is((SELECT jsonb_agg(jsonb_build_array(p->>'issuer',p#>>'{file,name}',p#>>'{file,path}'))
    FROM jsonb_array_elements(public.get_facility_permits(:'org')->'permits') p),
  jsonb_build_array(jsonb_build_array('City of Riverside','Riverside 2027.pdf',:'first_place'::jsonb->>'objectPath')),
  'an independent administrator opens the received permit and its document in Field Management');

-- ── A review that changes only the dates keeps the document ───────────────
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_begin_organization_snapshot(:'org') held \gset
SELECT pg_temp.propose(:'org',:'reuse_op',:'held'::jsonb->>'revision',:'permit_lineage',
  (SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'held'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') v
    WHERE v->>'lineage'=:'permit_lineage'),
  pg_temp.permit(:'permit_lineage',:'park_lineage',:'first_digest','2027-12-15','Riverside 2027.pdf')) reuse \gset
SELECT ok(:'reuse'::jsonb#>>'{changes,0,blockedReason}' IS NULL,'a later change to the dates alone is reviewed');
SELECT public.desktop_apply_organization_changes(:'org',(:'reuse'::jsonb->>'previewId')::uuid,:'reuse_op','{}');
SELECT is((SELECT jsonb_build_array(valid_to::text,file_path) FROM public.facility_permits WHERE organization_id=:'org'),
  jsonb_build_array('2027-12-15',:'first_place'::jsonb->>'objectPath'),
  'it keeps the document it already has, with no further bytes sent');

-- ── A replacement supersedes the document ─────────────────────────────────
SELECT public.desktop_begin_organization_snapshot(:'org') before_replace \gset
SELECT pg_temp.propose(:'org',:'replace_op',:'before_replace'::jsonb->>'revision',:'permit_lineage',
  (SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'before_replace'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') v
    WHERE v->>'lineage'=:'permit_lineage'),
  pg_temp.permit(:'permit_lineage',:'park_lineage',:'next_digest','2027-12-15','Riverside amended.pdf')) replacement \gset
SELECT public.desktop_reserve_permit_object(:'org',:'replace_op',:'next_digest') AS next_place \gset
RESET ROLE;
INSERT INTO storage.objects(bucket_id,name,owner,metadata)
  VALUES('facility-permits',:'next_place'::jsonb->>'objectPath',:'alice','{"size": 2048, "mimetype": "application/pdf"}');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE service_role;
SELECT public.desktop_record_staged_permit_object(:'org',:'replace_op',:'next_digest',:'next_digest');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_apply_organization_changes(:'org',(:'replacement'::jsonb->>'previewId')::uuid,:'replace_op','{}');
SELECT is((SELECT jsonb_build_array(file_path,file_name) FROM public.facility_permits WHERE organization_id=:'org'),
  jsonb_build_array(:'next_place'::jsonb->>'objectPath','Riverside amended.pdf'),
  'the replacement becomes the permit''s current document');
SELECT is(public.desktop_reclaim_staged_permit_objects(:'org',NULL)->'objectPaths',
  jsonb_build_array(:'first_place'::jsonb->>'objectPath'),
  'and the document it superseded is handed back for removal');
-- 20261207150000: the caller removes it, and only then is it forgotten.
RESET ROLE;
SET LOCAL storage.allow_delete_query = 'true';
DELETE FROM storage.objects WHERE bucket_id='facility-permits' AND name=:'first_place'::jsonb->>'objectPath';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT is(public.desktop_reclaim_staged_permit_objects(:'org',NULL)->'objectPaths','[]'::jsonb,
  'once removed it is not handed back again');

-- ── A removal takes the permit and releases its document ──────────────────
SELECT public.desktop_begin_organization_snapshot(:'org') before_remove \gset
SELECT pg_temp.propose(:'org',:'remove_op',:'before_remove'::jsonb->>'revision',:'permit_lineage',
  (SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'before_remove'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') v
    WHERE v->>'lineage'=:'permit_lineage'),NULL) removal \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'removal'::jsonb->>'previewId')::uuid,:'remove_op','{}');
SELECT is((SELECT count(*) FROM public.facility_permits WHERE organization_id=:'org'),0::bigint,
  'the permit is removed through the ordinary writer');
SELECT is(public.desktop_reclaim_staged_permit_objects(:'org',NULL)->'objectPaths',
  jsonb_build_array(:'next_place'::jsonb->>'objectPath'),
  'and its last document is released for removal too');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.desktop_detached_permit_objects WHERE organization_id=:'org'),1::bigint,
  'with its record kept until that removal has happened');

SELECT finish();
ROLLBACK;
