BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(47);
\set org 'c8888888-1111-4888-8888-111111111111'
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
\set season 'c8888888-1111-4888-8888-000000000001'
\set division 'c8888888-1111-4888-8888-000000000002'
\set team 'c8888888-1111-4888-8888-000000000003'
\set player 'c8888888-1111-4888-8888-000000000004'
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Snapshot sample','snapshot-sample');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org') AS blank \gset
SELECT is((:'blank'::jsonb->>'recordCount')::integer,0,'an empty destination has zero operational records');
SELECT ok((:'blank'::jsonb->>'canAdoptFamily')::boolean,'an empty destination offers reviewed adoption');
RESET ROLE;
INSERT INTO public.season_settings(id,organization_id,name,season_year,status,timezone) VALUES(:'season',:'org','Autumn',2026,'active','America/Los_Angeles');
INSERT INTO public.divisions(id,organization_id,season_settings_id,name) VALUES(:'division',:'org',:'season','U10');
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'team',:'org',:'division','West');
INSERT INTO public.players(id,organization_id,season_settings_id,division_id,first_name,last_name,custom_attributes)
VALUES(:'player',:'org',:'season',:'division','Sample','Player','{"team_name":"West","private_note":"synthetic marker"}');
INSERT INTO public.team_players(organization_id,team_id,player_id) VALUES(:'org',:'team',:'player');
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org') AS start \gset
SELECT :'start'::jsonb->>'snapshotId' AS frozen \gset
SELECT is((:'start'::jsonb->>'recordCount')::integer,5,'independent inventory finds league, season, division, team and player');
SELECT ok(NOT (:'start'::jsonb->>'canAdoptFamily')::boolean,'a populated destination retains its lineage');
SELECT public.desktop_read_organization_snapshot(:'org',:'frozen',NULL,2) AS first_page \gset
SELECT is(jsonb_array_length(:'first_page'::jsonb->'records'),2,'the first fixed-size page is complete');
SELECT ok(:'first_page'::jsonb->>'nextAfter' IS NOT NULL,'a further page has a keyset cursor');
SELECT public.admin_update_team(:'team','{"name":"Better West"}');
SELECT public.desktop_read_organization_snapshot(:'org',:'frozen',NULL,100) AS old \gset
SELECT ok((SELECT v#>'{content,settings}'='{"timeZone":"America/Los_Angeles","startDate":null,"endDate":null}'::jsonb
  FROM jsonb_array_elements(:'old'::jsonb->'records') v WHERE v->>'lineage'=:'season'),'onboarding preserves the season clock before either date is chosen');
