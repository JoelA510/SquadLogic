BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
\set squadlogic_registration_portfolio_include 1
\ir _desktop_registration_portfolio.sql
SELECT plan(11);
\set admin '11111111-1111-1111-1111-111111111111'
\set family '4b111111-0000-4000-9000-000000000001'
\set season '4b111111-0000-4000-9000-000000000002'
\set division '4b111111-0000-4000-9000-000000000003'
UPDATE registration_rows SET content=jsonb_set(content,'{lifecycle,status}','"draft"') WHERE lineage=:'season';
UPDATE registration_rows SET content=jsonb_set(content,'{rosterLimits,playFormat}','"7v7"') WHERE lineage=:'division';
SELECT gen_random_uuid() AS only_format,gen_random_uuid() AS history \gset
INSERT INTO registration_rows SELECT :'only_format',jsonb_set(jsonb_set(content,'{name}','"Format only"'),'{rosterLimits}','{"playFormat":"9v9"}') FROM registration_rows WHERE lineage=:'division';
SELECT ok(public.desktop_registration_valid_batch(jsonb_build_array(content)),'a sparse format does not invent numeric limits') FROM registration_rows WHERE lineage=:'only_format';
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(content,'{rosterLimits}','{"playFormat":"   "}'))),'a blank format is rejected') FROM registration_rows WHERE lineage=:'only_format';
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(content,'{rosterLimits}','{"playFormat":"9v9","maxRosterSize":12}'))),'partial numeric limits are rejected') FROM registration_rows WHERE lineage=:'only_format';
SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'base',null,'incoming',content)) AS adoption FROM registration_rows \gset
CREATE FUNCTION pg_temp.frame(org uuid) RETURNS jsonb LANGUAGE sql VOLATILE AS $$
 SELECT public.desktop_begin_organization_snapshot(org)
$$;
CREATE FUNCTION pg_temp.held(org uuid,snap jsonb,lineage uuid) RETURNS jsonb LANGUAGE sql VOLATILE AS $$
 SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,(snap->>'snapshotId')::uuid,NULL,100)->'records') v
  WHERE v->>'lineage'=lineage::text
$$;
CREATE FUNCTION pg_temp.edited(org uuid,snap jsonb,lineage uuid,path text[],value jsonb) RETURNS jsonb LANGUAGE sql VOLATILE AS $$
 SELECT jsonb_build_object('lineage',lineage,'base',pg_temp.held(org,snap,lineage),
   'incoming',jsonb_set(pg_temp.held(org,snap,lineage),path,value,false))
$$;
CREATE FUNCTION pg_temp.review(org uuid,family uuid,snap jsonb,op uuid,changes jsonb) RETURNS jsonb LANGUAGE sql VOLATILE AS $$
 SELECT public.desktop_preview_organization_changes(org,op,family,(snap->>'revision')::bigint,changes)
$$;
CREATE FUNCTION pg_temp.verdict(preview jsonb,lineage uuid) RETURNS text LANGUAGE sql IMMUTABLE AS $$
 SELECT coalesce(c->>'blockedReason',c->>'action','MISSING CHANGE')
  FROM jsonb_array_elements(preview->'changes') c WHERE c->>'id'=lineage::text
$$;

SELECT set_config('request.jwt.claim.sub',:'admin',true);
SET LOCAL ROLE authenticated;
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Format test league','division-format-spec','America/Los_Angeles') AS dest,
 gen_random_uuid() AS adopt_op \gset
SELECT pg_temp.frame(:'dest') AS empty_frame \gset
SELECT pg_temp.review(:'dest',:'family',:'empty_frame',:'adopt_op',:'adoption') AS adopt_review \gset
SELECT public.desktop_apply_organization_changes(:'dest',(:'adopt_review'::jsonb->>'previewId')::uuid,:'adopt_op','{}') AS adopted \gset

SELECT is((:'adopted'::jsonb->>'applied')::int,jsonb_array_length(:'adoption'::jsonb),'the original portfolio is adopted with its format and history');
SELECT pg_temp.frame(:'dest') AS first, gen_random_uuid() AS change_op \gset
SELECT is(pg_temp.held(:'dest',:'first',:'division')#>>'{rosterLimits,playFormat}','7v7','a new device sees the explicit format');
SELECT is(pg_temp.held(:'dest',:'first',:'only_format')->'rosterLimits','{"playFormat":"9v9"}'::jsonb,'an incoming format alone survives the round trip');
SELECT pg_temp.edited(:'dest',:'first',:'division',ARRAY['rosterLimits','playFormat'],'"5v5"') AS change \gset
SELECT jsonb_build_object('lineage',:'history','base',null,'incoming',jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',45,'occurred','2027-01-02T08:00:00Z','action','saveDivisionRosterLimits','changes',jsonb_build_object('divisionId',:'division','before',:'change'::jsonb#>'{base,rosterLimits}','after',:'change'::jsonb#>'{incoming,rosterLimits}'))) AS event \gset
SELECT pg_temp.review(:'dest',:'family',:'first',:'change_op',jsonb_build_array(:'event'::jsonb,:'change'::jsonb)) AS review \gset
SELECT public.desktop_apply_organization_changes(:'dest',(:'review'::jsonb->>'previewId')::uuid,:'change_op','{}') AS applied \gset
SELECT is((:'applied'::jsonb->>'applied')::int,2,'an existing organization accepts a changed format and its history');
SELECT is((SELECT jsonb_build_array(play_format,min_roster_size,target_team_size,max_roster_size) FROM public.divisions WHERE organization_id=:'dest' AND name='U10 sample'),'["5v5",1,3,5]'::jsonb,'the hosted division keeps its numeric settings and new format');
SELECT pg_temp.frame(:'dest') AS updated \gset
SELECT is(pg_temp.held(:'dest',:'updated',:'history'),:'event'::jsonb->'incoming','another device receives the original format history');
SELECT gen_random_uuid() AS race_op,gen_random_uuid() AS skipped_history \gset
SELECT jsonb_set(:'change'::jsonb,'{incoming,rosterLimits,playFormat}','"11v11"') AS race \gset
SELECT jsonb_set(jsonb_set(:'event'::jsonb,'{lineage}',to_jsonb(:'skipped_history'::text)),'{incoming,changes,after,playFormat}','"11v11"') AS race_event \gset
SELECT pg_temp.review(:'dest',:'family',:'updated',:'race_op',jsonb_build_array(:'race_event'::jsonb,:'race'::jsonb)) AS contested \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'contested'::jsonb->'changes') c WHERE c->>'id'=:'division' AND (c->>'conflict')::boolean AND c->>'blockedReason' IS NULL),'a conflicting format requires an explicit overwrite');
SELECT public.desktop_apply_organization_changes(:'dest',(:'contested'::jsonb->>'previewId')::uuid,:'race_op','{}') AS kept \gset
SELECT ok((:'kept'::jsonb->>'kept')::int=2 AND (SELECT play_format='5v5' FROM public.divisions WHERE organization_id=:'dest' AND name='U10 sample'),'keeping the organization format also leaves out the declined change history');
SELECT * FROM finish();
ROLLBACK;
