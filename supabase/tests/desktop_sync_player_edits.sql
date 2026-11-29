BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(15);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() AS org,gen_random_uuid() AS season,gen_random_uuid() AS player,gen_random_uuid() AS offline_actor \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Enrollment demo','enrollment-sync-edits');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,timezone) VALUES(:'season',:'org','Fall','active',2027,'UTC');
INSERT INTO public.players(id,organization_id,season_settings_id,first_name,last_name,status,rating) VALUES(:'player',:'org',:'season','Synthetic','Player','active',1);
CREATE FUNCTION pg_temp.frame(org uuid) RETURNS jsonb LANGUAGE sql VOLATILE AS $$
 SELECT public.desktop_begin_organization_snapshot(org)
$$;
CREATE FUNCTION pg_temp.person(org uuid,frame jsonb,lineage uuid) RETURNS jsonb LANGUAGE sql VOLATILE AS $$
 SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,(frame->>'snapshotId')::uuid,NULL,100)->'records') v WHERE v->>'lineage'=lineage::text
$$;
CREATE FUNCTION pg_temp.propose(org uuid,rev text,op uuid,lineage uuid,prior jsonb,after_image jsonb) RETURNS jsonb LANGUAGE sql VOLATILE AS $$
 SELECT public.desktop_preview_organization_changes(org,op,org,rev::bigint,jsonb_build_array(jsonb_build_object('lineage',lineage,'base',prior,'incoming',after_image)))
$$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT pg_temp.frame(:'org') AS f \gset
SELECT pg_temp.person(:'org',:'f',:'player') AS prior \gset
SELECT gen_random_uuid() AS op,
 jsonb_set(:'prior'::jsonb,'{attributes,status}','"pending"')||jsonb_build_object('modifiedBy',:'offline_actor','modifiedAt','2027-04-01T12:00:00.000Z') AS wanted \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_player(:'player','{"rating":3}');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT pg_temp.frame(:'org') AS current \gset
SELECT pg_temp.propose(:'org',:'current'::jsonb->>'revision',:'op',:'player',:'prior',:'wanted') AS preview \gset
SELECT ok(:'preview'::jsonb#>>'{changes,0,action}'='update' AND :'preview'::jsonb#>>'{changes,0,conflict}'='false'
 AND :'preview'::jsonb#>>'{changes,0,blockedReason}' IS NULL,'a concurrent rating preserves an independent enrollment edit');
SELECT public.desktop_apply_organization_changes(:'org',(:'preview'::jsonb->>'previewId')::uuid,:'op','{}') AS applied \gset
SELECT is((:'applied'::jsonb->>'applied')::int,1,'one reviewed player edit applies');
SELECT pg_temp.frame(:'org') AS after \gset
SELECT pg_temp.person(:'org',:'after',:'player') AS first \gset
SELECT ok(:'first'::jsonb#>>'{attributes,status}'='pending' AND :'first'::jsonb->>'rating'='3' AND :'first'::jsonb->>'modifiedBy'=:'offline_actor',
 'reopening preserves the disjoint rating, status and original editor');
SELECT is(public.desktop_apply_organization_changes(:'org',(:'preview'::jsonb->>'previewId')::uuid,:'op','{}'),:'applied'::jsonb,'a repeated confirmation returns its saved receipt');
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_player(:'player','{"status":"inactive"}');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT pg_temp.frame(:'org') AS clash \gset
SELECT jsonb_set(:'first'::jsonb,'{attributes,status}','"waitlist"')||jsonb_build_object('modifiedBy',:'offline_actor','modifiedAt','2027-04-02T12:00:00.000Z') AS competing,
 gen_random_uuid() AS keep_op,gen_random_uuid() AS accept_op \gset
SELECT pg_temp.propose(:'org',:'clash'::jsonb->>'revision',:'keep_op',:'player',:'first',:'competing') AS keep_review \gset
SELECT ok(:'keep_review'::jsonb#>>'{changes,0,conflict}'='true' AND :'keep_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL,
 'conflicting enrollment statuses can be reviewed and resolved');
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'keep_review'::jsonb#>'{changes,0,fields}') v WHERE v->>'field'='attributes.status' AND v->>'before'='inactive' AND v->>'incoming'='waitlist'),
 'the warning identifies the precise values that differ');
