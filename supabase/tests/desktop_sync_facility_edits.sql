-- Later edits of ground an organization already holds: a venue or field
-- rename, a game slot's capacity, a practice slot's window and a field
-- section's last date, each through the reviewed sync and the ordinary Field
-- Management operation. The locked-practice refusal in
-- admin_update_practice_slot needs a saved run and roster, so it is exercised
-- by the installed suite rather than here; what this file holds is the review,
-- the apply, the narrow scope of each edit and the next download.
BEGIN;
\set squadlogic_fixture_include 1
\ir _fixtures.sql
SELECT plan(26);
\set alice '11111111-1111-1111-1111-111111111111'
\set bob '22222222-2222-2222-2222-222222222222'
SELECT gen_random_uuid() org,gen_random_uuid() season,gen_random_uuid() park,gen_random_uuid() ground,
       gen_random_uuid() section,gen_random_uuid() practice,gen_random_uuid() game,gen_random_uuid() remote_actor,
       gen_random_uuid() venue_op,gen_random_uuid() field_op,gen_random_uuid() capacity_op,gen_random_uuid() window_op,
       gen_random_uuid() section_op,gen_random_uuid() scope_op,gen_random_uuid() add_op,gen_random_uuid() history_op,
       gen_random_uuid() history \gset
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Facility edit league','facility-edit-spec');
INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(:'org',:'alice','admin'),(:'org',:'bob','admin');
INSERT INTO public.season_settings(id,organization_id,name,status,season_year,season_start,season_end,timezone)
  VALUES(:'season',:'org','Autumn','active',2027,'2027-09-01','2027-11-20','UTC');
INSERT INTO public.locations(id,organization_id,name) VALUES(:'park',:'org','Riverside Park');
INSERT INTO public.fields(id,organization_id,location_id,name,supports_halves,priority_rating,active)
  VALUES(:'ground',:'org',:'park','North Pitch',true,1,true);
INSERT INTO public.field_subunits(id,organization_id,field_id,label)
  VALUES(:'section',:'org',:'ground','Half A'),(gen_random_uuid(),:'org',:'ground','Half B'),
        (gen_random_uuid(),:'org',:'ground','Full');
INSERT INTO public.practice_slots(id,organization_id,field_id,field_subunit_id,day_of_week,start_time,end_time,capacity,valid_from,valid_until)
  VALUES(gen_random_uuid(),:'org',:'ground',:'section','tue','17:00','18:00',1,'2027-09-01','2027-11-20');
INSERT INTO public.practice_slots(id,organization_id,field_id,day_of_week,start_time,end_time,capacity,valid_from,valid_until)
  VALUES(:'practice',:'org',:'ground','mon','17:00','18:00',1,'2027-09-01','2027-11-20');
INSERT INTO public.game_slots(id,organization_id,field_id,slot_date,start_time,end_time,start,"end",week_index,capacity)
  VALUES(:'game',:'org',:'ground','2027-09-11','10:00','11:00',
    public.desktop_unique_slot_instant('2027-09-11'::date+'10:00'::time,'UTC'),
    public.desktop_unique_slot_instant('2027-09-11'::date+'11:00'::time,'UTC'),1,1);
-- desktop_record_lineage is internal, so the portable identities of this
-- fixture are read here, as its owner, and every review and apply below runs
-- as the synthetic administrator.
SELECT public.desktop_record_lineage(:'org','locations',:'park') AS venue_id,
       public.desktop_record_lineage(:'org','fields',:'ground') AS field_id,
       public.desktop_record_lineage(:'org','field_subunits',:'section') AS section_id,
       public.desktop_record_lineage(:'org','practice_slots',:'practice') AS practice_id,
       public.desktop_record_lineage(:'org','game_slots',:'game') AS game_id,
       public.desktop_record_lineage(:'org','season_settings',:'season') AS season_id \gset
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
CREATE FUNCTION pg_temp.image(org uuid,snapshot jsonb,lineage uuid) RETURNS jsonb LANGUAGE sql VOLATILE AS $fn$
 SELECT v->'content' FROM jsonb_array_elements(public.desktop_read_organization_snapshot(org,(snapshot->>'snapshotId')::uuid,NULL,100)->'records') v WHERE v->>'lineage'=lineage::text
$fn$;
CREATE FUNCTION pg_temp.propose(org uuid,op uuid,rev text,lineage uuid,prior jsonb,incoming jsonb) RETURNS jsonb LANGUAGE sql VOLATILE AS $fn$
 SELECT public.desktop_preview_organization_changes(org,op,org,rev::bigint,jsonb_build_array(jsonb_build_object('lineage',lineage,'base',prior,'incoming',incoming)))
