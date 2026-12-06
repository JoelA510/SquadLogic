BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(39);
\set admin '11111111-1111-1111-1111-111111111111'
SELECT gen_random_uuid() AS org,gen_random_uuid() AS season,gen_random_uuid() AS existing,
 gen_random_uuid() AS park,gen_random_uuid() AS ground,gen_random_uuid() AS section,
 gen_random_uuid() AS slot,gen_random_uuid() AS practice,gen_random_uuid() AS op \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Populated register','weekly-sync-test');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'admin','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,season_start,season_end,timezone)
 VALUES(:'season',:'org','Autumn','active',2027,'2027-09-01','2027-10-31','America/Los_Angeles');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'existing',:'org','Existing Park');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'admin',true);
SELECT public.desktop_begin_organization_snapshot(:'org')->>'familyId' AS family \gset
RESET ROLE;
CREATE TEMP TABLE new_fields(lineage uuid PRIMARY KEY,content jsonb);
INSERT INTO new_fields VALUES
 (:'park',jsonb_build_object('kind','facility','season',null,'data',jsonb_build_object('kind','location','id',:'park','name','New Park','lighting_available',true,'latitude',null,'longitude',null))),
 (:'ground',jsonb_build_object('kind','facility','season',null,'data',jsonb_build_object('kind','field','id',:'ground','name','North','location_id',:'park','surface_type','Grass','size','9v9','supports_halves',false,'equipment','game','active',true,'priority_rating',1))),
 (:'section',jsonb_build_object('kind','subfield','field',:'ground','label','Full','active',true)),
 (:'slot',jsonb_build_object('kind','facility','season',:'season','data',jsonb_build_object('kind','gameSlot','id',:'slot','field_id',:'ground','field_subunit_id',null,'division_id',null,'slot_date','2027-10-02','start_time','09:00','end_time','10:00','capacity',1,'week_index',null))),
 (:'practice',jsonb_build_object('kind','facility','season',:'season','data',jsonb_build_object('kind','practiceSlot','id',:'practice','field_id',:'ground','field_subunit_id',null,'division_id',null,'day_of_week','mon','start_time','16:00','end_time','17:00','capacity',1,'valid_from',null,'valid_until',null)));
INSERT INTO new_fields
 SELECT gen_random_uuid(),jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',n,'occurred','2027-09-01T12:00:00Z',
 'action','saveFacility','changes',jsonb_build_object('source','admin','seasonId',:'season','before',null,'after',content->'data'))
 FROM (SELECT content,row_number() OVER(ORDER BY lineage) n FROM new_fields WHERE content->>'kind'='facility') k;
SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'base',null,'incoming',content) ORDER BY lineage) AS edits FROM new_fields \gset
GRANT SELECT ON new_fields TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'admin',true);
SELECT public.desktop_begin_organization_snapshot(:'org') AS frame \gset
-- A registrar can edit a new field more than once before the first shared sync.
SELECT gen_random_uuid() AS first_edit,gen_random_uuid() AS last_edit,gen_random_uuid() AS chain_op \gset
WITH ground AS (SELECT content->'data' AS original FROM new_fields WHERE lineage=:'ground'),
 images AS (SELECT original,jsonb_set(original,'{surface_type}','"Turf"') AS middle,
   jsonb_set(original,'{surface_type}','"Clay"') AS final FROM ground),
 resources AS (SELECT jsonb_agg(CASE WHEN e->>'lineage'=:'ground'
    THEN jsonb_set(e,'{incoming,data}',i.final) ELSE e END) records FROM images i,jsonb_array_elements(:'edits'::jsonb)e),
 history AS (SELECT jsonb_agg(jsonb_build_object('lineage',h.id,'base',null,'incoming',
   jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',h.rev,'occurred','2027-09-03T12:00:00Z','action','saveFacility',
    'changes',jsonb_build_object('source','admin','seasonId',:'season','before',h.prior,'after',h.after)))) records
   FROM images i CROSS JOIN LATERAL (VALUES(:'first_edit',20,i.original,i.middle),(:'last_edit',21,i.middle,i.final)) h(id,rev,prior,after))
