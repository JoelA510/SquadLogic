BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
\set squadlogic_registration_portfolio_include 1
\ir _desktop_registration_portfolio.sql
SELECT plan(27);
\set admin '11111111-1111-1111-1111-111111111111'
\set family '4b111111-0000-4000-9000-000000000001'
\set season '4b111111-0000-4000-9000-000000000002'
\set division '4b111111-0000-4000-9000-000000000003'
UPDATE registration_rows SET content=jsonb_set(content,'{lifecycle,status}','"draft"') WHERE lineage=:'season';
UPDATE registration_rows SET content=jsonb_set(content,'{diagnostics,playUp}',jsonb_build_array(jsonb_build_object(
  'playerId',content#>>'{snapshot,0,playerIds,1}','name','Synthetic Forward','kind','play-up','requested',false,'heldSeat',false,
  'ageExceptionApplied',true,'registeredDivision',content->>'division','playedDivision',content->>'division')))
  WHERE content->>'kind'='rosterRun';
SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'base',null,'incoming',content)) AS adoption FROM registration_rows \gset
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
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Division identity league','player-age-exception-spec','America/Los_Angeles') AS dest,
 gen_random_uuid() AS adopt_op \gset
SELECT pg_temp.frame(:'dest') AS empty_frame \gset
SELECT pg_temp.review(:'dest',:'family',:'empty_frame',:'adopt_op',:'adoption') AS adopt_review \gset
SELECT public.desktop_apply_organization_changes(:'dest',(:'adopt_review'::jsonb->>'previewId')::uuid,:'adopt_op','{}') AS adopted \gset


\set player '4b111111-0000-4000-9000-000000000004'
SELECT pg_temp.frame(:'dest') AS initial,gen_random_uuid() AS grant_op,gen_random_uuid() AS history \gset
SELECT is(pg_temp.held(:'dest',:'initial','4b111111-0000-4000-9000-000000000009')#>'{diagnostics,playUp,0,ageExceptionApplied}','true'::jsonb,'shared roster review retains the seasonal age exception explanation');
SELECT pg_temp.held(:'dest',:'initial',:'player') AS baseline \gset
SELECT ok(NOT (:'baseline'::jsonb?'ageExceptionDivision'),'older players have no exception');
SELECT :'baseline'::jsonb||jsonb_build_object('ageExceptionDivision',:'division') AS included \gset
SELECT jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',50,'occurred','2027-02-05T08:00:00Z','action','setPlayerAgeException',
 'changes',jsonb_build_object('seasonId',:'season','divisionId',:'division','playerId',:'player','before',false,'after',true)) AS event \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'player','base',:'baseline'::jsonb,'incoming',:'included'::jsonb),
 jsonb_build_object('lineage',:'history','base',null,'incoming',:'event'::jsonb)) AS changes \gset
SELECT pg_temp.review(:'dest',:'family',:'initial',gen_random_uuid(),jsonb_build_array(:'changes'::jsonb->1)) AS history_only \gset
SELECT ok(pg_temp.verdict(:'history_only',:'history') NOT IN ('add','MISSING CHANGE'),'a historical grant alone cannot describe an exception that was never applied');
SELECT gen_random_uuid() AS removed_event,gen_random_uuid() AS restored_event \gset
SELECT :'changes'::jsonb||jsonb_build_array(
 jsonb_build_object('lineage',:'removed_event','base',null,'incoming',jsonb_set(:'event'::jsonb,'{revision}','51')||jsonb_build_object('changes',(:'event'::jsonb->'changes')||'{"before":true,"after":false}')),
 jsonb_build_object('lineage',:'restored_event','base',null,'incoming',jsonb_set(:'event'::jsonb,'{revision}','52'))) AS chain \gset
