-- Four ordinary season edits — a practice series' end date, its lock, a coach's name and a
-- division's roster limits — reach a connected organization through the reviewed transfer.
-- Plan: docs/changes/2026-11-29-season-edit-sync.md
--
-- The two md5 guards below name the bodies of desktop_preview_organization_changes and
-- desktop_apply_organization_changes as 20261207130000 (the receiving slice) leaves them, which
-- is this migration's parent in repository order. A deployment whose bodies differ fails this
-- migration instead of receiving a different function. Each replacement is also checked
-- afterwards, so a substitution whose anchor stopped matching fails here rather than silently
-- installing the body unchanged. The substitutions insert beside the receiving slice's own
-- branches (its facility-permit branch stays immediately before the player branch).

INSERT INTO public.audit_actions(action) VALUES ('coach.updated') ON CONFLICT DO NOTHING;

-- The hosted app has never had a coach editor: a coach's name could only be corrected by
-- re-importing the roster file. This is the ordinary narrow writer for that one field, beside
-- admin_update_coach_status, which keeps the status lifecycle rules to itself.
-- It answers with the coach's identity and name only: a coach row carries contact columns, and no
-- writer a signed-in caller may execute returns one (20261025010000).
CREATE FUNCTION public.admin_update_coach(p_coach_id uuid,p_changes jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $fn$
DECLARE
    v_coach public.coaches%ROWTYPE;
    v_name text;
BEGIN
    IF p_coach_id IS NULL OR jsonb_typeof(p_changes) IS DISTINCT FROM 'object'
       OR NOT (p_changes ? 'full_name') OR p_changes-ARRAY['full_name'] <> '{}'::jsonb THEN
        RAISE EXCEPTION 'admin_update_coach accepts a full_name only' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_coach FROM public.coaches WHERE id = p_coach_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'coach % not found', p_coach_id USING ERRCODE = 'P0002';
    END IF;
    IF auth.uid() IS NULL OR NOT public.is_org_admin(v_coach.organization_id) THEN
        RAISE EXCEPTION 'Access denied: admin required for organization %', v_coach.organization_id
            USING ERRCODE = '42501';
    END IF;
    v_name := btrim(coalesce(p_changes->>'full_name',''));
    IF v_name = '' OR length(v_name) > 160 OR v_name ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'A coach needs a name of 1 to 160 ordinary characters' USING ERRCODE = '22023';
    END IF;
    IF v_name IS DISTINCT FROM v_coach.full_name THEN
        -- coaches_set_timestamp keeps updated_at current.
        UPDATE public.coaches SET full_name = v_name
         WHERE id = p_coach_id AND organization_id = v_coach.organization_id;
        PERFORM public.record_audit_event(v_coach.organization_id,'coach.updated','coach',p_coach_id,
            jsonb_build_object('coach_id',p_coach_id,'previous_full_name',v_coach.full_name,'full_name',v_name));
    END IF;
    RETURN jsonb_build_object('id',p_coach_id,'full_name',v_name);
END;
$fn$;
COMMENT ON FUNCTION public.admin_update_coach(uuid,jsonb) IS
    'Audited org-admin correction of one coach''s full name. Status, email, certifications and children keep their own writers.';
REVOKE ALL ON FUNCTION public.admin_update_coach(uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_update_coach(uuid,jsonb) TO authenticated,service_role;

-- One saved weekly series' dates and lock. It never relocates the series: the slot, team, field
-- and weekday stay as saved, so persist_practice_schedule and enact_practice_recommendation
-- remain the only writers that re-plan a schedule. capture_practice_versions records the
-- ordinary before/after practice version for a date change; a lock lives in its own table, so
-- this writer touches the desktop record version explicitly for it.
CREATE FUNCTION public.admin_update_practice_series(p_assignment_id uuid,p_changes jsonb)
RETURNS public.practice_assignments LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $fn$
DECLARE
    v_row public.practice_assignments%ROWTYPE;
    v_slot public.practice_slots%ROWTYPE;
    v_locked_before boolean;
    v_locked_after boolean;
    v_first date;
    v_last date;
    v_range daterange;
    v_before daterange;
BEGIN
    IF p_assignment_id IS NULL OR jsonb_typeof(p_changes) IS DISTINCT FROM 'object'
       OR p_changes = '{}'::jsonb OR p_changes-ARRAY['firstDate','lastDate','locked'] <> '{}'::jsonb THEN
        RAISE EXCEPTION 'admin_update_practice_series accepts firstDate, lastDate and locked only'
            USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_row FROM public.practice_assignments WHERE id = p_assignment_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'practice assignment % not found', p_assignment_id USING ERRCODE = 'P0002';
    END IF;
    IF auth.uid() IS NULL OR NOT public.is_org_admin(v_row.organization_id) THEN
        RAISE EXCEPTION 'Access denied: admin required for organization %', v_row.organization_id
            USING ERRCODE = '42501';
    END IF;
    v_before := v_row.effective_date_range;
    SELECT * INTO v_slot FROM public.practice_slots
     WHERE id = coalesce(v_row.practice_slot_id,v_row.slot_id) AND organization_id = v_row.organization_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'This practice has no weekly slot to validate its dates against'
            USING ERRCODE = '22023';
    END IF;
    -- A hosted practice with no recorded lock reads as locked, the way the snapshot reports it.
    SELECT coalesce((SELECT l.locked FROM public.desktop_practice_locks l
        WHERE l.organization_id = v_row.organization_id AND l.assignment_id = p_assignment_id),true)
      INTO v_locked_before;
    v_locked_after := coalesce((p_changes->>'locked')::boolean,v_locked_before);
    v_first := coalesce((p_changes->>'firstDate')::date,lower(v_before));
    v_last := coalesce((p_changes->>'lastDate')::date,upper(v_before)-1);
    IF v_first IS NULL OR v_last IS NULL OR v_first > v_last THEN
        RAISE EXCEPTION 'A practice series runs from its first date to its last' USING ERRCODE = '22023';
    END IF;
    IF v_slot.valid_from IS NOT NULL AND v_first < v_slot.valid_from THEN
        RAISE EXCEPTION 'The series starts before its weekly slot is available' USING ERRCODE = '22023';
    END IF;
    IF v_slot.valid_until IS NOT NULL AND v_last > v_slot.valid_until THEN
        RAISE EXCEPTION 'The series ends after its weekly slot stops being available' USING ERRCODE = '22023';
    END IF;
    v_range := daterange(v_first,v_last,'[]');
    IF v_range IS DISTINCT FROM v_before AND v_locked_before AND v_locked_after THEN
        RAISE EXCEPTION 'Unlock this practice before changing its dates' USING ERRCODE = '22023';
    END IF;
    IF v_range IS DISTINCT FROM v_before THEN
        -- practice_assignments_set_timestamp keeps updated_at current.
        UPDATE public.practice_assignments SET effective_date_range = v_range WHERE id = p_assignment_id;
    END IF;
    IF v_locked_after IS DISTINCT FROM v_locked_before THEN
        INSERT INTO public.desktop_practice_locks(organization_id,assignment_id,locked)
            VALUES(v_row.organization_id,p_assignment_id,v_locked_after)
          ON CONFLICT(assignment_id) DO UPDATE SET locked = excluded.locked;
        -- desktop_practice_locks carries no revision trigger of its own. Without this the
        -- downloaded lock would change while the organization's revision stood still.
        PERFORM public.desktop_record_version_touch(v_row.organization_id,'practice_assignments',p_assignment_id);
    END IF;
    IF v_range IS NOT DISTINCT FROM v_before AND v_locked_after IS NOT DISTINCT FROM v_locked_before THEN
        RETURN v_row;
    END IF;
    SELECT * INTO v_row FROM public.practice_assignments WHERE id = p_assignment_id;
    PERFORM public.record_audit_event(v_row.organization_id,'practice.saved','practice_assignments',p_assignment_id,
        jsonb_build_object('assignment_id',p_assignment_id,'changes',p_changes,
            'before',jsonb_build_object('effective_date_range',v_before,'locked',v_locked_before),
            'after',jsonb_build_object('effective_date_range',v_row.effective_date_range,'locked',v_locked_after)));
    RETURN v_row;
END;
$fn$;
COMMENT ON FUNCTION public.admin_update_practice_series(uuid,jsonb) IS
    'Audited org-admin edit of one saved practice series'' date range and lock. Never moves the series to another slot, team, field or weekday; refuses a range outside the weekly slot''s availability and a date change to a series that stays locked.';
REVOKE ALL ON FUNCTION public.admin_update_practice_series(uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_update_practice_series(uuid,jsonb) TO authenticated,service_role;

-- The closed wire schema for a dated practice series and the local history entry that records an
-- edit to one. The frame matches the practice assignment a saved scheduling review carries.
CREATE FUNCTION public.desktop_valid_sync_practice_batch(p jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
    SELECT extensions.jsonb_matches_schema($schema$
{
  "$schema":"http://json-schema.org/draft-07/schema#",
  "type":"array","maxItems":100000,
  "items":{"oneOf":[{"$ref":"#/definitions/series"},{"$ref":"#/definitions/moveEvent"}]},
  "definitions":{
    "id":{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},
    "date":{"type":"string","format":"date","pattern":"^\\d{4}-\\d{2}-\\d{2}$"},
    "at":{"type":"string","format":"date-time","pattern":"^\\d{4}-\\d{2}-\\d{2}T.*(Z|[+-]\\d{2}:\\d{2})$"},
    "frame":{"type":"object","additionalProperties":false,
      "properties":{"id":{"$ref":"#/definitions/id"},"divisionId":{"$ref":"#/definitions/id"},
        "teamId":{"$ref":"#/definitions/id"},"slotId":{"$ref":"#/definitions/id"},
        "firstDate":{"$ref":"#/definitions/date"},"lastDate":{"$ref":"#/definitions/date"},"locked":{"type":"boolean"}},
      "required":["id","divisionId","teamId","slotId","firstDate","lastDate","locked"]},
    "series":{"type":"object","additionalProperties":false,
      "properties":{"kind":{"const":"schedule"},"season":{"$ref":"#/definitions/id"},
        "data":{"type":"object","additionalProperties":false,
          "properties":{"entry":{"const":"practice"},"division":{"$ref":"#/definitions/id"},
            "team":{"$ref":"#/definitions/id"},"slot":{"$ref":"#/definitions/id"},
            "firstDate":{"$ref":"#/definitions/date"},"lastDate":{"$ref":"#/definitions/date"},"locked":{"type":"boolean"}},
          "required":["entry","division","team","slot","firstDate","lastDate","locked"]}},
      "required":["kind","season","data"]},
    "moveEvent":{"type":"object","additionalProperties":false,
      "properties":{"kind":{"const":"history"},"league":{"$ref":"#/definitions/id"},"actor":{"$ref":"#/definitions/id"},
        "revision":{"type":"integer","minimum":1,"maximum":9007199254740991},"occurred":{"$ref":"#/definitions/at"},
        "action":{"const":"changeSchedule.movePractice"},
        "changes":{"type":"object","additionalProperties":false,
          "properties":{"seasonId":{"$ref":"#/definitions/id"},"id":{"$ref":"#/definitions/id"},
            "before":{"$ref":"#/definitions/frame"},"after":{"$ref":"#/definitions/frame"}},
          "required":["seasonId","id","before","after"]}},
      "required":["kind","league","actor","revision","occurred","action","changes"]}
  }
}
$schema$::json,p)
$fn$;

-- Each translator returns exactly the patch the ordinary editor accepts, {} when the proposal
-- changes nothing the destination writes, and NULL when it touches anything this operation
-- cannot carry. The preview turns both of the latter into a named refusal.
CREATE FUNCTION public.desktop_coach_sync_patch(prior jsonb,proposal jsonb) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE before_data jsonb=prior->'data'; after_data jsonb=proposal->'data';
BEGIN
  IF prior->>'kind' IS DISTINCT FROM 'coach' OR proposal->>'kind' IS DISTINCT FROM 'coach'
    OR (prior-'data') IS DISTINCT FROM (proposal-'data')
    OR (before_data-ARRAY['fullName','modifiedBy','modifiedAt']) IS DISTINCT FROM (after_data-ARRAY['fullName','modifiedBy','modifiedAt'])
    OR NOT public.desktop_registration_valid_batch(jsonb_build_array(proposal)) THEN RETURN NULL; END IF;
  IF before_data->'fullName' IS NOT DISTINCT FROM after_data->'fullName' THEN RETURN '{}'::jsonb; END IF;
  RETURN jsonb_build_object('full_name',after_data->'fullName');
END $fn$;

CREATE FUNCTION public.desktop_division_sync_patch(prior jsonb,proposal jsonb) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE before_limits jsonb=prior->'rosterLimits'; after_limits jsonb=proposal->'rosterLimits';
BEGIN
  IF prior->>'kind' IS DISTINCT FROM 'division' OR proposal->>'kind' IS DISTINCT FROM 'division'
    OR (prior-'rosterLimits') IS DISTINCT FROM (proposal-'rosterLimits')
    OR jsonb_typeof(before_limits) IS DISTINCT FROM 'object' OR jsonb_typeof(after_limits) IS DISTINCT FROM 'object'
    OR NOT public.desktop_registration_valid_batch(jsonb_build_array(proposal)) THEN RETURN NULL; END IF;
  IF (after_limits->>'minRosterSize')::int>(after_limits->>'targetTeamSize')::int
    OR (after_limits->>'targetTeamSize')::int>(after_limits->>'maxRosterSize')::int THEN RETURN NULL; END IF;
  IF before_limits IS NOT DISTINCT FROM after_limits THEN RETURN '{}'::jsonb; END IF;
  RETURN after_limits;
END $fn$;

CREATE FUNCTION public.desktop_practice_sync_patch(prior jsonb,proposal jsonb) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE before_data jsonb=prior->'data'; after_data jsonb=proposal->'data'; patch jsonb='{}'; k text;
BEGIN
  IF NOT public.desktop_practice_series_kind(prior) OR NOT public.desktop_practice_series_kind(proposal)
    OR (prior-'data') IS DISTINCT FROM (proposal-'data')
    OR (before_data-ARRAY['firstDate','lastDate','locked']) IS DISTINCT FROM (after_data-ARRAY['firstDate','lastDate','locked'])
    OR NOT public.desktop_valid_sync_practice_batch(jsonb_build_array(proposal))
    OR after_data->>'firstDate'>after_data->>'lastDate' THEN RETURN NULL; END IF;
  FOREACH k IN ARRAY ARRAY['firstDate','lastDate','locked'] LOOP
    IF before_data->k IS DISTINCT FROM after_data->k THEN patch=patch||jsonb_build_object(k,after_data->k); END IF;
  END LOOP;
  RETURN patch;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_sync_practice_batch(jsonb),public.desktop_coach_sync_patch(jsonb,jsonb),
    public.desktop_division_sync_patch(jsonb,jsonb),public.desktop_practice_sync_patch(jsonb,jsonb)
    FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_apply_coach_sync(org uuid,identity uuid,prior jsonb,proposal jsonb) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE patch jsonb; target uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  patch=public.desktop_coach_sync_patch(prior,proposal);
  IF patch IS NULL OR patch='{}' THEN RAISE EXCEPTION 'Review the supported coach changes before confirming.' USING ERRCODE='22023'; END IF;
  SELECT c.id INTO STRICT target FROM public.coaches c JOIN public.season_settings s
      ON s.organization_id=c.organization_id AND s.id=c.season_settings_id
    WHERE c.organization_id=org AND public.desktop_record_lineage(org,'coaches',c.id)=identity
      AND public.desktop_record_lineage(org,'season_settings',s.id)::text=proposal->>'season' AND s.status<>'completed'
    FOR UPDATE OF c;
  PERFORM public.admin_update_coach(target,patch);
  -- Record the offline editor after the write: the ordinary coach edit trigger clears it first.
  INSERT INTO public.desktop_registration_origins(organization_id,relation_name,local_id,original_actor,original_time)
    VALUES(org,'coaches',target,(proposal#>>'{data,modifiedBy}')::uuid,proposal#>>'{data,modifiedAt}')
    ON CONFLICT(organization_id,relation_name,local_id) DO UPDATE SET original_actor=excluded.original_actor,original_time=excluded.original_time;
END $fn$;

CREATE FUNCTION public.desktop_apply_division_sync(org uuid,identity uuid,prior jsonb,proposal jsonb) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE limits jsonb; target public.divisions%rowtype;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  limits=public.desktop_division_sync_patch(prior,proposal);
  IF limits IS NULL OR limits='{}' THEN RAISE EXCEPTION 'Review the supported division changes before confirming.' USING ERRCODE='22023'; END IF;
  SELECT d.* INTO STRICT target FROM public.divisions d JOIN public.season_settings s
      ON s.organization_id=d.organization_id AND s.id=d.season_settings_id
    WHERE d.organization_id=org AND public.desktop_record_lineage(org,'divisions',d.id)=identity
      AND public.desktop_record_lineage(org,'season_settings',s.id)::text=proposal->>'season' AND s.status<>'completed'
    FOR UPDATE OF d;
  -- The ordinary writer sets every team-generation column from its arguments. Pass the stored
  -- values for the ones this edit does not carry so unrelated metadata survives.
  PERFORM public.admin_upsert_division_settings(org,target.season_settings_id,target.id,target.name,
    (limits->>'maxRosterSize')::int,(limits->>'minRosterSize')::int,(limits->>'targetTeamSize')::int,
    target.team_count_override,target.min_teams,target.max_teams,target.plays_games);
END $fn$;

CREATE FUNCTION public.desktop_apply_practice_sync(org uuid,identity uuid,prior jsonb,proposal jsonb) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE patch jsonb; target uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  patch=public.desktop_practice_sync_patch(prior,proposal);
  IF patch IS NULL OR patch='{}' THEN RAISE EXCEPTION 'Review the supported practice changes before confirming.' USING ERRCODE='22023'; END IF;
  SELECT p.id INTO STRICT target FROM public.practice_assignments p
      JOIN public.teams t ON t.organization_id=p.organization_id AND t.id=p.team_id
      JOIN public.divisions d ON d.organization_id=p.organization_id AND d.id=t.division_id
      JOIN public.season_settings s ON s.organization_id=d.organization_id AND s.id=d.season_settings_id
    WHERE p.organization_id=org AND public.desktop_record_lineage(org,'practice_assignments',p.id)=identity
      AND public.desktop_record_lineage(org,'teams',t.id)::text=proposal#>>'{data,team}'
      AND public.desktop_record_lineage(org,'divisions',d.id)::text=proposal#>>'{data,division}'
      AND public.desktop_record_lineage(org,'practice_slots',coalesce(p.practice_slot_id,p.slot_id))::text=proposal#>>'{data,slot}'
      AND public.desktop_record_lineage(org,'season_settings',s.id)::text=proposal->>'season' AND s.status<>'completed'
    FOR UPDATE OF p;
  PERFORM public.admin_update_practice_series(target,patch);
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_apply_coach_sync(uuid,uuid,jsonb,jsonb),public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb),
    public.desktop_apply_practice_sync(uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

DO $change$
DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure;
    stmt text=pg_get_functiondef(fn); marker text; body text;
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '04d3a6e911b92fd9c578f6fa52b56a35' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE AND public.desktop_valid_team_history(o,p_family_id) IS NOT TRUE$part$,
$part$AND NOT (NOT adoption AND o->>'kind' IN ('coach','division')
            AND public.desktop_registration_valid_batch(jsonb_build_array(o)))
          AND NOT (NOT adoption AND o->>'kind'='history' AND o->>'action' IN ('applyPeople','saveDivisionRosterLimits')
            AND public.desktop_registration_valid_batch(jsonb_build_array(o)))
          AND NOT (NOT adoption AND (public.desktop_practice_series_kind(o)
              OR (o->>'kind'='history' AND o->>'action'='changeSchedule.movePractice'))
            AND public.desktop_valid_sync_practice_batch(jsonb_build_array(o)))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE AND public.desktop_valid_team_history(o,p_family_id) IS NOT TRUE$part$);
  stmt=replace(stmt,$part$ELSIF kind='history' AND action<>'unchanged' THEN$part$,
$part$ELSIF kind='coach' AND action='update' THEN
            IF coalesce(public.desktop_coach_sync_patch(current_content,value->'value'),'{}')='{}' THEN
                blocked='Review changes to this coach through the matching people operation.';
            ELSIF NOT EXISTS(SELECT FROM public.coaches c JOIN public.season_settings ss ON ss.id=c.season_settings_id AND ss.organization_id=c.organization_id
                WHERE c.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'coaches',c.id)=row.id AND ss.status<>'completed') THEN
                blocked='The coach must belong to an editable season.';
            END IF;
        ELSIF kind='division' AND action='update' THEN
            IF coalesce(public.desktop_division_sync_patch(current_content,value->'value'),'{}')='{}' THEN
                blocked='Review changes to this division through the matching division operation.';
            ELSIF NOT EXISTS(SELECT FROM public.divisions d JOIN public.season_settings ss ON ss.id=d.season_settings_id AND ss.organization_id=d.organization_id
                WHERE d.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)=row.id AND ss.status<>'completed') THEN
                blocked='The division must belong to an editable season.';
            END IF;
        ELSIF kind='schedule' AND action='update' AND current_content#>>'{data,entry}'='practice' THEN
            label='Practice series';
            IF coalesce(public.desktop_practice_sync_patch(current_content,value->'value'),'{}')='{}' THEN
                blocked='Review this practice through the matching schedule operation.';
            ELSIF NOT EXISTS(SELECT FROM public.practice_assignments pa
                JOIN public.teams pt ON pt.organization_id=pa.organization_id AND pt.id=pa.team_id
                JOIN public.divisions pd ON pd.organization_id=pa.organization_id AND pd.id=pt.division_id
                JOIN public.season_settings ss ON ss.organization_id=pd.organization_id AND ss.id=pd.season_settings_id
                JOIN public.practice_slots psl ON psl.organization_id=pa.organization_id AND psl.id=coalesce(pa.practice_slot_id,pa.slot_id)
                WHERE pa.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'practice_assignments',pa.id)=row.id
                  AND ss.status<>'completed'
                  AND (psl.valid_from IS NULL OR (value#>>'{value,data,firstDate}')::date>=psl.valid_from)
                  AND (psl.valid_until IS NULL OR (value#>>'{value,data,lastDate}')::date<=psl.valid_until)) THEN
                blocked='The practice must belong to an editable season and stay inside its weekly slot''s available dates.';
            ELSIF value#>'{value,data,locked}'='true'::jsonb AND current_content#>'{data,locked}'='true'::jsonb
              AND (current_content#>'{data,firstDate}',current_content#>'{data,lastDate}')
                  IS DISTINCT FROM (value#>'{value,data,firstDate}',value#>'{value,data,lastDate}') THEN
                blocked='Unlock this practice before changing its dates.';
            END IF;
        ELSIF kind='history' AND action='add' AND incoming->>'action'='applyPeople' THEN
            label='Desktop people history';
            IF incoming->>'league' IS DISTINCT FROM p_family_id::text
              OR jsonb_array_length(incoming#>'{changes,records}')=0
              OR EXISTS(SELECT FROM jsonb_array_elements(incoming#>'{changes,records}') v WHERE NOT (v->'after' ? 'fullName'))
              OR EXISTS(SELECT FROM jsonb_array_elements(incoming#>'{changes,records}') v WHERE NOT EXISTS(
                SELECT FROM public.coaches c WHERE c.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'coaches',c.id)::text=v->>'id'
                  AND public.desktop_record_lineage(p_organization_id,'season_settings',c.season_settings_id)::text=incoming#>>'{changes,seasonId}')) THEN
                blocked='A people history entry must name its original coaches and season, without player ratings.';
            END IF;
        ELSIF kind='history' AND action='add' AND incoming->>'action'='saveDivisionRosterLimits' THEN
            label='Desktop division history';
            IF incoming->>'league' IS DISTINCT FROM p_family_id::text
              OR NOT EXISTS(SELECT FROM public.divisions d JOIN public.season_settings ss ON ss.id=d.season_settings_id AND ss.organization_id=d.organization_id
                WHERE d.organization_id=p_organization_id AND ss.status<>'completed'
                  AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,divisionId}') THEN
                blocked='The division history must name its original division in an editable season.';
            END IF;
        ELSIF kind='history' AND action='add' AND incoming->>'action'='changeSchedule.movePractice' THEN
            label='Desktop practice history';
            IF incoming->>'league' IS DISTINCT FROM p_family_id::text
              OR incoming#>>'{changes,before,id}' IS DISTINCT FROM incoming#>>'{changes,id}'
              OR incoming#>>'{changes,after,id}' IS DISTINCT FROM incoming#>>'{changes,id}'
              OR NOT EXISTS(SELECT FROM public.practice_assignments pa
                JOIN public.teams pt ON pt.organization_id=pa.organization_id AND pt.id=pa.team_id
                JOIN public.divisions pd ON pd.organization_id=pa.organization_id AND pd.id=pt.division_id
                WHERE pa.organization_id=p_organization_id
                  AND public.desktop_record_lineage(p_organization_id,'practice_assignments',pa.id)::text=incoming#>>'{changes,id}'
                  AND public.desktop_record_lineage(p_organization_id,'season_settings',pd.season_settings_id)::text=incoming#>>'{changes,seasonId}') THEN
                blocked='The practice history must name its original practice and season.';
            END IF;
        ELSIF kind='history' AND action<>'unchanged' THEN$part$);
  EXECUTE stmt;
  SELECT prosrc INTO body FROM pg_proc WHERE oid=fn;
  FOREACH marker IN ARRAY ARRAY['desktop_valid_sync_practice_batch','desktop_coach_sync_patch',
      'desktop_division_sync_patch','desktop_practice_sync_patch','changeSchedule.movePractice'] LOOP
    IF position(marker IN body)=0 THEN RAISE EXCEPTION 'desktop_preview_organization_changes kept its old body for %',marker; END IF;
  END LOOP;
END $change$;

DO $change$
DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure;
    stmt text=pg_get_functiondef(fn); marker text; body text;
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '75dfc4ed2f0b42664e2cc2425be74e7d' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$PERFORM t.id FROM public.teams t JOIN jsonb_array_elements(s.review->'changes') r ON$part$,
$part$PERFORM c.id FROM public.coaches c JOIN jsonb_array_elements(s.review->'changes') ch ON
      public.desktop_record_lineage(p_organization_id,'coaches',c.id)=(ch->>'id')::uuid
      WHERE c.organization_id=p_organization_id AND ch->>'kind'='coach' ORDER BY c.id FOR UPDATE OF c;
    PERFORM d.id FROM public.divisions d JOIN jsonb_array_elements(s.review->'changes') ch ON
      public.desktop_record_lineage(p_organization_id,'divisions',d.id)=(ch->>'id')::uuid
      WHERE d.organization_id=p_organization_id AND ch->>'kind'='division' ORDER BY d.id FOR UPDATE OF d;
    PERFORM pa.id FROM public.practice_assignments pa JOIN jsonb_array_elements(s.review->'changes') ch ON
      public.desktop_record_lineage(p_organization_id,'practice_assignments',pa.id)=(ch->>'id')::uuid
      WHERE pa.organization_id=p_organization_id AND ch->>'kind'='schedule' ORDER BY pa.id FOR UPDATE OF pa;
    PERFORM t.id FROM public.teams t JOIN jsonb_array_elements(s.review->'changes') r ON$part$);
  stmt=replace(stmt,$part$ELSIF decision->>'kind'='team' AND decision->>'action'='update' THEN$part$,
$part$ELSIF decision->>'kind'='coach' AND decision->>'action'='update' THEN
                PERFORM public.desktop_apply_coach_sync(p_organization_id,(decision->>'id')::uuid,item.proposal->'before',item.proposal->'after');
            ELSIF decision->>'kind'='division' AND decision->>'action'='update' THEN
                PERFORM public.desktop_apply_division_sync(p_organization_id,(decision->>'id')::uuid,item.proposal->'before',item.proposal->'after');
            ELSIF decision->>'kind'='schedule' AND decision->>'action'='update' AND item.proposal#>>'{after,data,entry}'='practice' THEN
                PERFORM public.desktop_apply_practice_sync(p_organization_id,(decision->>'id')::uuid,item.proposal->'before',item.proposal->'after');
            ELSIF decision->>'kind'='team' AND decision->>'action'='update' THEN$part$);
  EXECUTE stmt;
  SELECT prosrc INTO body FROM pg_proc WHERE oid=fn;
  FOREACH marker IN ARRAY ARRAY['desktop_apply_coach_sync','desktop_apply_division_sync',
      'desktop_apply_practice_sync','FOR UPDATE OF pa'] LOOP
    IF position(marker IN body)=0 THEN RAISE EXCEPTION 'desktop_apply_organization_changes kept its old body for %',marker; END IF;
  END LOOP;
END $change$;
