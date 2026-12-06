BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(26);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() AS org,gen_random_uuid() AS season,gen_random_uuid() AS park,gen_random_uuid() AS field,gen_random_uuid() AS practice,gen_random_uuid() AS game,gen_random_uuid() AS operation \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Synthetic fields','weekly-template-test');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin');
INSERT INTO public.season_settings(id,organization_id,season_year,season_start,season_end,timezone,name,status) VALUES
 (:'season',:'org',2027,'2027-04-01','2027-04-12','America/Los_Angeles','Spring','active');
SELECT jsonb_build_array(
 jsonb_build_object('line',2,'newId',:'park','record',jsonb_build_object('id',null,'kind','location','name','Park','lighting_available',true)),
 jsonb_build_object('line',2,'newId',:'field','record',jsonb_build_object('id',null,'kind','field','name','North','location_id',:'park','surface_type','Grass','size','9v9','equipment','game','supports_halves',true,'priority_rating',1,'active',true)),
 jsonb_build_object('line',2,'newId',:'practice','record',jsonb_build_object('id',null,'kind','practiceSlot','field_id',:'field','division_id',null,'start_time','09:00','end_time','10:00','capacity',1,'day_of_week','sat')),
 jsonb_build_object('line',2,'newId',:'game','record',jsonb_build_object('id',null,'kind','gameSlot','field_id',:'field','division_id',null,'start_time','09:00','end_time','10:00','capacity',1,'slot_date','2027-04-03'))) AS edits \gset
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT throws_ok(format('SELECT public.weekly_field_context(%L,%L)',:'org',:'season'),'42501',NULL,'only an administrator of this league can read the review');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.weekly_field_context(:'org',:'season')->>'revision' AS rev \gset
SELECT public.review_weekly_field_import(:'org',:'season',:'rev',:'edits') AS preview \gset
SELECT is(:'preview'::jsonb->'blocked','[]'::jsonb,'the synthetic venue, field and both uses pass through the ordinary writers');
SELECT ok(NOT EXISTS(SELECT FROM public.fields WHERE organization_id=:'org'),'preview creates no field');
SELECT public.review_weekly_field_import(:'org',:'season',:'rev',jsonb_set(:'edits','{1,record,equipment}','"practice_only"')) AS blocked \gset
SELECT ok(:'blocked'::jsonb->>'previewToken' IS NULL AND :'blocked'::jsonb#>>'{blocked,0,line}'='2','practice-only equipment refuses a game before confirmation');
SELECT public.review_weekly_field_import(:'org',:'season',:'rev',:'edits',:'operation',:'preview'::jsonb->>'previewToken') AS saved \gset
SELECT is((:'saved'::jsonb->>'applied')::int,4,'four covered changes commit together');
SELECT is(public.review_weekly_field_import(:'org',:'season',:'rev',:'edits',:'operation',:'preview'::jsonb->>'previewToken'),:'saved'::jsonb,'replaying returns exactly the original receipt');
SELECT public.weekly_field_context(:'org',:'season') AS fresh \gset
SELECT is(:'fresh'::jsonb->>'revision',:'saved'::jsonb->>'revision','the receiving league returns the new revision');
SELECT ok(jsonb_array_length(:'fresh'::jsonb->'locations')=1 AND jsonb_array_length(:'fresh'::jsonb->'fields')=1 AND jsonb_array_length(:'fresh'::jsonb->'practiceSlots')=1 AND jsonb_array_length(:'fresh'::jsonb->'gameSlots')=1,'each kind is visible once in this season');
SELECT ok(:'fresh'::jsonb#>>'{fields,0,equipment}'='game' AND :'fresh'::jsonb#>>'{fields,0,id}'=:'fresh'::jsonb#>>'{gameSlots,0,field_id}' AND :'fresh'::jsonb#>>'{fields,0,id}'<>:'field','the receiving database keys resolve the field equipment and game window');
SELECT is((SELECT start FROM public.game_slots WHERE organization_id=:'org'),'2027-04-03 16:00:00+00'::timestamptz,'the game opens at the reviewed local time');
SELECT throws_ok(format('SELECT public.review_weekly_field_import(%L,%L,%L,%L)',:'org',:'season',:'rev',:'edits'),'40001',NULL,'another file cannot apply a stale review');

-- Retiming an unbooked window is allowed. A later booking must still protect it
-- when the admin confirms, even though the field registry itself has not changed.
SELECT :'fresh'::jsonb#>'{gameSlots,0}' AS saved_game, :'fresh'::jsonb#>'{practiceSlots,0}' AS saved_practice,
       :'fresh'::jsonb#>'{locations,0}' AS saved_park, :'fresh'::jsonb#>>'{fields,0,id}' AS saved_field \gset
-- The same ground is available at different times in two independent seasons.
SAVEPOINT seasonal_window;
RESET ROLE;
INSERT INTO public.season_settings(organization_id,season_year,season_start,season_end,timezone,name,status)
 VALUES(:'org',2027,'2027-09-01','2027-11-30','America/Los_Angeles','Fall','draft') RETURNING id AS fall \gset
INSERT INTO public.availability_scopes(organization_id,origin_season_id,mode) VALUES(:'org',:'fall','origin') RETURNING id AS fall_scope \gset
INSERT INTO public.practice_slots(organization_id,field_id,day_of_week,start_time,end_time,capacity,availability_scope_id)
 VALUES(:'org',:'saved_field','sat','07:00','08:30',1,:'fall_scope') RETURNING id AS fall_slot \gset
SET LOCAL ROLE authenticated;
SELECT public.weekly_field_context(:'org',:'season')->>'revision' AS spring_rev \gset
SELECT jsonb_build_array(jsonb_build_object('line',2,'newId',null,'record',:'saved_practice'::jsonb||'{"start_time":"08:00"}')) AS spring_edit \gset
SELECT public.review_weekly_field_import(:'org',:'season',:'spring_rev',:'spring_edit') AS spring_preview \gset
SELECT ok(:'spring_preview'::jsonb->>'previewToken' IS NOT NULL,'a spring retime does not collide with an autumn-only window');
SELECT public.review_weekly_field_import(:'org',:'season',:'spring_rev',:'spring_edit',gen_random_uuid(),:'spring_preview'::jsonb->>'previewToken') WHERE :'spring_preview'::jsonb->>'previewToken' IS NOT NULL;
SELECT ok((SELECT start_time='08:00' FROM public.practice_slots WHERE id=(:'saved_practice'::jsonb->>'id')::uuid) AND
 (SELECT start_time='07:00' AND end_time='08:30' FROM public.practice_slots WHERE id=:'fall_slot'),'only the selected season is retimed');
ROLLBACK TO seasonal_window;
-- One full-field proposal cannot overlap either a different division or a half section.
SAVEPOINT other_ground_use;
RESET ROLE;
INSERT INTO public.divisions(organization_id,season_settings_id,name) VALUES(:'org',:'season','U12') RETURNING id AS another_division \gset
UPDATE public.practice_slots SET field_subunit_id=(SELECT id FROM public.field_subunits WHERE field_id=:'saved_field' AND label<>'Full' LIMIT 1)
 WHERE organization_id=:'org' AND id=(:'saved_practice'::jsonb->>'id')::uuid;
SET LOCAL ROLE authenticated;
SELECT public.weekly_field_context(:'org',:'season')->>'revision' AS ground_rev \gset
SELECT public.review_weekly_field_import(:'org',:'season',:'ground_rev',jsonb_build_array(jsonb_build_object('line',2,'newId',gen_random_uuid(),'record',
  :'saved_practice'::jsonb || jsonb_build_object('id',null,'division_id',:'another_division')))) AS practice_overlap \gset
SELECT ok(:'practice_overlap'::jsonb#>>'{blocked,0,reason}' ILIKE '%overlap%','a full-field practice refuses a shared time on a half section even across divisions');
SELECT public.review_weekly_field_import(:'org',:'season',:'ground_rev',jsonb_build_array(jsonb_build_object('line',2,'newId',gen_random_uuid(),'record',
  :'saved_game'::jsonb || jsonb_build_object('id',null,'division_id',:'another_division')))) AS game_overlap \gset
SELECT ok(:'game_overlap'::jsonb#>>'{blocked,0,reason}' ILIKE '%overlap%','an existing game window for another division protects the same ground');
ROLLBACK TO other_ground_use;
SELECT jsonb_build_array(
  jsonb_build_object('line',2,'newId',NULL,'record',:'saved_practice'::jsonb||'{"start_time":"08:00"}'),
  jsonb_build_object('line',3,'newId',NULL,'record',:'saved_game'::jsonb||'{"end_time":"10:30"}')) AS retime \gset
SELECT public.review_weekly_field_import(:'org',:'season',:'fresh'::jsonb->>'revision',:'retime') AS allowed \gset
SELECT ok(:'allowed'::jsonb->>'previewToken' IS NOT NULL,'unbooked season-specific windows can be retimed');
RESET ROLE;
INSERT INTO public.game_assignments(organization_id,season_settings_id,field_id,game_slot_id,published)
 VALUES(:'org',:'season',:'saved_field',(:'saved_game'::jsonb->>'id')::uuid,true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.review_weekly_field_import(%L,%L,%L,%L,%L,%L)',:'org',:'season',
 :'fresh'::jsonb->>'revision',:'retime',gen_random_uuid(),:'allowed'::jsonb->>'previewToken'),'22023',NULL,'a game booked after preview prevents confirmation');
SELECT is((SELECT start_time FROM public.practice_slots WHERE id=(:'saved_practice'::jsonb->>'id')::uuid),'09:00'::time,'a later blocked row rolls back the earlier practice edit');
SELECT is((SELECT end_time FROM public.game_slots WHERE id=(:'saved_game'::jsonb->>'id')::uuid),'10:00'::time,'the booked game keeps its original window');
RESET ROLE;
INSERT INTO public.practice_lighting_overrides(organization_id,practice_slot_id,"window",kind,status,requested_by)
 VALUES(:'org',(:'saved_practice'::jsonb->>'id')::uuid,'[2027-04-03,2027-04-10]','portable-lighting','requested',:'alice');
SET LOCAL ROLE authenticated;
SELECT public.review_weekly_field_import(:'org',:'season',:'fresh'::jsonb->>'revision',
 jsonb_build_array(:'retime'::jsonb->0,jsonb_build_object('line',4,'newId',NULL,'record',:'saved_park'::jsonb||'{"lighting_available":false}'))) AS protected \gset
SELECT ok(:'protected'::jsonb#>>'{blocked,0,line}'='2' AND :'protected'::jsonb#>>'{blocked,1,line}'='4','a lighting request holds both its practice window and venue lighting');
RESET ROLE;
INSERT INTO public.game_slots(organization_id,field_id,slot_date,start_time,end_time,capacity,availability_scope_id)
 SELECT organization_id,field_id,slot_date,'10:30','11:30',1,availability_scope_id FROM public.game_slots WHERE id=(:'saved_game'::jsonb->>'id')::uuid RETURNING id AS later_slot \gset
UPDATE public.season_settings SET season_start='2027-03-01', season_end='2027-11-30' WHERE id=:'season';
SET LOCAL ROLE authenticated;
SELECT public.weekly_field_context(:'org',:'season')->>'revision' AS latest \gset
SELECT public.review_weekly_field_import(:'org',:'season',:'latest',jsonb_build_array(
 jsonb_build_object('line',5,'newId',NULL,'record',:'saved_game'::jsonb||jsonb_build_object('id',:'later_slot','start_time','09:30','end_time','11:30')))) AS clash \gset
SELECT ok(:'clash'::jsonb#>>'{blocked,0,reason}' ILIKE '%overlap%', 'retiming a game refuses a sibling window already on that ground');
SELECT public.review_weekly_field_import(:'org',:'season',:'latest',jsonb_build_array(
 jsonb_build_object('line',6,'newId',gen_random_uuid(),'record',(:'saved_game'::jsonb-'id')||'{"slot_date":"2027-03-14","start_time":"02:15","end_time":"03:30"}'),
 jsonb_build_object('line',7,'newId',gen_random_uuid(),'record',(:'saved_game'::jsonb-'id')||'{"slot_date":"2027-11-07","start_time":"01:15","end_time":"03:30"}'))) AS dst \gset
SELECT is(jsonb_array_length(:'dst'::jsonb->'blocked'),2,'missing and repeated wall times are held for review');
SELECT ok(:'dst'::jsonb->>'previewToken' IS NULL,'unresolvable game times cannot be confirmed');
SELECT is((SELECT count(*)::int FROM public.practice_lighting_overrides WHERE organization_id=:'org' AND status='requested'),1,'the original lighting arrangement survives every review');
RESET ROLE;
INSERT INTO public.divisions(organization_id,season_settings_id,name) VALUES(:'org',:'season','Junior') RETURNING id AS div \gset
INSERT INTO public.teams(organization_id,division_id,name) VALUES(:'org',:'div','Red') RETURNING id AS team \gset
INSERT INTO public.practice_slots(organization_id,field_id,day_of_week,start_time,end_time,capacity,availability_scope_id)
 SELECT organization_id,field_id,'sun','10:00','11:00',1,availability_scope_id FROM public.practice_slots WHERE id=(:'saved_practice'::jsonb->>'id')::uuid RETURNING id AS regular_slot \gset
INSERT INTO public.practice_slots(organization_id,field_id,day_of_week,start_time,end_time,capacity,availability_scope_id)
 SELECT organization_id,field_id,'tue','11:00','12:00',1,availability_scope_id FROM public.practice_slots WHERE id=(:'saved_practice'::jsonb->>'id')::uuid RETURNING id AS relocation \gset
INSERT INTO public.practice_assignments(organization_id,team_id,practice_slot_id,effective_date_range)
 VALUES(:'org',:'team',:'regular_slot','[2027-04-01,2027-04-30]') RETURNING id AS series \gset
INSERT INTO public.practice_exceptions(organization_id,season_settings_id,team_id,assignment_id,"window",kind,practice_slot_id,created_by)
 VALUES(:'org',:'season',:'team',:'series','[2027-04-06,2027-04-06]','relocated',:'relocation',:'alice');
SET LOCAL ROLE authenticated;
SELECT public.weekly_field_context(:'org',:'season')->>'revision' AS revision_with_series \gset
SELECT public.review_weekly_field_import(:'org',:'season',:'revision_with_series',jsonb_build_array(
 jsonb_build_object('line',5,'newId',null,'record',:'saved_practice'::jsonb||jsonb_build_object('id',:'regular_slot','day_of_week','sun','start_time','09:30','end_time','11:00')),
 jsonb_build_object('line',6,'newId',null,'record',:'saved_practice'::jsonb||jsonb_build_object('id',:'relocation','day_of_week','tue','start_time','11:15','end_time','12:00')))) AS held_series \gset
SELECT ok(:'held_series'::jsonb#>>'{blocked,0,line}'='5' AND :'held_series'::jsonb#>>'{blocked,1,line}'='6','both a recurring booking and the destination of a dated relocation retain their windows');
SELECT is((SELECT practice_slot_id FROM public.practice_exceptions WHERE assignment_id=:'series'),:'relocation'::uuid,'the dated practice keeps its destination');
SELECT * FROM finish();
ROLLBACK;