SELECT resources.records||history.records AS offline_edits FROM resources,history \gset
SELECT public.desktop_preview_organization_changes(:'org',:'chain_op',:'family',(:'frame'::jsonb->>'revision')::bigint,:'offline_edits') AS chain_preview \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'chain_preview'::jsonb->'changes') r WHERE r->>'blockedReason' IS NULL),11,'a new field with two offline edits can be shared at its current surface along with every earlier image');
SELECT jsonb_agg(CASE WHEN e->>'lineage'=:'first_edit' THEN jsonb_set(e,'{incoming,changes,after,surface_type}','"Unrelated"') ELSE e END) AS broken_chain
 FROM jsonb_array_elements(:'offline_edits'::jsonb)e \gset
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'family',(:'frame'::jsonb->>'revision')::bigint,:'broken_chain') AS mismatch \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'mismatch'::jsonb->'changes')r WHERE r->>'blockedReason' IS NOT NULL),'a disconnected history chain is held');
SAVEPOINT chain_confirmation;
SELECT public.desktop_apply_organization_changes(:'org',(:'chain_preview'::jsonb->>'previewId')::uuid,:'chain_op','{}') AS chain_receipt \gset
SELECT ok((:'chain_receipt'::jsonb->>'applied')::int=11 AND EXISTS(SELECT FROM public.fields WHERE organization_id=:'org' AND surface_type='Clay'),'confirmation preserves the latest field and accepts all eleven records');
ROLLBACK TO chain_confirmation;
SELECT public.desktop_preview_organization_changes(:'org',:'op',:'family',(:'frame'::jsonb->>'revision')::bigint,:'edits') AS review \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'review'::jsonb->'changes') r WHERE r->>'blockedReason' IS NULL AND r->>'action'='add'),9,'every weekly facility and history row can join a populated organization');
SELECT ok(NOT EXISTS(SELECT FROM public.fields WHERE organization_id=:'org'),'preview has no lasting field write');
SELECT public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'op','{}') AS receipt \gset
SELECT is((:'receipt'::jsonb->>'applied')::int,9,'all nine independently identified records were accepted');
SELECT is(public.desktop_apply_organization_changes(:'org',(:'review'::jsonb->>'previewId')::uuid,:'op','{}'),:'receipt'::jsonb,'retrying confirms the same operation');
SELECT ok(EXISTS(SELECT FROM public.locations WHERE id=:'existing' AND name='Existing Park'),'an unrelated existing venue survives');
SELECT ok(EXISTS(SELECT FROM public.game_slots g JOIN public.fields f ON f.id=g.field_id WHERE g.organization_id=:'org' AND f.equipment='game' AND g.start='2027-10-02 16:00Z'::timestamptz),'the linked field and game open with the reviewed civil time');
SAVEPOINT existing_field_history;
SELECT gen_random_uuid() AS existing_history_op \gset
WITH g AS (
  SELECT content, content->'data' original FROM new_fields WHERE lineage=:'ground'
), images AS (
  SELECT content, original, jsonb_set(original,'{surface_type}','"Turf"') middle,
    jsonb_set(original,'{surface_type}','"Clay"') final FROM g
), updates AS (
  SELECT jsonb_build_object('lineage',:'ground','base',content,
    'incoming',jsonb_set(content,'{data}',final)) e FROM images
  UNION ALL
  SELECT jsonb_build_object('lineage',gen_random_uuid(),'base',null,'incoming',
    jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',v.rev,
      'occurred','2027-10-03T10:00:00Z','action','saveFacility',
      'changes',jsonb_build_object('source','admin','seasonId',:'season','before',v.prior,'after',v.later)))
  FROM images i CROSS JOIN LATERAL (VALUES(20,i.original,i.middle),(21,i.middle,i.final)) v(rev,prior,later)
)
SELECT jsonb_agg(e) AS existing_history_changes FROM updates \gset
SELECT public.desktop_begin_organization_snapshot(:'org') AS current_frame \gset
SELECT public.desktop_preview_organization_changes(:'org',:'existing_history_op',:'family',
  (:'current_frame'::jsonb->>'revision')::bigint,:'existing_history_changes') AS history_probe \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'history_probe'::jsonb->'changes') r
  WHERE r->>'blockedReason' IS NULL),3,'both intermediate and final edits to an existing field can be shared');
