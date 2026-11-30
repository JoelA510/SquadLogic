BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(19);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() AS source,gen_random_uuid() AS season,gen_random_uuid() AS evaluation,gen_random_uuid() AS metric \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'source','Evaluation source','evaluation-result-source-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'source',:'alice','admin');
INSERT INTO public.season_settings(id,organization_id,name,season_year,status,timezone) VALUES(:'season',:'source','Fall',2027,'active','UTC');
INSERT INTO public.evaluation_runs(id,organization_id,season_settings_id,scheduler_run_type,status,findings_severity,created_by,
 created_at,started_at,completed_at,updated_at,execution_time_ms,idempotency_key,metrics_summary,input_snapshot)
VALUES(:'evaluation',:'source',:'season','practice','completed','none',:'alice','2027-09-01 12:00:03Z',
 '2027-09-01 12:00:01Z','2027-09-01 12:00:02Z','2027-09-01 12:00:03Z',1000,gen_random_uuid(),
 '{"seedScore":0,"bestScore":1,"teamCount":2,"daylight":{"placementsExamined":2}}','{"teamCount":2,"slotCount":4,"seed":0}');
INSERT INTO public.evaluation_metrics(id,organization_id,evaluation_run_id,metric_key,metric_value,thresholds,created_at)
VALUES(:'metric',:'source',:'evaluation','optimization_best_score',1,'{"min":0.8,"target":0.95}','2027-09-01 12:00:03Z');

SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'source') AS snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'source',(:'snapshot'::jsonb->>'snapshotId')::uuid,NULL,100) AS page \gset
SELECT :'page'::jsonb->'records' AS records \gset
SELECT v->>'lineage' AS portable_evaluation FROM jsonb_array_elements(:'records') v WHERE v#>>'{content,receipt,operationKind}'='evaluation' \gset
SELECT v->'content' AS doc FROM jsonb_array_elements(:'records') v WHERE v->>'lineage'=:'portable_evaluation' \gset
SELECT v->>'revision' AS original_revision FROM jsonb_array_elements(:'page'::jsonb->'versions') v WHERE v->>'lineage'=:'portable_evaluation' \gset
SELECT is(jsonb_array_length(:'records'),3,'source administrator receives the league, season and evaluation');
SELECT ok(:'doc'::jsonb#>>'{receipt,outcome,metrics,0,id}'=:'metric' AND :'doc'::jsonb#>'{receipt,outcome,metrics,0,thresholds,target}'='0.95',
 'the child identity, measured value and target survive export');
SELECT ok((:'doc'::jsonb#>>'{receipt,completedAt}')::timestamptz<(:'doc'::jsonb#>>'{receipt,createdAt}')::timestamptz
 AND :'doc'::jsonb#>'{receipt,outcome,summary,seedScore}'='0','original evaluation and persistence times and a zero score remain distinguishable');
RESET ROLE;
SELECT ok(NOT public.desktop_valid_evaluation_outcome(jsonb_set(:'doc'::jsonb#>'{receipt,outcome}','{summary,other}','1')),
 'unknown report details cannot cross the transfer boundary');
UPDATE public.evaluation_metrics SET metric_value=0.5 WHERE id=:'metric';
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'source')->>'snapshotId' AS changed \gset
SELECT public.desktop_read_organization_snapshot(:'source',:'changed',NULL,100) AS changed_page \gset
SELECT ok((SELECT (v->>'revision')::bigint>:original_revision FROM jsonb_array_elements(:'changed_page'::jsonb->'versions') v WHERE v->>'lineage'=:'portable_evaluation')
 AND (SELECT v#>'{content,receipt,outcome,metrics,0,value}'='0.5' FROM jsonb_array_elements(:'changed_page'::jsonb->'records') v WHERE v->>'lineage'=:'portable_evaluation'),
 'changing a single measurement updates both the parent revision and its visible value');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT throws_ok(format('SELECT public.desktop_read_organization_snapshot(%L,%L,NULL,100)',:'source',:'changed'),'42501',NULL,'another organization administrator cannot read the source snapshot');
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Evaluation receiving league','evaluation-result-copy','UTC') AS dest,gen_random_uuid() AS request \gset
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'revision' AS revision \gset
SELECT jsonb_agg(jsonb_build_object('lineage',v->'lineage','base',NULL,'incoming',v->'content')) AS changes FROM jsonb_array_elements(:'records') v \gset
-- Exercise the public review before any write or successful proposal exists.
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'dest',:'snapshot'::jsonb->>'familyId',:revision,
  (SELECT jsonb_agg(CASE WHEN v->>'lineage'=:'portable_evaluation' THEN jsonb_set(v,'{incoming,receipt,createdAt}','"infinity"') ELSE v END) FROM jsonb_array_elements(:'changes') v)),
  '22023',NULL,'an unbounded database date cannot be reviewed as a portable creation time');
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'dest',:'snapshot'::jsonb->>'familyId',:revision,
  (SELECT jsonb_agg(CASE WHEN v->>'lineage'=:'portable_evaluation' THEN jsonb_set(v,'{incoming,receipt,completedAt}','"2099-01-01"') ELSE v END) FROM jsonb_array_elements(:'changes') v)),
  '22023',NULL,'a completion date without a time and offset cannot change meaning in the receiving timezone');
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'dest',:'snapshot'::jsonb->>'familyId',:revision,
  (SELECT jsonb_agg(CASE WHEN v->>'lineage'=:'portable_evaluation' THEN jsonb_set(v,'{incoming,receipt,outcome,executionMs}','2147483648') ELSE v END) FROM jsonb_array_elements(:'changes') v)),
  '22023',NULL,'review rejects a duration that cannot be stored by the receiving database');
