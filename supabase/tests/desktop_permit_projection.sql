BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(6);
\set admin '11111111-1111-1111-1111-111111111111'
SELECT gen_random_uuid() AS org, gen_random_uuid() AS venue, gen_random_uuid() AS field,
       gen_random_uuid() AS permit, gen_random_uuid() AS original_field \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Permit review','typed-permit-test');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'admin','admin');
INSERT INTO public.locations(id,organization_id,name,lighting_available) VALUES(:'venue',:'org','North venue',false);
INSERT INTO public.fields(id,organization_id,location_id,name,active) VALUES(:'field',:'org',:'venue','Field A',true);
INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage)
  VALUES(:'org','fields',:'field',:'original_field');
INSERT INTO public.facility_permits(id,organization_id,issuer,permit_number,valid_from,valid_to,notes)
  VALUES(:'permit',:'org','District','007','2027-01-02','2027-11-30','Use the side entrance');
INSERT INTO public.facility_permit_scopes(permit_id,organization_id,location_id) VALUES(:'permit',:'org',:'venue');
INSERT INTO public.facility_permit_scopes(permit_id,organization_id,field_id) VALUES(:'permit',:'org',:'field');
SELECT set_config('request.jwt.claim.sub',:'admin',true);
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'org',:'snapshot') AS page \gset
SELECT v->'content' AS record FROM jsonb_array_elements(:'page'::jsonb->'records') v
  WHERE v->>'lineage'=:'permit' \gset
SELECT is(:'record'::jsonb,jsonb_build_object('kind','permit','metadata',jsonb_build_object(
  'id',:'permit','issuer','District','permitNumber','007','validFrom','2027-01-02','validTo','2027-11-30',
  'notes','Use the side entrance','locationIds',jsonb_build_array(:'venue'),'fieldIds',jsonb_build_array(:'original_field')),'file',NULL),
  'the source record retains its number, dates, venue and original field identity');
SELECT is((SELECT count(*) FROM jsonb_array_elements(:'page'::jsonb->'records') v WHERE v#>>'{content,kind}'='permit'),
  1::bigint,'two scopes transfer one permit');
RESET ROLE;
UPDATE public.facility_permits SET issuer='New district' WHERE id=:'permit';
SET LOCAL ROLE authenticated;
SELECT is((SELECT v#>>'{content,metadata,issuer}' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',:'snapshot')->'records') v
  WHERE v->>'lineage'=:'permit'),'District','a later edit does not change the frozen snapshot');
RESET ROLE;
DELETE FROM public.facility_permit_scopes WHERE permit_id=:'permit';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'0A000',NULL,
  'a permit with every scope retired cannot disappear from the download');
RESET ROLE;
INSERT INTO public.facility_permit_scopes(permit_id,organization_id,location_id) VALUES(:'permit',:'org',:'venue');
UPDATE public.facility_permits SET file_path=:'org'||'/'||:'permit'||'/'||gen_random_uuid()||'.pdf',
  file_name='Facility.pdf',file_size=12,file_mime='application/pdf' WHERE id=:'permit';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'SLP01',NULL,
  'an unverified attachment cannot be turned into a permit without a file');
SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true);
SELECT throws_ok(format('SELECT public.desktop_read_organization_snapshot(%L,%L)',:'org',:'snapshot'),'42501',NULL,
  'an outside account cannot read the permit from the frozen league');
SELECT * FROM finish();
ROLLBACK;
