-- Reapply a reviewed historical change as a new authenticated operation.
CREATE TABLE public.league_restore_receipts (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    actor_id uuid NOT NULL,
    operation_id uuid NOT NULL,
    source_revision bigint NOT NULL,
    selected_side text NOT NULL CHECK (selected_side IN ('before','after')),
    expected_revision bigint NOT NULL,
    result jsonb NOT NULL,
    PRIMARY KEY (organization_id,actor_id,operation_id)
);
ALTER TABLE public.league_restore_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.league_restore_receipts FROM PUBLIC,anon,authenticated,service_role;
INSERT INTO public.audit_actions(action) VALUES ('league.version_restored') ON CONFLICT DO NOTHING;

-- Field imports carry a date and a wall time. The scheduler chooses the first
-- occurrence in a repeated hour and refuses a time skipped by the season clock.
CREATE FUNCTION public.league_slot_wall_instant(wall timestamp,zone text)
RETURNS timestamptz LANGUAGE sql STABLE STRICT SET search_path='' AS $function$
 WITH anchor AS (SELECT wall AT TIME ZONE name AS instant FROM pg_timezone_names WHERE name=zone),
 possibilities AS (SELECT (wall-((probe AT TIME ZONE zone)-(probe AT TIME ZONE 'UTC'))) AT TIME ZONE 'UTC' AS value
   FROM anchor CROSS JOIN LATERAL (VALUES(instant-interval '24 hours'),(instant),(instant+interval '24 hours')) p(probe))
 SELECT min(value) FROM possibilities WHERE value AT TIME ZONE zone=wall;
