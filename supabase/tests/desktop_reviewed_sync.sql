BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(44);
\set org 'c8888888-1111-4888-8888-111111111120'
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
\set season 'c8888888-1111-4888-8888-000000000011'
\set division 'c8888888-1111-4888-8888-000000000012'
\set team 'c8888888-1111-4888-8888-000000000013'
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Shared league','desktop-shared-sample');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
INSERT INTO public.season_settings(id,organization_id,name,season_year,status) VALUES(:'season',:'org','Autumn',2026,'active');
INSERT INTO public.divisions(id,organization_id,season_settings_id,name) VALUES(:'division',:'org',:'season','U10');
INSERT INTO public.teams(id,organization_id,division_id,name) VALUES(:'team',:'org',:'division','West');
SELECT is(public.desktop_merge_fields('{"staff":{"lead":"A","assistant":"B"}}','{"staff":{"lead":"C","assistant":"B"}}','{"staff":{"lead":"A","assistant":"D"}}')->'value',
    '{"staff":{"lead":"C","assistant":"D"}}'::jsonb,'disjoint nested changes preserve both editors');
SELECT ok((public.desktop_merge_fields('{"players":[1]}','{"players":[2]}','{"players":[3]}')->>'conflict')::boolean,'competing roster assignments require a decision');
SELECT ok(public.desktop_merge_fields('{"value":null}','{"value":0}','{}')->'fields'->0->'incomingPresent'='false','review distinguishes a removal from a selected null');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SET LOCAL ROLE authenticated;
SELECT gen_random_uuid() AS create_op \gset
SELECT public.desktop_create_transfer_destination(:'create_op','River destination','river-desktop','America/Los_Angeles') AS dest \gset
SELECT is(public.desktop_create_transfer_destination(:'create_op','River destination','river-desktop','America/Los_Angeles')::text,:'dest','retrying creation returns the same organization');
SELECT ok((public.desktop_begin_organization_snapshot(:'dest')->>'canAdoptFamily')::boolean,'a destination created from ordinary signed-in onboarding can receive a local family');
SELECT is((SELECT count(*)::int FROM public.season_settings WHERE organization_id=:'dest'),0,'desktop-origin onboarding does not create a placeholder season');
SELECT throws_ok(format('SELECT public.desktop_create_transfer_destination(%L,%L,%L,%L)',:'create_op','Other','other-river','UTC'),'22023',NULL,'retrying a changed destination requires a new request');
SELECT gen_random_uuid() AS family,gen_random_uuid() AS first_season,gen_random_uuid() AS creation_record,gen_random_uuid() AS local_profile,gen_random_uuid() AS adopt_op \gset
SELECT jsonb_build_object('kind','league','name','Local league','activeSeason',:'first_season') AS l_record,
 jsonb_build_object('kind','season','name','Fall','league',:'family','year',2026,'lifecycle',
 '{"status":"draft","inferred":true,"cutoffMode":"school_year_aug_jul","cutoffDay":null,"cutoffMonth":null}'::jsonb) AS s_record,
 jsonb_build_object('kind','history','action','createLeague','league',:'family','actor',:'local_profile','revision',0,'occurred','2026-09-01T12:00:00Z',
 'changes',jsonb_build_object('before',NULL,'after',jsonb_build_object('id',:'family','name','Local league','seasonId',:'first_season',
 'seasonName','Fall','seasonYear',2026,'revision',0,'ageCutoffMode','school_year_aug_jul','ageCutoffDay',NULL,'ageCutoffMonth',NULL,
 'status','draft','statusInferred',true,'timeZone',NULL,'startDate',NULL,'endDate',NULL))) AS origin_record \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'creation_record','base',NULL,'incoming',:'origin_record'::jsonb),
 jsonb_build_object('lineage',:'first_season','base',NULL,'incoming',:'s_record'::jsonb),
 jsonb_build_object('lineage',:'family','base',NULL,'incoming',:'l_record'::jsonb)) AS fresh_changes,
 public.desktop_begin_organization_snapshot(:'dest')->>'revision' AS destination_revision \gset
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'dest',:'family',:destination_revision,
 :'fresh_changes'::jsonb-1),'22023',NULL,'a partial family cannot be adopted without its selected season');
