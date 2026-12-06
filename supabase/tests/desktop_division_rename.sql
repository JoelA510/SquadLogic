BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
\set squadlogic_registration_portfolio_include 1
\ir _desktop_registration_portfolio.sql
SELECT plan(35);
\set admin '11111111-1111-1111-1111-111111111111'
\set family '4b111111-0000-4000-9000-000000000001'
\set season '4b111111-0000-4000-9000-000000000002'
\set division '4b111111-0000-4000-9000-000000000003'
UPDATE registration_rows SET content=jsonb_set(content,'{lifecycle,status}','"draft"') WHERE lineage=:'season';
UPDATE registration_rows SET content=jsonb_set(content,'{eligibility}',
 '{"minAge":null,"maxAge":null,"genderPolicy":"coed","birthdateStart":"2016-01-01","birthdateEnd":"2016-12-31"}')
WHERE lineage=:'division';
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
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Division identity league','division-identity-spec','America/Los_Angeles') AS dest,
 gen_random_uuid() AS adopt_op \gset
SELECT pg_temp.frame(:'dest') AS empty_frame \gset
SELECT pg_temp.review(:'dest',:'family',:'empty_frame',:'adopt_op',:'adoption') AS adopt_review \gset
SELECT public.desktop_apply_organization_changes(:'dest',(:'adopt_review'::jsonb->>'previewId')::uuid,:'adopt_op','{}') AS adopted \gset

SELECT is((:'adopted'::jsonb->>'applied')::int,jsonb_array_length(:'adoption'::jsonb),'the old local league opens without aliases');
SELECT pg_temp.frame(:'dest') AS first,gen_random_uuid() AS rename_op,gen_random_uuid() AS history \gset
SELECT pg_temp.held(:'dest',:'first',:'division') AS prior \gset
SELECT jsonb_set(jsonb_set(:'prior'::jsonb,'{name}','"Falcons"'),'{eligibility}',
 jsonb_build_object('minAge',null,'maxAge',null,'genderPolicy','coed','birthdateStart',null,'birthdateEnd',null) ||
 coalesce(:'prior'::jsonb->'eligibility','{}') || '{"genderPolicy":"coed","minAge":10,"maxAge":10}'::jsonb) ||
 jsonb_build_object('importAliases',jsonb_build_array(:'prior'::jsonb->'name')) AS renamed \gset
SELECT jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',99,'occurred','2027-01-05T08:00:00Z','action','renameDivision','changes',
 jsonb_build_object('seasonId',:'season','divisionId',:'division','before',jsonb_build_object('name',:'prior'::jsonb->'name','genderPolicy',:'prior'::jsonb#>'{eligibility,genderPolicy}','importAliases','[]'::jsonb),
 'after',jsonb_build_object('name','Falcons','genderPolicy','coed','importAliases',:'renamed'::jsonb->'importAliases'))) AS event \gset
SELECT pg_temp.review(:'dest',:'family',:'first',:'rename_op',jsonb_build_array(jsonb_build_object('lineage',:'division','base',:'prior'::jsonb,'incoming',:'renamed'::jsonb),jsonb_build_object('lineage',:'history','base',null,'incoming',:'event'::jsonb))) AS checked \gset
SELECT is(pg_temp.verdict(:'checked',:'division'),'update','a rename keeps the saved division identity');
SELECT is(pg_temp.verdict(:'checked',:'history'),'add','the matching history is reviewable');
SELECT s.age_rule_revision AS prior_age_revision FROM public.season_settings s JOIN public.divisions d ON d.season_settings_id=s.id
 WHERE d.organization_id=:'dest' AND d.name='U10 sample' \gset
SELECT public.desktop_apply_organization_changes(:'dest',(:'checked'::jsonb->>'previewId')::uuid,:'rename_op','{}') AS committed \gset
SELECT is((:'committed'::jsonb->>'applied')::int,2,'the shared organization receives the rename and history');
SELECT pg_temp.frame(:'dest') AS refreshed \gset
SELECT is(pg_temp.held(:'dest',:'refreshed',:'division'),:'renamed'::jsonb,'the next download has the exact renamed record');
SELECT is(pg_temp.held(:'dest',:'refreshed',:'history'),:'event'::jsonb,'the next download retains before and after');
SELECT is((SELECT count(*)::int FROM public.players p JOIN public.divisions d ON d.id=p.division_id WHERE d.organization_id=:'dest' AND d.name='Falcons'),1,'the existing player stays in the renamed division');
SELECT is((SELECT count(*)::int FROM public.teams t JOIN public.divisions d ON d.id=t.division_id WHERE d.organization_id=:'dest' AND d.name='Falcons'),1,'the existing team stays in the renamed division');
SELECT (public.upsert_division_for_import(:'dest',(SELECT season_settings_id FROM public.divisions WHERE organization_id=:'dest' AND name='Falcons'),'U10 sample','coed',NULL,NULL,NULL,NULL)).id AS imported \gset
SELECT is((SELECT name FROM public.divisions WHERE id=:'imported'),'Falcons','another import of the original label finds the same hosted division');
SELECT ok(NOT EXISTS(SELECT FROM public.divisions WHERE organization_id=:'dest' AND name='U10 sample'),'the old name was not recreated');
RESET ROLE;
SELECT is((SELECT ARRAY[min_age,max_age]::integer[] FROM public.divisions WHERE organization_id=:'dest' AND name='Falcons'),ARRAY[10,10],'renaming the imported U10 division retains its age bounds');
SELECT is((SELECT s.age_rule_revision FROM public.season_settings s JOIN public.divisions d ON d.season_settings_id=s.id WHERE d.id=:'imported'),
 :'prior_age_revision'::bigint,'a label change preserving both effective ages keeps the import rule revision');
