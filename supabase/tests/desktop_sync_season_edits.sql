-- Four ordinary season edits reach a connected organization: a practice series' end date, its
-- lock, a coach's name and a division's roster limits. A player rating and a team rename are the
-- controls that must keep working. Plan: docs/changes/2026-11-29-season-edit-sync.md
--
-- Every record below is synthetic. The league is adopted first so the edits run against an
-- organization that already holds it, which is what the reported refusal covers.
BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
\set squadlogic_registration_portfolio_include 1
\ir _desktop_registration_portfolio.sql
SELECT plan(40);
\set admin '11111111-1111-1111-1111-111111111111'
\set other '22222222-2222-2222-2222-222222222222'
\set family '4b111111-0000-4000-9000-000000000001'
\set season '4b111111-0000-4000-9000-000000000002'
\set division '4b111111-0000-4000-9000-000000000003'
\set player '4b111111-0000-4000-9000-000000000004'
\set coach '4b111111-0000-4000-9000-000000000007'
\set team '4b111111-0000-4000-9000-000000000008'
\set localactor '4b111111-0000-4000-9000-000000000011'

SELECT gen_random_uuid() AS venue,gen_random_uuid() AS field,gen_random_uuid() AS pslot,
 gen_random_uuid() AS early_series,gen_random_uuid() AS later_series,gen_random_uuid() AS away_team \gset
-- The practice calendar needs a season clock, a venue, a field and a weekly slot.
UPDATE registration_rows SET content=jsonb_set(content,'{lifecycle,status}','"draft"')
 ||'{"settings":{"timeZone":"America/Los_Angeles","startDate":"2027-03-01","endDate":"2027-06-30"}}'::jsonb
 WHERE lineage=:'season';
INSERT INTO registration_rows VALUES
(:'venue',jsonb_build_object('kind','facility','season',NULL,'data',jsonb_build_object('kind','location','id',:'venue',
  'name','Meadow','lighting_available',NULL,'latitude',NULL,'longitude',NULL,'address',NULL))),
(:'field',jsonb_build_object('kind','facility','season',NULL,'data',jsonb_build_object('kind','field','id',:'field',
  'name','South','location_id',:'venue','supports_halves',false,'active',true,'priority_rating',3,
  'surface_type',NULL,'size',NULL,'max_age',NULL))),
(:'pslot',jsonb_build_object('kind','facility','season',:'season','data',jsonb_build_object('kind','practiceSlot',
  'id',:'pslot','field_id',:'field','division_id',NULL,'field_subunit_id',NULL,'day_of_week','wed',
  'start_time','16:00','end_time','17:00','capacity',2,'valid_from','2027-03-01','valid_until','2027-06-01','label',NULL)));
INSERT INTO registration_rows
 SELECT gen_random_uuid(),jsonb_build_object('kind','history','league',:'family','actor',:'localactor','revision',40,
  'occurred','2027-02-01T12:00:00Z','action','saveFacility','changes',jsonb_build_object('seasonId',:'season',
  'source','admin','before',NULL,'after',content->'data'))
 FROM registration_rows WHERE lineage IN (:'venue',:'field',:'pslot');
-- A second team with no saved roster run reads as unlocked, which is what a rename needs.
INSERT INTO registration_rows SELECT :'away_team',(content-'staff')||'{"name":"Synthetic Owls","players":[],"locked":false}'::jsonb
 FROM registration_rows WHERE lineage=:'team';
INSERT INTO registration_rows SELECT v.id,jsonb_build_object('kind','schedule','season',:'season','data',jsonb_build_object(
  'entry','practice','division',:'division','team',:'team','slot',:'pslot',
  'firstDate',v.first_day,'lastDate',v.last_day,'locked',v.locked))
 FROM (VALUES (:'early_series'::uuid,'2027-03-01','2027-03-31',false),
              (:'later_series'::uuid,'2027-04-01','2027-04-30',true)) v(id,first_day,last_day,locked);

SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'base',NULL,'incoming',content)) AS adoption
 FROM registration_rows \gset

-- One edited record (and optionally its local history entry) at a time, the way the desktop
-- sends an ordinary reviewed change.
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
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Season edit destination','season-edit-destination','America/Los_Angeles') AS dest,
 gen_random_uuid() AS adopt_op \gset