SELECT pg_temp.review(:'dest',:'family',:'initial',gen_random_uuid(),:'chain') AS ordered \gset
SELECT ok((SELECT count(*)=4 FROM jsonb_array_elements(:'ordered'::jsonb->'changes') c WHERE c->>'blockedReason' IS NULL),'a grant, removal, and second grant can travel in the same review');
SELECT pg_temp.review(:'dest',:'family',:'initial',gen_random_uuid(),(:'chain'::jsonb)-2) AS incomplete \gset
SELECT ok(pg_temp.verdict(:'incomplete',:'restored_event') NOT IN ('add','MISSING CHANGE'),'two consecutive grants without a removal are held for review');
SELECT pg_temp.review(:'dest',:'family',:'initial',:'grant_op',:'changes') AS checked \gset
SELECT is(pg_temp.verdict(:'checked',:'player'),'update','a registered player has an editable exception');
SELECT is(pg_temp.verdict(:'checked',:'history'),'add','a dated player-specific history entry is reviewed');
SELECT public.desktop_apply_organization_changes(:'dest',(:'checked'::jsonb->>'previewId')::uuid,:'grant_op','{}') AS grant_receipt \gset
SELECT is((:'grant_receipt'::jsonb->>'applied')::int,2,'the player exception and its history are accepted together');
SELECT pg_temp.frame(:'dest') AS granted \gset
SELECT is(pg_temp.held(:'dest',:'granted',:'player'),:'included'::jsonb,'another device receives the same division exception');
SELECT is(pg_temp.held(:'dest',:'granted',:'history'),:'event'::jsonb,'another device sees who made the exception and which season it applies to');
SELECT public.desktop_create_transfer_destination(gen_random_uuid(),'Independent exception league','independent-age-exception','America/Los_Angeles') AS other_org, gen_random_uuid() AS other_op \gset
SELECT pg_temp.frame(:'other_org') AS empty_copy \gset
SELECT jsonb_agg(CASE WHEN entry->>'lineage'=:'player' THEN jsonb_set(entry,'{incoming}',:'included') ELSE entry END)
  ||jsonb_build_array(jsonb_build_object('lineage',:'history','base',null,'incoming',:'event'::jsonb)) AS complete_copy
 FROM jsonb_array_elements(:'adoption') entry \gset
SELECT pg_temp.review(:'other_org',:'family',:'empty_copy',:'other_op',:'complete_copy') AS copy_review \gset
SELECT public.desktop_apply_organization_changes(:'other_org',(:'copy_review'::jsonb->>'previewId')::uuid,:'other_op','{}') AS copy_saved \gset
SELECT is((:'copy_saved'::jsonb->>'applied')::int,jsonb_array_length(:'complete_copy'::jsonb),'a new organization can adopt the complete league with an age exception');
SELECT pg_temp.frame(:'other_org') AS copied \gset
SELECT is(pg_temp.held(:'other_org',:'copied',:'player'),:'included'::jsonb,'the copied player has the same portable exception');
SELECT is(pg_temp.held(:'other_org',:'copied',:'history'),:'event'::jsonb,'the second organization receives the matching event');
SELECT p.id AS copied_player, p.season_settings_id AS copied_season, p.division_id AS copied_division FROM public.players p
 WHERE p.organization_id=:'other_org' AND p.age_exception \gset
SELECT public.admin_set_player_age_exception(:'other_org',:'copied_season',:'copied_player',:'copied_division',true);
SELECT pg_temp.frame(:'other_org') AS after_noop \gset
SELECT is(pg_temp.held(:'other_org',:'after_noop',:'player')->>'modifiedBy',:'included'::jsonb->>'modifiedBy','saving the same exception preserves its original editor');
SELECT public.admin_set_player_age_exception(:'other_org',:'copied_season',:'copied_player',:'copied_division',false);
SELECT pg_temp.frame(:'other_org') AS web_edited \gset
SELECT is(pg_temp.held(:'other_org',:'web_edited',:'player')->>'modifiedBy',:'admin','the next download credits the administrator who changed the exception');
SELECT ok((pg_temp.held(:'other_org',:'web_edited',:'player')->>'modifiedAt')::timestamptz >= transaction_timestamp(),'the edit carries the new modification time');
SELECT p.id AS target, p.season_settings_id AS s, p.division_id AS d FROM public.players p
 JOIN public.divisions d ON d.organization_id=p.organization_id AND p.division_id=d.id WHERE p.organization_id=:'dest' AND p.age_exception \gset
