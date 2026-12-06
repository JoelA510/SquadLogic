BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
\set squadlogic_registration_portfolio_include 1
\ir _desktop_registration_portfolio.sql
SELECT plan(49);
\set admin '11111111-1111-1111-1111-111111111111'
\set family '4b111111-0000-4000-9000-000000000001'
\set season '4b111111-0000-4000-9000-000000000002'
SELECT gen_random_uuid() venue, gen_random_uuid() field, gen_random_uuid() part, gen_random_uuid() AS "localActor" \gset
INSERT INTO registration_rows VALUES
(:'venue',jsonb_build_object('kind','facility','season',NULL,'data',jsonb_build_object('kind','location','id',:'venue','name','Meadow',
  'lighting_available',NULL,'latitude',NULL,'longitude',NULL,'address',NULL))),
(:'field',jsonb_build_object('kind','facility','season',NULL,'data',jsonb_build_object('kind','field','id',:'field','name','South',
  'location_id',:'venue','supports_halves',true,'active',true,'priority_rating',3,'equipment','game','surface_type',NULL,'size',NULL,'max_age',NULL))),
(:'part',jsonb_build_object('kind','subfield','field',:'field','label','Half A','active',true,'effectiveTo','2028-10-08')),
(gen_random_uuid(),jsonb_build_object('kind','subfield','field',:'field','label','Half B','active',true)),
(gen_random_uuid(),jsonb_build_object('kind','subfield','field',:'field','label','Full','active',true));
INSERT INTO registration_rows
 SELECT gen_random_uuid(),jsonb_build_object('kind','history','league',:'family','actor',:'localActor','revision',40,'occurred','2026-10-01T12:00:00Z',
  'action','saveFacility','changes',jsonb_build_object('seasonId',:'season','source','admin','before',NULL,'after',content->'data'))
 FROM registration_rows WHERE lineage IN (:'venue',:'field');
WITH image AS (SELECT jsonb_build_object('id',:'part','field_id',:'field','label','Half A','active',true) d)
INSERT INTO registration_rows SELECT gen_random_uuid(),jsonb_build_object('kind','history','league',:'family','actor',:'localActor',
  'revision',41,'occurred','2026-10-02T12:00:00Z','action','setSubfieldEnd','changes',jsonb_build_object('seasonId',:'season','source','admin',
  'before',d,'after',d||'{"effective_to":"2028-10-08"}')) FROM image;
SELECT gen_random_uuid() game,gen_random_uuid() practice,gen_random_uuid() closure,gen_random_uuid() secondseason,gen_random_uuid() hist \gset
UPDATE registration_rows SET content=jsonb_set(content,'{lifecycle,status}','"draft"')||'{"settings":{"timeZone":"America/Los_Angeles","startDate":"2027-03-01","endDate":"2027-06-30"}}'
 WHERE lineage=:'season';
INSERT INTO registration_rows SELECT :'secondseason',jsonb_set(jsonb_set(content,'{name}','"Overlapping spring"'),'{lifecycle,status}','"draft"')
 FROM registration_rows WHERE lineage=:'season';
INSERT INTO registration_rows VALUES
(:'game',jsonb_build_object('kind','facility','season',:'season','sharing',jsonb_build_object('mode','selected','seasonIds',(
 SELECT jsonb_agg(id ORDER BY id) FROM unnest(ARRAY[:'season',:'secondseason']) id)),'data',
 jsonb_build_object('kind','gameSlot','id',:'game','field_id',:'field','field_subunit_id',:'part','division_id',NULL,'slot_date','2027-04-10',
 'start_time','10:00','end_time','11:00','capacity',1,'week_index',2))),
(:'practice',jsonb_build_object('kind','facility','season',:'season','data',
 jsonb_build_object('kind','practiceSlot','id',:'practice','field_id',:'field','division_id',NULL,'field_subunit_id',NULL,'day_of_week','wed',
 'start_time','16:00','end_time','17:00','capacity',2,'valid_from','2027-03-01','valid_until','2027-06-01','label',NULL))),
