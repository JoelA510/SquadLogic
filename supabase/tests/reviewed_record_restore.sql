BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(22);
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
UPDATE public.season_settings SET timezone='America/Los_Angeles' WHERE id=:'season';
INSERT INTO public.game_slots(id,organization_id,field_id,division_id,start,"end",slot_date,start_time,end_time,week_index,capacity) VALUES
(:'early',:'orga',:'field',:'div',NULL,NULL,'2026-10-10','02:00','03:00',1,1),
(:'late',:'orga',:'field',:'div','2026-10-10T11:00Z','2026-10-10T12:00Z','2026-10-10','11:00','12:00',1,1);
INSERT INTO public.game_assignments(id,organization_id,run_id,season_settings_id,home_team_id,away_team_id,division,week_index,start,"end",assignment_source,game_slot_id,slot_id,field_id)
VALUES (:'game',:'orga',:'run',:'season',:'team',:'second','Org A',1,'2026-10-10T09:00Z','2026-10-10T10:00Z','auto',:'early',:'early',:'field');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT public.admin_update_team(:'team','{"name":"Revised"}');
SELECT max(revision) AS rename_rev FROM public.league_record_versions WHERE organization_id=:'orga' AND kind='team' AND record_id=:'team' \gset
SELECT revision AS rename_base FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT is(public.preview_league_record_restore(:'orga',:rename_rev,'before')->'proposed'->>'name','A-Team','preview offers the prior name');
SELECT is((SELECT name FROM public.teams WHERE id=:'team'),'Revised','preview changes no league data');
SELECT public.admin_update_team(:'second','{"name":"Second renamed meanwhile"}');
SELECT throws_ok(format('SELECT public.apply_league_record_restore(%L,%s,''before'',%s,%L)',:'orga',:rename_rev,:rename_base,:'operation'),'40001',NULL,'stale confirmation requires a fresh preview');
SELECT public.preview_league_record_restore(:'orga',:rename_rev,'before')->>'baseRevision' AS refreshed \gset
SELECT public.apply_league_record_restore(:'orga',:rename_rev,'before',:refreshed,:'operation') AS restored \gset
SELECT is((SELECT name FROM public.teams WHERE id=:'team'),'A-Team','confirmed restore reuses the named team writer');
SELECT is((SELECT name FROM public.teams WHERE id=:'second'),'Second renamed meanwhile','another team’s newer name survives');
SELECT is(public.apply_league_record_restore(:'orga',:rename_rev,'before',:refreshed,:'operation'),:'restored'::jsonb,'retry returns the original receipt without another revision');
SELECT throws_ok(format('SELECT public.apply_league_record_restore(%L,%s,''after'',%s,%L)',:'orga',:rename_rev,:refreshed,:'operation'),'22023',NULL,'a receipt cannot be reused for a different decision');
SELECT public.persist_game_schedule(jsonb_build_object('organization_id',:'orga','season_settings_id',:'season','run_type','game','status','completed','completed_at',clock_timestamp()),
 jsonb_build_array(jsonb_build_object('id',:'game','home_team_id',:'team','away_team_id',:'second','game_slot_id',:'late','field_id',:'field',
 'week_index',1,'division','Org A','start','2026-10-10T11:00Z','end','2026-10-10T12:00Z','source','manual')));
SELECT run_id AS moved_run FROM public.game_assignments WHERE id=:'game' \gset
SELECT is((SELECT assignment_source FROM public.game_assignments WHERE id=:'game'),'manual','the normal schedule save marks the first manual move');
SELECT max(revision) AS rescheduled FROM public.league_record_versions WHERE organization_id=:'orga' AND kind='game' AND record_id=:'game' \gset
SELECT revision AS rescheduled_base FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT is(public.preview_league_record_restore(:'orga',:rescheduled,'before')->'proposed'->>'game_slot_id',:'early','game restore reviews the original slot');
SELECT is(public.preview_league_record_restore(:'orga',:rescheduled,'before')->>'blockedReason',NULL,'a wall-clock-only imported slot can receive its original kickoff after a manual move');
SAVEPOINT occupied_slot;
RESET ROLE;
SELECT gen_random_uuid() c_team, gen_random_uuid() d_team \gset
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'c_team',:'orga',:'div','Synthetic West'),(:'d_team',:'orga',:'div','Synthetic East');
UPDATE public.game_slots SET capacity=2 WHERE id=:'early';
INSERT INTO public.game_assignments(id,organization_id,run_id,season_settings_id,home_team_id,away_team_id,division,week_index,start,"end",assignment_source,game_slot_id,slot_id,field_id)
 VALUES(gen_random_uuid(),:'orga',:'moved_run',:'season',:'c_team',:'d_team','Org A',1,'2026-10-10T09:00Z','2026-10-10T10:00Z','manual',:'early',:'early',:'field');