SELECT pg_temp.frame(:'dest') AS empty_frame \gset
SELECT pg_temp.review(:'dest',:'family',:'empty_frame',:'adopt_op',:'adoption') AS adopt_review \gset
SELECT public.desktop_apply_organization_changes(:'dest',(:'adopt_review'::jsonb->>'previewId')::uuid,:'adopt_op','{}') AS adopted \gset
SELECT ok((:'adopted'::jsonb->>'kept')::int=0 AND (:'adopted'::jsonb->>'applied')::int=jsonb_array_length(:'adoption'::jsonb),
 'the synthetic league with its venue, field, weekly slot and two practice series is adopted whole');

-- ── 1. The end date of an unlocked practice series ────────────────────────────────────────────
SELECT pg_temp.frame(:'dest') AS f1,gen_random_uuid() AS op1,gen_random_uuid() AS move_event \gset
SELECT pg_temp.edited(:'dest',:'f1',:'early_series',ARRAY['data','lastDate'],'"2027-04-15"') AS series_change \gset
SELECT jsonb_build_object('lineage',:'move_event','base',NULL,'incoming',jsonb_build_object(
  'kind','history','league',:'family','actor',:'localactor','revision',60,'occurred','2027-03-05T12:00:00Z',
  'action','changeSchedule.movePractice','changes',jsonb_build_object('seasonId',:'season','id',:'early_series',
   'before',jsonb_build_object('id',:'early_series','divisionId',:'division','teamId',:'team','slotId',:'pslot',
     'firstDate','2027-03-01','lastDate','2027-03-31','locked',false),
   'after',jsonb_build_object('id',:'early_series','divisionId',:'division','teamId',:'team','slotId',:'pslot',
     'firstDate','2027-03-01','lastDate','2027-04-15','locked',false)))) AS move_history \gset
SELECT pg_temp.review(:'dest',:'family',:'f1',:'op1',
 jsonb_build_array(:'series_change'::jsonb,:'move_history'::jsonb)) AS r1 \gset
SELECT is(pg_temp.verdict(:'r1',:'early_series'),'update','an unlocked practice series'' new end date is reviewed, not refused');
SELECT is(pg_temp.verdict(:'r1',:'move_event'),'add','the local practice history entry travels with it');
SELECT public.desktop_apply_organization_changes(:'dest',(:'r1'::jsonb->>'previewId')::uuid,:'op1','{}') AS a1 \gset
SELECT is((:'a1'::jsonb->>'applied')::int,2,'both the series and its history are confirmed');
RESET ROLE;
SELECT ok((SELECT upper(p.effective_date_range)-1='2027-04-15'::date AND lower(p.effective_date_range)='2027-03-01'::date
   AND p.day_of_week=sl.day_of_week::text AND p.field_id=sl.field_id AND p.practice_slot_id=sl.id AND t.name='Synthetic Hawks'
  FROM public.practice_assignments p JOIN public.practice_slots sl ON sl.id=p.practice_slot_id AND sl.organization_id=p.organization_id
   JOIN public.teams t ON t.id=p.team_id AND t.organization_id=p.organization_id
  WHERE p.organization_id=:'dest' AND public.desktop_record_lineage(:'dest','practice_assignments',p.id)=:'early_series'::uuid),
 'the ordinary hosted practice keeps its team, weekly slot, field, weekday and first date');
SELECT ok(EXISTS(SELECT FROM public.league_record_versions v WHERE v.organization_id=:'dest' AND v.kind='practice'
  AND v.actor_id=:'admin' AND v.previous_value->>'effective_date_range'='[2027-03-01,2027-04-01)'
  AND v.current_value->>'effective_date_range'='[2027-03-01,2027-04-16)'),
 'the normal practice history records the confirming administrator and both date ranges');
SELECT ok(EXISTS(SELECT FROM public.audit_log WHERE organization_id=:'dest' AND action='practice.saved'
  AND metadata#>>'{changes,lastDate}'='2027-04-15'),'the audit trail records the ordinary practice save');
SET LOCAL ROLE authenticated;
SELECT ok(pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'early_series')#>>'{data,lastDate}'='2027-04-15'
  AND pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'early_series')#>>'{data,slot}'=:'pslot',
 'the next download returns the new end date against the same portable slot and series identity');
