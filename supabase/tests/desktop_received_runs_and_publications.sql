BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(17);
\set owner '11111111-1111-1111-1111-111111111111'
\set receiver '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() AS org,gen_random_uuid() AS season,gen_random_uuid() AS run \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Committee league','committee-season-copy');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'owner','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,timezone) VALUES(:'season',:'org','Autumn','active',2027,'UTC');
INSERT INTO public.scheduler_runs(id,organization_id,season_settings_id,run_type,status,parameters,metrics,results,created_by,created_at,updated_at,started_at,completed_at)
 VALUES(:'run',:'org',:'season','practice','completed','{}','{"iterations":4}','{"summary":{"totalAssignments":0},"not_judged":["NO_TEAMS"]}',:'owner',
 '2027-03-01 10:00:01Z','2027-03-01 10:02:02Z','2027-03-01 10:00:02Z','2027-03-01 10:02:01Z');
SELECT jsonb_build_object('version',1,'snapshotId','cup-v1','label','Tournament','publishedAt','2027-03-02T10:00:00',
 'channel','Club office','publishedBy','Committee','notes',NULL,'columns',jsonb_build_array('Team Name','Notes'),
 'rows',jsonb_build_array(jsonb_build_object('Team Name','Comets','Notes','Cup 🏆, "A"')),'digest','7c3d8b7d188a5b20') AS doc \gset
SELECT is(public.desktop_publication_digest(:'doc'),'7c3d8b7d188a5b20','the digest follows the original column order and UTF-16 code units');
SELECT set_config('request.jwt.claim.sub',:'owner',true);
SET LOCAL ROLE authenticated;
SELECT public.admin_publish_schedule_baseline(:'org',:'doc') AS published \gset
SELECT public.desktop_begin_organization_snapshot(:'org') AS src \gset
SELECT public.desktop_read_organization_snapshot(:'org',(:'src'::jsonb->>'snapshotId')::uuid,NULL,100)->'records' AS rows \gset
SELECT is(jsonb_array_length(:'rows'),4,'the source produces the league, season, scheduling run and published schedule');
SELECT jsonb_agg(jsonb_build_object('lineage',v->'lineage','base',NULL,'incoming',v->'content')) AS changes FROM jsonb_array_elements(:'rows') v \gset
SELECT set_config('request.jwt.claim.sub',:'receiver',true);
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'League copy','copied-committee-season','UTC') AS dest, gen_random_uuid() AS operation \gset
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'revision' AS rev \gset
SELECT jsonb_agg(CASE WHEN v#>>'{incoming,kind}'='publication' THEN jsonb_set(v,'{incoming,baseline,document,rows,0,Notes}','"Amended"') ELSE v END) AS damaged
 FROM jsonb_array_elements(:'changes') v \gset
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,%L,%L,%L,%L)',:'dest',:'operation',:'org',:'rev',:'damaged'),'22023',NULL,
  'a changed cell with the original digest cannot be previewed as the published schedule');
SELECT is((SELECT count(*) FROM public.publication_baselines WHERE organization_id=:'dest'),0::bigint,'a rejected preview leaves the destination empty');
SELECT jsonb_agg(CASE WHEN v->>'lineage'=:'run' THEN jsonb_set(v,'{incoming,receipt,outcome,unrecognized}', 'true') ELSE v END) AS unsupported,
  jsonb_agg(CASE WHEN v->>'lineage'=:'run' THEN jsonb_set(v,'{incoming,receipt,outcome,method}','"import"') ELSE v END) AS renamed_method
  FROM jsonb_array_elements(:'changes') v \gset
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'dest',:'org',:'rev',:'unsupported'),
  '22023',NULL,'an unknown report field is identified before an administrator confirms');
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'dest',:'org',:'rev',:'renamed_method'),
  '22023',NULL,'the receipt method must agree with the original scheduling parameters at preview');
