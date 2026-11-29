BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(37);
\set org '4b111111-aaaa-4000-9000-000000001234'
\set actor '11111111-1111-1111-1111-111111111111'
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Synthetic transfer','desktop-registration-first-test');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'actor','admin');
SELECT set_config('request.jwt.claim.sub',:'actor',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
\set squadlogic_registration_portfolio_include 1
\ir _desktop_registration_portfolio.sql
CREATE FUNCTION pg_temp.records() RETURNS jsonb LANGUAGE sql STABLE AS $test$
  SELECT jsonb_agg(to_jsonb(x) ORDER BY lineage DESC) FROM registration_rows x
$test$;
CREATE FUNCTION pg_temp.reg(should_write boolean) RETURNS integer LANGUAGE sql VOLATILE AS $test$
  SELECT public.desktop_transfer_registrations('4b111111-aaaa-4000-9000-000000001234','4b111111-0000-4000-9000-000000000001',pg_temp.records(),should_write)
$test$;
SELECT is(pg_temp.reg(false),15,'all typed records and registration history validate in reverse input order');
UPDATE registration_rows SET content=content-'lifecycle' WHERE lineage='4b111111-0000-4000-9000-000000000019';
SELECT is(pg_temp.reg(false),15,'registration references can validate earlier season records lacking a lifecycle');
UPDATE registration_rows SET content=content||'{"lifecycle":{"status":"active","inferred":false,"cutoffMode":"birth_year","cutoffMonth":null,"cutoffDay":null}}'::jsonb
  WHERE lineage='4b111111-0000-4000-9000-000000000019';
SELECT is((SELECT count(*) FROM public.players WHERE organization_id=:'org'),0::bigint,'a preview writes no player');
SELECT ok(NOT has_function_privilege('authenticated','public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean)','execute')
  AND NOT has_table_privilege('authenticated','public.desktop_registration_origins','insert'),'ordinary clients can only use the reviewed outer operation');
UPDATE registration_rows SET content=jsonb_set(content,'{data,childPlayerIds,0}',to_jsonb('4b111111-0000-4000-9000-000000000019'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000006';
SELECT throws_ok('SELECT pg_temp.reg(false)','22023',NULL,'a coach child must be a player in this season');
UPDATE registration_rows SET content=jsonb_set(content,'{data,childPlayerIds,0}',to_jsonb('4b111111-0000-4000-9000-000000000005'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000006';
UPDATE registration_rows SET content=jsonb_set(content,'{attributes,unlisted_example}','"synthetic"') WHERE lineage='4b111111-0000-4000-9000-000000000004';
SELECT throws_ok('SELECT pg_temp.reg(false)','22023',NULL,'extra player data is refused before writing');
UPDATE registration_rows SET content=content#-'{attributes,unlisted_example}' WHERE lineage='4b111111-0000-4000-9000-000000000004';
UPDATE registration_rows SET content=jsonb_set(content,'{changes,0,after,attributes,unlisted_example}','"synthetic"') WHERE lineage='4b111111-0000-4000-9000-000000000013';
SELECT throws_ok('SELECT pg_temp.reg(false)','22023',NULL,'the same allowlist applies to historical player images');
UPDATE registration_rows SET content=content#-'{changes,0,after,attributes,unlisted_example}' WHERE lineage='4b111111-0000-4000-9000-000000000013';
UPDATE registration_rows SET content=jsonb_set(content,'{season}',to_jsonb('4b111111-0000-4000-9000-000000000019'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000005';
SELECT throws_ok('SELECT pg_temp.reg(false)','22023',NULL,'an otherwise valid roster member from a different season is refused');
UPDATE registration_rows SET content=jsonb_set(content,'{season}',to_jsonb('4b111111-0000-4000-9000-000000000002'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000005';
UPDATE registration_rows SET content=jsonb_set(content,'{snapshot,0,id}',to_jsonb('4b111111-0000-4000-9000-000000000019'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000009';
SELECT throws_ok('SELECT pg_temp.reg(false)','0A000',NULL,'unsupported historical team identity is refused explicitly');
UPDATE registration_rows SET content=jsonb_set(content,'{snapshot,0,id}',to_jsonb('4b111111-0000-4000-9000-000000000008'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000009';
UPDATE registration_rows SET content=jsonb_set(content,'{locked}','false') WHERE lineage='4b111111-0000-4000-9000-000000000008';
SELECT throws_ok('SELECT pg_temp.reg(false)','0A000',NULL,'a later unmatched unlock cannot silently relock the receiving team');
UPDATE registration_rows SET content=jsonb_set(content,'{locked}','true') WHERE lineage='4b111111-0000-4000-9000-000000000008';
UPDATE registration_rows SET content=jsonb_set(content,'{changes,0,id}',to_jsonb('4b111111-0000-4000-9000-000000000019'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000013';
SELECT throws_ok('SELECT pg_temp.reg(false)','22023',NULL,'historical registration evidence identifies a real player in the family');
UPDATE registration_rows SET content=jsonb_set(content,'{changes,0,id}',to_jsonb('4b111111-0000-4000-9000-000000000004'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000013';
UPDATE registration_rows SET content=jsonb_set(content,'{diagnostics,playerFacts,1,playerId}',to_jsonb('4b111111-0000-4000-9000-000000000019'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000009';
SELECT throws_ok('SELECT pg_temp.reg(false)','22023',NULL,'seated player facts must cover the original review');
UPDATE registration_rows SET content=jsonb_set(content,'{diagnostics,playerFacts,1,playerId}',to_jsonb('4b111111-0000-4000-9000-000000000004'::text)) WHERE lineage='4b111111-0000-4000-9000-000000000009';
SELECT throws_ok('SELECT pg_temp.reg(true)','40001',NULL,'registration never adopts a destination by itself');
INSERT INTO public.desktop_league_lineages(organization_id,family_id,adopted) VALUES(:'org','4b111111-0000-4000-9000-000000000001',true)
  ON CONFLICT(organization_id) DO UPDATE SET family_id=EXCLUDED.family_id,adopted=true;
INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage)
  SELECT :'org','season_settings',gen_random_uuid(),lineage FROM registration_rows WHERE content->>'kind'='season';
SELECT throws_ok('SELECT pg_temp.reg(true)','22023',NULL,'unmaterialized season mappings cannot bind ordinary rows');
INSERT INTO public.season_settings(id,organization_id,name,season_year,status)
  SELECT m.local_id,:'org',r.content->>'name',2027,'draft' FROM registration_rows r
    JOIN public.desktop_record_lineages m ON m.lineage=r.lineage AND m.organization_id=:'org' WHERE r.content->>'kind'='season';
CREATE FUNCTION pg_temp.interrupt_team() RETURNS trigger LANGUAGE plpgsql AS $test$
BEGIN RAISE EXCEPTION 'Synthetic late refusal' USING ERRCODE='40001'; END;
$test$;
CREATE TRIGGER registration_transfer_interruption BEFORE INSERT ON public.teams FOR EACH ROW EXECUTE FUNCTION pg_temp.interrupt_team();
SELECT throws_ok('SELECT pg_temp.reg(true)','40001','Synthetic late refusal','a refusal during materialization aborts the entire transfer');
SELECT is((SELECT count(*) FROM public.desktop_record_lineages WHERE organization_id=:'org' AND relation_name<>'season_settings'),0::bigint,
    'a late refusal leaves no player, coach, division, team or run mapping');
SELECT is((SELECT count(*) FROM public.players WHERE organization_id=:'org'),0::bigint,'previously inserted players roll back with the failed team');
DROP TRIGGER registration_transfer_interruption ON public.teams;
SELECT is(pg_temp.reg(true),15,'one apply creates the reviewed ordinary records plus immutable evidence');
SELECT is((SELECT count(*) FROM public.team_players WHERE organization_id=:'org'),2::bigint,'both real players are seated');
SELECT ok((SELECT bool_and(local_id<>lineage) FROM public.desktop_record_lineages WHERE organization_id=:'org'),'ordinary records are rekeyed on this destination');
SELECT ok((SELECT count(*)=2 AND count(DISTINCT role)=2 FROM public.team_coach_assignments WHERE organization_id=:'org' AND effective_to IS NULL),'assistant and lead coaching appointments exist in ordinary assignment history');
SELECT is((SELECT count(*) FROM public.coach_team_requests WHERE organization_id=:'org'),2::bigint,'both coach-child relationships are available to normal registration queries');
SELECT ok((SELECT p.buddy_request='Synthetic Wing' AND p.mutual_buddy_code='QA-CIRCLE' AND p.rating=4 AND p.willing_to_coach IS NULL
   FROM public.players p WHERE p.organization_id=:'org' AND p.external_registration_id='qa-local-44'),'buddy request, original code, rating and unknown willingness survive');
SELECT ok((SELECT s.results#>>'{teams,0,locked}'='true' AND (s.results#>>'{teams,0,id}')::uuid=t.id AND jsonb_array_length(s.results->'team_players')=2
   FROM public.scheduler_runs s JOIN public.teams t ON t.organization_id=s.organization_id WHERE s.organization_id=:'org' AND s.run_type='team'),'normal hosted reviewed-run results hold correct team UUID, seats and lock');
SELECT ok((SELECT count(*)=8 AND bool_and(accepted_by=:'actor' AND content->>'actor'='4b111111-0000-4000-9000-000000000011') FROM public.desktop_imported_history WHERE organization_id=:'org'),'server acceptance and original local actor remain distinguishable');
SELECT public.desktop_begin_organization_snapshot(:'org') AS snap \gset
SELECT is((SELECT count(*) FROM public.desktop_league_snapshot_records s JOIN registration_rows f ON f.lineage=s.lineage AND f.content=s.content
    WHERE s.snapshot_id=(:'snap'::jsonb->>'snapshotId')::uuid AND public.desktop_registration_kind(f.content)),15::bigint,
  'fresh normal snapshot contains every exact typed row including roster diagnostics, original author/time, sparse nulls and child order');
SELECT id AS player FROM public.players WHERE organization_id=:'org' AND external_registration_id='qa-local-44' \gset
SELECT id AS assigned_team FROM public.teams WHERE organization_id=:'org' \gset
SELECT public.admin_update_player(:'player',jsonb_build_object('team_id',:'assigned_team'));
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS moved_snapshot \gset
SELECT ok((SELECT team_id=:'assigned_team' FROM public.players WHERE id=:'player')
  AND (SELECT content#>'{attributes,play_up_requested}'='null'::jsonb AND content->>'modifiedBy'='4b111111-0000-4000-9000-000000000011'
       FROM public.desktop_league_snapshot_records WHERE snapshot_id=:'moved_snapshot' AND lineage='4b111111-0000-4000-9000-000000000004'),
  'a normal team-only move preserves an unanswered play-up question and the source registration attribution');
SELECT public.admin_update_player(:'player','{"rating":5}');
SELECT ok((SELECT rating=5 FROM public.players WHERE id=:'player'),'the ordinary player editor saves its separate rating edit');
SELECT public.desktop_begin_organization_snapshot(:'org') AS edited \gset
SELECT ok((SELECT content->>'modifiedBy'=:'actor' AND content->>'rating'='5' AND content#>'{attributes,play_up_requested}'='null'::jsonb
  FROM public.desktop_league_snapshot_records WHERE snapshot_id=(:'edited'::jsonb->>'snapshotId')::uuid AND lineage='4b111111-0000-4000-9000-000000000004'),'a subsequent hosted rating edit has its real editor and preserves unknown play-up');
SAVEPOINT before_import;
INSERT INTO public.import_jobs(organization_id,season_settings_id,job_type,storage_path,status,created_by)
 SELECT organization_id,season_settings_id,'registration','synthetic/play-up.csv','importing',:'actor'
 FROM public.players WHERE id=:'player' RETURNING id AS mixed_job \gset
INSERT INTO public.staging_players(organization_id,import_job_id,source_row_number,raw_payload,normalized_payload) VALUES
 (:'org',:'mixed_job',1,'{}','{"first_name":"Synthetic","last_name":"Forward","external_registration_id":"qa-local-44"}'),
 (:'org',:'mixed_job',2,'{}','{"first_name":"Other","last_name":"Player","external_registration_id":"qa-import-answer","play_up":"yes"}');
SET LOCAL ROLE authenticated;
SELECT public.finalize_import_job(:'mixed_job') AS import_result \gset
RESET ROLE;
SELECT unknown_play_up AS still_unknown FROM public.desktop_registration_origins
 WHERE organization_id=:'org' AND relation_name='players' AND local_id=:'player' \gset
SELECT play_up_requested AS other_answer FROM public.players WHERE organization_id=:'org' AND external_registration_id='qa-import-answer' \gset
ROLLBACK TO before_import;
SELECT ok((:'import_result'::jsonb->>'updated_players')::int=1 AND :'still_unknown'::boolean,
  'a real mixed registration import preserves a matched player whose row omitted the play-up answer');
SELECT ok(:'other_answer'::boolean,'the same import applies the other registration row''s explicit answer');
SELECT public.admin_update_player(:'player','{"play_up_requested":false}');
SELECT public.desktop_begin_organization_snapshot(:'org') AS answered \gset
SELECT is((SELECT content#>'{attributes,play_up_requested}' FROM public.desktop_league_snapshot_records
  WHERE snapshot_id=(:'answered'::jsonb->>'snapshotId')::uuid AND lineage='4b111111-0000-4000-9000-000000000004'),'false'::jsonb,'explicitly answering no supersedes the original unknown');
UPDATE public.coach_team_requests req SET slot=3 WHERE req.organization_id=:'org' AND req.slot=2;
SELECT public.desktop_begin_organization_snapshot(:'org') AS edited_coach \gset
SELECT is((SELECT content#>>'{data,modifiedBy}' FROM public.desktop_league_snapshot_records
  WHERE snapshot_id=(:'edited_coach'::jsonb->>'snapshotId')::uuid AND lineage='4b111111-0000-4000-9000-000000000006'),:'actor','a web edit to related coach children has the real new editor');
UPDATE public.scheduler_runs SET results=jsonb_set(results,'{teams,0,name}','"Changed after acceptance"') WHERE organization_id=:'org' AND run_type='team';
SELECT ok((SELECT public.desktop_registration_roster_record(r) IS NULL FROM public.scheduler_runs r WHERE r.organization_id=:'org' AND r.run_type='team'),
  'a later hosted roster-run edit never returns the obsolete imported snapshot');
UPDATE public.season_settings SET status='completed' WHERE organization_id=:'org' AND id=(SELECT local_id FROM public.desktop_record_lineages
  WHERE organization_id=:'org' AND relation_name='season_settings' AND lineage='4b111111-0000-4000-9000-000000000002');
SELECT throws_ok(format('UPDATE public.players SET rating=2 WHERE organization_id=%L AND external_registration_id=%L',:'org','qa-local-44'),
   NULL,NULL,'the host enforces completed-season protection after the staged transfer');
SELECT throws_ok('SELECT pg_temp.reg(true)','40001',NULL,'a second first-transfer write cannot overwrite the newly populated roster');
SELECT set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true);
SELECT throws_ok('SELECT pg_temp.reg(false)','42501',NULL,'a caller outside the selected organization cannot preview the batch');
SELECT * FROM finish();
ROLLBACK;