SELECT public.desktop_preview_organization_changes(:'dest',:'adopt_op',:'family',:destination_revision,:'fresh_changes') AS adopt_preview \gset
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'adopt_preview'::jsonb->'changes') c WHERE c->>'action'<>'add' OR c->>'blockedReason' IS NOT NULL),
 'league, original season and its original offline creation appear as additions in preview');
SELECT is((SELECT count(*)::int FROM public.season_settings WHERE organization_id=:'dest'),0,'preview creates no ordinary season');
SELECT public.desktop_apply_organization_changes(:'dest',(:'adopt_preview'::jsonb->>'previewId')::uuid,:'adopt_op','{}') AS adoption \gset
SELECT is((SELECT count(*)::int FROM public.season_settings WHERE organization_id=:'dest' AND id<>:'first_season' AND name='Fall' AND status='draft'),1,
 'adoption writes the ordinary hosted season with an independent destination primary key');
SELECT public.desktop_begin_organization_snapshot(:'dest') AS adopted_snapshot \gset
SELECT is(:'adopted_snapshot'::jsonb->>'familyId',:'family','the reviewed destination records the independent league family');
SELECT is((SELECT jsonb_object_agg(r->>'lineage',r->'content') FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'dest',(:'adopted_snapshot'::jsonb->>'snapshotId')::uuid)->'records') r),
 jsonb_build_object(:'family',:'l_record'::jsonb,:'first_season',:'s_record'::jsonb,:'creation_record',:'origin_record'::jsonb),'a fresh download reproduces every lineage and value including inferred status and original actor');
SELECT is(public.desktop_apply_organization_changes(:'dest',(:'adopt_preview'::jsonb->>'previewId')::uuid,:'adopt_op','{}'),:'adoption'::jsonb,'retrying a confirmed family transfer returns its original acknowledgement');
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),gen_random_uuid(),%L,%L)',:'dest',:'adopted_snapshot'::jsonb->>'revision',:'fresh_changes'),
 '22023',NULL,'a second independent family cannot take over a populated destination');
