BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(9);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() AS org,gen_random_uuid() AS park,gen_random_uuid() AS field,gen_random_uuid() AS slot,gen_random_uuid() AS season \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Synthetic weekly fields','weekly-field-equipment');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year) VALUES(:'season',:'org','Fall','active',2027);
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','North park');
INSERT INTO public.fields(id,organization_id,location_id,name) VALUES(:'field',:'org',:'park','Grass');
CREATE FUNCTION pg_temp.field_content(org uuid,id uuid) RETURNS jsonb LANGUAGE plpgsql VOLATILE AS $$
DECLARE frame jsonb; content jsonb;
BEGIN
 frame=public.desktop_begin_organization_snapshot(org);
 SELECT rec->'content' INTO STRICT content FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,
 (frame->>'snapshotId')::uuid,NULL,100)->'records') rec WHERE rec->>'lineage'=id::text;
 RETURN content;
END
$$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT ok(NOT (pg_temp.field_content(:'org',:'field')->'data'?'equipment'),'legacy snapshots preserve unspecified equipment');
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT throws_ok(format('SELECT public.admin_set_field_equipment(%L,%L,%L)',:'org',:'field','game'),'42501',NULL,'another organization cannot change the field');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.admin_set_field_equipment(:'org',:'field','practice_only');
SELECT is(pg_temp.field_content(:'org',:'field')#>>'{data,equipment}','practice_only','a fresh portable snapshot carries the field equipment');
RESET ROLE;
SELECT throws_ok(format('INSERT INTO public.game_slots(id,organization_id,field_id,slot_date,start_time,end_time,capacity) VALUES(%L,%L,%L,%L,%L,%L,1)',
 :'slot',:'org',:'field','2027-10-02','09:00','10:00'),'23514','Choose a field with game equipment for game availability.','all game slot creation respects the field equipment');
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org') AS frame,gen_random_uuid() AS op \gset
SELECT pg_temp.field_content(:'org',:'field') AS prior \gset
SELECT public.desktop_preview_organization_changes(:'org',:'op',:'org',(:'frame'::jsonb->>'revision')::bigint,
 jsonb_build_array(jsonb_build_object('lineage',:'field','base',:'prior'::jsonb,'incoming',jsonb_set(:'prior','{data,equipment}','"game"')))) AS review \gset
SELECT ok(:'review'::jsonb#>>'{changes,0,action}'='update' AND :'review'::jsonb#>>'{changes,0,blockedReason}' IS NULL,'a shared equipment change can be reviewed');
SELECT public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'op','{}') AS saved \gset
SELECT is((:'saved'::jsonb->>'applied')::int,1,'the reviewed equipment update applies once');
SELECT is(pg_temp.field_content(:'org',:'field')#>>'{data,equipment}','game','reopening the league shows the accepted equipment');
RESET ROLE;
INSERT INTO public.game_slots(id,organization_id,field_id,slot_date,start_time,end_time,capacity) VALUES(:'slot',:'org',:'field','2027-10-02','09:00','10:00',1);
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_set_field_equipment(%L,%L,%L)',:'org',:'field','practice_only'),'23514',NULL,'changing equipment cannot remove game availability');
SELECT ok(EXISTS(SELECT FROM public.game_slots WHERE id=:'slot') AND (SELECT equipment='game' FROM public.fields WHERE id=:'field'),'the same game slot and equipment survive the refusal');
SELECT * FROM finish();
ROLLBACK;