SELECT public.desktop_apply_organization_changes(:'org',(:'history_probe'::jsonb->>'previewId')::uuid,
    :'existing_history_op','{}') AS existing_history_receipt \gset
SELECT is((:'existing_history_receipt'::jsonb->>'applied')::int,3,
  'confirmation accepts the field and both history entries');
SELECT public.desktop_begin_organization_snapshot(:'org') AS history_result \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.desktop_read_organization_snapshot(
  :'org',(:'history_result'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r
  JOIN jsonb_array_elements(:'existing_history_changes'::jsonb) c ON r->>'lineage'=c->>'lineage'
  AND r->'content'=c->'incoming'),3,'all three exact field and history images reach the next device');
ROLLBACK TO existing_field_history;

SELECT public.desktop_begin_organization_snapshot(:'org') AS received \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'received'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r JOIN new_fields s ON s.lineage=(r->>'lineage')::uuid AND s.content=r->'content'),9,'a second device receives the exact field and history images under their portable identities');
-- A second file may describe another venue with the same name, or omit a new
-- section. Each batch is held as a whole while the accepted register survives.
SELECT gen_random_uuid() AS duplicate,gen_random_uuid() AS independent,gen_random_uuid() AS duplicate_op \gset
SELECT jsonb_build_array(
 jsonb_build_object('lineage',:'duplicate','base',null,'incoming',jsonb_set(content,'{data,id}',to_jsonb(:'duplicate'::text))),
 jsonb_build_object('lineage',:'independent','base',null,'incoming',jsonb_set(jsonb_set(content,'{data,id}',to_jsonb(:'independent'::text)),'{data,name}','"Independent New Park"'))) AS duplicate_edits
 FROM new_fields WHERE lineage=:'park' \gset
SELECT public.desktop_preview_organization_changes(:'org',:'duplicate_op',:'family',(:'received'::jsonb->>'revision')::bigint,:'duplicate_edits') AS duplicate_review \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'duplicate_review'::jsonb->'changes') r WHERE r->>'blockedReason' ILIKE '%venue%already exists%'),2,'identity collisions name the conflict on the whole proposed addition');
SELECT public.desktop_apply_organization_changes(:'org',(:'duplicate_review'::jsonb->>'previewId')::uuid,:'duplicate_op','{}') AS held \gset
SELECT ok((:'held'::jsonb->>'kept')::int=2 AND NOT EXISTS(SELECT FROM public.locations WHERE organization_id=:'org' AND name='Independent New Park'),'a held batch cannot partially create a different venue');

SELECT gen_random_uuid() AS halves,gen_random_uuid() AS half_a,gen_random_uuid() AS half_b,gen_random_uuid() AS full_section,gen_random_uuid() AS half_op \gset
WITH new_ground AS (SELECT jsonb_set(jsonb_set(jsonb_set(content,'{data,id}',to_jsonb(:'halves'::text)),'{data,name}','"Split field"'),'{data,supports_halves}','true') p FROM new_fields WHERE lineage=:'ground'),
 parts(id,label) AS (VALUES(:'half_a','Half A'),(:'half_b','Half B'),(:'full_section','Full'))
SELECT (SELECT jsonb_build_array(jsonb_build_object('lineage',:'halves','base',null,'incoming',p)) FROM new_ground)||
 (SELECT jsonb_agg(jsonb_build_object('lineage',id,'base',null,'incoming',jsonb_build_object('kind','subfield','field',:'halves','label',label,'active',true)) ORDER BY label) FROM parts) AS split_edits \gset
