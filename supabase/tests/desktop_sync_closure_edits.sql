BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(11);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() org,gen_random_uuid() season,gen_random_uuid() park,gen_random_uuid() remote_actor,
       gen_random_uuid() edit_op,gen_random_uuid() history,gen_random_uuid() keep_op,gen_random_uuid() override_op,gen_random_uuid() stale_op \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Closure sync league','closure-sync-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,season_start,season_end,timezone)
  VALUES(:'season',:'org','Autumn','active',2027,'2027-09-01','2027-11-20','UTC');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','Park');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.admin_create_field_blackout(:'org',:'park',NULL,'2027-09-11','2027-09-11',NULL,NULL,'other',NULL)->>'id' AS closure \gset
CREATE FUNCTION pg_temp.image(org uuid,snapshot jsonb,lineage uuid) RETURNS jsonb LANGUAGE sql VOLATILE AS $fn$
 SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,(snapshot->>'snapshotId')::uuid,NULL,100)->'records') v WHERE v->>'lineage'=lineage::text
$fn$;
CREATE FUNCTION pg_temp.propose(org uuid,op uuid,rev text,lineage uuid,prior jsonb,incoming jsonb) RETURNS jsonb LANGUAGE sql VOLATILE AS $fn$
 SELECT public.desktop_preview_organization_changes(org,op,org,rev::bigint,jsonb_build_array(jsonb_build_object('lineage',lineage,'base',prior,'incoming',incoming)))
$fn$;
SELECT public.desktop_begin_organization_snapshot(:'org') frame \gset
SELECT pg_temp.image(:'org',:'frame',:'closure') AS initial \gset
SELECT jsonb_set(:'initial'::jsonb,'{data,reason}','"maintenance"') AS wanted \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_field_blackout(:'org',:'closure','2027-09-11','2027-09-12',NULL,NULL,'other',NULL);
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_begin_organization_snapshot(:'org') current \gset
SELECT pg_temp.propose(:'org',:'edit_op',:'current'::jsonb->>'revision',:'closure',:'initial',:'wanted') review \gset
SELECT ok(:'review'::jsonb#>>'{changes,0,conflict}'='false' AND :'review'::jsonb#>>'{changes,0,blockedReason}' IS NULL,
  'an independent reason and end-date edit can be reviewed together');
SELECT public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'edit_op','{}') receipt \gset
SELECT is((SELECT jsonb_build_array(reason,blackout_until) FROM public.field_blackouts WHERE id=:'closure' AND organization_id=:'org'),
  '["maintenance","2027-09-12"]'::jsonb,'the ordinary closure reader retains both edits');
SELECT is(public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'edit_op','{}'),:'receipt'::jsonb,'a repeated apply returns the first receipt');
SELECT public.desktop_begin_organization_snapshot(:'org') merged \gset
SELECT pg_temp.image(:'org',:'merged',:'closure') after_edit \gset
SELECT jsonb_build_object('kind','history','league',:'org','actor',:'remote_actor','revision',17,'occurred','2027-09-01T12:00:00.000Z',
 'action','saveFacility','changes',jsonb_build_object('source','admin','seasonId',:'season','before',:'initial'::jsonb->'data','after',:'wanted'::jsonb->'data')) AS event \gset
SELECT gen_random_uuid() hop \gset
SELECT pg_temp.propose(:'org',:'hop',:'merged'::jsonb->>'revision',:'history',NULL,:'event') h \gset
SELECT ok(:'h'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'h'::jsonb#>>'{changes,0,action}'='add','the original desktop history can be accepted');
SELECT public.desktop_apply_organization_changes(:'org',(:'h'::jsonb->>'previewId')::uuid,:'hop','{}');
SELECT public.desktop_begin_organization_snapshot(:'org') hf \gset
SELECT is(pg_temp.image(:'org',:'hf',:'history'),:'event'::jsonb,'an independent download preserves the original history and actor');
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_field_blackout(:'org',:'closure','2027-09-11','2027-09-12',NULL,NULL,'event',NULL);
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_begin_organization_snapshot(:'org') conflict_base \gset
SELECT jsonb_set(:'after_edit'::jsonb,'{data,reason}','"weather"') desired \gset
SELECT pg_temp.propose(:'org',:'keep_op',:'conflict_base'::jsonb->>'revision',:'closure',:'after_edit',:'desired') keep \gset
SELECT ok(:'keep'::jsonb#>>'{changes,0,conflict}'='true' AND :'keep'::jsonb#>>'{changes,0,blockedReason}' IS NULL,
  'two changes to the same reason require an explicit choice');
SELECT public.desktop_apply_organization_changes(:'org',(:'keep'::jsonb->>'previewId')::uuid,:'keep_op','{}');
SELECT is((SELECT reason FROM public.field_blackouts WHERE id=:'closure'),'event','keeping the online value preserves the other administrator’s edit');
SELECT public.desktop_begin_organization_snapshot(:'org') next \gset
SELECT pg_temp.propose(:'org',:'override_op',:'next'::jsonb->>'revision',:'closure',:'after_edit',:'desired') override_review \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'override_review'::jsonb->>'previewId')::uuid,:'override_op',ARRAY[:'closure'::uuid]);
SELECT is((SELECT reason FROM public.field_blackouts WHERE id=:'closure'),'weather','the explicitly selected closure is overwritten');
SELECT public.desktop_begin_organization_snapshot(:'org') last_frame \gset
SELECT pg_temp.image(:'org',:'last_frame',:'closure') last_image \gset
SELECT pg_temp.propose(:'org',:'stale_op',:'last_frame'::jsonb->>'revision',:'closure',:'last_image',jsonb_set(:'last_image','{data,note}','"Inspection"')) stale \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_field_blackout(:'org',:'closure','2027-09-11','2027-09-13',NULL,NULL,'weather',NULL);
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT throws_ok(format('SELECT public.desktop_apply_organization_changes(%L,%L,%L,ARRAY[]::uuid[])',:'org',:'stale'::jsonb->>'previewId',:'stale_op'),'40001',NULL,
  'a later shared edit invalidates the old preview');
SELECT public.desktop_begin_organization_snapshot(:'org') fresh \gset
SELECT pg_temp.image(:'org',:'fresh',:'closure') live \gset
SELECT ok(pg_temp.propose(:'org',gen_random_uuid(),:'fresh'::jsonb->>'revision',:'closure',:'live',jsonb_set(:'live','{data,scopeId}',to_jsonb(gen_random_uuid())))#>>'{changes,0,blockedReason}' IS NOT NULL,
  'an existing closure cannot be moved to unrelated ground');
SELECT ok(pg_temp.propose(:'org',gen_random_uuid(),:'fresh'::jsonb->>'revision',gen_random_uuid(),NULL,jsonb_set(:'event','{changes,seasonId}',to_jsonb(gen_random_uuid())))#>>'{changes,0,blockedReason}' IS NOT NULL,
  'the closure and its season must exist before its device history can be accepted');
SELECT * FROM finish();
ROLLBACK;