(:'closure',jsonb_build_object('kind','facility','season',:'season','sharing','{"mode":"organization","seasonIds":[]}'::jsonb,'data',
 jsonb_build_object('kind','blackout','id',:'closure','scope','field','scopeId',:'field','blackoutFrom','2027-04-01','blackoutUntil','2027-04-03',
 'allDay',true,'startMinutes',NULL,'endMinutes',NULL,'reason','maintenance','note','Grass repair')));
INSERT INTO registration_rows SELECT :'hist',jsonb_build_object('kind','history','league',:'family','actor',:'localActor','revision',48,
 'occurred','2027-03-01T10:00:00Z','action','saveFacility','changes',jsonb_build_object('seasonId',:'season','source','admin','before',NULL,'after',content->'data')) FROM registration_rows WHERE lineage=:'closure';
SELECT gen_random_uuid() sharing_history \gset
WITH seasons AS (
 SELECT lineage,jsonb_build_object('id',lineage,'name',content->>'name','status',content#>>'{lifecycle,status}') AS data
 FROM registration_rows WHERE lineage IN (:'season',:'secondseason')
), image AS (SELECT content->'data' AS data FROM registration_rows WHERE lineage=:'game')
INSERT INTO registration_rows SELECT :'sharing_history',jsonb_build_object('kind','history','league',:'family','actor',:'localActor','revision',49,
 'occurred','2027-03-01T10:01:00Z','action','applyAvailabilitySharing','changes',jsonb_build_object('action','facility.sharing_changed',
 'seasonId',:'season','before',jsonb_build_object('mode','selected','seasons',(SELECT jsonb_agg(data) FROM seasons WHERE lineage=:'season')),
 'after',jsonb_build_object('mode','selected','seasons',(SELECT jsonb_agg(data ORDER BY lineage) FROM seasons)),
 'previousRecord',image.data,'record',image.data,'affectedSeasons',(SELECT jsonb_agg(data||jsonb_build_object('wasShared',lineage=:'season',
 'willBeShared',true,'unavailableReason',NULL) ORDER BY lineage) FROM seasons))) FROM image;
SELECT gen_random_uuid() early_series,gen_random_uuid() later_series \gset
INSERT INTO registration_rows SELECT v.id,jsonb_build_object('kind','schedule','season',:'season','data',jsonb_build_object(
 'entry','practice','division',t.content->>'division','team',t.lineage,'slot',:'practice',
 'firstDate',v.first_day,'lastDate',v.last_day,'locked',v.locked))
 FROM registration_rows t CROSS JOIN (VALUES (:'early_series'::uuid,'2027-03-01','2027-03-31',false),
 (:'later_series'::uuid,'2027-04-01','2027-04-30',true)) v(id,first_day,last_day,locked) WHERE t.content->>'kind'='team';
SELECT set_config('request.jwt.claim.sub',:'admin',true);
SELECT gen_random_uuid() away_team,gen_random_uuid() scored_game \gset
INSERT INTO registration_rows SELECT :'away_team',(content-'staff')||'{"name":"Synthetic Owls","players":[],"locked":false}'::jsonb
 FROM registration_rows WHERE content->>'kind'='team';
INSERT INTO registration_rows SELECT :'scored_game',jsonb_build_object('kind','schedule','season',:'season','data',jsonb_build_object(
 'entry','game','division',content->>'division','homeTeam',lineage,'awayTeam',:'away_team','slot',:'game','week',2,
 'start','2027-04-10T10:00:00-07:00','end','2027-04-10T18:00:00.000Z','published',true,'score',jsonb_build_object('homeScore',0,'awayScore',2)))
 FROM registration_rows WHERE content->>'kind'='team' AND lineage<>:'away_team';
-- A saved local schedule includes its staged and applied review and the season-wide
-- byes/TIME TBD record, even when every game received a slot.
SELECT gen_random_uuid() AS review_run,public.desktop_schedule_related_key(:'season','games') AS exceptions,
 gen_random_uuid() AS stage_event,gen_random_uuid() AS apply_event,gen_random_uuid() AS clock_event,gen_random_uuid() AS score_event \gset
SELECT jsonb_build_object('id',:'scored_game','divisionId',content#>>'{data,division}','homeTeamId',content#>>'{data,homeTeam}',
 'awayTeamId',:'away_team','slotId',:'game','weekIndex',2,'start',content#>>'{data,start}','end',content#>>'{data,end}',
 'published',false,'scored',false) AS planned FROM registration_rows WHERE lineage=:'scored_game' \gset
SELECT jsonb_build_object('assignments',jsonb_build_array(:'planned'::jsonb),'byes','[]'::jsonb,'unplaced','[]'::jsonb) AS placed,
 '{"assignments":[],"unplaced":[],"byes":[]}'::jsonb AS empty_state \gset
INSERT INTO registration_rows VALUES
 (:'review_run',jsonb_build_object('kind','schedule','season',:'season','data',jsonb_build_object('entry','run','scheduleKind','games','status','applied',
  'stageRevision',51,'appliedRevision',52,'ready',false,'review',:'placed'::jsonb||'{"kind":"games","findings":[]}'))),
 (:'exceptions',jsonb_build_object('kind','schedule','season',:'season','data','{"entry":"exceptions","scheduleKind":"games","unplaced":[],"byes":[]}'::jsonb)),
 (:'stage_event',jsonb_build_object('kind','history','league',:'family','actor',:'localActor','revision',51,'occurred','2027-03-02T10:00:00Z',
  'action','changeSchedule.stage','changes',jsonb_build_object('seasonId',:'season','kind','games','after',jsonb_build_object('runId',:'review_run','status','staged')))),
 (:'apply_event',jsonb_build_object('kind','history','league',:'family','actor',:'localActor','revision',52,'occurred','2027-03-02T10:01:00Z',
  'action','changeSchedule.apply','changes',jsonb_build_object('seasonId',:'season','kind','games','runId',:'review_run','before',:'empty_state'::jsonb,'after',:'placed'::jsonb))),
 (:'clock_event',jsonb_build_object('kind','history','league',:'family','actor',:'localActor','revision',39,'occurred','2027-03-01T09:00:00Z',
  'action','saveSeasonSettings','changes',jsonb_build_object('seasonId',:'season','before',NULL,'after',(SELECT content->'settings' FROM registration_rows WHERE lineage=:'season')))),
 (:'score_event',jsonb_build_object('kind','history','league',:'family','actor',:'localActor','revision',53,'occurred','2027-04-10T20:00:00Z',
  'action','changeSchedule.scoreGame','changes',jsonb_build_object('seasonId',:'season','id',:'scored_game','before',NULL,'after','{"homeScore":0,"awayScore":2}'::jsonb)));
SELECT public.desktop_schedule_related_key(:'season','practices') AS practice_exceptions,gen_random_uuid() AS unplaced_game,gen_random_uuid() AS missing_practice \gset
SELECT jsonb_build_object('id',:'unplaced_game','divisionId',content#>>'{data,division}','homeTeamId',content#>>'{data,homeTeam}',
  'awayTeamId',:'away_team','weekIndex',3,'reason','imported-without-time','date','2027-04-17','externalRef','SYN-TBD-1') AS unplaced,
  jsonb_build_object('divisionId',content#>>'{data,division}','teamId',:'away_team','weekIndex',4) AS bye,
  jsonb_build_object('id',:'missing_practice','divisionId',content#>>'{data,division}','teamId',:'away_team','unitId','synthetic-unit-1','reason','no-slot-available') AS missing
 FROM registration_rows WHERE lineage=:'scored_game' \gset
UPDATE registration_rows SET content=jsonb_set(jsonb_set(content,'{data,unplaced}',jsonb_build_array(:'unplaced'::jsonb)),'{data,byes}',jsonb_build_array(:'bye'::jsonb))
 WHERE lineage=:'exceptions';
INSERT INTO registration_rows VALUES(:'practice_exceptions',jsonb_build_object('kind','schedule','season',:'season','data',
 jsonb_build_object('entry','exceptions','scheduleKind','practices','byes','[]'::jsonb,'unplaced',jsonb_build_array(:'missing'::jsonb))));
SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'content',content)) AS portfolio,
 jsonb_agg(jsonb_build_object('lineage',lineage,'base',NULL,'incoming',content)) AS changes,jsonb_object_agg(lineage::text,content) AS original
 FROM registration_rows \gset
SELECT throws_ok(format('SELECT public.desktop_transfer_availability(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'sharing_history' THEN jsonb_set(r,'{content,changes,affectedSeasons,0,id}',to_jsonb(gen_random_uuid())) ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)), '22023','The sharing history names an unknown or repeated season.',
 'sharing history must name existing seasons even when its current grant is valid');
SELECT ok(public.desktop_valid_registry_batch(jsonb_build_array(:'original'::jsonb->:'venue')),'unknown lighting is a valid register value');
SELECT ok(NOT public.desktop_valid_registry_batch(jsonb_build_array(jsonb_set(:'original'::jsonb->:'venue','{data,unlisted}','true'))),
 'unlisted venue metadata cannot enter a transfer');
SELECT throws_ok(format('SELECT public.desktop_transfer_facilities(%L,%L,%L,false)',
  'a1111111-1111-1111-1111-111111111111', :'family',
  (SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'venue' THEN jsonb_set(r,'{content,kind}','"historyShadow"') ELSE r END)
   FROM jsonb_array_elements(:'portfolio'::jsonb) r)), '22023', NULL,
  'a field requires a real facility record for its parent even during preview');
SELECT ok(NOT public.desktop_valid_registry_batch(jsonb_build_array(jsonb_set(:'original'::jsonb->:'part','{effectiveTo}','"2028-02-31"'))),
 'a section retirement must be a real calendar date');
SELECT throws_ok(format('SELECT public.desktop_transfer_availability(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'hist' THEN jsonb_set(r,'{content,changes,after,note}','"manager@example.invalid"') ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)),'22023',NULL,'a closure note is checked inside the historical image as well as on the current record');
SELECT throws_ok(format('SELECT public.desktop_transfer_availability(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'game' THEN jsonb_set(r,'{content,data}',(r#>'{content,data}')||'{"slot_date":"2027-03-14","start_time":"02:15","end_time":"03:30"}') ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)),'22023',NULL,'a nonexistent spring-forward kickoff is refused during preview');
SELECT throws_ok(format('SELECT public.desktop_transfer_availability(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'game' THEN jsonb_set(r,'{content,sharing,seasonIds}',jsonb_build_array(:'season',gen_random_uuid())) ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)),'22023',NULL,'a sharing grant cannot target a season absent from this league');
SELECT throws_ok(format('SELECT public.desktop_transfer_practice_series(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'early_series' THEN jsonb_set(r,'{content,season}',to_jsonb(:'secondseason'::text)) ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)),'22023',NULL,'a practice cannot borrow a team and slot from another season');
SELECT throws_ok(format('SELECT public.desktop_transfer_practice_series(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'early_series' THEN jsonb_set(r,'{content,data,lastDate}','"2027-02-30"') ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)),'22023',NULL,'the series end must be a real date');
SELECT throws_ok(format('SELECT public.desktop_transfer_practice_series(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'practice' THEN jsonb_set(r,'{content,data,valid_from}','"2027-04-01"') ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)),'22023',NULL,'a weekly practice outside the available dates is refused during preview before the destination changes');
SELECT throws_ok(format('SELECT public.desktop_transfer_schedule_reviews(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'review_run' THEN jsonb_set(r,'{content,data,review,assignments,0,unlisted}','true') ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)), '22023',NULL,'the scheduler rejects unlisted details nested inside a saved review');
SELECT throws_ok(format('SELECT public.desktop_transfer_schedule_reviews(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'apply_event' THEN jsonb_set(r,'{content,revision}','53') ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)), '22023',NULL,'the applied history must identify the exact run revision');
SELECT throws_ok(format('SELECT public.desktop_transfer_schedule_reviews(%L,%L,%L,false)','a1111111-1111-1111-1111-111111111111',:'family',(
 SELECT jsonb_agg(CASE WHEN r->>'lineage'=:'score_event' THEN jsonb_set(r,'{content,changes,seasonId}',to_jsonb(:'secondseason'::text)) ELSE r END)
 FROM jsonb_array_elements(:'portfolio'::jsonb) r)), '22023',NULL,'a score history item cannot refer to another season');
SET LOCAL ROLE authenticated;
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'School league','school-league-transfer','America/Los_Angeles') AS dest,
 gen_random_uuid() AS request \gset
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'revision' AS revision \gset
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%s,%L)',:'dest',:'family',:revision,:'changes'),
 '55000',NULL,'the preview identifies when saved results need score entry enabled at the destination');
RESET ROLE;
UPDATE public.organizations SET feature_flags=coalesce(feature_flags,'{}')||'{"score_entry":true}' WHERE id=:'dest';
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'revision' AS revision \gset
SELECT public.desktop_preview_organization_changes(:'dest',:'request',:'family',:revision,:'changes') AS reviewed \gset
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'reviewed'::jsonb->'changes') r WHERE r->>'action'<>'add' OR r->>'blockedReason' IS NOT NULL),
 'every facility and original history entry can be adopted together');
SELECT is((SELECT count(*) FROM public.locations WHERE organization_id=:'dest'),0::bigint,'a preview leaves the register empty');
SELECT public.desktop_apply_organization_changes(:'dest',(:'reviewed'::jsonb->>'previewId')::uuid,:'request','{}') AS saved \gset
SELECT is((:'saved'::jsonb->>'applied')::integer,43,'confirmation includes the whole portfolio');
SELECT ok(EXISTS(SELECT FROM public.game_assignments g JOIN public.current_game_runs r ON r.organization_id=g.organization_id AND r.run_id=g.run_id
 JOIN public.teams h ON h.id=g.home_team_id JOIN public.teams a ON a.id=g.away_team_id JOIN public.game_scores s ON s.game_id=g.id
 WHERE g.organization_id=:'dest' AND h.name='Synthetic Hawks' AND a.name='Synthetic Owls' AND g.published AND g.week_index=2
 AND s.score_home=0 AND s.score_away=2 AND g.start='2027-04-10T17:00Z'::timestamptz),'the current Games and Scores views have the reviewed teams, kickoff and zero score');
SELECT is((SELECT count(*) FROM public.practice_assignments p JOIN public.teams t ON t.id=p.team_id AND t.organization_id=p.organization_id
 JOIN public.practice_slots sl ON sl.id=p.practice_slot_id AND sl.organization_id=p.organization_id WHERE p.organization_id=:'dest'
 AND t.name='Synthetic Hawks' AND p.slot_id=sl.id AND p.field_id=sl.field_id AND p.day_of_week=sl.day_of_week::text),
 2::bigint,'the ordinary hosted practice calendar receives both dated series under the right team and field');
SELECT is((SELECT array_agg(upper(effective_date_range)-1 ORDER BY lower(effective_date_range)) FROM public.practice_assignments
 WHERE organization_id=:'dest'),ARRAY['2027-03-31','2027-04-30']::date[],'both practices keep their inclusive final dates');
SELECT is((SELECT f.name FROM public.fields f JOIN public.locations l ON l.id=f.location_id AND l.organization_id=f.organization_id
 WHERE f.organization_id=:'dest' AND l.name='Meadow' AND f.id<>:'field' AND l.id<>:'venue'),'South','Field Management sees the new linked venue and field');
SELECT is((SELECT equipment FROM public.fields WHERE organization_id=:'dest' AND name='South'),'game','the adopted field carries its game equipment across physical IDs');
SELECT is((SELECT count(*) FROM public.field_subunits WHERE organization_id=:'dest' AND (label<>'Half A' OR effective_to='2028-10-08')),3::bigint,
 'all three sections preserve their identity and individual retirement dates');
SELECT ok((SELECT s.start='2027-04-10T17:00Z' AND u.label='Half A' FROM public.game_slots s JOIN public.field_subunits u ON u.id=s.field_subunit_id
 WHERE s.organization_id=:'dest'),'the normal game slot has the reviewed clock instant and section');
SELECT ok((SELECT count(*) FROM public.practice_slots WHERE organization_id=:'dest' AND capacity=2 AND label IS NULL)=1,'the normal practice registry receives the weekly slot');
SELECT ok((SELECT count(*) FROM public.field_closures WHERE organization_id=:'dest' AND reason='maintenance')=1,'the closure is visible through the ordinary field-closures view');
SELECT public.get_season_availability_exclusions(:'dest',(SELECT id FROM public.season_settings WHERE organization_id=:'dest' AND name='Overlapping spring')) AS exclusions \gset
SELECT ok((:'exclusions'::jsonb->'gameSlots')='[]' AND (:'exclusions'::jsonb->'blackouts')='[]' AND
 (:'exclusions'::jsonb->'practiceSlots')=jsonb_build_array((SELECT id FROM public.practice_slots WHERE organization_id=:'dest')),
 'a second season gets the selected game and organization closure, while the origin-only practice stays out');
SELECT is((SELECT count(*) FROM public.schedule_tbd WHERE organization_id=:'dest' AND kind='game' AND reason='imported-without-time'
 AND game_date='2027-04-17' AND external_ref='SYN-TBD-1' AND week_index=3),1::bigint,'the hosted TIME TBD game retains its date, matching key and week');
SELECT is((SELECT count(*) FROM public.schedule_tbd t JOIN public.teams a ON a.organization_id=t.organization_id AND a.id=t.team_id
 WHERE t.organization_id=:'dest' AND kind='practice' AND missing_count=1 AND a.name='Synthetic Owls'),1::bigint,'the hosted practice shortage is recorded for the original team');
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS snapshot \gset
SELECT is((SELECT jsonb_object_agg(r->>'lineage',r->'content') FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'dest',:'snapshot',NULL,100)->'records') r),
 :'original'::jsonb,'downloading preserves every ID, optional null, field section and authored history entry');
SELECT is(public.desktop_apply_organization_changes(:'dest',(:'reviewed'::jsonb->>'previewId')::uuid,:'request','{}'),:'saved'::jsonb,'redelivery returns the same receipt');
RESET ROLE;
SELECT ok(EXISTS(SELECT FROM public.desktop_game_transfer_runs t WHERE t.organization_id=:'dest'),'the adopted games have a real hosted scheduling run');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'dest','22222222-2222-2222-2222-222222222222','admin');
SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true);
UPDATE public.schedule_tbd SET game_date='2027-04-18' WHERE organization_id=:'dest' AND kind='game';
UPDATE public.scheduler_runs SET metrics='{"iterations":1}' WHERE organization_id=:'dest' AND run_type='game';
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS edited_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'dest',:'edited_snapshot',NULL,100) AS edited_page \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'edited_page'::jsonb->'records') r WHERE r->>'lineage'=:'exceptions'
 AND r#>>'{content,data,unplaced,0,date}'='2027-04-18' AND r#>>'{content,data,unplaced,0,id}'=:'unplaced_game'),
 'a later hosted TIME TBD edit updates the same local fixture in the next download');
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'edited_page'::jsonb->'records') r WHERE r#>>'{content,kind}'='operationReceipt'
 AND r#>>'{content,receipt,outcome,metrics,iterations}'='1'),'a later hosted run edit becomes visible in the ordinary downloaded history');
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'edited_page'::jsonb->'records') r WHERE r#>>'{content,kind}'='fixtureSource'
 AND r#>>'{content,fixture}'=:'scored_game'),'an edited hosted run keeps its link to the original fixture');
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'edited_page'::jsonb->'versions') r WHERE r->>'lineage'=:'exceptions'
 AND r->>'actorId'='22222222-2222-2222-2222-222222222222'),'the changed TIME TBD group identifies the second administrator');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',:'admin',true);
