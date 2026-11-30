-- A permit this organization made itself in Field Management has an ordinary
-- identity and no stored portable mapping. A reviewed change to it from a
-- desktop league must reach that same permit, not install a second one.
BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(4);
\set alice '11111111-1111-1111-1111-111111111111'
SELECT gen_random_uuid() org,gen_random_uuid() season,gen_random_uuid() park,gen_random_uuid() edit_op,gen_random_uuid() remove_op \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Native permit league','native-permit-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,season_start,season_end,timezone)
  VALUES(:'season',:'org','Autumn','active',2027,'2027-09-01','2027-11-20','UTC');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','Riverside Park');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.admin_create_facility_permit(:'org','City of Riverside','RIV-2027-9','2027-09-01','2027-11-20',NULL,
  ARRAY[:'park'::uuid],ARRAY[]::uuid[])->>'id' AS permit \gset
CREATE FUNCTION pg_temp.image(org uuid,snapshot jsonb,lineage uuid) RETURNS jsonb LANGUAGE sql VOLATILE AS $fn$
 SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,(snapshot->>'snapshotId')::uuid,NULL,100)->'records') v WHERE v->>'lineage'=lineage::text
$fn$;
CREATE FUNCTION pg_temp.propose(org uuid,op uuid,rev text,lineage uuid,prior jsonb,incoming jsonb) RETURNS jsonb LANGUAGE sql VOLATILE AS $fn$
 SELECT public.desktop_preview_organization_changes(org,op,org,rev::bigint,jsonb_build_array(jsonb_build_object('lineage',lineage,'base',prior,'incoming',incoming)))
$fn$;
SELECT public.desktop_begin_organization_snapshot(:'org') frame \gset
SELECT pg_temp.image(:'org',:'frame',:'permit') AS held \gset
SELECT pg_temp.propose(:'org',:'edit_op',:'frame'::jsonb->>'revision',:'permit',:'held',
  jsonb_set(:'held','{metadata,validTo}','"2027-12-05"')) review \gset
SELECT ok(:'review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'review'::jsonb#>>'{changes,0,action}'='update',
  'a later date for a permit made in Field Management is reviewed as a change to it');
SELECT public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'edit_op','{}');
SELECT is((SELECT jsonb_agg(jsonb_build_array(id,valid_to) ORDER BY id) FROM public.facility_permits WHERE organization_id=:'org'),
  jsonb_build_array(jsonb_build_array(:'permit','2027-12-05')),'the same permit has the new date, and no second permit exists');
SELECT public.desktop_begin_organization_snapshot(:'org') after_edit \gset
SELECT is(pg_temp.image(:'org',:'after_edit',:'permit')#>>'{metadata,validTo}','2027-12-05',
  'the next download shows that permit under its own identity');
SELECT pg_temp.propose(:'org',:'remove_op',:'after_edit'::jsonb->>'revision',:'permit',
  pg_temp.image(:'org',:'after_edit',:'permit'),NULL) removal \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'removal'::jsonb->>'previewId')::uuid,:'remove_op','{}');
SELECT is((SELECT count(*) FROM public.facility_permits WHERE organization_id=:'org'),0::bigint,
  'and a reviewed removal takes that same permit');
SELECT * FROM finish();
ROLLBACK;