SELECT is((SELECT ARRAY[birthdate_start,birthdate_end] FROM public.divisions WHERE id=:'imported'),
 ARRAY['2016-01-01'::date,'2016-12-31'::date],'the registered division retains its window after applying the reviewed rename');
SELECT throws_ok(format('UPDATE public.divisions SET max_age=11 WHERE id=%L',:'imported'),
 '22023',NULL,'a real eligibility change to this populated division remains refused');
UPDATE public.organizations SET feature_flags=coalesce(feature_flags,'{}') || '{"gender_model":"coed"}'::jsonb WHERE id=:'dest';
INSERT INTO public.divisions(organization_id,season_settings_id,name,created_at)
SELECT organization_id,season_settings_id,'U10',clock_timestamp() FROM public.divisions WHERE id=:'imported';
SELECT gen_random_uuid() AS job \gset
INSERT INTO public.import_jobs(id,organization_id,season_settings_id,job_type,storage_path,status,created_by) VALUES
(:'job',:'dest',(SELECT season_settings_id FROM public.divisions WHERE organization_id=:'dest' AND name='Falcons'),'registration','fixture/registrations.csv','processing',:'admin');
INSERT INTO public.staging_players(organization_id,import_job_id,source_row_number,raw_payload,normalized_payload)
 VALUES(:'dest',:'job',1,'{}','{"first_name":"First","last_name":"Example","division":"U10 SAMPLE","external_registration_id":"rename-reg-1","gender":"Female","age_group":"9"}');
SET LOCAL ROLE authenticated;
SELECT public.finalize_import_job(:'job') AS imported_registration \gset
SELECT is((SELECT division_id FROM public.players WHERE organization_id=:'dest' AND external_registration_id='rename-reg-1'),:'imported'::uuid,'the ordinary registration import resolves the original division label without recreating it');
SELECT ok(NOT EXISTS(SELECT FROM public.divisions WHERE organization_id=:'dest' AND lower(name)='u10 sample'),'the finalizer created no duplicate division');
SELECT ok(EXISTS(SELECT FROM public.divisions WHERE organization_id=:'dest' AND name='U10'),'a newer age-derived candidate competed with the explicit alias');
RESET ROLE;
SAVEPOINT alias_rollover;
SET LOCAL ROLE authenticated;
SELECT public.admin_create_season_from((SELECT season_settings_id FROM public.divisions WHERE id=:'imported'),'Division alias rollover',2029,'2029-03-01','2029-05-31') AS rolled \gset
SELECT ok(EXISTS(SELECT FROM public.divisions d WHERE d.season_settings_id=(:'rolled'::jsonb->>'id')::uuid AND d.organization_id=:'dest' AND d.name='Falcons' AND 'U10 sample'=ANY(d.import_aliases) AND d.id<>:'imported'::uuid),'a hosted season rollover creates a new division with the renamed display name and original import alias');
SELECT is((SELECT ARRAY[birthdate_start,birthdate_end] FROM public.upsert_division_for_import(
 :'dest',(:'rolled'::jsonb->>'id')::uuid,'U10 sample','coed',NULL,NULL,'2019-01-01','2019-12-31')),
 ARRAY['2019-01-01'::date,'2019-12-31'::date],'the former label applies the birth-date window to the same division in an empty season');
SELECT is((SELECT ARRAY[min_age,max_age]::integer[] FROM public.upsert_division_for_import(
 :'dest',(:'rolled'::jsonb->>'id')::uuid,'U10 sample','coed',8,11,NULL,NULL)),ARRAY[8,11],
 'the former label applies supplied bounds to the existing division in an editable empty season');
ROLLBACK TO alias_rollover;
SET LOCAL ROLE authenticated;
SELECT public.weekly_field_context(:'dest',(SELECT season_settings_id FROM public.divisions WHERE organization_id=:'dest' AND name='Falcons')) AS available \gset
SELECT is((SELECT d->'importAliases' FROM jsonb_array_elements(:'available'::jsonb->'divisions') d WHERE d->>'name'='Falcons'),'["U10 sample"]'::jsonb,'weekly availability accepts the previous division label');
SELECT is((SELECT count(*)::int FROM public.divisions WHERE organization_id=:'dest' AND id=:'imported'),1,'the same hosted id remains active in its organization');
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Other division league','other-division-identity-spec','America/Los_Angeles') AS second_org,gen_random_uuid() AS second_op \gset
SELECT pg_temp.frame(:'second_org') AS blank \gset
SELECT jsonb_agg(CASE WHEN entry->>'lineage'=:'division' THEN jsonb_set(entry,'{incoming}',:'renamed') ELSE entry END)
  || jsonb_build_array(jsonb_build_object('lineage',:'history','base',null,'incoming',:'event'::jsonb)) AS portable
  FROM jsonb_array_elements(:'adoption') entry \gset
