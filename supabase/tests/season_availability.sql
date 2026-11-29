BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(28);
\set org 'a1111111-1111-1111-1111-111111111111'
\set foreignorg 'b2222222-2222-2222-2222-222222222222'
\set first 'a1111111-1111-1111-1111-111111111aaa'
\set team 'aaaaaaaa-0000-0000-0000-000000000001'
\set div 'a1111111-1111-1111-1111-11111111abcd'
SELECT gen_random_uuid() secondseason,gen_random_uuid() thirdseason,gen_random_uuid() scope,gen_random_uuid() scope2,
 gen_random_uuid() field,gen_random_uuid() venue,gen_random_uuid() part,gen_random_uuid() practice,gen_random_uuid() game,
 gen_random_uuid() closure,gen_random_uuid() otherteam,gen_random_uuid() run \gset
INSERT INTO public.season_settings(id,organization_id,name,status,season_year) VALUES
 (:'secondseason',:'org','Second season','draft',2027),(:'thirdseason',:'org','Third season','draft',2028);
UPDATE public.season_settings SET timezone='America/Los_Angeles',season_start='2026-09-01',season_end='2026-12-01'
 WHERE organization_id=:'org' AND id IN (:'first',:'secondseason',:'thirdseason');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'venue',:'org','Synthetic park');
INSERT INTO public.fields(id,organization_id,location_id,name,supports_halves) VALUES(:'field',:'org',:'venue','East ground',true);
INSERT INTO public.field_subunits(id,organization_id,field_id,label) VALUES(:'part',:'org',:'field','Half A');
INSERT INTO public.availability_scopes(id,organization_id,origin_season_id,mode) VALUES
 (:'scope',:'org',:'secondseason','origin'),(:'scope2',:'org',:'first','selected');
INSERT INTO public.availability_scope_seasons(scope_id,organization_id,season_id) VALUES (:'scope2',:'org',:'secondseason');
INSERT INTO public.practice_slots(id,organization_id,field_id,day_of_week,start_time,end_time,capacity,availability_scope_id)
 VALUES(:'practice',:'org',:'field','mon','16:00','17:00',1,:'scope');
INSERT INTO public.game_slots(id,organization_id,field_id,slot_date,start_time,end_time,start,"end",week_index,capacity,field_subunit_id,availability_scope_id)
 VALUES(:'game',:'org',:'field','2026-10-10','10:00','11:00','2026-10-10T10:00Z','2026-10-10T11:00Z',1,1,:'part',:'scope2');
INSERT INTO public.field_blackouts(id,organization_id,field_id,blackout_from,blackout_until,reason,created_by,availability_scope_id)
 VALUES(:'closure',:'org',:'field','2026-10-10','2026-10-11','maintenance','11111111-1111-1111-1111-111111111111',:'scope');
SELECT set_config('request.jwt.claim.sub','11111111-1111-1111-1111-111111111111',true);
SET LOCAL ROLE authenticated;
SELECT is(public.get_season_availability_exclusions(:'org',:'first'),
 jsonb_build_object('practiceSlots',jsonb_build_array(:'practice'),'gameSlots','[]'::jsonb,'blackouts',jsonb_build_array(:'closure')),
 'the first season sees the shared game slot, while the practice and closure belong only to the second season');
SELECT is(public.get_season_availability_exclusions(:'org',:'secondseason'),'{"practiceSlots":[],"gameSlots":[],"blackouts":[]}'::jsonb,
 'the origin and the selected second season share the same ground');
SELECT is(public.get_season_availability_exclusions(:'org',:'thirdseason'),
 jsonb_build_object('practiceSlots',jsonb_build_array(:'practice'),'gameSlots',jsonb_build_array(:'game'),'blackouts',jsonb_build_array(:'closure')),
 'a third overlapping season excludes every restricted record, even without a division reservation');
SELECT throws_ok(format('SELECT public.get_season_availability_exclusions(%L,%L)',:'foreignorg',:'first'),'42501',NULL,
 'an administrator cannot query a different organization');
SELECT throws_ok(format('SELECT public.get_season_availability_exclusions(%L,%L)',:'org',gen_random_uuid()),'22023',NULL,
 'the season must belong to the selected organization');
RESET ROLE;
SELECT throws_ok(format('INSERT INTO public.practice_assignments(organization_id,team_id,practice_slot_id,slot_id,effective_date_range)
 VALUES(%L,%L,%L,%L,daterange(''2026-09-01'',''2026-10-01'',''[)''))',:'org',:'team',:'practice',:'practice'),'23514',
 'This time slot is unavailable in the selected season. Choose another slot.','an ordinary practice booking enforces its team’s season');
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'otherteam',:'org',:'div','Synthetic visitors');
INSERT INTO public.scheduler_runs(id,organization_id,season_id,season_settings_id,run_type,status,completed_at)
 VALUES(:'run',:'org',:'first',:'first','game','completed',now());