SELECT gen_random_uuid() AS newer,gen_random_uuid() AS older_run \gset
WITH images AS (SELECT v FROM jsonb_array_elements(:'changes') v),
 mixed(v) AS (
   SELECT CASE WHEN v->>'lineage'=:'run' THEN jsonb_set(v,'{incoming,receipt,outcome,parameters,previousRunId}',to_jsonb(:'older_run'::text)) ELSE v END FROM images
   UNION ALL SELECT jsonb_set(jsonb_set(jsonb_set(v,'{lineage}',to_jsonb(:'newer'::text)),'{incoming,name}','"Winter"'),'{incoming,lifecycle,status}','"draft"') FROM images WHERE v->>'lineage'=:'season'
   UNION ALL SELECT jsonb_set(jsonb_set(jsonb_set(v,'{lineage}',to_jsonb(:'older_run'::text)),'{incoming,season}',to_jsonb(:'newer'::text)),'{incoming,receipt,outcome,seasonSettingsId}',to_jsonb(:'newer'::text)) FROM images WHERE v->>'lineage'=:'run')
 SELECT jsonb_agg(v) AS mixed_seasons FROM mixed \gset
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'dest',:'org',:'rev',:'mixed_seasons'),
  '22023','The scheduling review refers to a record from another season.',
  'a recognized prior run from a different season cannot be attached to this review');
SELECT public.desktop_preview_organization_changes(:'dest',:'operation',:'org',:'rev',:'changes') AS preview \gset
SELECT ok((SELECT bool_and(v->>'action'='add' AND v->>'blockedReason' IS NULL) FROM jsonb_array_elements(:'preview'::jsonb->'changes') v),
 'the independent receiver can review both records without overriding another league');
SELECT public.desktop_apply_organization_changes(:'dest',(:'preview'::jsonb->>'previewId')::uuid,:'operation','{}') AS saved \gset
SELECT is((:'saved'::jsonb->>'applied')::int,4,'confirmation applies all the reviewed records');
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS recipient \gset
SELECT public.desktop_read_organization_snapshot(:'dest',:'recipient',NULL,100)->'records' AS copies \gset
SELECT is((SELECT jsonb_object_agg(v->>'lineage',v->'content') FROM jsonb_array_elements(:'copies') v),
 (SELECT jsonb_object_agg(v->>'lineage',v->'content') FROM jsonb_array_elements(:'rows') v),'the independent copy reproduces every identity and full original document');
SELECT ok((SELECT count(*)=1 AND bool_and(recorded_by=:'receiver' AND export_rows=(:'doc'::jsonb->'rows') AND digest='7c3d8b7d188a5b20')
 FROM public.publication_baselines WHERE organization_id=:'dest'),'the ordinary publication register holds the rows and actual accepting account');
SELECT ok((SELECT count(*)=1 AND bool_and(id<>:'run' AND created_by=:'receiver' AND results->'not_judged'='["NO_TEAMS"]' AND created_at='2027-03-01 10:00:01Z')
 FROM public.scheduler_runs WHERE organization_id=:'dest'),'the scheduling screen can read the independent run ID, original clock and outcome');
SELECT is(public.desktop_apply_organization_changes(:'dest',(:'preview'::jsonb->>'previewId')::uuid,:'operation','{}'),:'saved'::jsonb,
 'retrying confirmation returns the same receipt');
SELECT ok(NOT has_table_privilege('authenticated','public.desktop_hosted_run_origins','SELECT') AND NOT has_table_privilege('authenticated','public.desktop_publication_origins','INSERT'),
 'provenance is accessible through organization-scoped application operations');
SELECT is((SELECT count(*) FROM public.publication_baselines WHERE organization_id=:'org'),0::bigint,'receiving the publication does not grant access to its source organization');
SELECT is(public.desktop_publication_comparison_ids(:'dest',(SELECT id FROM public.publication_baselines WHERE organization_id=:'dest')),
  '{"teamIds":{},"fieldIds":{}}'::jsonb,'a publication with no identifier columns compares without translating its labels');
SELECT throws_ok(format('SELECT public.desktop_publication_comparison_ids(%L,%L)',:'org',(:'published'::jsonb->>'id')::uuid),'42501',NULL,
  'a receiving member cannot read publication aliases in the source organization');
SELECT * FROM finish();
ROLLBACK;