$function$;
REVOKE ALL ON FUNCTION public.league_slot_wall_instant(timestamp,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.league_slot_wall_instant(timestamp,text) TO authenticated;

CREATE FUNCTION public.preview_league_record_restore(p_organization_id uuid,p_source_revision bigint,p_side text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $function$
DECLARE
    v public.league_record_versions%ROWTYPE;
    desired jsonb; current_fields jsonb; target_fields jsonb;
    base_revision bigint; blocked text; target_team uuid; current_team uuid; assignments integer;
    fixture public.game_assignments%rowtype; historical_slot public.game_slots%rowtype;
    season_zone text;
    placement constant text[]=ARRAY['game_slot_id','slot_id','field_id','week_index','start','end'];
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501';
    END IF;
    IF p_side IS NULL OR p_side NOT IN ('before','after') THEN
        RAISE EXCEPTION 'Select the before or after value' USING ERRCODE='22023';
    END IF;
    SELECT * INTO STRICT v FROM public.league_record_versions
        WHERE organization_id=p_organization_id AND revision=p_source_revision;
    desired=CASE WHEN p_side='before' THEN v.previous_value ELSE v.current_value END;
    SELECT revision INTO STRICT base_revision FROM public.league_revision_counters WHERE organization_id=p_organization_id;
    CASE v.kind
    WHEN 'game' THEN
        SELECT * INTO fixture FROM public.game_assignments g WHERE g.organization_id=p_organization_id AND g.id=v.record_id;
        SELECT jsonb_object_agg(k,val) INTO current_fields FROM jsonb_each(to_jsonb(fixture)) f(k,val) WHERE k=ANY(placement);
        SELECT jsonb_object_agg(k,val) INTO target_fields FROM jsonb_each(desired) f(k,val) WHERE k=ANY(placement);
        SELECT * INTO historical_slot FROM public.game_slots gs WHERE gs.organization_id=p_organization_id AND gs.id=(desired->>'game_slot_id')::uuid;
        SELECT timezone INTO season_zone FROM public.season_settings WHERE organization_id=p_organization_id AND id=fixture.season_settings_id;
        historical_slot.start=coalesce(historical_slot.start,public.league_slot_wall_instant(historical_slot.slot_date+historical_slot.start_time,season_zone));
        historical_slot."end"=coalesce(historical_slot."end",public.league_slot_wall_instant(historical_slot.slot_date+historical_slot.end_time,season_zone));
        IF fixture.id IS NULL OR v.previous_value IS NULL OR v.current_value IS NULL THEN
            blocked='Select a reschedule of an existing game. Creating or canceling a game requires the season schedule.';
        ELSIF (v.previous_value-placement-'assignment_source') IS DISTINCT FROM (v.current_value-placement-'assignment_source')
            OR (v.previous_value->>'assignment_source' IS DISTINCT FROM v.current_value->>'assignment_source'
                AND NOT (v.previous_value->>'assignment_source'='auto' AND v.current_value->>'assignment_source'='manual'))
            OR (fixture.home_team_id,fixture.away_team_id,fixture.season_settings_id)
              IS DISTINCT FROM ((desired->>'home_team_id')::uuid,(desired->>'away_team_id')::uuid,(desired->>'season_settings_id')::uuid) THEN
            blocked='This version changes more than the placement or names different teams. Review the game in its season.';
        ELSIF fixture.published OR EXISTS(SELECT FROM public.game_scores gs WHERE gs.organization_id=p_organization_id AND gs.game_id=fixture.id) THEN
            blocked='This game is published or has a score. Review its protection before moving it.';
        ELSIF NOT EXISTS(SELECT FROM public.current_game_runs cr JOIN public.season_settings ss ON ss.id=fixture.season_settings_id
            WHERE cr.organization_id=p_organization_id AND cr.run_id=fixture.run_id AND ss.organization_id=p_organization_id AND ss.status<>'completed') THEN
            blocked='Only a game on the current schedule of an editable season can move.';
        ELSIF historical_slot.id IS NULL OR (historical_slot.field_id,historical_slot.start,historical_slot."end") IS DISTINCT FROM
            ((desired->>'field_id')::uuid,(desired->>'start')::timestamptz,(desired->>'end')::timestamptz) THEN
            blocked='The original slot no longer has the same field and kickoff. Choose an available slot in the schedule.';
        ELSIF EXISTS(SELECT FROM public.game_assignments other JOIN public.current_game_runs cr ON cr.organization_id=other.organization_id AND cr.run_id=other.run_id
            WHERE other.organization_id=p_organization_id AND other.id<>fixture.id AND other.start<historical_slot."end" AND other."end">historical_slot.start
            AND ARRAY[other.home_team_id,other.away_team_id] && ARRAY[fixture.home_team_id,fixture.away_team_id]) THEN
            blocked='One of these teams now plays another game during the historical slot.';
        ELSIF EXISTS(SELECT FROM public.game_assignments other JOIN public.current_game_runs cr ON cr.organization_id=other.organization_id AND cr.run_id=other.run_id
            WHERE other.organization_id=p_organization_id AND other.id<>fixture.id AND historical_slot.id IN (other.game_slot_id,other.slot_id)) THEN
            blocked='Another game now occupies the historical slot. Choose an empty slot in the schedule.';
        END IF;
    WHEN 'score' THEN
        SELECT jsonb_build_object('score_home',s.score_home,'score_away',s.score_away,
            'home_team_id',g.home_team_id,'away_team_id',g.away_team_id) INTO current_fields
        FROM public.game_assignments g LEFT JOIN public.game_scores s ON s.game_id=g.id AND s.organization_id=g.organization_id
        WHERE g.id=v.record_id AND g.organization_id=p_organization_id;
        target_fields=jsonb_build_object('score_home',desired->'score_home','score_away',desired->'score_away',
            'home_team_id',coalesce(desired,v.current_value,v.previous_value)->'home_team_id',
            'away_team_id',coalesce(desired,v.current_value,v.previous_value)->'away_team_id');
        IF current_fields IS NULL OR current_fields->'home_team_id' IS DISTINCT FROM target_fields->'home_team_id'
            OR current_fields->'away_team_id' IS DISTINCT FROM target_fields->'away_team_id' THEN
            blocked='The original game and both sides must match before this score can be restored.';
        ELSIF desired IS NOT NULL AND NOT public.org_flag(p_organization_id,'score_entry',false) THEN
            blocked='Enable score entry in organization settings before restoring a score.';
        ELSIF desired IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.game_assignments g JOIN public.current_game_runs r
            ON r.organization_id=g.organization_id AND r.run_id=g.run_id WHERE g.organization_id=p_organization_id AND g.id=v.record_id) THEN
            blocked='Reopen the current season schedule to select a game that can receive a score.';
        END IF;
    WHEN 'team' THEN
        SELECT jsonb_build_object('name',t.name) INTO current_fields FROM public.teams t
        WHERE t.id=v.record_id AND t.organization_id=p_organization_id;
        target_fields=jsonb_build_object('name',desired->'name');
        IF current_fields IS NULL OR desired IS NULL OR v.previous_value IS NULL OR v.current_value IS NULL
            OR (v.previous_value-'name') IS DISTINCT FROM (v.current_value-'name') THEN
            blocked='This entry includes a change beyond a team rename. Review the team in its season.';
        END IF;
    WHEN 'membership' THEN
        SELECT count(*),min(tp.team_id::text)::uuid INTO assignments,current_team
            FROM public.team_players tp WHERE tp.organization_id=p_organization_id AND tp.player_id=v.related_id;
        -- A move writes a departure and arrival in the same command. Either entry
        -- recovers the whole move, including the team from which the player came.
        SELECT CASE WHEN count(*)=1 THEN min((s.val->>'team_id'))::uuid END INTO target_team
        FROM (SELECT CASE WHEN p_side='before' THEN x.previous_value ELSE x.current_value END val
              FROM public.league_record_versions x WHERE x.organization_id=p_organization_id AND x.kind='membership'
              AND x.related_id=v.related_id AND x.transaction_id=v.transaction_id AND x.command_at=v.command_at) s
        WHERE s.val IS NOT NULL;
        current_fields=jsonb_build_object('team_id',current_team,'player_id',v.related_id);
        target_fields=jsonb_build_object('team_id',target_team,'player_id',v.related_id);
        IF assignments>1 OR (target_team IS NULL AND EXISTS (
            SELECT 1 FROM public.league_record_versions x WHERE x.organization_id=p_organization_id AND x.kind='membership'
              AND x.related_id=v.related_id AND x.transaction_id=v.transaction_id AND x.command_at=v.command_at
              AND (CASE WHEN p_side='before' THEN x.previous_value ELSE x.current_value END) IS NOT NULL)) THEN
            blocked='This player has more than one affected roster. Review each roster in the team builder.';
        ELSIF NOT EXISTS(SELECT 1 FROM public.players p WHERE p.organization_id=p_organization_id AND p.id=v.related_id) THEN
            blocked='The player is no longer in this organization.';
        ELSIF target_team IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.teams t JOIN public.players p
            ON p.organization_id=t.organization_id AND p.division_id=t.division_id
            WHERE p.id=v.related_id AND t.id=target_team AND t.organization_id=p_organization_id) THEN
            blocked='The historical team is no longer in the player’s current division.';
        END IF;
    ELSE
        blocked='This change requires a fixture review in its season.';
    END CASE;
    RETURN jsonb_build_object('kind',v.kind,'recordId',v.record_id,'relatedId',v.related_id,
        'sourceRevision',v.revision::text,'baseRevision',base_revision::text,'before',current_fields,
        'proposed',target_fields,'beforeLabels',public.league_version_labels(p_organization_id,v.kind,current_fields),
        'proposedLabels',public.league_version_labels(p_organization_id,v.kind,target_fields),
        'blockedReason',blocked,'changed',current_fields IS DISTINCT FROM target_fields);