SELECT public.desktop_begin_organization_snapshot(:'org') AS fresh \gset
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'family',(:'fresh'::jsonb->>'revision')::bigint,(:'split_edits'::jsonb)-3) AS incomplete \gset
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'incomplete'::jsonb->'changes') r WHERE r->>'blockedReason' IS NULL),'a field with only part of its section register stays outside the organization');
SELECT public.desktop_preview_organization_changes(:'org',:'half_op',:'family',(:'fresh'::jsonb->>'revision')::bigint,:'split_edits') AS split_review \gset
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'split_review'::jsonb->'changes') r WHERE r->>'blockedReason' IS NOT NULL),'all three sections can be received under the previously adopted venue');
SELECT public.desktop_apply_organization_changes(:'org',(:'split_review'::jsonb->>'previewId')::uuid,:'half_op','{}') AS split_receipt \gset
SELECT is((:'split_receipt'::jsonb->>'applied')::int,4,'the receiving field retains all three portable section identities');
SELECT is((SELECT count(*)::int FROM public.field_subunits u JOIN public.fields f ON f.id=u.field_id WHERE f.organization_id=:'org' AND f.name='Split field' AND u.label IN ('Half A','Half B','Full')),3,'the receiving field has the full surface and both halves exactly once');
SAVEPOINT independent_field_shapes;
SELECT gen_random_uuid() AS two_op \gset
SELECT f.id AS ground_id,f.location_id AS venue_id FROM public.fields f
  WHERE f.organization_id=:'org' AND f.name='North' \gset
SELECT public.admin_update_field(:'org',:'ground_id',:'venue_id','North','Turf','9v9',false,1,true);
SELECT public.desktop_begin_organization_snapshot(:'org') AS current_frame \gset
WITH records AS (
  SELECT jsonb_build_object('lineage',:'ground','base',content,'incoming',
    jsonb_set(jsonb_set(content,'{data,supports_halves}','true'),'{data,surface_type}','"Clay"')) e
    FROM new_fields WHERE lineage=:'ground'
  UNION ALL SELECT jsonb_build_object('lineage',gen_random_uuid(),'base',null,'incoming',
    jsonb_build_object('kind','subfield','label',label,'active',true,'field',:'ground'))
  FROM unnest(ARRAY['Half A','Half B']) label
  UNION ALL SELECT jsonb_build_object('lineage',s->'lineage','base',s->'incoming','incoming',
    CASE WHEN s#>>'{incoming,data,kind}'='field' THEN jsonb_set(s->'incoming','{data,supports_halves}','false')
    ELSE jsonb_set(s->'incoming','{active}','false') END)
  FROM jsonb_array_elements(:'split_edits'::jsonb) s WHERE s#>>'{incoming,label}' IS DISTINCT FROM 'Full'
) SELECT jsonb_agg(e) AS shape_edits FROM records \gset
SELECT public.desktop_preview_organization_changes(:'org',:'two_op',:'family',
  (:'current_frame'::jsonb->>'revision')::bigint,:'shape_edits') AS shape_probe \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'shape_probe'::jsonb->'changes') r
  WHERE (r->>'conflict')::boolean),1,'only the competing surface conflicts across these two fields');
SELECT public.desktop_apply_organization_changes(:'org',(:'shape_probe'::jsonb->>'previewId')::uuid,
  :'two_op','{}') AS shape_actual \gset
SELECT ok((:'shape_actual'::jsonb->>'applied')::int=3 AND (:'shape_actual'::jsonb->>'kept')::int=3,
  'keeping the conflicting field still applies the unrelated fold and its two sections');
SELECT ok(EXISTS(SELECT FROM public.fields WHERE organization_id=:'org' AND name='North'
  AND surface_type='Turf' AND NOT supports_halves) AND EXISTS(SELECT FROM public.fields
  WHERE organization_id=:'org' AND name='Split field' AND NOT supports_halves),
  'North retains its hosted surface and the second field folds');
ROLLBACK TO independent_field_shapes;

SELECT gen_random_uuid() AS update_op \gset
WITH updated AS (SELECT lineage, content, CASE content#>>'{data,kind}'
 WHEN 'location' THEN jsonb_set(content,'{data,lighting_available}','false')
 WHEN 'field' THEN jsonb_set(content,'{data,surface_type}','"Turf"')
 ELSE jsonb_set(content,'{data,start_time}',CASE WHEN content#>>'{data,kind}'='practiceSlot' THEN '"16:15"'::jsonb ELSE '"09:15"'::jsonb END)
 END edited FROM new_fields WHERE content->>'kind'='facility'),
changes AS (SELECT lineage,content prior,edited FROM updated UNION ALL
 SELECT gen_random_uuid(),null,jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',20,'occurred','2027-09-02T12:00:00Z',
 'action','saveFacility','changes',jsonb_build_object('source','admin','seasonId',:'season','before',content->'data','after',edited->'data')) FROM updated)
SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'base',prior,'incoming',edited) ORDER BY lineage) AS updates FROM changes \gset
SELECT public.desktop_begin_organization_snapshot(:'org') AS before_update \gset
SELECT public.desktop_preview_organization_changes(:'org',:'update_op',:'family',(:'before_update'::jsonb->>'revision')::bigint,:'updates') AS update_review \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(:'update_review'::jsonb->'changes') r WHERE r->>'blockedReason' IS NULL),8,'later changes to lighting, surface and both windows can travel with their history');
SELECT public.desktop_apply_organization_changes(:'org',(:'update_review'::jsonb->>'previewId')::uuid,:'update_op','{}') AS updated_receipt \gset
SELECT is((:'updated_receipt'::jsonb->>'applied')::int,8,'the eight approved record and history changes are accepted');
SELECT public.desktop_begin_organization_snapshot(:'org') AS edited_snapshot \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'edited_snapshot'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r JOIN jsonb_array_elements(:'updates'::jsonb) u ON r->>'lineage'=u->>'lineage' AND r->'content'=u->'incoming'),8,'the receiving client sees the eight accepted images exactly');
RESET ROLE;
INSERT INTO public.divisions(organization_id,season_settings_id,name) VALUES(:'org',:'season','U10') RETURNING id AS division \gset
INSERT INTO public.teams(organization_id,division_id,name) VALUES(:'org',:'division','North') RETURNING id AS home_team \gset
INSERT INTO public.teams(organization_id,division_id,name) VALUES(:'org',:'division','South') RETURNING id AS away_team \gset
INSERT INTO public.scheduler_runs(organization_id,season_id,season_settings_id,run_type,status,created_by,started_at,completed_at)
 VALUES(:'org',:'season',:'season','game','completed',:'admin','2027-09-01T12:00Z','2027-09-01T12:01Z') RETURNING id AS games_run \gset
INSERT INTO public.game_assignments(organization_id,season_settings_id,run_id,game_slot_id,slot_id,field_id,home_team_id,away_team_id,week_index,start,"end",published)
 SELECT :'org',:'season',:'games_run',id,id,field_id,:'home_team',:'away_team',1,start,"end",true FROM public.game_slots g
 WHERE organization_id=:'org' AND public.desktop_record_lineage(:'org','game_slots',g.id)=:'slot';