DELETE FROM public.schedule_tbd WHERE organization_id=:'dest' AND kind='game';
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS cleared_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'dest',:'cleared_snapshot',NULL,100) AS cleared_page \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'cleared_page'::jsonb->'records') r WHERE r->>'lineage'=:'exceptions'
 AND r#>'{content,data,unplaced}'='[]' AND r#>'{content,data,byes}'=(:'original'::jsonb->:'exceptions'#>'{data,byes}')
 AND EXISTS(SELECT FROM jsonb_array_elements(:'cleared_page'::jsonb->'versions') v WHERE v->>'lineage'=:'exceptions'
 AND v->>'actorId'=:'admin' AND (v->>'revision')::bigint>(SELECT (prior->>'revision')::bigint
 FROM jsonb_array_elements(:'edited_page'::jsonb->'versions') prior WHERE prior->>'lineage'=:'exceptions'))),
 'resolving the final unplaced game preserves its group and byes and attributes the newer revision to the resolving administrator');
RESET ROLE;
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_facility_null_fields'::regclass)
 AND NOT has_table_privilege('authenticated','public.desktop_facility_null_fields','SELECT,INSERT,DELETE,UPDATE'),'registry metadata stays private');
-- Save a later review through the same RPC and payload shapes used by the hosted game editor.
SELECT g.id AS shared_game,g.season_settings_id AS shared_season,g.home_team_id AS home_host,
 jsonb_build_object('division',g.division,'weekIndex',g.week_index,'slotId',g.game_slot_id,'fieldId',g.field_id,
  'start',to_char(g.start AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'end',to_char(g."end" AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),
  'homeTeamId',g.home_team_id,'awayTeamId',g.away_team_id,'source','manual') AS host_row
 FROM public.game_assignments g WHERE g.organization_id=:'dest' \gset
SELECT gen_random_uuid() host_run,
 jsonb_build_object('summary',jsonb_build_object('totalGames',1,'scheduledRate',1,'unscheduledMatchups',0,'teamsWithByes',1),
 'assignments',jsonb_build_array(:'host_row'::jsonb),'byes',jsonb_build_array(jsonb_build_object('weekIndex',3,'division',:'host_row'::jsonb->'division','teamId',:'home_host')),
 'unscheduled','[]'::jsonb,'sharedSlotUsage','[]'::jsonb,'warnings','[]'::jsonb) actual_review \gset
SET LOCAL ROLE authenticated;
SELECT public.persist_game_schedule(jsonb_build_object('id',:'host_run','organization_id',:'dest','season_settings_id',:'shared_season','run_type','game','completed_at',clock_timestamp(),
 'parameters',jsonb_build_object('organizationId',:'dest','teamCount',2,'practiceOnlyTeamCount',0,'slotCount',1,'generationMode','round-robin'),
 'metrics','{}'::jsonb,'results',:'actual_review'::jsonb),jsonb_build_array(:'host_row'::jsonb||jsonb_build_object('id',:'shared_game')));
SELECT public.desktop_begin_organization_snapshot(:'dest')->>'snapshotId' AS ordinary_snapshot \gset
SELECT public.desktop_read_organization_snapshot(:'dest',:'ordinary_snapshot',NULL,100) AS ordinary_page \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'ordinary_page'::jsonb->'records') r WHERE r->>'lineage'=:'host_run'
 AND r#>>'{content,receipt,outcome,parameters,organizationId}'=:'family' AND r#>>'{content,receipt,outcome,gameReview,assignments,0,slotId}'=:'game'
 AND r#>>'{content,receipt,outcome,gameReview,byes,0,teamId}'=(:'original'::jsonb->:'scored_game'#>>'{data,homeTeam}')
 AND r#>'{content,receipt,outcome,gameReview,summary}'=(:'actual_review'::jsonb->'summary')),
 'a game saved in the hosted editor downloads its actual assignments, bye, statistics and portable organization and slot IDs');
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'ordinary_page'::jsonb->'records') r WHERE r->>'lineage'=:'exceptions'
 AND r#>'{content,data,byes}'=jsonb_build_array(jsonb_build_object('weekIndex',3,'teamId',(:'original'::jsonb->:'scored_game'#>'{data,homeTeam}'),
 'divisionId',(:'original'::jsonb->:'scored_game'#>'{data,division}')))),
 'the offline season calendar uses the current hosted bye and removes the superseded local bye');
