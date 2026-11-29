BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
\set squadlogic_registration_portfolio_include 1
\ir _desktop_registration_portfolio.sql
SELECT plan(16);
\set admin '11111111-1111-1111-1111-111111111111'
\set family '4b111111-0000-4000-9000-000000000001'
SELECT set_config('request.jwt.claim.sub',:'admin',true);
UPDATE registration_rows SET content=jsonb_set(content,'{changes,records,1,email}','"coach@example.test"')
 WHERE content->>'action'='applyPeople';
WITH source AS (SELECT content p FROM registration_rows WHERE content->>'action'='applyPeople'),
 receipts AS (SELECT p,job,CASE WHEN job='registrations' THEN '{"kind":"unavailable","reason":"noJobUndo"}'::jsonb
 ELSE jsonb_build_object('kind','coaches','records',jsonb_build_array(((p#>'{changes,records,1}')-'id')||
   jsonb_build_object('entityId',p#>'{changes,records,1,id}'))) END effects
 FROM source CROSS JOIN (VALUES('coaches'),('registrations')) kinds(job))
INSERT INTO registration_rows SELECT gen_random_uuid(),jsonb_build_object('kind','operationReceipt','season',p#>'{changes,seasonId}',
 'receipt',jsonb_build_object('operationKind',job,'source','local','status','completed','completedAt',p->'occurred','createdAt',NULL,
 'actor',p->'actor','sourceLabel',job||'.csv','totalRows',1,'processedRows',1,
 'counts','{"blocked":null,"created":1,"deleted":null,"errors":null,"restored":null,"unchanged":0,"unmatched":null,"updated":0,"warnings":null}'::jsonb,
 'effectSet',effects,'outcome','{"kind":"import"}'::jsonb)) FROM receipts;
SELECT lineage AS receipt_id,content AS coach_receipt FROM registration_rows WHERE content#>>'{receipt,operationKind}'='coaches' \gset
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(:'coach_receipt','{receipt,effectSet,records,0,after,telephone}','"extra"'))),
 'the coach history contract refuses an extra contact field in an undo image');
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(:'coach_receipt','{receipt,effectSet,records,0,email}','"bad"'))),
 'an invalid coach import key is refused');
SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'base',NULL,'incoming',content) ORDER BY lineage DESC) AS changes,
 jsonb_object_agg(lineage::text,content) AS original FROM registration_rows \gset
SELECT throws_ok(format('SELECT public.desktop_check_registration_graph(%L,%L)',:'family',
 jsonb_set(:'original',ARRAY[:'receipt_id','receipt','effectSet','records','0','email'],'"other@example.test"')),
 '22023','The coach import receipt refers to an unavailable coach or player.','a receipt must identify the same registered coach');
SELECT throws_ok(format('SELECT public.desktop_check_registration_graph(%L,%L)',:'family',
 jsonb_set(:'original',ARRAY[:'receipt_id','receipt','effectSet','records'],
 (:'coach_receipt'::jsonb#>'{receipt,effectSet,records}')||(:'coach_receipt'::jsonb#>'{receipt,effectSet,records}'))),
 '22023','The coach import receipt refers to an unavailable coach or player.','an undo journal cannot list a coach twice');
SELECT throws_ok(format('SELECT public.desktop_check_registration_graph(%L,%L)',:'family',
 jsonb_set(:'original',ARRAY[:'receipt_id','receipt','processedRows'],'2')),
 '22023','The import receipt has invalid dates, counts, filename or season.','processed rows cannot exceed the original import size');
SET LOCAL ROLE authenticated;
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Rec seasons','rec-seasons-transfer','America/Los_Angeles') AS dest,
 gen_random_uuid() AS request \gset
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'revision' AS revision \gset
SELECT public.desktop_preview_organization_changes(:'dest',:'request',:'family',:revision,:'changes') AS reviewed \gset
SELECT is(jsonb_array_length(:'reviewed'::jsonb->'changes'),20,'preview names both season portfolios and their original import receipts');
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'reviewed'::jsonb->'changes') r WHERE r->>'action'<>'add' OR
 r->>'blockedReason' IS NOT NULL),'all registration, roster and history entries are eligible together');
SELECT is((SELECT count(*) FROM public.players WHERE organization_id=:'dest'),0::bigint,'preview leaves the registration list empty');
SELECT public.desktop_apply_organization_changes(:'dest',(:'reviewed'::jsonb->>'previewId')::uuid,:'request','{}') AS saved \gset
SELECT is((:'saved'::jsonb->>'applied')::int,20,'confirmation acknowledges all twenty entries');
SELECT is((SELECT count(*) FROM public.team_players WHERE organization_id=:'dest'),2::bigint,'both players appear on the hosted roster');
SELECT ok((SELECT bool_and((name='Spring' AND status='completed') OR (name='Autumn' AND status='active')) FROM public.season_settings
 WHERE organization_id=:'dest'),'the selection preserves a completed season alongside an active season');
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS reread \gset
SELECT is((SELECT jsonb_object_agg(r->>'lineage',r->'content') FROM jsonb_array_elements(
 public.desktop_read_organization_snapshot(:'dest',:'reread',NULL,100)->'records') r),:'original'::jsonb,
 'a fresh signed-in download preserves every reviewed record, relationship, original author and roster run');
SELECT is(public.desktop_apply_organization_changes(:'dest',(:'reviewed'::jsonb->>'previewId')::uuid,:'request','{}'),:'saved'::jsonb,
 'replaying confirmation returns the original full receipt');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.desktop_imported_operations WHERE organization_id=:'dest' AND accepted_by=:'admin'
 AND content#>>'{receipt,actor}'<>accepted_by::text),2::bigint,'the original profile and accepting administrator remain distinct');
SELECT ok(NOT has_table_privilege('authenticated','public.desktop_imported_operations','SELECT,UPDATE,INSERT,DELETE'),
 'operation receipts are visible only through the organization-scoped RPC');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_imported_operations'::regclass),
 'operation receipts use row-level security');
SELECT * FROM finish();
ROLLBACK;
