-- Where a sent current document waits: the identity reserved for its permit,
-- the private place its bytes go, the same answer on a retry, and what is
-- reclaimed when the operation never completes.
BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(19);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() org,gen_random_uuid() season,gen_random_uuid() park,gen_random_uuid() lineage,
       gen_random_uuid() other_lineage,gen_random_uuid() operation,gen_random_uuid() stale_operation,
       gen_random_uuid() preview,gen_random_uuid() stale_preview,gen_random_uuid() family \gset
\set sha 'aaaaaaaabbbbbbbbccccccccddddddddeeeeeeeeffffffff00000000111111'
\set digest :sha '11'
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Receiving league','receive-permits-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,season_start,season_end,timezone)
  VALUES(:'season',:'org','Autumn','active',2027,'2027-09-01','2027-11-20','UTC');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','Riverside Park');

-- One review of this administrator's, carrying a permit whose current
-- attachment is the document below, and one whose review has expired.
CREATE FUNCTION pg_temp.permit_record(lineage uuid,digest text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $fn$
  SELECT jsonb_build_object('lineage',lineage,'before',NULL,'after',jsonb_build_object(
    'kind','permit','metadata',jsonb_build_object('id',lineage,'issuer','City of Riverside','permitNumber','RIV-1',
      'validFrom','2027-09-01','validTo','2027-11-20','notes',NULL,'locationIds',jsonb_build_array(),'fieldIds',jsonb_build_array()),
    'file',jsonb_build_object('name','Riverside.pdf','mime','application/pdf','byteLength',2048,'sha256',digest)))
$fn$;
INSERT INTO public.desktop_sync_reviews(id,organization_id,actor_id,operation_id,family_id,base_revision,
    request_digest,expires_at,review,decisions,adopt_family,state)
  VALUES(:'preview',:'org',:'alice',:'operation',:'family',1,sha256('{}'::bytea),
      statement_timestamp()+interval '30 minutes','{}'::jsonb,
      jsonb_build_array(pg_temp.permit_record(:'lineage',:'digest')),false,'review'),
    (:'stale_preview',:'org',:'alice',:'stale_operation',:'family',1,sha256('[]'::bytea),
      statement_timestamp()-interval '1 minute','{}'::jsonb,
      jsonb_build_array(pg_temp.permit_record(:'other_lineage',:'digest')),false,'review');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_reserve_permit_object(:'org',:'operation',:'digest') AS reservation \gset
SELECT is(:'reservation'::jsonb->>'mime','application/pdf','the reservation reports the document the review recorded');
SELECT is((:'reservation'::jsonb->>'size')::bigint,2048::bigint,'and its recorded size');
SELECT ok(:'reservation'::jsonb->>'objectPath' LIKE :'org'||'/'||(:'reservation'::jsonb->>'permitId')||'/%.pdf',
  'the bytes go to the folder the reserved permit identity owns');
RESET ROLE;
SELECT is((SELECT local_id::text FROM public.desktop_record_lineages WHERE organization_id=:'org'
    AND relation_name='facility_permits' AND lineage=:'lineage'),:'reservation'::jsonb->>'permitId',
  'that identity is the one the permit will keep here');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
-- Nothing points at the reserved place yet.
SELECT is((SELECT count(*) FROM public.facility_permits WHERE organization_id=:'org'),0::bigint,
  'no permit exists before the reviewed apply');
SELECT is(public.desktop_reserve_permit_object(:'org',:'operation',:'digest'),:'reservation'::jsonb,
  'asking again returns the same place, so a retry uploads the same object');
SELECT throws_ok(format('SELECT public.desktop_reserve_permit_object(%L,%L,%L)',:'org',:'operation',repeat('b',64)),
  '22023',NULL,'a document this operation does not carry is not reserved');
SELECT throws_ok(format('SELECT public.desktop_reserve_permit_object(%L,%L,%L)',:'org',:'stale_operation',:'digest'),
  '40001',NULL,'an expired review reserves nothing');
-- The bytes must really be there, and be what was reserved.
-- Only the deployment records what it read: an administrator's own session
-- cannot make that claim at all.
SELECT throws_ok(format('SELECT public.desktop_record_staged_permit_object(%L,%L,%L,%L)',:'org',:'operation',:'digest',:'digest'),
  '42501',NULL,'an administrator may not record a document''s bytes themselves');
SET LOCAL ROLE service_role;
SELECT throws_ok(format('SELECT public.desktop_record_staged_permit_object(%L,%L,%L,%L)',:'org',:'operation',:'digest',:'digest'),
  '22023',NULL,'an unrecorded object is not accepted as uploaded');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
RESET ROLE;
INSERT INTO storage.objects(bucket_id,name,metadata)
  VALUES('facility-permits',:'reservation'::jsonb->>'objectPath','{"size": 2048, "mimetype": "application/pdf"}');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE service_role;
SELECT is(public.desktop_record_staged_permit_object(:'org',:'operation',:'digest',:'digest')->>'sha256',:'digest',
  'the uploaded object is accepted once Storage has it');
SELECT throws_ok(format('SELECT public.desktop_record_staged_permit_object(%L,%L,%L,%L)',:'org',:'operation',:'digest',repeat('c',64)),
  '22023',NULL,'bytes whose digest is not the reserved one are never recorded as verified');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT is(public.desktop_reclaim_staged_permit_objects(:'org',:'operation')->'objectPaths','[]'::jsonb,
  'a document of a pending review is not reclaimed');
SELECT ok(NOT public.desktop_permit_object_releasable(:'org',:'reservation'::jsonb->>'objectPath',:'alice'),
  'nor may another administrator remove it while that review is pending');
RESET ROLE;
DELETE FROM public.desktop_sync_reviews WHERE organization_id=:'org' AND operation_id=:'operation';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT is(public.desktop_reclaim_staged_permit_objects(:'org',NULL),
  jsonb_build_object('organizationId',:'org','objectPaths',jsonb_build_array(:'reservation'::jsonb->>'objectPath')),
  'once its review is gone the document is handed back for removal');
-- 20261207150000: the record outlives the object, so a removal that did not
-- happen is offered again, and any administrator may carry it out.
SELECT is(public.desktop_reclaim_staged_permit_objects(:'org',NULL)->'objectPaths',
  jsonb_build_array(:'reservation'::jsonb->>'objectPath'),
  'and is handed back again for as long as Storage still holds it');
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT ok(public.desktop_permit_object_releasable(:'org',:'reservation'::jsonb->>'objectPath',:'alice'),
  'another administrator may remove the abandoned upload');
RESET ROLE;
SET LOCAL storage.allow_delete_query = 'true';
DELETE FROM storage.objects WHERE bucket_id='facility-permits' AND name=:'reservation'::jsonb->>'objectPath';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT is(public.desktop_reclaim_staged_permit_objects(:'org',NULL)->'objectPaths','[]'::jsonb,
  'once the object is gone there is nothing left to hand back');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.desktop_staged_permit_files WHERE organization_id=:'org'),0::bigint,
  'and its record is forgotten');

SELECT finish();
ROLLBACK;
