BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(15);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() AS source, gen_random_uuid() AS season, gen_random_uuid() AS job \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'source','Registration source','registration-source-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'source',:'alice','admin');
INSERT INTO public.season_settings(id,organization_id,name,season_year,status,timezone)
VALUES(:'season',:'source','Spring',2027,'active','America/Los_Angeles');
INSERT INTO public.import_jobs(id,organization_id,season_settings_id,job_type,status,storage_path,created_by,
 created_at,started_at,completed_at,last_heartbeat_at,total_rows,processed_rows,progress_percent,age_rule_season_id,
 age_rule_revision,warning_summary,efficiency_metadata)
VALUES(:'job',:'source',:'season','registration','completed','private-prefix/Rosters.csv',:'alice',
 '2027-01-21T18:00Z','2027-01-21T18:01Z','2027-01-21T18:04Z','2027-01-21T18:03Z',0,5,100,:'season',0,
 '{"finalize":{"status":"completed","staged_rows":5,"total_promoted_rows":5,"inserted_players":3,"updated_players":2},"buddy_pairs":{"status":"completed","requested_rows":2,"materialized_pairs":1}}',
 '{"latency":0,"efficiency":100,"needs_confirmation":["Registration ID"]}');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'source') AS snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'source',(:'snapshot'::jsonb->>'snapshotId')::uuid,NULL,100)->'records' AS records \gset
SELECT v->'content' AS doc FROM jsonb_array_elements(:'records') v WHERE v->>'lineage'=:'job' \gset
SELECT is(jsonb_array_length(:'records'),3,'the signed-in source has the league, season and completed registration');
SELECT is(:'doc'::jsonb#>>'{receipt,sourceLabel}','Rosters.csv','the portable receipt exposes only the selected filename');
SELECT ok(position('private-prefix' IN :'doc')=0 AND :'doc'::jsonb#>>'{receipt,outcome,registrationReview,ageRuleRevision}'='0'
 AND :'doc'::jsonb#>'{receipt,outcome,registrationReview,buddyPairs,materialized_pairs}'='1'::jsonb
 AND :'doc'::jsonb#>'{receipt,counts,created}'='3'::jsonb,'the projection keeps the zero revision and original results');
RESET ROLE;
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(:'doc','{receipt,outcome,registrationReview,finalize,other}','1'))),'an unknown result field is refused');
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(:'doc','{receipt,source}','"local"'))),'hosted evidence cannot claim a local origin');
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(:'doc','{receipt,effectSet,reason}','"noJobUndo"'))),'origin-only undo availability is preserved');
SELECT ok(NOT public.desktop_registration_valid_batch(jsonb_build_array(jsonb_set(:'doc','{receipt,outcome,registrationReview,efficiency,needs_confirmation}','["Unrecognized column"]'))),'only recognized mapping labels can travel');
SELECT is(:'doc'::jsonb#>'{receipt,totalRows}','0'::jsonb,'a missing initial estimate retains the recorded zero even after five rows were promoted');
SELECT ok((SELECT public.desktop_hosted_registration_receipt(jsonb_populate_record(j,'{"total_rows":1}')) IS NULL FROM public.import_jobs j WHERE id=:'job'),
  'a nonzero estimate below the processed count remains inconsistent');
SELECT ok((SELECT public.desktop_hosted_registration_receipt(jsonb_populate_record(j,'{"warning_summary":{}}')) IS NULL FROM public.import_jobs j WHERE id=:'job'),
  'the zero estimate requires the original finalizer to confirm the promoted count');
UPDATE public.import_jobs SET status='processing' WHERE id=:'job';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'source'),'0A000',NULL,'an unfinished import keeps the season from being marked available offline');
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Independent copy','hosted-registration-copy','America/Los_Angeles') AS dest,
 gen_random_uuid() AS request \gset
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'revision' AS revision \gset
SELECT jsonb_agg(jsonb_build_object('lineage',v->'lineage','base',NULL,'incoming',v->'content')) AS changes FROM jsonb_array_elements(:'records') v \gset
SELECT public.desktop_preview_organization_changes(:'dest',:'request',(:'snapshot'::jsonb->>'familyId')::uuid,:revision,:'changes') AS preview \gset
SELECT ok((SELECT count(*)=3 AND bool_and(v->>'action'='add' AND v->>'blockedReason' IS NULL) FROM jsonb_array_elements(:'preview'::jsonb->'changes') v),'a second administrator may review every incoming record');
SELECT public.desktop_apply_organization_changes(:'dest',(:'preview'::jsonb->>'previewId')::uuid,:'request','{}') AS applied \gset
SELECT is((:'applied'::jsonb->>'applied')::int,3,'confirmation acknowledges all three records');
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS copied \gset
SELECT is((SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'dest',:'copied',NULL,100)->'records') v WHERE v->>'lineage'=:'job'),:'doc'::jsonb,'a fresh recipient download has the exact original receipt');
RESET ROLE;
SELECT ok((SELECT accepted_by=:'bob' AND content#>>'{receipt,actor}'=:'alice' FROM public.desktop_imported_operations WHERE organization_id=:'dest' AND id=:'job'),'the receiving admin and the original operator remain distinguishable');
SELECT * FROM finish();
ROLLBACK;
