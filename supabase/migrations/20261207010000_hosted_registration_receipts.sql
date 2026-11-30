-- Export completed web registration work as a reviewed receipt, without copying staged player rows or a storage locator.
CREATE FUNCTION public.desktop_valid_registration_review(item jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT CASE WHEN extensions.jsonb_matches_schema($schema${"type":"object","properties":{"startedAt":{"anyOf":[{"type":"string","format":"date-time","maxLength":64},{"type":"null"}]},"heartbeatAt":{"anyOf":[{"type":"string","format":"date-time","maxLength":64},{"type":"null"}]},"progressPercent":{"anyOf":[{"type":"integer","minimum":0,"maximum":100},{"type":"null"}]},"usesSeasonAgeRule":{"type":"boolean"},"ageRuleRevision":{"anyOf":[{"type":"string","pattern":"^(0|[1-9][0-9]{0,18})$"},{"type":"null"}]},"finalize":{"anyOf":[{"type":"object","properties":{"status":{"enum":["completed","completed_with_warnings","failed"]},"staged_rows":{"type":"integer","minimum":0,"maximum":4294967295},"promoted_rows":{"type":"integer","minimum":0,"maximum":4294967295},"updated_players":{"type":"integer","minimum":0,"maximum":4294967295},"waitlisted_rows":{"type":"integer","minimum":0,"maximum":4294967295},"inserted_players":{"type":"integer","minimum":0,"maximum":4294967295},"created_divisions":{"type":"integer","minimum":0,"maximum":4294967295},"valid_staged_rows":{"type":"integer","minimum":0,"maximum":4294967295},"total_promoted_rows":{"type":"integer","minimum":0,"maximum":4294967295},"without_external_id":{"type":"integer","minimum":0,"maximum":4294967295},"validation_error_rows":{"type":"integer","minimum":0,"maximum":4294967295},"duplicate_external_rows":{"type":"integer","minimum":0,"maximum":4294967295},"unmatched_division_rows":{"type":"integer","minimum":0,"maximum":4294967295}},"required":["status"],"additionalProperties":false},{"type":"null"}]},"buddyPairs":{"anyOf":[{"type":"object","properties":{"status":{"enum":["completed","completed_with_warnings","failed"]},"promoted_rows":{"type":"integer","minimum":0,"maximum":4294967295},"requested_rows":{"type":"integer","minimum":0,"maximum":4294967295},"self_request_rows":{"type":"integer","minimum":0,"maximum":4294967295},"materialized_pairs":{"type":"integer","minimum":0,"maximum":4294967295},"invalid_code_groups":{"type":"integer","minimum":0,"maximum":4294967295},"existing_relationships":{"type":"integer","minimum":0,"maximum":4294967295},"inserted_relationships":{"type":"integer","minimum":0,"maximum":4294967295},"unmatched_request_rows":{"type":"integer","minimum":0,"maximum":4294967295},"candidate_relationships":{"type":"integer","minimum":0,"maximum":4294967295},"unmatched_promoted_rows":{"type":"integer","minimum":0,"maximum":4294967295},"missing_external_id_rows":{"type":"integer","minimum":0,"maximum":4294967295},"nonreciprocal_request_rows":{"type":"integer","minimum":0,"maximum":4294967295},"cross_division_request_rows":{"type":"integer","minimum":0,"maximum":4294967295}},"required":["status"],"additionalProperties":false},{"type":"null"}]},"efficiency":{"anyOf":[{"type":"object","properties":{"latency":{"type":"number","minimum":0},"efficiency":{"anyOf":[{"type":"number","minimum":0,"maximum":100},{"type":"null"}]},"needs_confirmation":{"type":"array","maxItems":100,"items":{"enum":["Registration ID","First Name","Last Name","Date of Birth","Division","Player ID","Program","Program Name","Team","Team Name","Gender","Status","Registration Status","Natural Age","Play Up","Friend Request"]}}},"required":[],"additionalProperties":false},{"type":"null"}]}},"required":["startedAt","heartbeatAt","progressPercent","usesSeasonAgeRule","ageRuleRevision","finalize","buddyPairs","efficiency"],"additionalProperties":false}$schema$,item)
    THEN coalesce((item->>'ageRuleRevision')::numeric <= 9223372036854775807,true) ELSE false END
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_registration_review(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_hosted_registration_receipt(j public.import_jobs) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE review jsonb; label text=regexp_replace(j.storage_path,'^.*/',''); result jsonb=j.warning_summary->'finalize';
BEGIN
  IF j.job_type<>'registration' OR j.status<>'completed' OR j.completed_at IS NULL OR j.created_at>j.completed_at
    OR j.season_settings_id IS NULL OR NOT EXISTS(SELECT FROM public.season_settings s WHERE s.id=j.season_settings_id AND s.organization_id=j.organization_id)
    OR (j.age_rule_season_id IS NOT NULL AND j.age_rule_season_id<>j.season_settings_id)
    OR (j.storage_path IS NOT NULL AND (label='' OR label<>btrim(label) OR char_length(label)>200 OR label IN ('.','..') OR label~'[[:cntrl:]:*?"<>|]' OR strpos(label,chr(92))>0))
    OR j.total_rows<0 OR j.processed_rows<0 OR (j.processed_rows>j.total_rows AND NOT coalesce(
      j.total_rows=0 AND result->'total_promoted_rows'=to_jsonb(j.processed_rows),false))
    OR (j.error_summary IS NOT NULL AND j.error_summary NOT IN ('{}'::jsonb,'{"rowErrors":[]}'::jsonb))
    OR (j.warning_summary IS NOT NULL AND (jsonb_typeof(j.warning_summary)<>'object' OR j.warning_summary-ARRAY['finalize','buddy_pairs']<>'{}'::jsonb))
  THEN RETURN NULL; END IF;
  review=jsonb_build_object('startedAt',j.started_at,'heartbeatAt',j.last_heartbeat_at,'progressPercent',j.progress_percent,
    'usesSeasonAgeRule',j.age_rule_season_id IS NOT NULL,'ageRuleRevision',j.age_rule_revision::text,'finalize',result,
    'buddyPairs',j.warning_summary->'buddy_pairs','efficiency',j.efficiency_metadata);
  IF NOT public.desktop_valid_registration_review(review) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('kind','operationReceipt','season',public.desktop_record_lineage(j.organization_id,'season_settings',j.season_settings_id),
    'receipt',jsonb_build_object('operationKind','registrations','source','hosted','status','completed','createdAt',j.created_at,'completedAt',j.completed_at,
      'actor',j.created_by,'sourceLabel',label,'totalRows',j.total_rows,'processedRows',j.processed_rows,
      'counts',jsonb_build_object('created',result->'inserted_players','updated',result->'updated_players','unmatched',result->'unmatched_division_rows',
        'unchanged',NULL,'warnings',NULL,'errors',result->'validation_error_rows','deleted',NULL,'restored',NULL,'blocked',NULL),
      'effectSet',jsonb_build_object('kind','unavailable','reason','sourceOnly'),'outcome',jsonb_build_object('kind','import','registrationReview',review)));
END
$fn$;
REVOKE ALL ON FUNCTION public.desktop_hosted_registration_receipt(public.import_jobs) FROM PUBLIC,anon,authenticated,service_role;
DO $guard$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_core_projection(uuid,uuid)'::regprocedure) IS DISTINCT FROM '75b54e76fdb2a4c8afb4d8dff5628742' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_core_projection(uuid,uuid)'::regprocedure),'FUNCTION public.desktop_core_projection(','FUNCTION public.desktop_before_web_job_core_projection(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_before_web_job_core_projection(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $change$ DECLARE definition text=pg_get_functiondef('public.desktop_core_projection(uuid,uuid)'::regprocedure); BEGIN
  definition=replace(definition,$patch$    SELECT * FROM public.desktop_schedule_review_rows(p_org)$patch$,$patch$    SELECT 'import_jobs',j.id,public.desktop_hosted_registration_receipt(j),coalesce(j.completed_at,j.created_at) FROM public.import_jobs j WHERE j.organization_id=p_org
    UNION ALL
    SELECT * FROM public.desktop_schedule_review_rows(p_org)$patch$);
  EXECUTE definition;
END $change$;
DO $checked$ BEGIN IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_core_projection(uuid,uuid)'::regprocedure) IS DISTINCT FROM '230e22bc609595e4ebb23d35a9736a01' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF; END $checked$;
DO $change$ DECLARE fn regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7ae1470a62489784812b74b18da1edb1' THEN RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body'; END IF;
  stmt=replace(stmt,$part$      'import_jobs','import_application_records'$part$,$part$      'import_application_records'$part$);
  stmt=replace(stmt,$part$    IF cardinality(unhandled)>0$part$,$part$    IF EXISTS(SELECT FROM public.import_jobs j WHERE j.organization_id=p_organization_id AND public.desktop_hosted_registration_receipt(j) IS NULL) THEN unhandled=array_append(unhandled,'unavailable or unfinished import receipts'); END IF;
    IF cardinality(unhandled)>0$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '5e239a97f4cbeadbf40104ed05330e74' THEN RAISE EXCEPTION 'Unexpected desktop_begin_organization_snapshot body'; END IF;
END $change$;
DO $guard$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM '4de549cf3cf5f92c0a1d8bf2d44f87b7' THEN RAISE EXCEPTION 'Unexpected desktop_registration_valid_batch body'; END IF;
  EXECUTE replace(pg_get_functiondef('public.desktop_registration_valid_batch(jsonb)'::regprocedure),'FUNCTION public.desktop_registration_valid_batch(','FUNCTION public.desktop_before_web_job_registration_valid_batch(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_before_web_job_registration_valid_batch(jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.desktop_registration_valid_batch(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT CASE WHEN jsonb_typeof(p)<>'array' THEN false ELSE
    public.desktop_before_web_job_registration_valid_batch(coalesce((SELECT jsonb_agg(CASE WHEN entry#>'{receipt,outcome,registrationReview}' IS NULL THEN entry ELSE
      jsonb_set(jsonb_set(entry,'{receipt,source}','"local"'),'{receipt,outcome}','{"kind":"import"}') END ORDER BY ord)
      FROM jsonb_array_elements(p) WITH ORDINALITY x(entry,ord)),'[]')) AND
    NOT EXISTS(SELECT FROM jsonb_array_elements(p) entry WHERE entry#>'{receipt,outcome,registrationReview}' IS NOT NULL AND (
      entry->>'kind' IS DISTINCT FROM 'operationReceipt' OR entry#>>'{receipt,operationKind}' IS DISTINCT FROM 'registrations'
      OR entry#>>'{receipt,source}' IS DISTINCT FROM 'hosted' OR entry#>>'{receipt,status}' IS DISTINCT FROM 'completed'
      OR entry#>'{receipt,effectSet}' IS DISTINCT FROM '{"kind":"unavailable","reason":"sourceOnly"}'::jsonb
      OR (entry#>'{receipt,outcome}')-'registrationReview' IS DISTINCT FROM '{"kind":"import"}'::jsonb
      OR NOT public.desktop_valid_registration_review(entry#>'{receipt,outcome,registrationReview}'))) END
$fn$;
DO $checked$ BEGIN IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_registration_valid_batch(jsonb)'::regprocedure) IS DISTINCT FROM 'c906fd412a474fbacc0f2d5454357d91' THEN RAISE EXCEPTION 'Unexpected desktop_registration_valid_batch body'; END IF; END $checked$;

-- Some completed web imports retain the initial zero estimate. Require independent final counts.
DO $change$ DECLARE fn regprocedure='public.desktop_check_registration_graph(uuid,jsonb)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'c34c979911b7c55bb5f828a2b20adff6' THEN RAISE EXCEPTION 'Unexpected desktop_check_registration_graph body'; END IF;
  EXECUTE replace(pg_get_functiondef(fn),$part$(p#>>'{receipt,processedRows}')::bigint>(p#>>'{receipt,totalRows}')::bigint$part$,$part$((p#>>'{receipt,processedRows}')::bigint>(p#>>'{receipt,totalRows}')::bigint AND NOT coalesce(
                 p#>>'{receipt,source}'='hosted' AND p#>>'{receipt,totalRows}'='0'
                 AND p#>'{receipt,outcome,registrationReview,finalize,total_promoted_rows}'=p#>'{receipt,processedRows}',false))$part$);
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '74183e60c67dc9b56ed1dce7a855bbb2' THEN RAISE EXCEPTION 'Unexpected updated desktop_check_registration_graph body'; END IF;
END $change$;