SELECT public.desktop_begin_organization_snapshot(:'org') AS seed \gset
SELECT (SELECT r->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'seed'::jsonb->>'snapshotId')::uuid)->'records') r WHERE r->>'lineage'=:'team') AS original \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'team','base',:'original'::jsonb,'incoming',:'original'::jsonb||'{"name":"Offline West"}')) AS edits \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_team(:'team','{"name":"Shared West"}');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_begin_organization_snapshot(:'org')->>'revision' AS first_rev,gen_random_uuid() AS op \gset
SELECT public.desktop_preview_organization_changes(:'org',:'op',:'org',:first_rev,:'edits') AS first_look \gset
SELECT :'first_look'::jsonb->>'previewId' AS first_id \gset
SELECT ok((:'first_look'::jsonb#>>'{changes,0,conflict}')::boolean,'two editors changing the same field receive a conflict');
SELECT is(:'first_look'::jsonb#>>'{changes,0,previousActor}','Bob Admin-B','the destination editor comes from the authenticated hosted writer');
SELECT is(:'first_look'::jsonb#>>'{changes,0,fields,0,before}','Shared West','the actual overwritten value is visible');
SELECT is(public.desktop_preview_organization_changes(:'org',:'op',:'org',:first_rev,:'edits'),:'first_look'::jsonb,'retry after a lost preview returns the same review');
SELECT is(public.desktop_apply_organization_changes(:'org',:'first_id',:'op','{}')->>'kept','1','keeping the destination requires no override');
SELECT is((SELECT name FROM public.teams WHERE id=:'team'),'Shared West','keeping the destination left the hosted roster alone');
SELECT gen_random_uuid() AS again \gset
SELECT public.desktop_preview_organization_changes(:'org',:'again',:'org',:first_rev,:'edits')->>'previewId' AS second_id \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_team(:'team','{"name":"Edited during review"}');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT throws_ok(format('SELECT public.desktop_apply_organization_changes(%L,%L,%L,ARRAY[%L::uuid])',:'org',:'second_id',:'again',:'team'),'40001',NULL,'an intervening edit invalidates the earlier decision');
SELECT is(public.desktop_cancel_organization_changes(:'org',:'second_id',:'again')->>'status','canceled','the stale review can be discarded');
SELECT public.desktop_begin_organization_snapshot(:'org')->>'revision' AS fresh_rev,gen_random_uuid() AS final_op \gset
SELECT public.desktop_preview_organization_changes(:'org',:'final_op',:'org',:fresh_rev,:'edits')->>'previewId' AS final_id \gset
SELECT public.desktop_apply_organization_changes(:'org',:'final_id',:'final_op',ARRAY[:'team'::uuid]) AS receipt \gset
SELECT is((SELECT name FROM public.teams WHERE id=:'team'),'Offline West','deliberately overriding updates the ordinary hosted team');
SELECT is(:'receipt'::jsonb#>>'{acknowledged,0,content,name}','Offline West','the receipt contains the exact canonical team');
SELECT is(public.desktop_apply_organization_changes(:'org',:'final_id',:'final_op',ARRAY[:'team'::uuid]),:'receipt'::jsonb,'a lost acknowledgement can be replayed without applying again');
SELECT throws_ok(format('SELECT public.desktop_apply_organization_changes(%L,%L,%L,''{}'')',:'org',:'final_id',:'final_op'),'22023',NULL,'a retry cannot silently change the override');
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT throws_ok(format('SELECT public.desktop_apply_organization_changes(%L,%L,%L,''{}'')',:'org',:'final_id',:'final_op'),'P0002',NULL,'an admin cannot confirm another actor’s operation');
RESET ROLE;
SELECT ok(EXISTS(SELECT FROM public.league_record_versions WHERE organization_id=:'org' AND record_id=:'team' AND actor_id=:'alice' AND source='sync'
    AND previous_value->>'name'='Edited during review' AND current_value->>'name'='Offline West'),'version history retains the authenticated overwrite and the displaced value');
SELECT is((SELECT count(*)::integer FROM public.audit_log WHERE organization_id=:'org' AND action='league.sync_applied'),2,'only the accepted keep and override generated sync audit receipts');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT gen_random_uuid() AS source_profile,gen_random_uuid() AS h_id,gen_random_uuid() AS h_op \gset
SELECT public.desktop_begin_organization_snapshot(:'org') AS hs \gset
SELECT (SELECT r->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'hs'::jsonb->>'snapshotId')::uuid)->'records') r WHERE r->>'lineage'=:'team') AS current_team \gset
SELECT jsonb_build_object('kind','history','action','changeTeam','league',:'org','actor',:'source_profile','revision',4,'occurred','2026-10-01T01:02:03Z',
  'changes',jsonb_build_object('seasonId',:'season','divisionId',:'division','entityId',:'team','action','team.renamed',
    'before',jsonb_build_object('name','Offline West','locked',false),'after',jsonb_build_object('name','Lakeside','locked',false))) AS h \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'team','base',:'current_team'::jsonb,'incoming',:'current_team'::jsonb||'{"name":"Lakeside"}'),
    jsonb_build_object('lineage',:'h_id','base',null,'incoming',:'h'::jsonb)) AS h_batch \gset
SELECT public.desktop_preview_organization_changes(:'org',:'h_op',:'org',(:'hs'::jsonb->>'revision')::bigint,:'h_batch') AS h_preview \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'h_preview'::jsonb->'changes') r WHERE r->>'blockedReason' IS NULL),2,'a team rename and its original desktop history both appear in review');
SELECT public.desktop_apply_organization_changes(:'org',(:'h_preview'::jsonb->>'previewId')::uuid,:'h_op','{}') AS h_receipt \gset
SELECT is(jsonb_array_length(:'h_receipt'::jsonb->'acknowledged'),2,'the actual rename and original history commit together');
SELECT public.desktop_begin_organization_snapshot(:'org') AS h_after \gset
SELECT public.desktop_read_organization_snapshot(:'org',(:'h_after'::jsonb->>'snapshotId')::uuid,NULL,100) AS h_page \gset
SELECT is((SELECT r->'content' FROM jsonb_array_elements(:'h_page'::jsonb->'records') r WHERE r->>'lineage'=:'h_id'),:'h'::jsonb,'the next download restores the exact desktop evidence');
SELECT is((SELECT r->>'name' FROM jsonb_array_elements(:'h_page'::jsonb->'actors') r WHERE r->>'id'=:'source_profile'),'Imported desktop profile','an offline author has a separate label from the organization signer');
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'org',(:'h_after'::jsonb->>'revision')::bigint,
    jsonb_build_array(jsonb_build_object('lineage',:'h_id','base',:'h'::jsonb,'incoming',NULL))) AS h_delete \gset