SELECT is(pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'move_event'),:'move_history'::jsonb->'incoming',
 'the practice history entry reappears exactly as the desktop recorded it');

-- ── 2. Locking a practice series ──────────────────────────────────────────────────────────────
SELECT pg_temp.frame(:'dest') AS f2,gen_random_uuid() AS op2 \gset
SELECT pg_temp.review(:'dest',:'family',:'f2',:'op2',
 jsonb_build_array(pg_temp.edited(:'dest',:'f2',:'early_series',ARRAY['data','locked'],'true'))) AS r2 \gset
SELECT is(pg_temp.verdict(:'r2',:'early_series'),'update','locking a practice series is reviewed, not refused');
SELECT public.desktop_apply_organization_changes(:'dest',(:'r2'::jsonb->>'previewId')::uuid,:'op2','{}') AS done2 \gset
SELECT ok(pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'early_series')#>'{data,locked}'='true'::jsonb,
 'the next download reports the series as locked');
RESET ROLE;
SELECT ok((SELECT locked FROM public.desktop_practice_locks WHERE organization_id=:'dest'
  AND assignment_id=(SELECT p.id FROM public.practice_assignments p WHERE p.organization_id=:'dest'
    AND public.desktop_record_lineage(:'dest','practice_assignments',p.id)=:'early_series'::uuid)),
 'the lock is stored against the same practice assignment');
SET LOCAL ROLE authenticated;

-- ── 3. A coach's name ─────────────────────────────────────────────────────────────────────────
SELECT pg_temp.frame(:'dest') AS f3,gen_random_uuid() AS op3,gen_random_uuid() AS people_event \gset
SELECT pg_temp.held(:'dest',:'f3',:'coach') AS coach_before \gset
SELECT jsonb_build_object('lineage',:'coach','base',:'coach_before'::jsonb,'incoming',
  jsonb_set(jsonb_set(:'coach_before'::jsonb,ARRAY['data','fullName'],'"Synthetic Assistant Revised"'),
    ARRAY['data','modifiedAt'],'"2027-03-06T09:00:00.000Z"')) AS coach_change \gset
SELECT jsonb_build_object('lineage',:'people_event','base',NULL,'incoming',jsonb_build_object(
  'kind','history','league',:'family','actor',:'localactor','revision',61,'occurred','2027-03-06T09:00:00.000Z',
  'action','applyPeople','changes',jsonb_build_object('seasonId',:'season','records',jsonb_build_array(
   jsonb_build_object('id',:'coach',
    'before',(:'coach_before'::jsonb->'data')-ARRAY['email','modifiedBy','modifiedAt'],
    'after',((:'coach_before'::jsonb->'data')-ARRAY['email','modifiedBy','modifiedAt'])||'{"fullName":"Synthetic Assistant Revised"}'::jsonb))))) AS people_history \gset
SELECT pg_temp.review(:'dest',:'family',:'f3',:'op3',
 jsonb_build_array(:'coach_change'::jsonb,:'people_history'::jsonb)) AS r3 \gset
SELECT is(pg_temp.verdict(:'r3',:'coach'),'update','a coach name correction is reviewed, not refused');
SELECT is(pg_temp.verdict(:'r3',:'people_event'),'add','the local people history entry travels with it');
SELECT public.desktop_apply_organization_changes(:'dest',(:'r3'::jsonb->>'previewId')::uuid,:'op3','{}') AS done3 \gset
RESET ROLE;
SELECT ok((SELECT c.full_name='Synthetic Assistant Revised' AND c.email='assistant@example.test'
   AND c.status='active' AND c.certifications='["Volunteer training"]'::jsonb AND NOT c.can_coach_multiple_teams
  FROM public.coaches c WHERE c.organization_id=:'dest'
   AND public.desktop_record_lineage(:'dest','coaches',c.id)=:'coach'::uuid),
 'only the coach''s name changes; the email, status, certifications and multi-team rule are kept');
SELECT ok(EXISTS(SELECT FROM public.audit_log WHERE organization_id=:'dest' AND action='coach.updated'
  AND metadata->>'previous_full_name'='Synthetic Assistant'),'the audit trail records the ordinary coach update');
