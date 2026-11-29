-- Exercise the actual table writers and the public admin RPC; every row is synthetic.
BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(28);

\set orga 'a1111111-1111-1111-1111-111111111111'
\set orgb 'b2222222-2222-2222-2222-222222222222'
\set alice '11111111-1111-1111-1111-111111111111'
\set ateam 'aaaaaaaa-0000-0000-0000-000000000001'
\set second 'aaaaaaaa-0000-0000-0000-000000000009'
\set division 'a1111111-1111-1111-1111-11111111abcd'
\set player 'aaaaaaaa-0000-0000-0000-000000000019'
\set fixture 'aaaaaaaa-0000-0000-0000-000000000029'
\set practice 'aaaaaaaa-0000-0000-0000-000000000039'

SELECT is((SELECT revision FROM public.league_revision_counters WHERE organization_id=:'orga'),1::bigint,'creating the fixture team produced the first org revision');
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES (:'second',:'orga',:'division','Second synthetic team');
INSERT INTO public.players(id,organization_id,division_id,first_name,last_name) VALUES (:'player',:'orga',:'division','River','Synthetic');
INSERT INTO public.team_players(team_id,player_id,organization_id) VALUES (:'ateam',:'player',:'orga');
UPDATE public.team_players SET team_id=:'second' WHERE team_id=:'ateam' AND player_id=:'player';
SELECT is((SELECT count(*) FROM public.league_record_versions WHERE organization_id=:'orga' AND kind='membership' AND related_id=:'player'),3::bigint,'moving a player retains both team histories and their shared player ID');
SELECT ok(EXISTS (SELECT 1 FROM public.league_record_versions WHERE record_id=:'ateam' AND related_id=:'player' AND current_value IS NULL AND previous_value->>'team_id'=:'ateam'),'old roster retains its departure');
SELECT ok(EXISTS (SELECT 1 FROM public.league_record_versions WHERE record_id=:'second' AND related_id=:'player' AND previous_value IS NULL AND current_value->>'team_id'=:'second'),'new roster retains its arrival');

INSERT INTO public.game_assignments(id,organization_id,home_team_id,away_team_id,division,week_index,start,"end",assignment_source)
VALUES (:'fixture',:'orga',:'ateam',:'second','Synthetic division',1,'2026-08-08T09:00Z','2026-08-08T10:00Z','auto');
UPDATE public.game_assignments SET start='2026-08-08T11:00Z',"end"='2026-08-08T12:00Z' WHERE id=:'fixture';
SELECT is((SELECT previous_value->>'start' FROM public.league_record_versions WHERE record_id=:'fixture' AND previous_value IS NOT NULL)::timestamptz,'2026-08-08T09:00Z'::timestamptz,'game history keeps the displaced kickoff');
INSERT INTO public.practice_assignments(id,organization_id,team_id,day_of_week,start_time,end_time) VALUES (:'practice',:'orga',:'ateam','mon','16:00','17:00');
UPDATE public.practice_assignments SET day_of_week='wed' WHERE id=:'practice';
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE record_id=:'practice' AND previous_value->>'day_of_week'='mon' AND current_value->>'day_of_week'='wed'),'practice rescheduling keeps both weekdays');

INSERT INTO public.practice_exceptions(organization_id,season_settings_id,team_id,assignment_id,"window",kind,tbd_reason)
VALUES (:'orga','a1111111-1111-1111-1111-111111111aaa',:'ateam',:'practice','[2026-08-02,2026-08-09)'::daterange,'time_tbd','no-legal-slot-at-venue');
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE kind='practiceException' AND current_value->>'assignment_id'=:'practice' AND current_value->>'tbd_reason'='no-legal-slot-at-venue'),'a dated practice exception identifies the affected assignment and reason');
INSERT INTO public.schedule_tbd(organization_id,season_settings_id,kind,division_id,team_id,missing_count,reason)
VALUES (:'orga','a1111111-1111-1111-1111-111111111aaa','practice',:'division',:'ateam',1,'no-slot-available');
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE kind='unplaced' AND current_value->>'reason'='no-slot-available'),'unplaced fixtures retain their reason');
INSERT INTO public.game_scores(game_id,organization_id,home_team_id,away_team_id,score_home,score_away)
VALUES (:'fixture',:'orga',:'ateam',:'second',0,2);
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE kind='score' AND record_id=:'fixture' AND current_value->'score_home'='0'::jsonb AND current_value->'score_away'='2'::jsonb),'zero is retained as a scored value in game history');

SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT revision AS before_rename FROM public.league_revision_counters WHERE organization_id=:'orga' \gset
SELECT public.admin_update_team(:'ateam','{"name":"Renamed synthetic team"}'::jsonb);
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE organization_id=:'orga' AND record_id=:'ateam' AND actor_id=:'alice' AND previous_value->>'name'='A-Team' AND current_value->>'name'='Renamed synthetic team'),'normal rename RPC records actor and exact before and after values');
SELECT is((SELECT count(*) FROM public.league_record_versions WHERE organization_id=:'orgb'),0::bigint,'org A cannot read org B history');
SELECT is((SELECT count(*) FROM public.league_revision_counters WHERE organization_id=:'orgb'),0::bigint,'org A cannot read org B cursor');
SELECT ok(NOT has_table_privilege('authenticated','public.league_record_versions','INSERT,UPDATE,DELETE'),'members cannot modify the journal');
SELECT ok(NOT has_function_privilege('authenticated','public.append_league_record_version(uuid,text,uuid,uuid,jsonb,jsonb)','EXECUTE'),'clients cannot manufacture versions');
SELECT is((public.list_league_record_versions(:'orga','team',:'ateam',null,1)->'versions'->0->>'after')::jsonb->>'name','Renamed synthetic team','the most recent team page shows the explicit rename');
SELECT is(public.list_league_record_versions(:'orga','team',:'ateam',null,1)->'versions'->0->>'actorName','Alice Admin-A','the change carries its actor display name from the time of the write');
SELECT is(jsonb_array_length(public.list_league_record_versions(:'orga','team',:'ateam',
    (public.list_league_record_versions(:'orga','team',:'ateam',null,1)->>'nextBeforeRevision')::bigint,50)->'versions'),3,'the next page contains the earlier creation, arrival and departure once each');
SELECT is(jsonb_array_length(public.list_league_record_versions(:'orga','player',:'player')->'versions'),3,'player history spans both teams');
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(public.list_league_record_versions(:'orga','player',:'player')->'versions') r
 WHERE r#>>'{before,team_id}'=:'ateam' AND r#>>'{beforeLabels,team_id}'='A-Team' AND r#>>'{beforeLabels,player_id}'='River Synthetic'),
 'the departing roster retains the original team and player names after the team is renamed');
SELECT is(public.list_league_record_versions(:'orga','practice',:'practice')->'versions'->0->>'kind','practiceException','the recurring fixture history includes its dated exception');
RESET ROLE;
UPDATE public.teams SET notes='sample operational note' WHERE id=:'ateam';
SELECT is((SELECT count(*) FROM public.league_record_versions WHERE organization_id=:'orga' AND kind='team' AND record_id=:'ateam'),2::bigint,'excluded and unchanged fields cause no revision churn');
SELECT ok(NOT EXISTS(SELECT 1 FROM public.league_record_versions WHERE kind='team' AND (current_value ?| ARRAY['notes','custom_attributes','calendar_token'] OR previous_value ?| ARRAY['notes','custom_attributes','calendar_token'])),'team history stores only its approved fields');
SELECT is((SELECT revision FROM public.league_revision_counters WHERE organization_id=:'orga'),:before_rename::bigint+1,'the explicit rename advances this organization’s review watermark once');
DO $command$ BEGIN
    PERFORM public.admin_update_team('aaaaaaaa-0000-0000-0000-000000000001','{"name":"Intermediate name"}');
    PERFORM public.admin_update_team('aaaaaaaa-0000-0000-0000-000000000001','{"name":"Reviewed final name"}');
END $command$;
SELECT ok(EXISTS(SELECT 1 FROM public.league_record_versions WHERE record_id=:'ateam' AND previous_value->>'name'='Renamed synthetic team' AND current_value->>'name'='Reviewed final name'),'one command retains its initial and final names');
SELECT ok(NOT EXISTS(SELECT 1 FROM public.league_record_versions WHERE record_id=:'ateam' AND (previous_value->>'name'='Intermediate name' OR current_value->>'name'='Intermediate name')),'transient values are never offered as earlier versions');
DO $command$ BEGIN
    PERFORM public.admin_update_team('aaaaaaaa-0000-0000-0000-000000000001','{"name":"Temporary name"}');
    PERFORM public.admin_update_team('aaaaaaaa-0000-0000-0000-000000000001','{"name":"Reviewed final name"}');
END $command$;
SELECT is((SELECT count(*) FROM public.league_record_versions WHERE record_id=:'ateam' AND kind='team'),3::bigint,'a command returning to the original value adds no visible version');
RESET ROLE;
SELECT gen_random_uuid() departed_team,gen_random_uuid() departed_player \gset
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'departed_team',:'orga',:'division','Historical Falcons');
INSERT INTO public.players(id,organization_id,division_id,first_name,last_name) VALUES(:'departed_player',:'orga',:'division','River','North');
INSERT INTO public.team_players(team_id,player_id,organization_id) VALUES(:'departed_team',:'departed_player',:'orga');
SET LOCAL ROLE authenticated;
SELECT public.admin_delete_team(:'departed_team');
SELECT is((SELECT previous_labels->>'team_id' FROM public.league_record_versions WHERE kind='membership' AND record_id=:'departed_team'
 AND related_id=:'departed_player' AND current_value IS NULL),'Historical Falcons','the ordinary team deletion preserves the departing roster’s name');
RESET ROLE;
INSERT INTO public.team_players(team_id,player_id,organization_id) VALUES(:'ateam',:'departed_player',:'orga');
SET LOCAL ROLE authenticated;
SELECT public.admin_delete_players(ARRAY[:'departed_player'::uuid]);
SELECT is((SELECT previous_labels->>'player_id' FROM public.league_record_versions WHERE kind='membership' AND record_id=:'ateam'
 AND related_id=:'departed_player' AND current_value IS NULL),'River North','a player deletion preserves the departed player’s roster label');
SELECT * FROM finish();
ROLLBACK;