SELECT public.desktop_preview_organization_changes(:'dest',:'request',(:'snapshot'::jsonb->>'familyId')::uuid,:revision,:'changes') AS preview \gset
SELECT ok((SELECT count(*)=3 AND bool_and(v->>'action'='add' AND v->>'blockedReason' IS NULL) FROM jsonb_array_elements(:'preview'::jsonb->'changes') v),'recipient reviews each incoming record');
SELECT public.desktop_apply_organization_changes(:'dest',(:'preview'::jsonb->>'previewId')::uuid,:'request','{}') AS applied \gset
SELECT is((:'applied'::jsonb->>'applied')::int,3,'recipient confirms all source records');
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS copied \gset
SELECT is((SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'dest',:'copied',NULL,100)->'records') v WHERE v->>'lineage'=:'portable_evaluation'),:'doc'::jsonb,'a new recipient download reproduces the original reviewed report and child');
SELECT ok((SELECT count(*)=1 AND bool_and(metrics_summary->'bestScore'='1' AND id<>:'evaluation' AND created_by=:'bob')
 FROM public.evaluation_runs WHERE organization_id=:'dest'),'the normal authenticated analytics reader sees the independently stored evaluation');
SELECT ok((SELECT count(*)=1 AND bool_and(m.metric_value=1 AND m.thresholds->'target'='0.95' AND m.id<>:'metric')
 FROM public.evaluation_metrics m JOIN public.evaluation_runs e ON e.organization_id=m.organization_id AND e.id=m.evaluation_run_id
 WHERE e.organization_id=:'dest'),'the normal measurement reader sees its remapped parent and preserved target');
RESET ROLE;
SELECT ok((SELECT count(*)=1 AND bool_and(original_actor=:'alice' AND accepted_by=:'bob') FROM public.desktop_evaluation_origins WHERE organization_id=:'dest'),
 'the original and accepting administrators remain separately attributed');
-- The web practice optimizer uses one UUID in two independent tables.
INSERT INTO public.scheduler_runs(id,organization_id,season_id,season_settings_id,run_type,status,created_by,started_at,completed_at,parameters,results,metrics)
VALUES(:'evaluation',:'source',:'season',:'season','practice','completed',:'alice',now(),now(),'{}','{}','{}');
UPDATE public.evaluation_runs SET scheduler_run_id=:'evaluation' WHERE organization_id=:'source' AND id=:'evaluation';
SELECT ok(:'portable_evaluation'::uuid <> :'evaluation'::uuid,'the evaluation already has an independent identity before a same-ID run appears');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'source')->>'snapshotId' AS shared_id_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'source',:'shared_id_snapshot',NULL,100)->'records' AS coexist \gset
SELECT is((SELECT count(*)::integer FROM jsonb_array_elements(:'coexist') v WHERE v->>'lineage' IN (:'evaluation',:'portable_evaluation')),2,
 'the authenticated snapshot returns the independent scheduler and evaluation records');
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'coexist') v WHERE v->>'lineage'=:'portable_evaluation' AND v#>>'{content,receipt,outcome,schedulerRunId}'=:'evaluation')
 AND EXISTS(SELECT FROM jsonb_array_elements(:'coexist') v WHERE v->>'lineage'=:'evaluation' AND v#>>'{content,receipt,operationKind}'='scheduler'),
 'the evaluation references its actual scheduler after an independently created recipient copy exists');
RESET ROLE;
INSERT INTO public.evaluation_run_events(organization_id,evaluation_run_id,event_type,event_payload) VALUES(:'source',:'evaluation','note','{"unrecognizedField":"private"}');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'source'),'0A000',NULL,'an unrecognized event prevents an incomplete download');
SELECT * FROM finish();
ROLLBACK;