SET LOCAL ROLE authenticated;
SELECT is(public.preview_league_record_restore(:'orga',:rescheduled,'before')->>'blockedReason',
 'Another game now occupies the historical slot. Choose an empty slot in the schedule.','an occupied game slot cannot receive another game even when capacity exceeds one');
ROLLBACK TO occupied_slot;
SELECT public.apply_league_record_restore(:'orga',:rescheduled,'before',:rescheduled_base,gen_random_uuid());
SELECT is((SELECT game_slot_id::text FROM public.game_assignments WHERE id=:'game'),:'early','the same game UUID returns to its earlier slot');
SELECT is((SELECT run_id::text FROM public.game_assignments WHERE id=:'game'),:'moved_run','selective game restore retains the current scheduler run');
SELECT public.update_game_score(:'orga',:'game',0::smallint,2::smallint);
SELECT ok((public.preview_league_record_restore(:'orga',:rescheduled,'after')->>'blockedReason') LIKE '%has a score%','a later score protects the current placement');
SELECT public.update_game_score(:'orga',:'game',1::smallint,3::smallint);
SELECT max(revision) AS scored FROM public.league_record_versions WHERE organization_id=:'orga' AND kind='score' AND record_id=:'game' \gset
SELECT revision AS scored_base FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT public.apply_league_record_restore(:'orga',:scored,'before',:scored_base,gen_random_uuid());
SELECT is((SELECT score_home::text||'-'||score_away::text FROM public.game_scores WHERE game_id=:'game'),'0-2','the original scored zero is restored');
SELECT public.admin_update_player(:'player',jsonb_build_object('team_id',:'team'));
SELECT public.admin_update_player(:'player',jsonb_build_object('team_id',:'second'));
SELECT max(revision) AS moved FROM public.league_record_versions WHERE organization_id=:'orga' AND kind='membership' AND record_id=:'second' \gset
SELECT revision AS moved_base FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT is(public.preview_league_record_restore(:'orga',:moved,'before')->'proposed'->>'team_id',:'team','the player move preview finds the opposite side of the move');
SELECT public.apply_league_record_restore(:'orga',:moved,'before',:moved_base,gen_random_uuid());
SELECT is((SELECT team_id::text FROM public.team_players WHERE player_id=:'player'),:'team','membership returns to the earlier team through its ordinary writer');
SELECT throws_ok(format('SELECT public.preview_league_record_restore(%L,%s,''before'')',:'orgb',:moved),'42501',NULL,'a different organization cannot preview a restore');
RESET ROLE;
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE organization_id=:'orga' AND source='restore' AND source_revision=:scored AND actor_id=:'alice' AND current_value->>'score_home'='0'),'the new score version records the restoring actor and selected source revision');
SELECT is((SELECT count(*)::integer FROM public.audit_log WHERE organization_id=:'orga' AND action='league.version_restored'),4,'distinct confirmed restores each leave one audit event');
SELECT is(public.league_slot_wall_instant('2026-11-01 01:30','America/New_York'),'2026-11-01 05:30Z'::timestamptz,'an ambiguous kickoff uses the first occurrence on the season clock');
SELECT is(public.league_slot_wall_instant('2026-03-08 02:30','America/New_York'),NULL,'a skipped clock time cannot receive a restored game');
SELECT * FROM finish();
ROLLBACK;
