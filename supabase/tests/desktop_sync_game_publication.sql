BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(12);
\set org 'c8888888-1111-4888-8888-111111111120'
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
\set season 'c8888888-1111-4888-8888-000000000011'
\set division 'c8888888-1111-4888-8888-000000000012'
\set team 'c8888888-1111-4888-8888-000000000013'
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Shared league','desktop-game-publication');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
INSERT INTO public.season_settings(id,organization_id,name,season_year,status) VALUES(:'season',:'org','Autumn',2026,'active');
INSERT INTO public.divisions(id,organization_id,season_settings_id,name) VALUES(:'division',:'org',:'season','U10');
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'team',:'org',:'division','West');
SELECT gen_random_uuid() AS game,gen_random_uuid() AS slot,gen_random_uuid() AS field,gen_random_uuid() AS park,gen_random_uuid() AS away,gen_random_uuid() AS game_run \gset
UPDATE public.organizations SET feature_flags=coalesce(feature_flags,'{}')||'{"score_entry":true}' WHERE id=:'org';
UPDATE public.season_settings SET timezone='America/Los_Angeles',season_start='2026-09-01',season_end='2026-09-30' WHERE id=:'season';
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'away',:'org',:'division','East');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','Sunlit park');
INSERT INTO public.fields(id,organization_id,location_id,name) VALUES(:'field',:'org',:'park','South field');
INSERT INTO public.game_slots(id,organization_id,division_id,field_id,start,"end",week_index,capacity)
 VALUES(:'slot',:'org',:'division',:'field','2026-09-05T17:00Z','2026-09-05T18:00Z',1,1);
INSERT INTO public.scheduler_runs(id,organization_id,season_id,season_settings_id,run_type,status,created_by,started_at,completed_at)
 VALUES(:'game_run',:'org',:'season',:'season','game','completed',:'alice','2026-09-01T12:00Z','2026-09-01T12:01Z');
INSERT INTO public.game_assignments(id,organization_id,season_settings_id,run_id,home_team_id,away_team_id,week_index,start,"end",game_slot_id,slot_id,field_id,published)
 VALUES(:'game',:'org',:'season',:'game_run',:'team',:'away',1,'2026-09-05T17:00Z','2026-09-05T18:00Z',:'slot',:'slot',:'field',true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
CREATE FUNCTION pg_temp.propose(org uuid,op uuid,game uuid,published boolean,score jsonb DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql VOLATILE AS $fn$
DECLARE snapshot jsonb=public.desktop_begin_organization_snapshot(org); image jsonb; wanted jsonb;
BEGIN
 SELECT v->'content' INTO STRICT image FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,(snapshot->>'snapshotId')::uuid)->'records') v WHERE v->>'lineage'=game::text;
 wanted=jsonb_set(image,'{data,published}',to_jsonb(published));
 IF score IS NOT NULL THEN wanted=jsonb_set(wanted,'{data,score}',score); END IF;
 RETURN public.desktop_preview_organization_changes(org,op,org,(snapshot->>'revision')::bigint,
  jsonb_build_array(jsonb_build_object('lineage',game,'base',image,'incoming',wanted)));
END $fn$;
SELECT gen_random_uuid() AS protect_op,gen_random_uuid() AS keep_op,gen_random_uuid() AS allow_op \gset
SELECT pg_temp.propose(:'org',:'keep_op',:'game',false) AS optional \gset
SELECT ok(:'optional'::jsonb#>>'{changes,0,conflict}'='true' AND :'optional'::jsonb#>>'{changes,0,blockedReason}' IS NULL,
 'removing the published protection needs a separate affirmative decision');
SELECT public.desktop_apply_organization_changes(:'org',(:'optional'::jsonb->>'previewId')::uuid,:'keep_op','{}') AS kept \gset
SELECT ok((:'kept'::jsonb->>'kept')::int=1 AND (SELECT published FROM public.game_assignments WHERE id=:'game'),'the default decision keeps the published game protected');
SELECT pg_temp.propose(:'org',:'allow_op',:'game',false) AS allow_review \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'allow_review'::jsonb->>'previewId')::uuid,:'allow_op',ARRAY[:'game'::uuid]) AS allowed \gset
SELECT ok((:'allowed'::jsonb->>'applied')::int=1 AND (SELECT NOT published FROM public.game_assignments WHERE id=:'game'),'the approved game can be changed on the hosted schedule');
SELECT ok(EXISTS(SELECT FROM public.audit_log WHERE organization_id=:'org' AND action='game.publish_overridden'
 AND resource_id=:'game' AND metadata->>'reason_code'='other'),'the normal game audit retains the explicit desktop override');