SELECT throws_ok(format('SELECT public.admin_set_player_age_exception(%L,%L,%L,%L,false)',:'dest',gen_random_uuid(),:'target',:'d'),'22023',NULL,'a different season cannot remove the exception');
SELECT throws_ok(format('SELECT public.admin_set_player_age_exception(%L,%L,%L,%L,false)',:'dest',:'s',:'target',gen_random_uuid()),'22023',NULL,'the same name in another division is not a match');
SAVEPOINT frozen_season;
RESET ROLE;
UPDATE public.season_settings SET status='completed' WHERE id=:'s';
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_set_player_age_exception(%L,%L,%L,%L,false)',:'dest',:'s',:'target',:'d'),'22023',NULL,'the completed season retains its historical exception');
ROLLBACK TO frozen_season;
SAVEPOINT outside_admin;
SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true);
SELECT throws_ok(format('SELECT public.admin_set_player_age_exception(%L,%L,%L,%L,false)',:'dest',:'s',:'target',:'d'),'42501',NULL,'a nonmember cannot change the exception');
ROLLBACK TO outside_admin;
SELECT ok((SELECT age_exception FROM public.players WHERE id=:'target'),'both rejected changes preserve the granted player');
SELECT is(public.admin_set_player_age_exception(:'dest',:'s',:'target',:'d',false),false,'an administrator can remove the exception');
SELECT pg_temp.frame(:'dest') AS removed \gset
SELECT ok(NOT (pg_temp.held(:'dest',:'removed',:'player')?'ageExceptionDivision'),'the subsequent download removes the exception');
SELECT ok(NOT EXISTS(SELECT FROM public.players WHERE organization_id=:'dest' AND age_exception),'no other player was granted an exception');
-- A reviewed player update competes with the shared registrar's newer rating.
SELECT public.admin_update_player(:'target','{"rating":2}');
SELECT pg_temp.frame(:'dest') AS online_changed \gset
SELECT gen_random_uuid() AS race,gen_random_uuid() AS rejected_event \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'player','base',:'baseline'::jsonb,'incoming',jsonb_set(:'included'::jsonb,'{rating}','3')),
  jsonb_build_object('lineage',:'rejected_event','base',null,'incoming',jsonb_set(:'event'::jsonb,'{revision}','62'))) AS race_changes \gset
SELECT pg_temp.review(:'dest',:'family',:'online_changed',:'race',:'race_changes') AS raced \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'raced'::jsonb->'changes') d WHERE d->>'id'=:'player' AND (d->>'conflict')::boolean AND d->>'blockedReason' IS NULL),'a competing player change is visible to the reviewing registrar');
SELECT public.desktop_apply_organization_changes(:'dest',(:'raced'::jsonb->>'previewId')::uuid,:'race','{}') AS race_kept \gset
SELECT pg_temp.frame(:'dest') AS after_race \gset
SELECT ok((:'race_kept'::jsonb->>'kept')::int=2 AND (SELECT rating=2 AND NOT age_exception FROM public.players WHERE id=:'target') AND pg_temp.held(:'dest',:'after_race',:'rejected_event') IS NULL,'keeping the online player also keeps the unaccepted exception out of history');
SELECT gen_random_uuid() AS accept_op \gset
SELECT pg_temp.review(:'dest',:'family',:'after_race',:'accept_op',:'race_changes') AS accept_review \gset
SELECT public.desktop_apply_organization_changes(:'dest',(:'accept_review'::jsonb->>'previewId')::uuid,:'accept_op',ARRAY[:'player'::uuid]) AS accepted \gset
SELECT pg_temp.frame(:'dest') AS after_accept \gset
SELECT ok((:'accepted'::jsonb->>'applied')::int=2 AND (SELECT rating=3 AND age_exception FROM public.players WHERE id=:'target') AND pg_temp.held(:'dest',:'after_accept',:'rejected_event') IS NOT NULL,'explicit overwrite applies the two reviewed values and their history');
SELECT * FROM finish();
ROLLBACK;