INSERT INTO public.game_assignments(organization_id,run_id,season_settings_id,home_team_id,away_team_id,division,week_index,start,"end",assignment_source,game_slot_id,slot_id,field_id)
 VALUES(:'org',:'run',:'first',:'team',:'otherteam','Synthetic',1,'2026-10-10T10:00Z','2026-10-10T11:00Z','auto',:'game',:'game',:'field');
SELECT is((SELECT count(*) FROM public.game_assignments WHERE game_slot_id=:'game'),1::bigint,'an allowed shared game slot can be booked');
SELECT is((SELECT field_subunit_id FROM public.game_slots WHERE id=:'game'),:'part'::uuid,'the game slot preserves its physical field section');
SET CONSTRAINTS ALL IMMEDIATE;
SELECT throws_ok(format('UPDATE public.game_slots SET availability_scope_id=%L WHERE id=%L',:'scope',:'game'),'23514',
 'A saved game or practice still uses this availability. Move that booking before changing its season access.','sharing cannot be narrowed while an existing game still relies on the slot');
SELECT gen_random_uuid() excludedgame,gen_random_uuid() seconddiv,gen_random_uuid() guest,gen_random_uuid() series,gen_random_uuid() dated \gset
INSERT INTO public.game_slots(id,organization_id,field_id,slot_date,start_time,end_time,start,"end",week_index,capacity,availability_scope_id)
 VALUES(:'excludedgame',:'org',:'field','2026-10-11','10:00','11:00','2026-10-11T10:00Z','2026-10-11T11:00Z',1,1,:'scope');
SELECT throws_ok(format('UPDATE public.game_assignments SET slot_id=%L,game_slot_id=%L WHERE game_slot_id=%L',:'excludedgame',:'excludedgame',:'game'),'23514',
 'This time slot is unavailable in the selected season. Choose another slot.','a stale review cannot move an existing fixture to another season’s slot');
SELECT ok(public.availability_scope_allows(:'org',NULL,:'thirdseason',false,NULL,NULL,true),'existing unrestricted hosted slots remain usable');
SELECT ok(NOT public.availability_scope_allows(:'org',:'scope2',:'secondseason',true,NULL,NULL,true),'a reserved division cannot supply another season');
SELECT ok(NOT public.availability_scope_allows(:'org',:'scope2',:'secondseason',false,'2027-01-01','2027-01-01',true),'a shared dated slot must intersect the selected season');
UPDATE public.season_settings SET timezone='America/New_York' WHERE id=:'secondseason';
SELECT ok(NOT public.availability_scope_allows(:'org',:'scope2',:'secondseason',false,NULL,NULL,true) AND
 public.availability_scope_allows(:'org',:'scope2',:'secondseason',false,NULL,NULL,false),'wall-clock slots require matching zones but all-day closures can cross them');
UPDATE public.season_settings SET timezone='America/Los_Angeles' WHERE id=:'secondseason';
UPDATE public.practice_slots SET availability_scope_id=:'scope2' WHERE id=:'practice';
INSERT INTO public.divisions(id,organization_id,season_settings_id,name) VALUES(:'seconddiv',:'org',:'secondseason','U12');
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'guest',:'org',:'seconddiv','Summer visitors');
INSERT INTO public.practice_assignments(id,organization_id,team_id,practice_slot_id,slot_id,effective_date_range)
 VALUES(:'series',:'org',:'guest',:'practice',:'practice','[2026-09-01,2026-10-15)');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_set_practice_slot_division(%L,%L)',:'practice',:'div'),'23514',
 'A saved game or practice still uses this availability. Move that booking before changing its season access.','the signed-in reservation writer protects a booking already shared with another season');
RESET ROLE;
SELECT throws_ok(format('DELETE FROM public.availability_scope_seasons WHERE scope_id=%L AND season_id=%L',:'scope2',:'secondseason'),'23514',
 'A saved game or practice still uses this availability. Move that booking before changing its season access.','removing a selected season preserves the membership of an existing practice booking');
SELECT throws_ok(format('UPDATE public.season_settings SET timezone=%L WHERE id=%L','America/New_York',:'secondseason'),'23514',
 'A saved game or practice still uses this availability. Move that booking before changing its season access.','changing the clock cannot silently invalidate a saved shared practice');
INSERT INTO public.practice_exceptions(id,organization_id,season_settings_id,team_id,assignment_id,"window",kind,tbd_reason,cause_kind,cause_id)
 VALUES(:'dated',:'org',:'secondseason',:'guest',:'series','[2026-10-05,2026-10-06)','time_tbd','declined','blackout',:'closure');
SELECT gen_random_uuid() closure_scope \gset
INSERT INTO public.availability_scopes(id,organization_id,origin_season_id,mode) VALUES(:'closure_scope',:'org',:'thirdseason','origin');
SELECT throws_ok(format('UPDATE public.field_blackouts SET availability_scope_id=%L WHERE id=%L',:'closure_scope',:'closure'),'23514',
 'A saved game or practice still uses this availability. Move that booking before changing its season access.','a dated exception retains access to the closure that caused it');