SELECT is((SELECT v#>>'{content,name}' FROM jsonb_array_elements(:'old'::jsonb->'records') v WHERE v->>'lineage'=:'team'),'West','a rename during download cannot change an earlier snapshot');
SELECT ok((SELECT (v#>'{content,players}') ? :'player' FROM jsonb_array_elements(:'old'::jsonb->'records') v WHERE v->>'lineage'=:'team'),'snapshot membership still names the known player');
SELECT ok((SELECT NOT(v#>'{content,scheduleRules}' ? 'practicePairs') FROM jsonb_array_elements(:'old'::jsonb->'records') v WHERE v->>'lineage'=:'division'),'a fresh offline read of an empty paired-practice rule has no spurious local edit');
SELECT ok(position('synthetic marker' IN :'old')=0,'out-of-contract player attributes are excluded');
SELECT public.desktop_begin_organization_snapshot(:'org') AS newer \gset
SELECT ok((:'newer'::jsonb->>'revision')::bigint>(:'start'::jsonb->>'revision')::bigint,'a hosted rename advances the next snapshot');
SELECT throws_ok(format('SELECT public.desktop_read_organization_snapshot(%L,%L,%L,100)',:'org',:'frozen',gen_random_uuid()),'22023',NULL,'a cursor outside this snapshot is refused');
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT throws_ok(format('SELECT public.desktop_read_organization_snapshot(%L,%L)',:'org',:'frozen'),'P0002',NULL,'a second admin must start a separate download');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
RESET ROLE;
INSERT INTO public.locations(id,organization_id,name) VALUES('c8888888-1111-4888-8888-000000000005',:'org','Synthetic park');
INSERT INTO public.fields(id,organization_id,location_id,name) VALUES('c8888888-1111-4888-8888-000000000006',:'org','c8888888-1111-4888-8888-000000000005','North');
INSERT INTO public.season_settings(organization_id,name,season_year,status,age_cutoff_mode,age_cutoff_month,age_cutoff_day)
VALUES(:'org','Earlier',2025,'completed','custom',9,1);
UPDATE public.divisions SET practices_per_week=2 WHERE id=:'division';
SET LOCAL ROLE authenticated;
SELECT public.admin_set_scoped_setting('practice_pairs','division',:'division','["mon-wed"]');
SELECT jsonb_build_object('version',1,'snapshotId','synthetic-week','label','Autumn publication','channel','exports-panel','publishedAt','2026-09-01T09:00:00',
  'publishedBy',:'alice','notes',null,'columns','["Team ID","Field"]'::jsonb,'rows',jsonb_build_array(jsonb_build_object('Team ID',:'team','Field','c8888888-1111-4888-8888-000000000006')),
  'digest','e78b1222019f2559') AS document \gset
SELECT public.admin_publish_schedule_baseline(:'org',:'document');
SELECT public.desktop_begin_organization_snapshot(:'org') AS published \gset
SELECT is((:'published'::jsonb->>'archiveSchemaVersion')::int,16,'the response declares the historical game format it emits');
SELECT public.desktop_read_organization_snapshot(:'org',(:'published'::jsonb->>'snapshotId')::uuid,NULL,100) AS page_with_history \gset
SELECT is((SELECT r#>'{content,baseline,document}' FROM jsonb_array_elements(:'page_with_history'::jsonb->'records') r WHERE r#>>'{content,kind}'='publication'),:'document'::jsonb,'a hosted publication keeps the exact original rows and digest');
SELECT ok((SELECT r#>>ARRAY['content','baseline','teamIds',:'team']=:'team' AND r#>>'{content,baseline,fieldIds,c8888888-1111-4888-8888-000000000006}'='c8888888-1111-4888-8888-000000000006'
  AND r#>'{content,season}'='null'::jsonb FROM jsonb_array_elements(:'page_with_history'::jsonb->'records') r WHERE r#>>'{content,kind}'='publication'),'an originally league-wide publication preserves resolvable team and field identities');
SELECT is((SELECT r#>'{content,lifecycle}' FROM jsonb_array_elements(:'page_with_history'::jsonb->'records') r WHERE r#>>'{content,name}'='Earlier'),
  '{"status":"completed","inferred":false,"cutoffMode":"custom","cutoffMonth":9,"cutoffDay":1}'::jsonb,'a completed prior season retains its actual cutoff and read-only status');
SELECT is((SELECT r#>'{content,scheduleRules,practicePairs}' FROM jsonb_array_elements(:'page_with_history'::jsonb->'records') r WHERE r->>'lineage'=:'division'),'["mon-wed"]'::jsonb,'a nonempty paired-practice rule survives transfer');
RESET ROLE;
\set field 'c8888888-1111-4888-8888-000000000006'
\set ground 'c8888888-1111-4888-8888-000000000005'
\set game_slot 'c8888888-1111-4888-8888-000000000007'
\set practice_slot 'c8888888-1111-4888-8888-000000000008'
\set closure 'c8888888-1111-4888-8888-000000000009'
UPDATE public.season_settings SET season_start='2026-08-01',season_end='2026-11-30' WHERE id=:'season';
INSERT INTO public.game_slots(id,organization_id,field_id,start,"end",week_index,capacity)
VALUES(:'game_slot',:'org',:'field','2026-09-20T01:00:00Z','2026-09-20T02:00:00Z',3,2);
SELECT gen_random_uuid() AS civil_slot \gset
INSERT INTO public.game_slots(id,organization_id,division_id,field_id,slot_date,start_time,end_time,week_index,capacity)
 VALUES(:'civil_slot',:'org',:'division',:'field','2026-09-20','15:15','16:45',3,1);
SELECT ok(public.desktop_unique_slot_instant('2026-11-01 01:30','America/Los_Angeles') IS NULL,'a repeated civil hour cannot silently become one particular kickoff');
SELECT ok(public.desktop_unique_slot_instant('2026-03-08 02:15','America/Los_Angeles') IS NULL,'a nonexistent civil time cannot silently shift an hour');
INSERT INTO public.practice_slots(id,organization_id,field_id,division_id,day_of_week,start_time,end_time,capacity)
VALUES(:'practice_slot',:'org',:'field',:'division','tue','17:00','18:00',1);
INSERT INTO public.field_blackouts(id,organization_id,location_id,blackout_from,blackout_until,reason)
VALUES(:'closure',:'org',:'ground','2026-09-21','2026-09-22','maintenance');
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS availability_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'org',:'availability_snapshot',NULL,100) AS availability \gset
SELECT ok((SELECT r#>'{content,data}' @> '{"kind":"gameSlot","slot_date":"2026-09-19","start_time":"18:00","end_time":"19:00","week_index":3,"capacity":2}'::jsonb
  AND r#>>'{content,data,field_id}'=:'field' FROM jsonb_array_elements(:'availability'::jsonb->'records') r WHERE r->>'lineage'=:'game_slot'),'a UTC-only game slot retains its actual evening on the previous local date');
SELECT ok((SELECT r#>'{content,sharing}'='{"mode":"organization","seasonIds":[]}'::jsonb AND r#>>'{content,season}'=:'season'
  FROM jsonb_array_elements(:'availability'::jsonb->'records') r WHERE r->>'lineage'=:'game_slot'),'an unrestricted game slot has one owning season and league-wide availability');
SELECT ok((SELECT r#>'{content,data}' @> '{"slot_date":"2026-09-20","start_time":"15:15","end_time":"16:45"}'::jsonb
  FROM jsonb_array_elements(:'availability'::jsonb->'records') r WHERE r->>'lineage'=:'civil_slot'),'valid date- and wall-time-only availability is preserved in the selected season clock');
SELECT ok((SELECT NOT(r->'content' ? 'sharing') AND r#>>'{content,data,division_id}'=:'division' AND r#>>'{content,data,day_of_week}'='tue' AND r#>>'{content,season}'=:'season'
  FROM jsonb_array_elements(:'availability'::jsonb->'records') r WHERE r->>'lineage'=:'practice_slot'),'a division-reserved practice slot retains its exact season and division');
SELECT ok((SELECT r#>>'{content,data,scopeId}'=:'ground' AND r#>'{content,data}' @> '{"kind":"blackout","scope":"location","allDay":true,"blackoutFrom":"2026-09-21","blackoutUntil":"2026-09-22","reason":"maintenance"}'::jsonb
  AND r#>>'{content,sharing,mode}'='organization' FROM jsonb_array_elements(:'availability'::jsonb->'records') r WHERE r->>'lineage'=:'closure'),'an all-day park closure keeps its full window and applies across seasons');
RESET ROLE;
INSERT INTO public.season_settings(organization_id,name,season_year,status,timezone,season_start,season_end,created_at)
VALUES(:'org','Earlier overlapping season',2026,'draft','America/New_York','2026-08-01','2026-11-30','2020-01-01');
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS overlapping_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'org',:'overlapping_snapshot',NULL,100) AS overlapping \gset
SELECT is((SELECT r->'content' FROM jsonb_array_elements(:'overlapping'::jsonb->'records') r WHERE r->>'lineage'=:'game_slot'),
  (SELECT r->'content' FROM jsonb_array_elements(:'availability'::jsonb->'records') r WHERE r->>'lineage'=:'game_slot'),'adding an overlapping season cannot move or reinterpret a shared game slot');
RESET ROLE;
\set away 'c8888888-1111-4888-8888-000000000010'
\set coach 'c8888888-1111-4888-8888-000000000011'
\set rule 'c8888888-1111-4888-8888-000000000012'
\set game 'c8888888-1111-4888-8888-000000000013'
\set practice 'c8888888-1111-4888-8888-000000000014'
INSERT INTO public.teams(id,organization_id,division_id,name,is_external) VALUES(:'away',:'org',:'division','Eastern hills',true);
INSERT INTO public.coaches(id,organization_id,season_settings_id,full_name,email) VALUES(:'coach',:'org',:'season','Coach Sample','coach@example.test');
UPDATE public.teams SET coach_id=:'coach' WHERE id=:'team';
INSERT INTO public.coach_practice_preferences(id,organization_id,coach_id,team_id,level,requested_level,must_decision,source,weekdays,venue_ids,created_by,created_at,decided_by,decided_at)
VALUES(:'rule',:'org',:'coach',:'team','prefer','must','kept_prefer','admin',ARRAY['TUE'],ARRAY[:'ground'::uuid],:'alice','2026-08-05T12:00Z',:'bob','2026-09-01T02:00Z');
INSERT INTO public.game_assignments(id,organization_id,season_settings_id,home_team_id,away_team_id,week_index,start,"end",game_slot_id,slot_id,field_id,published)
VALUES(:'game',:'org',:'season',:'team',:'away',3,'2026-09-20T01:00Z','2026-09-20T02:00Z',:'game_slot',:'game_slot',:'field',true);
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'0A000',NULL,'a game without its original run is flagged, as it has no live hosted fixture');
SELECT gen_random_uuid() AS first_game_run \gset
INSERT INTO public.scheduler_runs(id,organization_id,season_settings_id,run_type,status,created_by,started_at,completed_at)
 VALUES(:'first_game_run',:'org',:'season','game','completed',:'alice','2026-09-01','2026-09-01');
UPDATE public.game_assignments SET run_id=:'first_game_run',external_ref='RIVER-101' WHERE id=:'game';
INSERT INTO public.game_scores(game_id,organization_id,home_team_id,away_team_id,score_home,score_away,updated_by) VALUES(:'game',:'org',:'team',:'away',0,2,:'bob');
INSERT INTO public.practice_assignments(id,organization_id,team_id,practice_slot_id,slot_id,field_id,effective_date_range)
VALUES(:'practice',:'org',:'team',:'practice_slot',:'practice_slot',:'field','[2026-09-01,2026-09-30]');
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS season_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'org',:'season_snapshot',NULL,100) AS season_page \gset
SELECT is((SELECT r#>'{content,external}' FROM jsonb_array_elements(:'season_page'::jsonb->'records') r
    WHERE r->>'lineage'=:'away'),'true'::jsonb,'an outside opponent retains its separate team identity and external status');
SELECT ok((SELECT r#>'{content,data}' @> '{"entry":"game","week":3,"published":true,"score":{"homeScore":0,"awayScore":2},"start":"2026-09-20T01:00:00.000Z","end":"2026-09-20T02:00:00.000Z"}'::jsonb
 AND r#>>'{content,data,slot}'=:'game_slot' AND r#>>'{content,data,homeTeam}'=:'team' AND r#>>'{content,data,awayTeam}'=:'away'
 FROM jsonb_array_elements(:'season_page'::jsonb->'records') r WHERE r->>'lineage'=:'game'),'a published game preserves both sides, kickoff and a 0–2 result in the offline copy');
SELECT ok((SELECT r#>'{content,data}' @> '{"entry":"practice","firstDate":"2026-09-01","lastDate":"2026-09-30","locked":true}'::jsonb
 AND r#>>'{content,data,slot}'=:'practice_slot' AND r#>>'{content,data,team}'=:'team' FROM jsonb_array_elements(:'season_page'::jsonb->'records') r WHERE r->>'lineage'=:'practice'),'a hosted fixed practice keeps its inclusive end date and division slot');
SELECT ok((SELECT r#>'{content,rule}' @> '{"requestedLevel":"must","level":"prefer","mustDecision":"kept_prefer","weekdays":["TUE"],"source":"admin"}'::jsonb
 AND r#>>'{content,rule,venueIds,0}'=:'ground' AND r#>>'{content,rule,coachId}'=:'coach' AND r#>>'{content,rule,teamId}'=:'team'
 AND r#>>'{content,rule,modifiedBy}'=:'bob' AND r#>>'{content,rule,createdBy}'=:'alice'
 FROM jsonb_array_elements(:'season_page'::jsonb->'records') r WHERE r->>'lineage'=:'rule'),'the requested must, actual decision, coach, venue and both actors remain distinct');
SELECT ok((SELECT count(DISTINCT r->>'id')=2 FROM jsonb_array_elements(:'season_page'::jsonb->'actors') r WHERE r->>'id' IN (:'alice',:'bob')),'a rule-only decision actor is available to the native reader');
RESET ROLE;
UPDATE public.locations SET address='1 Sample Road',effective_to='2026-11-30' WHERE id=:'ground';
UPDATE public.fields SET max_age='U12',effective_to='2026-10-31',supports_halves=false WHERE id=:'field';
INSERT INTO public.field_subunits(organization_id,field_id,label,effective_to) VALUES(:'org',:'field','Half A','2026-09-30')
 ON CONFLICT(field_id,label) DO UPDATE SET effective_to=EXCLUDED.effective_to;
UPDATE public.practice_slots SET label='Early session' WHERE id=:'practice_slot';
INSERT INTO public.practice_exceptions(organization_id,season_settings_id,team_id,assignment_id,"window",kind,tbd_reason,created_by)
VALUES(:'org',:'season',:'team',:'practice','[2026-09-08,2026-09-08]','time_tbd','contended',:'alice');
INSERT INTO public.practice_lighting_overrides(organization_id,practice_slot_id,"window",kind,status,requested_by,requested_at,decided_by,decided_at)
VALUES(:'org',:'practice_slot','[2026-09-15,2026-09-29]','portable-lighting','approved',:'alice','2026-08-16T08:00Z',:'bob','2026-08-17T09:00Z');
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS dates_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'org',:'dates_snapshot',NULL,100) AS dates_page \gset
SELECT ok((SELECT r#>'{content}' @> '{"kind":"subfield","label":"Half A","active":false,"effectiveTo":"2026-09-30"}'::jsonb
 FROM jsonb_array_elements(:'dates_page'::jsonb->'records') r WHERE r#>>'{content,label}'='Half A'),'a disabled half keeps its identity and last usable date independently');
SELECT ok((SELECT count(*)=3 FROM jsonb_array_elements(:'dates_page'::jsonb->'records') r WHERE
 (r->>'lineage'=:'ground' AND r#>'{content,data}' @> '{"address":"1 Sample Road","effective_to":"2026-11-30"}'::jsonb)
 OR (r->>'lineage'=:'field' AND r#>'{content,data}' @> '{"max_age":"U12","effective_to":"2026-10-31"}'::jsonb)
 OR (r->>'lineage'=:'practice_slot' AND r#>>'{content,data,label}'='Early session')),'venue address, age limit, inclusive retirements and practice label survive together');
SELECT ok((SELECT r#>'{content,data}' @> '{"kind":"time_tbd","firstDate":"2026-09-08","lastDate":"2026-09-08","reason":"contended"}'::jsonb
 AND r#>>'{content,data,practiceId}'=:'practice' AND r#>>'{content,data,teamId}'=:'team' FROM jsonb_array_elements(:'dates_page'::jsonb->'records') r WHERE r#>>'{content,kind}'='practiceException'),'a dated shortage refers to its actual practice and team');
SELECT ok((SELECT r#>>'{content,data,slotId}'=:'practice_slot' AND r#>>'{content,data,originSeasonId}'=:'season'
 AND r#>'{content,data}' @> '{"firstDate":"2026-09-15","lastDate":"2026-09-29","status":"approved"}'::jsonb
 AND r#>>'{content,data,requestedBy}'=:'alice' AND r#>>'{content,data,decidedBy}'=:'bob'
 FROM jsonb_array_elements(:'dates_page'::jsonb->'records') r WHERE r#>>'{content,kind}'='practiceLighting'),'portable lighting preserves the actual slot, window and two administrators');
RESET ROLE;
SELECT gen_random_uuid() AS first_practice_run,gen_random_uuid() AS next_game_run,gen_random_uuid() AS next_practice_run \gset
INSERT INTO public.scheduler_runs(id,organization_id,season_settings_id,run_type,status,created_by,started_at,completed_at)
 VALUES(:'first_practice_run',:'org',:'season','practice','completed',:'alice','2026-09-01','2026-09-01'),
 (:'next_practice_run',:'org',:'season','practice','completed',:'alice','2026-09-02','2026-09-02');
UPDATE public.practice_assignments SET run_id=:'first_practice_run' WHERE id=:'practice';
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS linked_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'org',:'linked_snapshot',NULL,100) AS linked_page \gset
SELECT ok((SELECT r#>>'{content,run}'=:'first_game_run' AND v->>'actorId'=:'alice' AND (v->>'revision')::bigint>0
 FROM jsonb_array_elements(:'linked_page'::jsonb->'records') r JOIN jsonb_array_elements(:'linked_page'::jsonb->'versions') v
 ON v->>'lineage'=r->>'lineage' WHERE r#>>'{content,fixture}'=:'game' AND r#>>'{content,kind}'='fixtureSource'),'a current game names its run and the administrator who assigned it');
SELECT is((SELECT r#>>'{content,externalRef}' FROM jsonb_array_elements(:'linked_page'::jsonb->'records') r
 WHERE r#>>'{content,fixture}'=:'game' AND r#>>'{content,kind}'='scheduleFileKey'),'RIVER-101','the active game keeps its file-matching reference');
SELECT ok((SELECT r#>>'{content,run}'=:'first_practice_run' FROM jsonb_array_elements(:'linked_page'::jsonb->'records') r
 WHERE r#>>'{content,fixture}'=:'practice'),'a remaining live practice keeps its original run after the next practice run');
RESET ROLE;
UPDATE public.practice_assignments SET run_id=:'first_game_run' WHERE id=:'practice';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'0A000',NULL,'a game run cannot own a practice fixture');
RESET ROLE;
UPDATE public.practice_assignments SET run_id=:'first_practice_run' WHERE id=:'practice';
INSERT INTO public.scheduler_runs(id,organization_id,season_settings_id,run_type,status,created_by,started_at,completed_at)
 VALUES(:'next_game_run',:'org',:'season','game','completed',:'alice','2026-09-02','2026-09-02');
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS past_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'org',:'past_snapshot',NULL,100) AS past_page \gset
SELECT ok((SELECT r#>>'{content,kind}'='historicalGame' AND r#>>'{content,run}'=:'first_game_run' AND
 r#>'{content,data,score}' @> jsonb_build_object('homeScore',0,'awayScore',2,'updatedBy',:'bob') AND
 r#>>'{content,data,externalRef}'='RIVER-101' AND r#>>'{content,data,field}'=:'field'
 FROM jsonb_array_elements(:'past_page'::jsonb->'records') r WHERE r->>'lineage'=:'game'),'a superseded 0–2 game becomes history with its own run, field, reference and scorer');
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'past_page'::jsonb->'records') r WHERE r#>>'{content,fixture}'=:'game'),
 'historical games never create an active schedule key or active fixture-source link');
RESET ROLE;
UPDATE public.game_assignments SET run_id=:'next_game_run' WHERE id=:'game';
SET LOCAL ROLE authenticated;
SELECT lives_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'a game on the new current run downloads again');
RESET ROLE;
UPDATE public.practice_assignments SET effective_date_range='[2026-09-01,)' WHERE id=:'practice';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'0A000',NULL,'an open series date range is flagged before a partial schedule can be delivered');
RESET ROLE;
DELETE FROM public.organization_members WHERE organization_id=:'org' AND profile_id=:'alice';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_read_organization_snapshot(%L,%L)',:'org',:'frozen'),'42501',NULL,'a revoked admin cannot resume a frozen download');
SELECT ok(NOT has_table_privilege('authenticated','public.desktop_league_snapshot_records','SELECT'),'records can be read only through the scoped page RPC');
SELECT * FROM finish();
ROLLBACK;