SET LOCAL ROLE authenticated;
SELECT public.desktop_begin_organization_snapshot(:'org') AS booked \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'slot','base',u->'incoming','incoming',jsonb_set(u->'incoming','{data,end_time}','"10:30"'))) AS retime
 FROM jsonb_array_elements(:'updates'::jsonb) u WHERE u->>'lineage'=:'slot' \gset
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'family',(:'booked'::jsonb->>'revision')::bigint,:'retime') AS busy \gset
SELECT ok(:'busy'::jsonb#>>'{changes,0,blockedReason}' ILIKE '%scheduled game%','a game booked online is held before an offline retiming can move it');
RESET ROLE;
SELECT is((SELECT "end" FROM public.game_slots g WHERE organization_id=:'org' AND public.desktop_record_lineage(:'org','game_slots',g.id)=:'slot'),'2027-10-02T17:00Z'::timestamptz,'the published fixture keeps its exact end');
-- Keep a later change made by another administrator and do not adopt an
-- offline history image for the surface that the reviewer declined.
SET LOCAL ROLE authenticated;
SELECT gen_random_uuid() AS conflict_op,gen_random_uuid() AS conflict_history \gset
SELECT u->'incoming' AS base_field FROM jsonb_array_elements(:'updates'::jsonb) u WHERE u->>'lineage'=:'ground' \gset
SELECT jsonb_set(:'base_field'::jsonb,'{data,surface_type}','"Clay"') AS away_surface \gset
SELECT f.id AS field_key,f.location_id AS venue_key FROM public.fields f WHERE f.organization_id=:'org' AND f.name='North' \gset
SELECT public.admin_update_field(:'org',:'field_key',:'venue_key','North','Grass','9v9',false,1,true);
SELECT public.desktop_begin_organization_snapshot(:'org') AS changed \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'ground','base',:'base_field'::jsonb,'incoming',:'away_surface'::jsonb),
 jsonb_build_object('lineage',:'conflict_history','base',null,'incoming',jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',40,'occurred','2027-09-05T12:00:00Z','action','saveFacility','changes',jsonb_build_object('source','admin','seasonId',:'season','before',:'base_field'::jsonb->'data','after',:'away_surface'::jsonb->'data')))) AS racing \gset
SELECT public.desktop_preview_organization_changes(:'org',:'conflict_op',:'family',(:'changed'::jsonb->>'revision')::bigint,:'racing') AS contested \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'contested'::jsonb->'changes') r WHERE r->>'id'=:'ground' AND (r->>'conflict')::boolean AND r->>'blockedReason' IS NULL),'the competing surface remains selectable for explicit overwrite');
SELECT public.desktop_apply_organization_changes(:'org',(:'contested'::jsonb->>'previewId')::uuid,:'conflict_op','{}') AS retained \gset
SELECT ok((:'retained'::jsonb->>'kept')::int=2 AND (SELECT surface_type='Grass' FROM public.fields WHERE id=:'field_key'),'keeping the organization surface also keeps its actual history');
SELECT public.desktop_begin_organization_snapshot(:'org') AS before_split \gset
SELECT jsonb_set(:'base_field'::jsonb,'{data,surface_type}','"Grass"') AS original_pitch \gset
SELECT jsonb_set(:'original_pitch'::jsonb,'{data,supports_halves}','true') AS split_pitch \gset
SELECT gen_random_uuid() AS new_a,gen_random_uuid() AS new_b,gen_random_uuid() AS split_op \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'ground','base',:'original_pitch'::jsonb,'incoming',:'split_pitch'::jsonb))||
 (SELECT jsonb_agg(jsonb_build_object('lineage',id,'base',null,'incoming',jsonb_build_object('kind','subfield','field',:'ground','label',label,'active',true)) ORDER BY label)
 FROM (VALUES(:'new_a','Half A'),(:'new_b','Half B')) t(id,label)) AS splitting \gset