SET LOCAL ROLE authenticated;
SELECT ok(pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'coach')#>>'{data,modifiedBy}'=:'localactor'
  AND pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'coach')#>>'{data,modifiedAt}'='2027-03-06T09:00:00.000Z',
 'the next download reports the original offline editor and time, not the confirming administrator');
SELECT ok(pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'coach')#>'{data,childPlayerIds}'=(:'coach_before'::jsonb#>'{data,childPlayerIds}'),
 'the coach keeps the children it arrived with');

-- ── 4. A division's roster limits ─────────────────────────────────────────────────────────────
SELECT pg_temp.frame(:'dest') AS f4,gen_random_uuid() AS op4,gen_random_uuid() AS limits_event \gset
SELECT pg_temp.held(:'dest',:'f4',:'division') AS division_before \gset
SELECT jsonb_build_object('lineage',:'limits_event','base',NULL,'incoming',jsonb_build_object(
  'kind','history','league',:'family','actor',:'localactor','revision',62,'occurred','2027-03-07T09:00:00.000Z',
  'action','saveDivisionRosterLimits','changes',jsonb_build_object('divisionId',:'division',
   'before',:'division_before'::jsonb->'rosterLimits',
   'after',jsonb_set(:'division_before'::jsonb->'rosterLimits','{targetTeamSize}','4')))) AS limits_history \gset
SELECT pg_temp.review(:'dest',:'family',:'f4',:'op4',jsonb_build_array(
  pg_temp.edited(:'dest',:'f4',:'division',ARRAY['rosterLimits','targetTeamSize'],'4'),
  :'limits_history'::jsonb)) AS r4 \gset
SELECT is(pg_temp.verdict(:'r4',:'division'),'update','a division roster target change is reviewed, not refused');
SELECT is(pg_temp.verdict(:'r4',:'limits_event'),'add','the local division history entry travels with it');
SELECT public.desktop_apply_organization_changes(:'dest',(:'r4'::jsonb->>'previewId')::uuid,:'op4','{}') AS done4 \gset
RESET ROLE;
SELECT ok((SELECT d.target_team_size=4 AND d.min_roster_size=1 AND d.max_roster_size=5 AND d.name='U10 sample'
   AND d.team_count_override IS NULL AND d.min_teams IS NULL AND d.max_teams IS NULL AND d.plays_games
  FROM public.divisions d WHERE d.organization_id=:'dest'
   AND public.desktop_record_lineage(:'dest','divisions',d.id)=:'division'::uuid),
 'only the roster limits change; the division name, team-count metadata and games flag are kept');