END;
$function$;

CREATE FUNCTION public.apply_league_record_restore(p_organization_id uuid,p_source_revision bigint,p_side text,
    p_expected_revision bigint,p_operation_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    actor uuid=auth.uid(); prior public.league_restore_receipts%ROWTYPE; reviewed jsonb;
    target_id uuid; related uuid; subject_kind text; target jsonb; result jsonb; new_revision bigint; previous_event bigint;
BEGIN
    IF actor IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501';
    END IF;
    IF p_operation_id IS NULL OR p_expected_revision IS NULL OR p_source_revision IS NULL OR p_side IS NULL THEN
        RAISE EXCEPTION 'Reopen the restore preview' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('league_restore:'||p_organization_id::text||actor::text||p_operation_id::text,0));
    SELECT * INTO prior FROM public.league_restore_receipts
        WHERE organization_id=p_organization_id AND actor_id=actor AND operation_id=p_operation_id;
    IF FOUND THEN
        IF (prior.source_revision,prior.selected_side,prior.expected_revision) IS DISTINCT FROM (p_source_revision,p_side,p_expected_revision) THEN
            RAISE EXCEPTION 'This operation already belongs to another restore' USING ERRCODE='22023';
        END IF;
        RETURN prior.result;
    END IF;
    IF NOT pg_try_advisory_xact_lock(hashtextextended('league-history:'||p_organization_id::text,0)) THEN
        RAISE EXCEPTION 'Another administrator is saving this league. Refresh your restore preview.' USING ERRCODE='40001';
    END IF;
    SELECT record_id,related_id,kind INTO STRICT target_id,related,subject_kind FROM public.league_record_versions
      WHERE organization_id=p_organization_id AND revision=p_source_revision;
    -- Ordinary writers take their resource lock before recording its version.
    -- Use the same order so a concurrent rename or roster edit can finish.
    IF subject_kind IN ('score','game') THEN
        PERFORM pg_advisory_xact_lock(hashtextextended('game_published:'||p_organization_id::text,0));
        PERFORM 1 FROM public.game_assignments WHERE organization_id=p_organization_id AND id=target_id FOR UPDATE;
        IF subject_kind='game' THEN
          PERFORM 1 FROM public.game_slots gs JOIN public.league_record_versions v ON v.organization_id=gs.organization_id
            AND gs.id=((CASE WHEN p_side='before' THEN v.previous_value ELSE v.current_value END)->>'game_slot_id')::uuid
            WHERE v.organization_id=p_organization_id AND v.revision=p_source_revision FOR SHARE OF gs;
        END IF;
    ELSIF subject_kind='team' THEN
        PERFORM 1 FROM public.teams WHERE organization_id=p_organization_id AND id=target_id FOR UPDATE;
    ELSIF subject_kind='membership' THEN
        PERFORM 1 FROM public.players WHERE organization_id=p_organization_id AND players.id=related FOR UPDATE;
        PERFORM 1 FROM public.team_players WHERE organization_id=p_organization_id AND player_id=related ORDER BY team_id FOR UPDATE;
    END IF;
    SELECT coalesce(max(revision),0) INTO previous_event FROM public.league_record_versions WHERE organization_id=p_organization_id;
    reviewed=public.preview_league_record_restore(p_organization_id,p_source_revision,p_side);
    IF (reviewed->>'baseRevision')::bigint<>p_expected_revision THEN
        RAISE EXCEPTION 'The organization changed after your preview. Review the current values and confirm again.' USING ERRCODE='40001';
    END IF;
    IF reviewed->>'blockedReason' IS NOT NULL THEN RAISE EXCEPTION '%',reviewed->>'blockedReason' USING ERRCODE='22023'; END IF;
    IF NOT (reviewed->>'changed')::boolean THEN RAISE EXCEPTION 'The current values already match this version' USING ERRCODE='22023'; END IF;
    target=reviewed->'proposed';
    CASE reviewed->>'kind'
        WHEN 'game' THEN
            UPDATE public.game_assignments g SET game_slot_id=(target->>'game_slot_id')::uuid,slot_id=(target->>'slot_id')::uuid,
                field_id=(target->>'field_id')::uuid,week_index=(target->>'week_index')::smallint,
                start=(target->>'start')::timestamptz,"end"=(target->>'end')::timestamptz,updated_at=clock_timestamp()
            WHERE g.organization_id=p_organization_id AND g.id=target_id;
        WHEN 'score' THEN
            PERFORM public.update_game_score(p_organization_id,target_id,(target->>'score_home')::smallint,(target->>'score_away')::smallint,
                jsonb_build_object('restored_revision',p_source_revision));
        WHEN 'team' THEN
            PERFORM public.admin_update_team(target_id,jsonb_build_object('name',target->'name'));
        WHEN 'membership' THEN
            PERFORM public.admin_update_player((reviewed->>'relatedId')::uuid,jsonb_build_object('team_id',target->'team_id'));
        ELSE RAISE EXCEPTION 'Review the fixture in its season' USING ERRCODE='22023';
    END CASE;
    SELECT max(revision) INTO new_revision FROM public.league_record_versions
      WHERE organization_id=p_organization_id AND transaction_id=pg_current_xact_id() AND command_at=statement_timestamp() AND revision>previous_event;
    IF new_revision IS NULL THEN RAISE EXCEPTION 'The restore did not produce a new version' USING ERRCODE='40001'; END IF;
    UPDATE public.league_record_versions SET source='restore',source_revision=p_source_revision
      WHERE organization_id=p_organization_id AND transaction_id=pg_current_xact_id() AND command_at=statement_timestamp()
        AND actor_id=actor AND revision>previous_event AND revision<=new_revision;
    result=jsonb_build_object('recordId',target_id,'revision',new_revision::text,'sourceRevision',p_source_revision::text,'operationId',p_operation_id);
    PERFORM public.record_audit_event(p_organization_id,'league.version_restored','league_record_versions',target_id,
        result||jsonb_build_object('side',p_side,'kind',reviewed->>'kind','before',reviewed->'before','after',target));
    INSERT INTO public.league_restore_receipts(organization_id,actor_id,operation_id,source_revision,selected_side,expected_revision,result)
        VALUES(p_organization_id,actor,p_operation_id,p_source_revision,p_side,p_expected_revision,result);
    RETURN result;
END;
$function$;
REVOKE ALL ON FUNCTION public.preview_league_record_restore(uuid,bigint,text),
    public.apply_league_record_restore(uuid,bigint,text,bigint,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.preview_league_record_restore(uuid,bigint,text),
    public.apply_league_record_restore(uuid,bigint,text,bigint,uuid) TO authenticated;