SELECT pg_temp.review(:'second_org',:'family',:'blank',:'second_op',:'portable') AS second_review \gset
SELECT is(pg_temp.verdict(:'second_review',:'division'),'add','a new deployment can adopt the renamed division with old import labels');
SELECT public.desktop_apply_organization_changes(:'second_org',(:'second_review'::jsonb->>'previewId')::uuid,:'second_op','{}') AS second_receipt \gset
SELECT is((:'second_receipt'::jsonb->>'applied')::int,jsonb_array_length(:'portable'::jsonb),'the receiving organization accepts the entire league');
SELECT pg_temp.frame(:'second_org') AS downloaded \gset
SELECT is(pg_temp.held(:'second_org',:'downloaded',:'division'),:'renamed'::jsonb,'both organizations return the same division content');
SELECT is(pg_temp.held(:'second_org',:'downloaded',:'history'),:'event'::jsonb,'the independent destination retains rename history');
SELECT isnt((SELECT id FROM public.divisions WHERE organization_id=:'second_org' AND name='Falcons'),:'imported'::uuid,'each organization owns its own physical division');
SELECT gen_random_uuid() AS stale_op, gen_random_uuid() AS stale_history,gen_random_uuid() AS overwrite_op \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'division','base',:'prior'::jsonb,'incoming',jsonb_set(:'renamed'::jsonb,'{name}','"Eagles"')),
  jsonb_build_object('lineage',:'stale_history','base',null,'incoming',jsonb_set(:'event'::jsonb,'{changes,after,name}','"Eagles"'))) AS stale \gset
SELECT pg_temp.review(:'second_org',:'family',:'downloaded',:'stale_op',:'stale') AS contested \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'contested'::jsonb->'changes') c WHERE c->>'id'=:'division' AND (c->>'conflict')::boolean AND c->>'blockedReason' IS NULL),'another registrar renaming the same division flags an actionable conflict');
SELECT public.desktop_apply_organization_changes(:'second_org',(:'contested'::jsonb->>'previewId')::uuid,:'stale_op','{}') AS kept \gset
SELECT pg_temp.frame(:'second_org') AS kept_frame \gset
SELECT ok((:'kept'::jsonb->>'kept')::int=2 AND pg_temp.held(:'second_org',:'kept_frame',:'stale_history') IS NULL,'keeping the current name omits the declined rename and its history');
SELECT pg_temp.review(:'second_org',:'family',:'kept_frame',:'overwrite_op',:'stale') AS consent \gset
SELECT public.desktop_apply_organization_changes(:'second_org',(:'consent'::jsonb->>'previewId')::uuid,:'overwrite_op',ARRAY[:'division'::uuid]) AS overwritten \gset
SELECT is((:'overwritten'::jsonb->>'applied')::int,2,'an explicit overwrite can accept a concurrent rename');
SELECT pg_temp.frame(:'second_org') AS final_frame \gset
SELECT ok(pg_temp.held(:'second_org',:'final_frame',:'division')->>'name'='Eagles' AND
 (pg_temp.held(:'second_org',:'final_frame',:'division')->'importAliases') @> '["Falcons","U10 sample"]'::jsonb,'the next device can still import under either previous name');
SELECT is(pg_temp.held(:'dest',:'refreshed',:'division')->>'name','Falcons','overwriting one organization leaves the other organization unchanged');
RESET ROLE;
UPDATE public.divisions SET gender_policy='girls' WHERE organization_id=:'dest' AND id=:'imported';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.upsert_division_for_import(%L,%L,%L,%L,NULL,NULL,NULL,NULL)',:'dest',
 (SELECT season_settings_id FROM public.divisions WHERE organization_id=:'dest' AND id=:'imported'),'U10 sample','Male'),
 '22023',NULL,'a conflicting gender on a former label asks for an explicit division');
RESET ROLE;
UPDATE public.divisions SET gender_policy='coed' WHERE id=:'imported';
INSERT INTO public.divisions(organization_id,season_settings_id,name,gender_policy,import_aliases)
SELECT organization_id,season_settings_id,'Second team division','boys',ARRAY['U10 sample'] FROM public.divisions WHERE id=:'imported';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.upsert_division_for_import(%L,%L,%L,%L,NULL,NULL,NULL,NULL)',:'dest',
 (SELECT season_settings_id FROM public.divisions WHERE id=:'imported'),'U10 sample','Male'),
 '22023',NULL,'boys and coed are both eligible and require a choice');
SELECT is((public.upsert_division_for_import(:'dest',(SELECT season_settings_id FROM public.divisions WHERE id=:'imported'),'U10 sample','Female',NULL,NULL,NULL,NULL)).id,
 :'imported'::uuid,'the coed former label is the only compatible match for a girl');
SELECT * FROM finish();
ROLLBACK;