$fn$;
SELECT public.desktop_begin_organization_snapshot(:'org') frame \gset
SELECT pg_temp.image(:'org',:'frame',:'venue_id') AS venue,pg_temp.image(:'org',:'frame',:'field_id') AS ground_image,
       pg_temp.image(:'org',:'frame',:'section_id') AS section_image,
       pg_temp.image(:'org',:'frame',:'practice_id') AS practice_image,
       pg_temp.image(:'org',:'frame',:'game_id') AS game_image \gset

-- 1-2. A venue's name.
SELECT jsonb_set(:'venue'::jsonb,'{data,name}','"Riverside Fields"') AS renamed_venue \gset
SELECT pg_temp.propose(:'org',:'venue_op',:'frame'::jsonb->>'revision',:'venue_id',:'venue',:'renamed_venue') venue_review \gset
SELECT ok(:'venue_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'venue_review'::jsonb#>>'{changes,0,label}'='Venue',
  'a venue rename is reviewed as a venue change');
SELECT public.desktop_apply_organization_changes(:'org',(:'venue_review'::jsonb->>'previewId')::uuid,:'venue_op','{}');
SELECT is((SELECT name FROM public.locations WHERE id=:'park'),'Riverside Fields','the ordinary venue reader has the new name');

-- 3. Nothing else about a venue travels this path.
SELECT public.desktop_begin_organization_snapshot(:'org') after_venue \gset
SELECT jsonb_set(pg_temp.image(:'org',:'after_venue',:'venue_id'),'{data,address}','"500 River Road"') AS moved_venue \gset
SELECT pg_temp.propose(:'org',:'scope_op',:'after_venue'::jsonb->>'revision',:'venue_id',
  pg_temp.image(:'org',:'after_venue',:'venue_id'),:'moved_venue') scope_review \gset
SELECT ok(:'scope_review'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,
  'a venue change other than its name is refused with a reason to review in Field Management');

-- 4. A field's name.
SELECT jsonb_set(:'ground_image'::jsonb,'{data,name}','"North Pitch A"') AS renamed_field \gset
SELECT pg_temp.propose(:'org',:'field_op',:'after_venue'::jsonb->>'revision',:'field_id',:'ground_image',:'renamed_field') field_review \gset
SELECT ok(:'field_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'field_review'::jsonb#>>'{changes,0,label}'='Field',
  'a field rename is reviewed as a field change');
SELECT public.desktop_apply_organization_changes(:'org',(:'field_review'::jsonb->>'previewId')::uuid,:'field_op','{}');
SELECT is((SELECT name FROM public.fields WHERE id=:'ground'),'North Pitch A','the ordinary field reader has the new name');
SELECT is((SELECT array_agg(label ORDER BY label) FROM public.field_subunits WHERE field_id=:'ground'),
  ARRAY['Full','Half A','Half B'],'renaming an adopted half-size field adds no section of its own spelling');
SELECT is((SELECT count(*) FROM public.practice_slots WHERE organization_id=:'org' AND field_subunit_id=:'section'),1::bigint,
  'the booking on that half still names the same section');

-- 5-6. A game slot's capacity, never below one.
SELECT public.desktop_begin_organization_snapshot(:'org') after_field \gset
SELECT jsonb_set(pg_temp.image(:'org',:'after_field',:'game_id'),'{data,capacity}','3') AS wider_slot \gset
SELECT pg_temp.propose(:'org',:'capacity_op',:'after_field'::jsonb->>'revision',:'game_id',
  pg_temp.image(:'org',:'after_field',:'game_id'),:'wider_slot') capacity_review \gset
SELECT ok(:'capacity_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'capacity_review'::jsonb#>>'{changes,0,label}'='Game slot',
  'a game slot capacity change is reviewed as a game slot change');
SELECT public.desktop_apply_organization_changes(:'org',(:'capacity_review'::jsonb->>'previewId')::uuid,:'capacity_op','{}');
SELECT is((SELECT capacity FROM public.game_slots WHERE id=:'game'),3::smallint,'the ordinary game slot reader has the new capacity');
SELECT throws_ok(format('SELECT public.admin_update_game_slot_capacity(%L,%L,0::smallint)',:'org',:'game'),'22023',NULL,
  'a game slot still holds at least one game');

-- 7. A practice slot's window, in place.
SELECT public.desktop_begin_organization_snapshot(:'org') after_capacity \gset
SELECT jsonb_set(jsonb_set(pg_temp.image(:'org',:'after_capacity',:'practice_id'),'{data,start_time}','"18:00"'),
  '{data,end_time}','"19:00"') AS later_practice \gset
SELECT pg_temp.propose(:'org',:'window_op',:'after_capacity'::jsonb->>'revision',:'practice_id',
  pg_temp.image(:'org',:'after_capacity',:'practice_id'),:'later_practice') window_review \gset
SELECT ok(:'window_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'window_review'::jsonb#>>'{changes,0,label}'='Practice slot',
  'a practice slot retiming is reviewed as a practice slot change');