SELECT ok(:'h_delete'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'imported history cannot be overwritten or deleted');
SELECT throws_ok(format('SELECT public.desktop_preview_organization_changes(%L,gen_random_uuid(),%L,%L,%L)',:'org',:'org',:'h_after'::jsonb->>'revision',
  jsonb_build_array(jsonb_build_object('lineage',gen_random_uuid(),'base',NULL,'incoming',:'h'::jsonb||'{"extra":"unexpected"}'))),'0A000',NULL,'only allowlisted evidence can enter organization snapshots');
RESET ROLE;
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
SELECT public.desktop_begin_organization_snapshot(:'org') AS game_snap \gset
SELECT public.desktop_read_organization_snapshot(:'org',(:'game_snap'::jsonb->>'snapshotId')::uuid) AS game_page \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'game_page'::jsonb->'records') r WHERE r->>'lineage'=:'game_run' AND
   r#>>'{content,receipt,outcome,scope}'='game' AND r#>>'{content,receipt,actor}'=:'alice') AND EXISTS(
   SELECT FROM jsonb_array_elements(:'game_page'::jsonb->'records') r WHERE r#>>'{content,kind}'='fixtureSource' AND
   r#>>'{content,fixture}'=:'game' AND r#>>'{content,run}'=:'game_run'),'the game download carries its authenticated scheduler record and fixture provenance');
SELECT (SELECT r->'content' FROM jsonb_array_elements(:'game_page'::jsonb->'records') r WHERE r->>'lineage'=:'game') AS game_base,
 gen_random_uuid() AS score_history,gen_random_uuid() AS score_op \gset
SELECT jsonb_build_object('kind','history','action','changeSchedule.scoreGame','league',:'org','actor',:'local_profile','revision',2,'occurred','2026-09-05T19:00:00Z',
 'changes',jsonb_build_object('seasonId',:'season','id',:'game','before',NULL,'after','{"homeScore":0,"awayScore":2}'::jsonb)) AS score_h \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'game','base',:'game_base'::jsonb,'incoming',jsonb_set(:'game_base','{data,score}','{"homeScore":0,"awayScore":2}')),
 jsonb_build_object('lineage',:'score_history','base',NULL,'incoming',:'score_h'::jsonb)) AS result_and_history \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.update_game_score(:'org',:'game',1::smallint,2::smallint);
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_begin_organization_snapshot(:'org')->>'revision' AS game_rev \gset
SELECT public.desktop_preview_organization_changes(:'org',:'score_op',:'org',:game_rev,:'result_and_history') AS score_preview \gset
SELECT ok((:'score_preview'::jsonb#>>'{changes,0,conflict}')::boolean AND :'score_preview'::jsonb#>>'{changes,0,previousActor}'='Bob Admin-B','review names the other scorekeeper and requires a decision on the entire result');
SELECT is(:'score_preview'::jsonb#>'{changes,0,fields,0,before}','{"homeScore":1,"awayScore":2}'::jsonb,'the two sides of the prior result appear together');
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'score_preview'::jsonb->'changes') c WHERE c->>'blockedReason' IS NOT NULL),'the typed result and original desktop scoring history can be confirmed together');
SELECT public.desktop_apply_organization_changes(:'org',(:'score_preview'::jsonb->>'previewId')::uuid,:'score_op',ARRAY[:'game'::uuid]) AS score_receipt \gset
SELECT is((SELECT jsonb_build_array(score_home,score_away) FROM public.game_scores WHERE organization_id=:'org' AND game_id=:'game'),'[0,2]'::jsonb,'confirmed offline result changes the ordinary hosted score on the published game');
SELECT is(jsonb_array_length(:'score_receipt'::jsonb->'acknowledged'),2,'score and history are acknowledged together');
SELECT public.desktop_begin_organization_snapshot(:'org')->>'snapshotId' AS score_snapshot \gset
SELECT is((SELECT r->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',:'score_snapshot')->'records') r WHERE r->>'lineage'=:'score_history'),
 :'score_h'::jsonb,'a second copy gets the original offline author and exact score history');
RESET ROLE;
UPDATE public.scheduler_runs SET results='{"unsupportedEvidence":true}' WHERE organization_id=:'org' AND id=:'game_run';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.desktop_begin_organization_snapshot(%L)',:'org'),'0A000',NULL,'a run with unrepresented evidence refuses the complete download');
SELECT * FROM finish();
ROLLBACK;