SELECT ok(EXISTS(SELECT FROM public.audit_log WHERE organization_id=:'dest' AND action='settings.updated'
  AND metadata->>'setting'='division_team_generation_rules' AND (metadata#>>'{current,target_team_size}')='4'),
 'the audit trail records the ordinary division settings update');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.held(:'dest',pg_temp.frame(:'dest'),:'division')-'rosterLimits',:'division_before'::jsonb-'rosterLimits',
 'everything else the division carries — its season, name, eligibility and schedule rules — is unchanged');

-- ── Controls that must keep working ───────────────────────────────────────────────────────────
SELECT pg_temp.frame(:'dest') AS f5,gen_random_uuid() AS op5 \gset
SELECT pg_temp.review(:'dest',:'family',:'f5',:'op5',jsonb_build_array(
  pg_temp.edited(:'dest',:'f5',:'player',ARRAY['rating'],'3'),
  pg_temp.edited(:'dest',:'f5',:'away_team',ARRAY['name'],'"Synthetic Meteors"'))) AS r5 \gset
SELECT is(pg_temp.verdict(:'r5',:'player'),'update','a player rating change still previews');
SELECT is(pg_temp.verdict(:'r5',:'away_team'),'update','a team rename still previews');
SELECT public.desktop_apply_organization_changes(:'dest',(:'r5'::jsonb->>'previewId')::uuid,:'op5','{}') AS done5 \gset
RESET ROLE;
SELECT ok((SELECT count(*) FROM public.players p WHERE p.organization_id=:'dest' AND p.rating=3
   AND public.desktop_record_lineage(:'dest','players',p.id)=:'player'::uuid)=1
  AND (SELECT count(*) FROM public.teams t WHERE t.organization_id=:'dest' AND t.name='Synthetic Meteors')=1,
 'both controls are written through their own ordinary editors');
SET LOCAL ROLE authenticated;

-- ── Named refusals, with the destination left alone ───────────────────────────────────────────
SELECT pg_temp.frame(:'dest') AS f6,gen_random_uuid() AS op6 \gset
SELECT pg_temp.review(:'dest',:'family',:'f6',:'op6',jsonb_build_array(
  pg_temp.edited(:'dest',:'f6',:'later_series',ARRAY['data','lastDate'],'"2027-04-20"'))) AS locked_review \gset
SELECT is(pg_temp.verdict(:'locked_review',:'later_series'),'Unlock this practice before changing its dates.',
 'a locked series keeps its dates and says so');
SELECT ok((public.desktop_apply_organization_changes(:'dest',(:'locked_review'::jsonb->>'previewId')::uuid,:'op6','{}')->>'kept')::int=1,
 'the refused practice edit is kept, not applied');
SELECT pg_temp.frame(:'dest') AS f7,gen_random_uuid() AS op7 \gset
SELECT is(pg_temp.verdict(pg_temp.review(:'dest',:'family',:'f7',:'op7',jsonb_build_array(
  pg_temp.edited(:'dest',:'f7',:'early_series',ARRAY['data','lastDate'],'"2027-07-15"'))),:'early_series'),
 'The practice must belong to an editable season and stay inside its weekly slot''s available dates.',
 'a series reaching past its weekly slot''s availability is refused by name');
SELECT pg_temp.frame(:'dest') AS f8,gen_random_uuid() AS op8 \gset
SELECT is(pg_temp.verdict(pg_temp.review(:'dest',:'family',:'f8',:'op8',jsonb_build_array(
  pg_temp.edited(:'dest',:'f8',:'early_series',ARRAY['data','slot'],to_jsonb(gen_random_uuid()::text)))),:'early_series'),
 'Review this practice through the matching schedule operation.',
 'moving a series to another weekly slot needs its own schedule operation');
SELECT pg_temp.frame(:'dest') AS f9,gen_random_uuid() AS op9 \gset
SELECT is(pg_temp.verdict(pg_temp.review(:'dest',:'family',:'f9',:'op9',jsonb_build_array(
  pg_temp.edited(:'dest',:'f9',:'coach',ARRAY['data','email'],'"changed@example.test"'))),:'coach'),
 'Review changes to this coach through the matching people operation.',
 'a coach email correction needs the people import, not this transfer');
SELECT pg_temp.frame(:'dest') AS f10,gen_random_uuid() AS op10 \gset
SELECT is(pg_temp.verdict(pg_temp.review(:'dest',:'family',:'f10',:'op10',jsonb_build_array(
  pg_temp.edited(:'dest',:'f10',:'division',ARRAY['name'],'"U10 renamed"'))),:'division'),
 'Review changes to this division through the matching division operation.',
 'a division rename needs its own operation');
SELECT pg_temp.frame(:'dest') AS f11,gen_random_uuid() AS op11 \gset
SELECT is(pg_temp.verdict(pg_temp.review(:'dest',:'family',:'f11',:'op11',jsonb_build_array(
  pg_temp.edited(:'dest',:'f11',:'division',ARRAY['rosterLimits','targetTeamSize'],'9'))),:'division'),
 'Review changes to this division through the matching division operation.',
 'roster limits outside min and max are refused by name');
RESET ROLE;
SELECT ok((SELECT upper(effective_date_range)-1='2027-04-30'::date FROM public.practice_assignments p
   WHERE p.organization_id=:'dest' AND public.desktop_record_lineage(:'dest','practice_assignments',p.id)=:'later_series'::uuid)
  AND (SELECT c.email='assistant@example.test' FROM public.coaches c WHERE c.organization_id=:'dest'
   AND public.desktop_record_lineage(:'dest','coaches',c.id)=:'coach'::uuid)
  AND (SELECT d.name='U10 sample' AND d.target_team_size=4 FROM public.divisions d WHERE d.organization_id=:'dest'
   AND public.desktop_record_lineage(:'dest','divisions',d.id)=:'division'::uuid),
 'every refusal left the organization exactly as it was');
SET LOCAL ROLE authenticated;

-- A record format the deployment cannot represent still refuses the whole preview before staging.
SELECT pg_temp.frame(:'dest') AS f12,gen_random_uuid() AS op12 \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'early_series','base',pg_temp.held(:'dest',:'f12',:'early_series'),
  'incoming',jsonb_set(pg_temp.held(:'dest',:'f12',:'early_series'),ARRAY['data'],
    (pg_temp.held(:'dest',:'f12',:'early_series')->'data')||'{"unlisted":true}'::jsonb))) AS unlisted_change \gset
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,%L,%L,%s,%L)',:'dest',:'op12',:'family',
  :'f12'::jsonb->>'revision',:'unlisted_change'),'0A000',NULL,
 'an unlisted practice field is refused by name before any record is staged');