RESET ROLE;
-- The web editor supplies a client completion time. Older Edge versions recorded their own start.
SELECT jsonb_build_object('type','unscheduled-matchups','message','1 matchup(s) could not be scheduled (no-slot-available: 1).',
  'details',jsonb_build_object('breakdown',jsonb_build_object('no-slot-available',1),'divisionBreakdown',jsonb_build_object('U10',1))) warning \gset
SELECT to_jsonb(r)||jsonb_build_object('started_at','2027-04-01T01:00:01Z','completed_at','2027-04-01T01:00:00Z',
  'metrics',r.metrics||'{"terminationReason":"deterministic-round-robin"}',
  'results',jsonb_set(r.results-'unscheduled','{summary,unscheduledMatchups}','1')||jsonb_build_object('warnings',jsonb_build_array(:'warning'::jsonb))) review_with_warning
  FROM public.scheduler_runs r WHERE r.id=:'host_run' \gset
SELECT public.desktop_run_receipt(jsonb_populate_record(NULL::public.scheduler_runs,:'review_with_warning'::jsonb)) AS historic_warning \gset
SELECT ok(:'historic_warning'::jsonb#>'{receipt,outcome,gameReview,warnings,0}'=:'warning'::jsonb AND
  :'historic_warning'::jsonb#>>'{receipt,outcome,gameReview,metricTerminationReason}'='deterministic-round-robin' AND
  (:'historic_warning'::jsonb#>>'{receipt,outcome,startedAt}')::timestamptz='2027-04-01T01:00:01Z' AND
  (:'historic_warning'::jsonb#>>'{receipt,completedAt}')::timestamptz='2027-04-01T01:00:00Z','the original client and Edge clocks, warning breakdown and stop reason travel intact');
SELECT ok(public.desktop_run_receipt(jsonb_populate_record(NULL::public.scheduler_runs,jsonb_set(:'review_with_warning'::jsonb,
  '{results,warnings,0,message}','"Unrecognized message"'::jsonb))) IS NULL,
  'an unrecognized warning description cannot stand in for the recorded counts');
-- Reuse the saved hosted run and the portable lineup for an unplaced game entered after download.
SELECT public.desktop_run_receipt(r) AS source_receipt FROM public.scheduler_runs r WHERE id=:'host_run' \gset
SELECT :'original'::jsonb||jsonb_build_object(:'host_run',:'source_receipt'::jsonb) AS with_run,
  jsonb_build_object('unplaced',jsonb_build_array(:'unplaced'::jsonb||jsonb_build_object('origin',
    jsonb_build_object('runId',:'host_run','divisionLabel','U10'))),'byes','[]'::jsonb,'scheduleKind','games') AS shortage,
  (SELECT jsonb_object_agg(lineage::text,local_id::text) FROM public.desktop_record_lineages WHERE organization_id=:'dest')
     ||jsonb_build_object(:'host_run',:'host_run') AS local_ids \gset
SELECT lives_ok(format('SELECT public.desktop_check_schedule_frame(%L,%L,%L,%L)',:'shortage','games',:'season',:'with_run'),
 'the original hosted scheduling run can accompany its pending game');
SELECT throws_ok(format('SELECT public.desktop_check_schedule_frame(%L,%L,%L,%L)',:'shortage','games',:'season',:'original'),
 '22023',NULL,'preview refuses a missing original scheduling run');
SELECT throws_ok(format('SELECT public.desktop_check_schedule_frame(%L,%L,%L,%L)',:'shortage','games',:'season',
 jsonb_set(:'with_run'::jsonb,ARRAY[:'host_run','season'],to_jsonb(:'secondseason'::text))),
 '22023',NULL,'a run belonging to another season cannot provide this fixture origin');
SELECT throws_ok(format('SELECT public.desktop_transfer_tbd(%L,%L,%L,%L,true)',:'dest',:'shared_season',:'shortage',
 (:'local_ids'::jsonb)-:'host_run'),'22023',NULL,'a destination that lacks the original run refuses the unmatched game before inserting it');
SELECT public.desktop_transfer_tbd(:'dest',:'shared_season',:'shortage',:'local_ids',true);
SELECT ok(EXISTS(SELECT FROM public.schedule_tbd t CROSS JOIN LATERAL public.desktop_tbd_items(:'dest') x
 WHERE x.host_id=t.id AND t.organization_id=:'dest' AND t.run_id=:'host_run' AND t.detail='{"division":"U10"}'
 AND x.item=(:'shortage'::jsonb#>'{unplaced,0}')),'the destination calendar keeps the genuine run, division and portable fixture ID on the next download');
SELECT ok(public.desktop_valid_tbd_detail('practice','{"target":2,"held":1}')
 AND NOT public.desktop_valid_tbd_detail('practice','{"target":1,"held":2}')
 AND NOT public.desktop_valid_tbd_detail('practice','{"target":2,"held":1,"notes":"unexpected"}'),
 'practice shortfalls accept a recorded weekly target and held count only when the counts agree');
SELECT * FROM finish();
ROLLBACK;
