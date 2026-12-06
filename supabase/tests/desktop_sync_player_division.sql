BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(15);
\set actor '11111111-1111-1111-1111-111111111111'
SELECT gen_random_uuid() AS org,gen_random_uuid() AS season,gen_random_uuid() AS other_season,
  gen_random_uuid() AS player,gen_random_uuid() AS namesake,gen_random_uuid() AS div,
  gen_random_uuid() AS lineage,gen_random_uuid() AS wrong_div,gen_random_uuid() AS hist,gen_random_uuid() AS op \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Synthetic league','division-assignment-sync');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'actor','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,timezone)
 VALUES(:'season',:'org','Fall','active',2027,'UTC'),(:'other_season',:'org','Spring','draft',2028,'UTC');
INSERT INTO public.divisions(id,organization_id,season_settings_id,name) VALUES
 (:'div',:'org',:'season','U10'),(:'wrong_div',:'org',:'other_season','U10');
INSERT INTO public.desktop_record_lineages VALUES(:'org','divisions',:'div',:'lineage');
INSERT INTO public.players(id,organization_id,season_settings_id,first_name,last_name,status) VALUES
 (:'player',:'org',:'season','Same','Name','active'),(:'namesake',:'org',:'season','Same','Name','active');
CREATE FUNCTION pg_temp.content(org uuid,frame jsonb,id uuid) RETURNS jsonb LANGUAGE sql AS $$
 SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,(frame->>'snapshotId')::uuid,NULL,100)->'records') v WHERE v->>'lineage'=id::text
$$;
CREATE FUNCTION pg_temp.proposal(id uuid,b jsonb,v jsonb) RETURNS jsonb LANGUAGE sql AS $$
 SELECT jsonb_build_object('lineage',id,'base',b,'incoming',v)
$$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'actor',true);
SELECT public.desktop_begin_organization_snapshot(:'org') AS frame \gset
SELECT pg_temp.content(:'org',:'frame',:'player') AS prior \gset
SELECT jsonb_set(jsonb_set(:'prior','{division}',to_jsonb(:'lineage'::text)),'{attributes,division_name}','"U10"') AS desired,
 jsonb_build_object('kind','history','action','setPlayerDivision','league',:'org','actor',:'actor','revision',3,'occurred','2027-05-01T12:00:00.000Z',
 'changes',jsonb_build_object('action','player.division_assigned','playerId',:'player','seasonId',:'season','before',null,'after',jsonb_build_object('divisionId',:'lineage'))) AS history \gset
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'org',(:'frame'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.proposal(:'player',:'prior',jsonb_set(:'desired','{division}',to_jsonb(:'wrong_div'::text))))) AS foreign_preview \gset
SELECT ok(:'foreign_preview'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'the other season has the same division name but cannot receive this player');
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'org',(:'frame'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.proposal(:'player',:'prior',jsonb_set(:'desired','{attributes,division_name}','"Other"')))) AS label_preview \gset
SELECT ok(:'label_preview'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'the label must identify the chosen division');
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'org',(:'frame'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.proposal(:'hist',NULL,:'history'))) AS detached \gset
SELECT ok(:'detached'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'an unrelated assignment history is held');
-- Keeping another administrator's enrollment edit also keeps the unaccepted assignment history.
SELECT public.admin_update_player(:'player','{"status":"pending"}');
SELECT public.desktop_begin_organization_snapshot(:'org') AS concurrent,gen_random_uuid() AS keep_op \gset
SELECT public.desktop_preview_organization_changes(:'org',:'keep_op',:'org',(:'concurrent'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.proposal(:'hist',NULL,:'history'),
   pg_temp.proposal(:'player',:'prior',jsonb_set(:'desired','{attributes,status}','"inactive"')))) AS conflict \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'conflict'::jsonb->'changes') ch WHERE ch->>'id'=:'player'
  AND ch->>'blockedReason' IS NULL AND (ch->>'conflict')::boolean),'the review identifies the concurrent enrollment edit');
SELECT public.desktop_apply_organization_changes(:'org',(:'conflict'::jsonb->>'previewId')::uuid,:'keep_op','{}') AS kept \gset
SELECT is((:'kept'::jsonb->>'kept')::int,2,'keeping the player also keeps its associated history out of the shared league');
SELECT ok((SELECT division_id IS NULL AND status='pending' FROM public.players WHERE id=:'player'),'the newer enrollment remains intact');
SELECT is(pg_temp.content(:'org',public.desktop_begin_organization_snapshot(:'org'),:'hist'),NULL::jsonb,'a skipped assignment has no shared history event');
SELECT public.admin_update_player(:'player','{"status":"active"}');
SELECT public.desktop_begin_organization_snapshot(:'org') AS frame \gset
SELECT pg_temp.content(:'org',:'frame',:'player') AS prior \gset
SELECT jsonb_set(jsonb_set(:'prior','{division}',to_jsonb(:'lineage'::text)),'{attributes,division_name}','"U10"') AS desired \gset
SELECT public.desktop_preview_organization_changes(:'org',:'op',:'org',(:'frame'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.proposal(:'hist',NULL,:'history'),pg_temp.proposal(:'player',:'prior',:'desired'))) AS review \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'review'::jsonb->'changes') ch
 WHERE ch->>'blockedReason' IS NULL AND ch->>'action' IN ('add','update')),2,'both the player and division history can apply');
SELECT public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'op','{}') AS receipt \gset
SELECT is((:'receipt'::jsonb->>'applied')::int,2,'the reviewed assignment and its event apply in one transaction');
SELECT is((SELECT division_id FROM public.players WHERE id=:'player'),:'div'::uuid,'the hosted player uses the actual division ID');
SELECT ok((SELECT division_id IS NULL FROM public.players WHERE id=:'namesake'),'the unkeyed namesake remains unassigned');
SELECT public.desktop_begin_organization_snapshot(:'org') AS updated \gset
SELECT is(pg_temp.content(:'org',:'updated',:'player'),:'desired'::jsonb,'downloading reproduces the original reviewed portable player exactly');
SELECT is(pg_temp.content(:'org',:'updated',:'hist'),:'history'::jsonb,'a fresh download includes the history with original lineages');
SELECT is(public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'op','{}'),:'receipt'::jsonb,'retrying returns the original receipt');
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'org',(:'updated'::jsonb->>'revision')::bigint,
 jsonb_build_array(pg_temp.proposal(:'player',:'desired',:'prior'))) AS undo \gset
SELECT ok(:'undo'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'the assignment command cannot clear an assigned player');
SELECT * FROM finish();
ROLLBACK;