SELECT public.desktop_preview_organization_changes(:'org',gen_random_uuid(),:'family',(:'before_split'::jsonb->>'revision')::bigint,(:'splitting'::jsonb)-2) AS missing_half \gset
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'missing_half'::jsonb->'changes') r WHERE r->>'blockedReason' IS NULL),'a split with a missing section cannot change the field');
SELECT public.desktop_preview_organization_changes(:'org',:'split_op',:'family',(:'before_split'::jsonb->>'revision')::bigint,:'splitting') AS split_pitch_review \gset
SELECT ok(NOT EXISTS(SELECT FROM jsonb_array_elements(:'split_pitch_review'::jsonb->'changes') r WHERE r->>'blockedReason' IS NOT NULL),'an existing field can gain the two reviewed section identities');
SELECT public.desktop_apply_organization_changes(:'org',(:'split_pitch_review'::jsonb->>'previewId')::uuid,:'split_op','{}') AS pitch_receipt \gset
SELECT is((:'pitch_receipt'::jsonb->>'applied')::int,3,'all three related records are acknowledged');
SELECT public.desktop_begin_organization_snapshot(:'org') AS reshaped \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'reshaped'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r JOIN jsonb_array_elements(:'splitting'::jsonb) u ON r->>'lineage'=u->>'lineage' AND r->'content'=u->'incoming'),3,'the next download keeps the edited field and both section identities');
SELECT gen_random_uuid() AS folded_op,gen_random_uuid() AS restored_op \gset
SELECT jsonb_agg(jsonb_build_object('lineage',u->'lineage','base',u->'incoming','incoming',
 CASE WHEN u#>>'{incoming,kind}'='subfield' THEN jsonb_set(u->'incoming','{active}','false') ELSE jsonb_set(u->'incoming','{data,supports_halves}','false') END)) AS fold
 FROM jsonb_array_elements(:'splitting'::jsonb) u \gset
SELECT public.desktop_preview_organization_changes(:'org',:'folded_op',:'family',(:'reshaped'::jsonb->>'revision')::bigint,:'fold') AS fold_review \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'fold_review'::jsonb->>'previewId')::uuid,:'folded_op','{}') AS folded \gset
SELECT is((:'folded'::jsonb->>'applied')::int,3,'disabling halves retires both sections together');
SELECT public.desktop_begin_organization_snapshot(:'org') AS closed_halves \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'closed_halves'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r JOIN jsonb_array_elements(:'fold'::jsonb) u ON r->>'lineage'=u->>'lineage' AND r->'content'=u->'incoming'),3,'the dormant section identities remain in the league');
SELECT jsonb_agg(jsonb_build_object('lineage',u->'lineage','base',u->'incoming','incoming',u->'base')) AS unfold FROM jsonb_array_elements(:'fold'::jsonb) u \gset
SELECT public.desktop_preview_organization_changes(:'org',:'restored_op',:'family',(:'closed_halves'::jsonb->>'revision')::bigint,:'unfold') AS restore_halves \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'restore_halves'::jsonb->>'previewId')::uuid,:'restored_op','{}') AS reopened \gset
SELECT is((:'reopened'::jsonb->>'applied')::int,3,'the existing halves can be reactivated');
SELECT public.desktop_begin_organization_snapshot(:'org') AS again \gset
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'again'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r JOIN jsonb_array_elements(:'splitting'::jsonb) u ON r->>'lineage'=u->>'lineage' AND r->'content'=u->'incoming'),3,'the second opening restores the original three portable images');
-- The offline machine last saw unspecified equipment. The shared field now has game equipment.
SELECT public.desktop_begin_organization_snapshot(:'org') AS equip_snapshot \gset
SELECT r->'content' AS equip_current FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'equip_snapshot'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r WHERE r->>'lineage'=:'halves' \gset
SELECT :'equip_current'::jsonb #- '{data,equipment}' AS equip_base, jsonb_set(:'equip_current'::jsonb,'{data,equipment}','"practice_only"') AS equip_away,
  gen_random_uuid() AS equip_event,gen_random_uuid() AS equip_op \gset
SELECT jsonb_build_array(jsonb_build_object('lineage',:'halves','base',:'equip_base'::jsonb,'incoming',:'equip_away'::jsonb),
 jsonb_build_object('lineage',:'equip_event','base',null,'incoming',jsonb_build_object('kind','history','league',:'family','actor',:'admin','revision',61,'occurred','2027-09-06T12:00:00Z','action','saveFacility','changes',jsonb_build_object('source','admin','seasonId',:'season','before',:'equip_base'::jsonb->'data','after',:'equip_away'::jsonb->'data')))) AS equip_edits \gset
SELECT public.desktop_preview_organization_changes(:'org',:'equip_op',:'family',(:'equip_snapshot'::jsonb->>'revision')::bigint,:'equip_edits') AS equip_review \gset
SELECT ok(EXISTS(SELECT FROM jsonb_array_elements(:'equip_review'::jsonb->'changes') r WHERE r->>'id'=:'halves' AND (r->>'conflict')::boolean AND r->>'blockedReason' IS NULL),'competing equipment-only changes offer a choice');
SELECT public.desktop_apply_organization_changes(:'org',(:'equip_review'::jsonb->>'previewId')::uuid,:'equip_op','{}') AS equip_kept \gset
SELECT public.desktop_begin_organization_snapshot(:'org') AS equip_result \gset
SELECT ok((:'equip_kept'::jsonb->>'kept')::int=2 AND (SELECT equipment='game' FROM public.fields WHERE organization_id=:'org' AND name='Split field')
 AND NOT EXISTS(SELECT FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'equip_result'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') r WHERE r->>'lineage'=:'equip_event'),
 'keeping shared equipment also keeps the rejected offline event out of the downloaded history');
SELECT * FROM finish();
ROLLBACK;
