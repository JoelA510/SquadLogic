BEGIN;
SELECT plan(7);
SELECT gen_random_uuid() org,gen_random_uuid() season,gen_random_uuid() team,gen_random_uuid() slot,gen_random_uuid() run \gset
-- toPersistenceAssignment represents a newly generated placement with an explicit
-- null identity and no provenance until practice-persistence creates the assignment.
SELECT jsonb_build_object('parameters',jsonb_build_object('organizationId',:'org','teamCount',1,'slotCount',1,'lockedCount',0,'timezone','UTC','schoolDayEnd',null),
 'results',jsonb_build_object('metricsArm','core','summary',jsonb_build_object('totalTeams',1,'assignedTeams',1,'unassignedTeams',0,'assignmentsRead',1,
 'assignmentsCounted',1,'assignmentRate',1,'manualFollowUpRate',0,'dateModel','dated'),'assignments',jsonb_build_array(jsonb_build_object('id',null,
 'teamId',:'team','slotId',:'slot','source','auto','assignedVia',null,'effectiveDateRange',null)))) report \gset
SELECT ok(public.desktop_valid_practice_report(:'report'),'a newly generated placement can retain both explicit nulls');
SELECT is(public.desktop_practice_report_ids(:'org',:'report',ARRAY[]::text[])#>'{results,assignments,0}',:'report'::jsonb#>'{results,assignments,0}',
 'translating a generated assignment preserves its empty identity, provenance, team and slot');
SELECT ok((SELECT bool_and(public.desktop_valid_practice_report(jsonb_set(:'report','{results,assignments,0,assignedVia}',to_jsonb(v))))
 FROM (VALUES('repair'::text),('recommendation'::text)) methods(v)),'held placements retain the provenance recorded by practice repair and by an enacted recommendation');
SELECT ok(NOT public.desktop_valid_practice_report(jsonb_set(:'report','{results,assignments,0,assignedVia}','"unrecognized"')),
 'unsupported provenance still requires an updated client');
INSERT INTO public.organizations(id,name,slug) VALUES(:'org','Practice reports','practice-reports-spec');
INSERT INTO public.season_settings(id,organization_id,name,season_year,status,timezone)
VALUES(:'season',:'org','Summer',2027,'active','UTC');
SELECT '{"seedScore":0.8,"bestScore":1,"improvement":0.2,"iterations":100,"restarts":1,"elapsedMs":20,"terminationReason":"max-iterations"}'::jsonb optimizer \gset
SELECT public.desktop_run_receipt(jsonb_populate_record(NULL::public.scheduler_runs,jsonb_build_object(
 'id',:'run','organization_id',:'org','season_settings_id',:'season','run_type','practice','status','completed',
 'parameters',:'report'::jsonb->'parameters','results',(:'report'::jsonb->'results')||jsonb_build_object('optimization',:'optimizer'::jsonb),
 'metrics',:'optimizer'::jsonb,'created_at','2027-02-01T10:00:02Z','started_at','2027-02-01T10:00:01Z',
 'completed_at','2027-02-01T10:00:00Z','updated_at','2027-02-01T10:00:02Z'))) receipt \gset
SELECT is((:'receipt'::jsonb#>>'{receipt,outcome,startedAt}')::timestamptz,'2027-02-01T10:00:01Z'::timestamptz,
 'the original Edge start survives even when it was recorded after the browser finished');
SELECT is((:'receipt'::jsonb#>>'{receipt,completedAt}')::timestamptz,'2027-02-01T10:00:00Z'::timestamptz,
 'the original browser finish remains independently observable');
SELECT is(:'receipt'::jsonb#>'{receipt,outcome,practiceReview,optimizerMetrics}',:'optimizer'::jsonb,
 'the optimizer counters and scores retain their original values');
SELECT * FROM finish();
ROLLBACK;
