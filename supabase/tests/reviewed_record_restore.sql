BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(17);
\set orga 'a1111111-1111-1111-1111-111111111111'
\set orgb 'b2222222-2222-2222-2222-222222222222'
\set alice '11111111-1111-1111-1111-111111111111'
\set team 'aaaaaaaa-0000-0000-0000-000000000001'
\set second 'aaaaaaaa-0000-0000-0000-000000000009'
\set div 'a1111111-1111-1111-1111-11111111abcd'
\set player 'aaaaaaaa-0000-0000-0000-000000000019'
\set game 'aaaaaaaa-0000-0000-0000-000000000029'
\set season 'a1111111-1111-1111-1111-111111111aaa'
\set run 'aaaaaaaa-0000-0000-0000-000000000039'
\set operation 'aaaaaaaa-0000-0000-0000-000000000041'
\set venue 'aaaaaaaa-0000-0000-0000-000000000042'
\set field 'aaaaaaaa-0000-0000-0000-000000000043'
\set early 'aaaaaaaa-0000-0000-0000-000000000044'
\set late 'aaaaaaaa-0000-0000-0000-000000000045'
UPDATE public.organizations SET feature_flags=feature_flags||'{"score_entry":true}'::jsonb WHERE id=:'orga';
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES (:'second',:'orga',:'div','Second');
INSERT INTO public.players(id,organization_id,division_id,first_name,last_name) VALUES (:'player',:'orga',:'div','Sample','Player');
INSERT INTO public.scheduler_runs(id,organization_id,season_id,season_settings_id,run_type,status,completed_at)
VALUES(:'run',:'orga',:'season',:'season','game','completed',now());
INSERT INTO public.locations(id,organization_id,name) VALUES(:'venue',:'orga','Sample park');
INSERT INTO public.fields(id,organization_id,location_id,name) VALUES(:'field',:'orga',:'venue','West field');
INSERT INTO public.game_slots(id,organization_id,field_id,division_id,start,"end",slot_date,start_time,end_time,week_index,capacity) VALUES
(:'early',:'orga',:'field',:'div','2026-10-10T09:00Z','2026-10-10T10:00Z','2026-10-10','09:00','10:00',1,1),
(:'late',:'orga',:'field',:'div','2026-10-10T11:00Z','2026-10-10T12:00Z','2026-10-10','11:00','12:00',1,1);
INSERT INTO public.game_assignments(id,organization_id,run_id,season_settings_id,home_team_id,away_team_id,division,week_index,start,"end",assignment_source,game_slot_id,slot_id,field_id)
VALUES (:'game',:'orga',:'run',:'season',:'team',:'second','Org A',1,'2026-10-10T09:00Z','2026-10-10T10:00Z','auto',:'early',:'early',:'field');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT public.admin_update_team(:'team','{"name":"Revised"}');
SELECT revision AS rename_rev FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT is(public.preview_league_record_restore(:'orga',:rename_rev,'before')->'proposed'->>'name','A-Team','preview offers the prior name');
SELECT is((SELECT name FROM public.teams WHERE id=:'team'),'Revised','preview changes no league data');
SELECT public.admin_update_team(:'second','{"name":"Second renamed meanwhile"}');
SELECT throws_ok(format('SELECT public.apply_league_record_restore(%L,%s,''before'',%s,%L)',:'orga',:rename_rev,:rename_rev,:'operation'),'40001',NULL,'stale confirmation requires a fresh preview');
SELECT public.preview_league_record_restore(:'orga',:rename_rev,'before')->>'baseRevision' AS refreshed \gset
SELECT public.apply_league_record_restore(:'orga',:rename_rev,'before',:refreshed,:'operation') AS restored \gset
SELECT is((SELECT name FROM public.teams WHERE id=:'team'),'A-Team','confirmed restore reuses the named team writer');
SELECT is((SELECT name FROM public.teams WHERE id=:'second'),'Second renamed meanwhile','another team’s newer name survives');
SELECT is(public.apply_league_record_restore(:'orga',:rename_rev,'before',:refreshed,:'operation'),:'restored'::jsonb,'retry returns the original receipt without another revision');
SELECT throws_ok(format('SELECT public.apply_league_record_restore(%L,%s,''after'',%s,%L)',:'orga',:rename_rev,:refreshed,:'operation'),'22023',NULL,'a receipt cannot be reused for a different decision');
RESET ROLE;
UPDATE public.game_assignments SET game_slot_id=:'late',slot_id=:'late',start='2026-10-10T11:00Z',"end"='2026-10-10T12:00Z' WHERE id=:'game';
SET LOCAL ROLE authenticated;
SELECT revision AS rescheduled FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT is(public.preview_league_record_restore(:'orga',:rescheduled,'before')->'proposed'->>'game_slot_id',:'early','game restore reviews the original slot');
SELECT public.apply_league_record_restore(:'orga',:rescheduled,'before',:rescheduled,gen_random_uuid());
SELECT is((SELECT game_slot_id::text FROM public.game_assignments WHERE id=:'game'),:'early','the same game UUID returns to its earlier slot');
SELECT is((SELECT run_id::text FROM public.game_assignments WHERE id=:'game'),:'run','selective game restore retains the current scheduler run');
SELECT public.update_game_score(:'orga',:'game',0::smallint,2::smallint);
SELECT ok((public.preview_league_record_restore(:'orga',:rescheduled,'after')->>'blockedReason') LIKE '%has a score%','a later score protects the current placement');
SELECT public.update_game_score(:'orga',:'game',1::smallint,3::smallint);
SELECT revision AS scored FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT public.apply_league_record_restore(:'orga',:scored,'before',:scored,gen_random_uuid());
SELECT is((SELECT score_home::text||'-'||score_away::text FROM public.game_scores WHERE game_id=:'game'),'0-2','the original scored zero is restored');
SELECT public.admin_update_player(:'player',jsonb_build_object('team_id',:'team'));
SELECT public.admin_update_player(:'player',jsonb_build_object('team_id',:'second'));
SELECT revision AS moved FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT is(public.preview_league_record_restore(:'orga',:moved,'before')->'proposed'->>'team_id',:'team','the player move preview finds the opposite side of the move');
SELECT public.apply_league_record_restore(:'orga',:moved,'before',:moved,gen_random_uuid());
SELECT is((SELECT team_id::text FROM public.team_players WHERE player_id=:'player'),:'team','membership returns to the earlier team through its ordinary writer');
SELECT throws_ok(format('SELECT public.preview_league_record_restore(%L,%s,''before'')',:'orgb',:moved),'42501',NULL,'a different organization cannot preview a restore');
RESET ROLE;
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE organization_id=:'orga' AND source='restore' AND source_revision=:scored AND actor_id=:'alice' AND current_value->>'score_home'='0'),'the new score version records the restoring actor and selected source revision');
SELECT is((SELECT count(*)::integer FROM public.audit_log WHERE organization_id=:'orga' AND action='league.version_restored'),4,'distinct confirmed restores each leave one audit event');
SELECT * FROM finish();
ROLLBACK;