SELECT pg_temp.propose(:'org',:'protect_op',:'game',true,'{"homeScore":0,"awayScore":2}') AS reviewed \gset
SELECT ok(:'reviewed'::jsonb#>>'{changes,0,conflict}'='false' AND :'reviewed'::jsonb#>>'{changes,0,blockedReason}' IS NULL,
 'publishing and recording a score can be reviewed together after working offline');
SELECT public.desktop_apply_organization_changes(:'org',(:'reviewed'::jsonb->>'previewId')::uuid,:'protect_op','{}') AS saved \gset
SELECT ok((SELECT g.published AND gs.score_home=0 AND gs.score_away=2 FROM public.game_assignments g JOIN public.game_scores gs ON gs.game_id=g.id WHERE g.id=:'game'),
 'the ordinary schedule and score reader see both confirmed changes');
SELECT is(public.desktop_apply_organization_changes(:'org',(:'reviewed'::jsonb->>'previewId')::uuid,:'protect_op','{}'),:'saved'::jsonb,
 'replaying the confirmation returns the original receipt');
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS fresh \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',:'fresh')->'records') v WHERE v->>'lineage'=:'game' AND
 v#>'{content,data,score}'='{"homeScore":0,"awayScore":2}'::jsonb AND (v#>>'{content,data,published}')::boolean),'a fresh download sees the same protected game and its score');
SELECT gen_random_uuid() AS hist,gen_random_uuid() AS hist_op,gen_random_uuid() AS desktop_actor \gset
SELECT jsonb_build_object('kind','history','action','changeSchedule.publishGame','league',:'org','actor',:'desktop_actor','revision',4,'occurred','2027-01-05T12:00:00Z',
 'changes',jsonb_build_object('id',:'game','seasonId',:'season','before',jsonb_build_object('published',false),'after',jsonb_build_object('published',true))) AS original_history \gset
SELECT public.desktop_begin_organization_snapshot(:'org')->>'revision' AS hist_rev \gset
SELECT public.desktop_preview_organization_changes(:'org',:'hist_op',:'org',:hist_rev,
 jsonb_build_array(jsonb_build_object('lineage',:'hist','base',NULL,'incoming',:'original_history'::jsonb))) AS observed \gset
SELECT is(:'observed'::jsonb#>>'{changes,0,blockedReason}',NULL::text,'an original publication event names its real game and season');
SELECT public.desktop_apply_organization_changes(:'org',(:'observed'::jsonb->>'previewId')::uuid,:'hist_op','{}');
SELECT public.desktop_begin_organization_snapshot(:'org') AS verified \gset
SELECT is((SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'verified'::jsonb->>'snapshotId')::uuid)->'records') v WHERE v->>'lineage'=:'hist'),
 :'original_history'::jsonb,'another download retains the original publication change and its desktop actor');
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'org',:'org',:'verified'::jsonb->>'revision',
 jsonb_build_array(jsonb_build_object('lineage',gen_random_uuid(),'base',NULL,'incoming',jsonb_set(:'original_history','{changes,after,unreviewed}','true')))),
 '0A000',NULL,'a publication event accepts only the reviewed boolean state');
SELECT gen_random_uuid() AS stale_op \gset
SELECT pg_temp.propose(:'org',:'stale_op',:'game',false) AS stale \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.update_game_score(:'org',:'game',3::smallint,2::smallint);
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT throws_ok(format('SELECT public.desktop_apply_organization_changes(%L,%L,%L,ARRAY[%L::uuid])',:'org',:'stale'::jsonb->>'previewId',:'stale_op',:'game'),
 '40001',NULL,'an intervening score change invalidates even an explicitly approved removal of protection');
SELECT * FROM finish();
ROLLBACK;