SELECT public.desktop_apply_organization_changes(:'org',(:'window_review'::jsonb->>'previewId')::uuid,:'window_op','{}');
SELECT is((SELECT jsonb_build_array(id,start_time::text,end_time::text) FROM public.practice_slots WHERE id=:'practice'),
  jsonb_build_array(:'practice'::uuid,'18:00:00','19:00:00'),'the slot keeps its identity and holds the new window');

-- 8. A field section's last date.
SELECT public.desktop_begin_organization_snapshot(:'org') after_window \gset
SELECT jsonb_set(pg_temp.image(:'org',:'after_window',:'section_id'),'{effectiveTo}','"2027-10-31"') AS retired_section \gset
SELECT pg_temp.propose(:'org',:'section_op',:'after_window'::jsonb->>'revision',:'section_id',
  pg_temp.image(:'org',:'after_window',:'section_id'),:'retired_section') section_review \gset
SELECT ok(:'section_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'section_review'::jsonb#>>'{changes,0,label}'='Field section',
  'a field section''s last date is reviewed as a section change');
SELECT public.desktop_apply_organization_changes(:'org',(:'section_review'::jsonb->>'previewId')::uuid,:'section_op','{}');
SELECT is((SELECT effective_to::text FROM public.field_subunits WHERE id=:'section'),'2027-10-31',
  'the ordinary section reader has the new last date');
SELECT public.desktop_begin_organization_snapshot(:'org') after_section \gset
SELECT ok(pg_temp.propose(:'org',gen_random_uuid(),:'after_section'::jsonb->>'revision',:'section_id',
  pg_temp.image(:'org',:'after_section',:'section_id'),
  pg_temp.image(:'org',:'after_section',:'section_id')-'effectiveTo')#>>'{changes,0,blockedReason}' IS NOT NULL,
  'a section whose last date was removed offline is left for Field Management');

-- 9. A venue the organization does not hold is not created this way, and the
-- edits reach the next download.
SELECT public.desktop_begin_organization_snapshot(:'org') final \gset
SELECT gen_random_uuid() AS newcomer \gset
SELECT pg_temp.propose(:'org',:'add_op',:'final'::jsonb->>'revision',:'newcomer',jsonb_set(:'venue'::jsonb,'{data,id}',to_jsonb(:'newcomer'::text)),
  jsonb_build_object('kind','facility','season',NULL,'data',jsonb_build_object('kind','location','id',:'newcomer',
    'name','Another Park','lighting_available',false,'latitude',NULL,'longitude',NULL))) add_review \gset
SELECT ok(:'add_review'::jsonb#>>'{changes,0,blockedReason}' IS NOT NULL,'a venue this organization does not hold is not added by an edit');
SELECT is(jsonb_build_array(pg_temp.image(:'org',:'final',:'venue_id')#>>'{data,name}',
    pg_temp.image(:'org',:'final',:'field_id')#>>'{data,name}',
    pg_temp.image(:'org',:'final',:'game_id')#>>'{data,capacity}',
    pg_temp.image(:'org',:'final',:'practice_id')#>>'{data,start_time}',
    pg_temp.image(:'org',:'final',:'section_id')->>'effectiveTo'),
  '["Riverside Fields","North Pitch A","3","18:00","2027-10-31"]'::jsonb,
  'a subsequent download carries every applied value');

-- 10. The desktop's own record of the rename, kept as it was written.
SELECT jsonb_build_object('kind','history','league',:'org','actor',:'remote_actor','revision',12,
  'occurred','2027-09-02T09:00:00.000Z','action','saveFacility','changes',jsonb_build_object('source','admin',
  'seasonId',:'season_id','before',:'venue'::jsonb->'data','after',:'renamed_venue'::jsonb->'data')) AS event \gset
SELECT pg_temp.propose(:'org',:'history_op',:'final'::jsonb->>'revision',:'history',NULL,:'event') history_review \gset
SELECT ok(:'history_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL AND :'history_review'::jsonb#>>'{changes,0,action}'='add',
  'the desktop''s own record of the rename is accepted');
SELECT public.desktop_apply_organization_changes(:'org',(:'history_review'::jsonb->>'previewId')::uuid,:'history_op','{}');
SELECT public.desktop_begin_organization_snapshot(:'org') with_history \gset
SELECT is(pg_temp.image(:'org',:'with_history',:'history'),:'event'::jsonb,
  'a later download returns that record with its original actor and values');

-- 11. A field of this organization's own making, and one holding both
-- spellings at once.
SELECT public.admin_create_field(:'org',:'park','South Pitch',NULL,NULL,true,1,true)->>'id' AS hosted_field \gset
SELECT is((SELECT array_agg(label ORDER BY label) FROM public.field_subunits WHERE field_id=:'hosted_field'::uuid),
  ARRAY['A','B'],'a hosted field keeps the two halves it spells itself');
SELECT public.desktop_begin_organization_snapshot(:'org') hosted_frame \gset
SELECT is((SELECT array_agg(v->'content'->>'label' ORDER BY v->'content'->>'label')
    FROM jsonb_array_elements(public.desktop_read_organization_snapshot(:'org',(:'hosted_frame'::jsonb->>'snapshotId')::uuid,NULL,100)->'records') v
   WHERE v->'content'->>'kind'='subfield'),
  ARRAY['A','B','Full','Half A','Half B'],'a download carries every section with the label it was saved with');
RESET ROLE;
INSERT INTO public.field_subunits(id,organization_id,field_id,label) VALUES(gen_random_uuid(),:'org',:'ground','A');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',:'alice',true);
SELECT public.desktop_begin_organization_snapshot(:'org') mixed \gset
SELECT jsonb_set(pg_temp.image(:'org',:'mixed',:'field_id'),'{data,name}','"North Pitch B"') AS renamed_again \gset
SELECT gen_random_uuid() AS mixed_op \gset
SELECT pg_temp.propose(:'org',:'mixed_op',:'mixed'::jsonb->>'revision',:'field_id',
  pg_temp.image(:'org',:'mixed',:'field_id'),:'renamed_again') mixed_review \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'mixed_review'::jsonb->>'previewId')::uuid,:'mixed_op','{}');
