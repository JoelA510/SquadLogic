BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(12);
\set owner '11111111-1111-1111-1111-111111111111'
\set colleague '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() AS org,gen_random_uuid() AS loc,gen_random_uuid() AS permit,gen_random_uuid() AS obj,
       repeat('a',64) AS sha \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Document test','current-document-test');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'owner','admin'),(:'org',:'colleague','admin');
INSERT INTO public.locations(id,organization_id,name,lighting_available) VALUES(:'loc',:'org','South park',true);
SELECT :'org'||'/'||:'permit'||'/'||gen_random_uuid()||'.pdf' AS path \gset
INSERT INTO storage.objects(id,bucket_id,name,metadata) VALUES(:'obj','facility-permits',:'path','{"mimetype":"application/pdf","size":13}');
INSERT INTO public.facility_permits(id,organization_id,issuer,valid_from,valid_to,file_path,file_mime,file_name,file_size)
 VALUES(:'permit',:'org','Town','2027-01-01','2027-12-31',:'path','application/pdf','Permit.pdf',13);
INSERT INTO public.facility_permit_scopes(organization_id,permit_id,location_id) VALUES(:'org',:'permit',:'loc');
SELECT set_config('request.jwt.claim.sub',:'owner',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'SLP01',NULL,
  'the first download verifies a document already in ordinary website storage');
SELECT public.desktop_permit_files_to_verify(:'org')->0 AS item \gset
SELECT is(:'item'::jsonb->>'object_path',:'path','preparation identifies the currently attached object');
SELECT throws_ok(format('SELECT public.desktop_record_permit_digest(%L,%L,%L,%L,%L)',:'org',:'permit',gen_random_uuid(),:'item'::jsonb->>'object_version',:'sha'),
  '40001',NULL,'a replaced object cannot supply a digest');
SELECT public.desktop_record_permit_digest(:'org',:'permit',:'obj',:'item'::jsonb->>'object_version',:'sha');
SELECT is(public.desktop_permit_files_to_verify(:'org'),'[]'::jsonb,'restarting verification reuses a checked current object');
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS snap \gset
SELECT is((SELECT r#>'{content,file}' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',:'snap')->'records') r
  WHERE r->>'lineage'=:'permit'),jsonb_build_object('name','Permit.pdf','mime','application/pdf','byteLength',13,'sha256',:'sha'),
  'the frozen permit contains the actual identity needed by the desktop reader');
SELECT is(public.desktop_read_snapshot_permit(:'org',:'snap',:'sha')->>'object_path',:'path','the current file can be read through the selected snapshot');
SELECT throws_ok(format('SELECT public.desktop_read_snapshot_permit(%L,%L,%L)',:'org',:'snap',repeat('b',64)),'PT409',NULL,'an unrelated digest cannot select a file');
SELECT set_config('request.jwt.claim.sub',:'colleague',true);
SELECT is(jsonb_array_length(public.desktop_permit_files_to_verify(:'org')),1,'another administrator verifies their own copy');
SELECT throws_ok(format('SELECT public.desktop_read_snapshot_permit(%L,%L,%L)',:'org',:'snap',:'sha'),'PT409',NULL,'a different administrator cannot reuse the frozen read');
RESET ROLE;
UPDATE public.facility_permits SET file_path=NULL,file_name=NULL,file_mime=NULL,file_size=NULL WHERE id=:'permit';
SELECT is((SELECT count(*) FROM public.desktop_current_permit_digests WHERE permit_id=:'permit'),0::bigint,'detaching the document clears its cached identity');
SELECT set_config('request.jwt.claim.sub',:'owner',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_read_snapshot_permit(%L,%L,%L)',:'org',:'snap',:'sha'),'PT409',NULL,'the earlier snapshot cannot retrieve a detached document');
SELECT set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true);
SELECT throws_ok(format('SELECT public.desktop_permit_files_to_verify(%L)',:'org'),'42501',NULL,'a nonmember cannot find attached documents');
SELECT * FROM finish();
ROLLBACK;