-- A later hosted edit invalidates a confirmation even when the reviewed change is disjoint.
SELECT pg_temp.frame(:'dest') AS f13,gen_random_uuid() AS op13 \gset
SELECT pg_temp.review(:'dest',:'family',:'f13',:'op13',jsonb_build_array(
  pg_temp.edited(:'dest',:'f13',:'coach',ARRAY['data','fullName'],'"Synthetic Assistant Again"'))) AS stale_review \gset
RESET ROLE;
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'dest',:'other','admin');
-- desktop_record_lineages stays private, so resolve the host key before taking a client role.
SELECT c.id AS host_coach FROM public.coaches c WHERE c.organization_id=:'dest'
  AND public.desktop_record_lineage(:'dest','coaches',c.id)=:'coach'::uuid \gset
SELECT set_config('request.jwt.claim.sub',:'other',true);
SET LOCAL ROLE authenticated;
SELECT public.admin_update_coach(:'host_coach','{"full_name":"Synthetic Assistant Hosted"}') AS hosted_edit \gset
SELECT set_config('request.jwt.claim.sub',:'admin',true);
SELECT throws_ok(format('SELECT public.desktop_apply_organization_changes(%L,%L,%L,ARRAY[]::uuid[])',
  :'dest',:'stale_review'::jsonb->>'previewId',:'op13'),'40001',NULL,
 'another administrator editing a coach after the preview requires a new comparison');
RESET ROLE;
SELECT is((SELECT c.full_name FROM public.coaches c WHERE c.organization_id=:'dest'
  AND public.desktop_record_lineage(:'dest','coaches',c.id)=:'coach'::uuid),'Synthetic Assistant Hosted',
 'the intervening hosted coach edit survives the stale confirmation');

-- The same competing edit, reviewed again, is an honest conflict the administrator resolves.
SELECT set_config('request.jwt.claim.sub',:'admin',true);
SET LOCAL ROLE authenticated;
SELECT pg_temp.frame(:'dest') AS f15,gen_random_uuid() AS op15 \gset
SELECT pg_temp.review(:'dest',:'family',:'f15',:'op15',jsonb_build_array(jsonb_build_object(
  'lineage',:'coach','base',:'coach_before'::jsonb,'incoming',
  jsonb_set(:'coach_before'::jsonb,ARRAY['data','fullName'],'"Synthetic Assistant Offline"')))) AS conflict_review \gset
SELECT ok((SELECT (c->>'conflict')::boolean AND c->>'blockedReason' IS NULL
   FROM jsonb_array_elements(:'conflict_review'::jsonb->'changes') c WHERE c->>'id'=:'coach'),
 'a competing hosted and offline coach name is an honest conflict, not a silent drop');
SELECT ok((public.desktop_apply_organization_changes(:'dest',(:'conflict_review'::jsonb->>'previewId')::uuid,:'op15','{}')->>'kept')::int=1,
 'keeping the hosted change leaves the coach untouched');
RESET ROLE;
SELECT is((SELECT c.full_name FROM public.coaches c WHERE c.organization_id=:'dest'
  AND public.desktop_record_lineage(:'dest','coaches',c.id)=:'coach'::uuid),'Synthetic Assistant Hosted',
 'the hosted name survives when the reviewer keeps it');
SELECT * FROM finish();
ROLLBACK;