SELECT is((SELECT array_agg(label ORDER BY label) FROM public.field_subunits WHERE field_id=:'ground'),
  ARRAY['A','Full','Half A','Half B'],'a field holding both spellings keeps every section, merged with nothing');

-- 12. The two shapes of an optional value: a hosted slot omits its label, the
-- portable form sends it as an explicit null. Both describe the same slot.
SELECT public.desktop_begin_organization_snapshot(:'org') shapes \gset
SELECT gen_random_uuid() AS null_op,gen_random_uuid() AS label_op \gset
SELECT jsonb_set(jsonb_set(jsonb_set(pg_temp.image(:'org',:'shapes',:'practice_id'),'{data,label}','null'),
  '{data,start_time}','"19:00"'),'{data,end_time}','"20:00"') AS portable_shape \gset
SELECT ok(pg_temp.image(:'org',:'shapes',:'practice_id')#>'{data}' ? 'label' IS NOT TRUE,
  'the hosted slot leaves its unset label out altogether');
SELECT pg_temp.propose(:'org',:'null_op',:'shapes'::jsonb->>'revision',:'practice_id',
  pg_temp.image(:'org',:'shapes',:'practice_id'),:'portable_shape') null_review \gset
SELECT ok(:'null_review'::jsonb#>>'{changes,0,blockedReason}' IS NULL,
  'a retiming that names the unset label explicitly is reviewed like any other');

-- 13. The window's two ends travel together: naming only the end, or only the
-- start, is the same reviewed change as naming both.
SELECT public.desktop_apply_organization_changes(:'org',(:'null_review'::jsonb->>'previewId')::uuid,:'null_op','{}');
SELECT public.desktop_begin_organization_snapshot(:'org') ends \gset
SELECT gen_random_uuid() AS end_op,gen_random_uuid() AS start_op \gset
SELECT jsonb_set(pg_temp.image(:'org',:'ends',:'practice_id'),'{data,end_time}','"20:30"') AS later_end \gset
SELECT pg_temp.propose(:'org',:'end_op',:'ends'::jsonb->>'revision',:'practice_id',
  pg_temp.image(:'org',:'ends',:'practice_id'),:'later_end') end_review \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'end_review'::jsonb->>'previewId')::uuid,:'end_op','{}');
SELECT is((SELECT jsonb_build_array(start_time::text,end_time::text) FROM public.practice_slots WHERE id=:'practice'),
  '["19:00:00","20:30:00"]'::jsonb,'a change to the end alone is reviewed and written');
SELECT public.desktop_begin_organization_snapshot(:'org') starts \gset
SELECT jsonb_set(pg_temp.image(:'org',:'starts',:'practice_id'),'{data,start_time}','"19:15"') AS later_start \gset
SELECT pg_temp.propose(:'org',:'start_op',:'starts'::jsonb->>'revision',:'practice_id',
  pg_temp.image(:'org',:'starts',:'practice_id'),:'later_start') start_review \gset
SELECT public.desktop_apply_organization_changes(:'org',(:'start_review'::jsonb->>'previewId')::uuid,:'start_op','{}');
SELECT is((SELECT jsonb_build_array(start_time::text,end_time::text) FROM public.practice_slots WHERE id=:'practice'),
  '["19:15:00","20:30:00"]'::jsonb,'a change to the start alone keeps the end it was given');

SELECT finish();
ROLLBACK;