SELECT public.desktop_apply_organization_changes(:'org',(:'keep_review'::jsonb->>'previewId')::uuid,:'keep_op','{}') AS kept \gset
SELECT ok((:'kept'::jsonb->>'kept')::int=1 AND (SELECT status='inactive' FROM public.players WHERE id=:'player'),'keeping the shared change leaves enrollment untouched');
SELECT pg_temp.frame(:'org') AS keep_frame \gset
SELECT pg_temp.propose(:'org',:'keep_frame'::jsonb->>'revision',:'accept_op',:'player',:'first',:'competing') AS overwrite \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'overwrite'::jsonb->>'previewId')::uuid,:'accept_op',ARRAY[:'player'::uuid]) AS changed \gset
SELECT ok((:'changed'::jsonb->>'applied')::int=1 AND (SELECT status='waitlist' AND rating=3 FROM public.players WHERE id=:'player'),'explicitly overriding changes only the reviewed enrollment value');
SELECT pg_temp.frame(:'org') AS final_frame \gset
SELECT pg_temp.person(:'org',:'final_frame',:'player') AS final_player \gset
SELECT is(:'final_player'::jsonb->>'modifiedAt','2027-04-02T12:00:00.000Z','the original offline edit time is retained');
SELECT gen_random_uuid() AS hist,gen_random_uuid() AS hist_op \gset
SELECT jsonb_build_object('kind','history','action','setPlayerStatus','league',:'org','actor',:'offline_actor','revision',5,'occurred','2027-04-02T12:00:00.000Z',
 'changes',jsonb_build_object('action','player.status_changed','seasonId',:'season','playerId',:'player','before','pending','after','waitlist')) AS h \gset
SELECT pg_temp.propose(:'org',:'final_frame'::jsonb->>'revision',:'hist_op',:'hist',NULL,:'h') AS history_review \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'history_review'::jsonb->>'previewId')::uuid,:'hist_op','{}') AS history_done \gset
SELECT is(pg_temp.person(:'org',pg_temp.frame(:'org'),:'hist'),:'h'::jsonb,'the source enrollment history remains identifiable after another download');
-- A later edit invalidates even an otherwise disjoint confirmation.
SELECT pg_temp.frame(:'org') AS stale_frame,gen_random_uuid() AS stale_op \gset
SELECT pg_temp.person(:'org',:'stale_frame',:'player') AS stale_player \gset
SELECT pg_temp.propose(:'org',:'stale_frame'::jsonb->>'revision',:'stale_op',:'player',:'stale_player',
  jsonb_set(:'stale_player'::jsonb,'{rating}','4')) AS stale_review \gset
SELECT set_config('request.jwt.claim.sub',:'bob',true);
SELECT public.admin_update_player(:'player','{"rating":2}');
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT throws_ok(format('SELECT public.desktop_apply_organization_changes(%L,%L,%L,ARRAY[]::uuid[])',
  :'org',:'stale_review'::jsonb->>'previewId',:'stale_op'),'40001',NULL,'another administrator editing after preview requires a new comparison');
SELECT is((SELECT rating::int FROM public.players WHERE id=:'player'),2,'the intervening change survives the stale confirmation');
SELECT pg_temp.frame(:'org') AS latest \gset
SELECT pg_temp.propose(:'org',:'latest'::jsonb->>'revision',gen_random_uuid(),gen_random_uuid(),NULL,
  jsonb_set(:'h'::jsonb,'{changes,seasonId}','"b2222222-2222-2222-2222-222222222bbb"')) AS foreign_history \gset
SELECT is(:'foreign_history'::jsonb#>>'{changes,0,blockedReason}',
  'The enrollment history must name its original player and season.','history cannot be attached to a season from a different league');
SELECT public.admin_create_season_from(:'season','Next season',2028,'2028-03-01','2028-09-01')->>'id' AS next_season \gset
SELECT public.admin_activate_season(:'next_season');
SELECT pg_temp.frame(:'org') AS closed_frame \gset
SELECT pg_temp.person(:'org',:'closed_frame',:'player') AS closed_player \gset
SELECT pg_temp.propose(:'org',:'closed_frame'::jsonb->>'revision',gen_random_uuid(),:'player',:'closed_player',
  jsonb_set(:'closed_player'::jsonb,'{rating}','4')) AS closed_review \gset
SELECT is(:'closed_review'::jsonb#>>'{changes,0,blockedReason}','The player must belong to an editable season.',
  'rollover leaves the previous season readable and closes it to new player edits');
RESET ROLE;
SELECT ok(NOT has_function_privilege('authenticated','public.desktop_apply_player_sync(uuid,uuid,jsonb,jsonb)','EXECUTE'),
 'the ordinary client confirms reviewed changes through the organization RPC');
SELECT * FROM finish();
ROLLBACK;