SELECT ok((SELECT division_id IS NULL FROM public.practice_slots WHERE id=:'practice') AND
 EXISTS(SELECT FROM public.practice_assignments WHERE id=:'series' AND practice_slot_id=:'practice'),'the refused changes retain both the practice and the shared slot');
SELECT throws_ok(format('INSERT INTO public.availability_scope_seasons VALUES(%L,%L,%L)',:'scope2',:'foreignorg',:'thirdseason'),'23503',NULL,'cross-organization season grants cannot exist');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE oid='public.availability_scopes'::regclass)
 AND NOT has_table_privilege('authenticated','public.availability_scope_seasons','INSERT'),'members can only change sharing through authorized operations');
SELECT gen_random_uuid() lampslot,gen_random_uuid() lamp,gen_random_uuid() lamp_scope \gset
INSERT INTO public.practice_slots(id,organization_id,field_id,day_of_week,start_time,end_time,capacity,availability_scope_id)
 VALUES(:'lampslot',:'org',:'field','wed','17:00','18:00',1,:'scope2');
INSERT INTO public.availability_scopes(id,organization_id,origin_season_id,mode) VALUES(:'lamp_scope',:'org',:'first','origin');
SET LOCAL ROLE authenticated;
SELECT public.admin_set_practice_lighting_override(:'lampslot','2026-10-01','2026-10-04')->>'id' AS ordinary_lamp \gset
RESET ROLE;
SELECT is((SELECT origin_season_id FROM public.practice_lighting_overrides WHERE id=:'ordinary_lamp'),:'first'::uuid,
 'the normal administrator command preserves the scoped slot’s originating season');
SELECT throws_ok(format('INSERT INTO public.practice_lighting_overrides(organization_id,practice_slot_id,origin_season_id,"window",requested_by)
 VALUES(%L,%L,%L,%L,%L)',:'org',:'lampslot',:'thirdseason','[2026-10-05,2026-10-09)','11111111-1111-1111-1111-111111111111'),'23514',
 'This time slot is unavailable in the selected season. Choose another slot.','a lighting request cannot be imported against a slot unavailable in its season');
INSERT INTO public.practice_lighting_overrides(id,organization_id,origin_season_id,practice_slot_id,"window",requested_by)
 VALUES(:'lamp',:'org',:'secondseason',:'lampslot','[2026-10-05,2026-10-09)','11111111-1111-1111-1111-111111111111');
SELECT throws_ok(format('UPDATE public.practice_slots SET availability_scope_id=%L WHERE id=%L',:'lamp_scope',:'lampslot'),'23514',
 'A saved game or practice still uses this availability. Move that booking before changing its season access.','a second season’s requested lighting protects its scoped practice slot');
SET LOCAL ROLE authenticated;
SELECT public.withdraw_practice_lighting_override(:'lamp');
RESET ROLE;
SELECT lives_ok(format('UPDATE public.practice_slots SET availability_scope_id=%L WHERE id=%L',:'lamp_scope',:'lampslot'),
 'withdrawing the request releases the second season; the originating season’s approved lighting remains');
SELECT is((SELECT array_agg(DISTINCT kind ORDER BY kind) FROM public.field_bookings(:'org',:'part',NULL,'subunit')
  WHERE kind LIKE 'game%'),ARRAY['game_assignment','game_slot']::text[],'section retirement finds both the game slot and its saved fixture');
SELECT ok(NOT EXISTS(SELECT FROM public.field_bookings(:'org',:'part',NULL,'subunit') WHERE kind LIKE 'game%' AND cascades)
  AND EXISTS(SELECT FROM public.field_bookings(:'org',:'field',NULL,'field') WHERE kind='game_slot' AND booking_id=:'game' AND cascades),
  'a section removal is restricted while deleting a field would cascade to its game slot');
SELECT gen_random_uuid() section_job \gset
INSERT INTO public.import_jobs(id,organization_id,job_type,storage_path,status,created_by)
 VALUES(:'section_job',:'org','fields','imports/section-test.csv','completed','11111111-1111-1111-1111-111111111111');
INSERT INTO public.import_application_records(organization_id,import_job_id,import_type,target_table,target_id,operation,applied_by)
 VALUES(:'org',:'section_job','fields','field_subunits',:'part','inserted','11111111-1111-1111-1111-111111111111');
SET LOCAL ROLE authenticated;
SELECT public.rollback_field_import_job(:'section_job') AS section_refusal \gset
RESET ROLE;
SELECT ok(:'section_refusal'::jsonb#>>'{blocked,0,reason}'='subunit_in_use'
 AND EXISTS(SELECT FROM public.import_application_records WHERE import_job_id=:'section_job' AND rolled_back_at IS NULL)
 AND EXISTS(SELECT FROM public.game_slots WHERE id=:'game' AND field_subunit_id=:'part'),
 'rolling back a section import reports the booking, preserves the game slot and leaves a retryable row');
SELECT * FROM finish();
ROLLBACK;
