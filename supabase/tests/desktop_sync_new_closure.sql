BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(8);
\set alice '11111111-1111-1111-1111-111111111111'
SELECT gen_random_uuid() org,gen_random_uuid() season,gen_random_uuid() park,gen_random_uuid() park_lineage,
       gen_random_uuid() actor,gen_random_uuid() op,gen_random_uuid() history,gen_random_uuid() closure \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Field review','field-review-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,season_start,season_end,timezone)
  VALUES(:'season',:'org','Summer','active',2027,'2027-08-01','2027-11-22','UTC');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','League park');
INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(:'org','locations',:'park',:'park_lineage');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_begin_organization_snapshot(:'org') snapshot \gset
SELECT jsonb_build_object('kind','facility','season',:'season','data',jsonb_build_object('kind','blackout','id',:'closure',
  'scope','location','scopeId',:'park_lineage','blackoutFrom','2027-09-04','blackoutUntil','2027-09-08',
  'allDay',false,'startMinutes',600,'endMinutes',760,'reason','maintenance','note',null)) AS facility \gset
SELECT jsonb_build_object('kind','history','league',:'org','actor',:'actor','revision',12,'occurred','2027-08-30T16:00:00.000Z',
 'action','saveFacility','changes',jsonb_build_object('source','admin','seasonId',:'season','before',null,'after',:'facility'::jsonb->'data')) AS event \gset
CREATE FUNCTION pg_temp.addition(lineage uuid,image jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $fn$
 SELECT jsonb_build_object('lineage',lineage,'base',null,'incoming',image)
$fn$;
SELECT public.desktop_preview_organization_changes(:'org',:'op',:'org',(:'snapshot'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.addition(:'history',:'event'),pg_temp.addition(:'closure',:'facility'))) review \gset
SELECT ok((SELECT count(*)=2 AND bool_and(r->>'action'='add' AND r->>'blockedReason' IS NULL) FROM jsonb_array_elements(:'review'::jsonb->'changes') r),
 'a new closure and its earlier device history are both available for review');
SELECT ok(NOT EXISTS(SELECT FROM public.field_blackouts WHERE organization_id=:'org'),'a preview leaves the shared calendar unchanged');
SELECT public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'op','{}') receipt \gset
SELECT is((SELECT jsonb_build_array(location_id,blackout_from,blackout_until,start_minutes,end_minutes,reason,created_by) FROM public.field_blackouts WHERE organization_id=:'org'),
 jsonb_build_array(:'park'::text,'2027-09-04','2027-09-08',600,760,'maintenance',:'alice'::text),'the receiving calendar and actor use their actual local identifiers');
SELECT is(public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'op','{}'),:'receipt'::jsonb,'a retry produces the same receipt');
SELECT public.desktop_begin_organization_snapshot(:'org') reopened \gset
SELECT public.desktop_read_organization_snapshot(:'org',(:'reopened'::jsonb->>'snapshotId')::uuid,NULL,100)->'records' AS rows \gset
SELECT is((SELECT r->'content' FROM jsonb_array_elements(:'rows') r WHERE r->>'lineage'=:'closure'),:'facility'::jsonb,'another download retains the season and portable park identity');
SELECT is((SELECT r->'content' FROM jsonb_array_elements(:'rows') r WHERE r->>'lineage'=:'history'),:'event'::jsonb,'the device history retains the original actor and local time interval');
SELECT gen_random_uuid() absent \gset
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'org',(:'reopened'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.addition(:'absent',jsonb_set(jsonb_set(:'facility','{data,id}',to_jsonb(:'absent'::text)),'{data,scopeId}',to_jsonb(gen_random_uuid()))))) missing \gset
SELECT ok(:'missing'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'a new closure must name existing ground in this league');
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'org',(:'reopened'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.addition(gen_random_uuid(),jsonb_set(:'event','{changes,after,id}',to_jsonb(:'absent'::text))))) orphan \gset
SELECT ok(:'orphan'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'a history item for an absent closure remains unaccepted');
SELECT * FROM finish();
ROLLBACK;
