-- Revert 20261207140000_sync_season_edits.sql.
--
-- The two reviewed-sync functions are restored by reversing the exact substitutions the
-- migration made. Each one must end up as 20261207130000 (the receiving slice) left it, so the
-- reversal is checked both by md5 of the restored body and by the absence of the text this
-- migration inserted.
BEGIN;
DO $change$
DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure;
    stmt text=pg_get_functiondef(fn); marker text; body text;
BEGIN
  stmt=replace(stmt,$part$PERFORM c.id FROM public.coaches c JOIN jsonb_array_elements(s.review->'changes') ch ON
      public.desktop_record_lineage(p_organization_id,'coaches',c.id)=(ch->>'id')::uuid
      WHERE c.organization_id=p_organization_id AND ch->>'kind'='coach' ORDER BY c.id FOR UPDATE OF c;
    PERFORM d.id FROM public.divisions d JOIN jsonb_array_elements(s.review->'changes') ch ON
      public.desktop_record_lineage(p_organization_id,'divisions',d.id)=(ch->>'id')::uuid
      WHERE d.organization_id=p_organization_id AND ch->>'kind'='division' ORDER BY d.id FOR UPDATE OF d;
    PERFORM pa.id FROM public.practice_assignments pa JOIN jsonb_array_elements(s.review->'changes') ch ON
      public.desktop_record_lineage(p_organization_id,'practice_assignments',pa.id)=(ch->>'id')::uuid
      WHERE pa.organization_id=p_organization_id AND ch->>'kind'='schedule' ORDER BY pa.id FOR UPDATE OF pa;
    PERFORM t.id FROM public.teams t JOIN jsonb_array_elements(s.review->'changes') r ON$part$,
$part$PERFORM t.id FROM public.teams t JOIN jsonb_array_elements(s.review->'changes') r ON$part$);
  stmt=replace(stmt,$part$ELSIF decision->>'kind'='coach' AND decision->>'action'='update' THEN
                PERFORM public.desktop_apply_coach_sync(p_organization_id,(decision->>'id')::uuid,item.proposal->'before',item.proposal->'after');
            ELSIF decision->>'kind'='division' AND decision->>'action'='update' THEN
                PERFORM public.desktop_apply_division_sync(p_organization_id,(decision->>'id')::uuid,item.proposal->'before',item.proposal->'after');
            ELSIF decision->>'kind'='schedule' AND decision->>'action'='update' AND item.proposal#>>'{after,data,entry}'='practice' THEN
                PERFORM public.desktop_apply_practice_sync(p_organization_id,(decision->>'id')::uuid,item.proposal->'before',item.proposal->'after');
            ELSIF decision->>'kind'='team' AND decision->>'action'='update' THEN$part$,
$part$ELSIF decision->>'kind'='team' AND decision->>'action'='update' THEN$part$);
  EXECUTE stmt;
  SELECT prosrc INTO body FROM pg_proc WHERE oid=fn;
  FOREACH marker IN ARRAY ARRAY['desktop_apply_coach_sync','desktop_apply_division_sync',
      'desktop_apply_practice_sync','FOR UPDATE OF pa'] LOOP
    IF position(marker IN body)>0 THEN RAISE EXCEPTION 'desktop_apply_organization_changes still carries %',marker; END IF;
  END LOOP;
  IF md5(body) IS DISTINCT FROM '75dfc4ed2f0b42664e2cc2425be74e7d' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
DO $change$
DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure;
    stmt text=pg_get_functiondef(fn); marker text; body text;
BEGIN
  stmt=replace(stmt,$part$ELSIF kind='coach' AND action='update' THEN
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
        ELSIF kind='history' AND action<>'unchanged' THEN$part$,
$part$ELSIF kind='history' AND action<>'unchanged' THEN$part$);
  stmt=replace(stmt,$part$AND NOT (NOT adoption AND o->>'kind' IN ('coach','division')
            AND public.desktop_registration_valid_batch(jsonb_build_array(o)))
          AND NOT (NOT adoption AND o->>'kind'='history' AND o->>'action' IN ('applyPeople','saveDivisionRosterLimits')
            AND public.desktop_registration_valid_batch(jsonb_build_array(o)))
          AND NOT (NOT adoption AND (public.desktop_practice_series_kind(o)
              OR (o->>'kind'='history' AND o->>'action'='changeSchedule.movePractice'))
            AND public.desktop_valid_sync_practice_batch(jsonb_build_array(o)))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE AND public.desktop_valid_team_history(o,p_family_id) IS NOT TRUE$part$,
$part$AND public.desktop_valid_sync_team(o) IS NOT TRUE AND public.desktop_valid_team_history(o,p_family_id) IS NOT TRUE$part$);
  EXECUTE stmt;
  SELECT prosrc INTO body FROM pg_proc WHERE oid=fn;
  FOREACH marker IN ARRAY ARRAY['desktop_valid_sync_practice_batch','desktop_coach_sync_patch',
      'desktop_division_sync_patch','desktop_practice_sync_patch','changeSchedule.movePractice'] LOOP
    IF position(marker IN body)>0 THEN RAISE EXCEPTION 'desktop_preview_organization_changes still carries %',marker; END IF;
  END LOOP;
  IF md5(body) IS DISTINCT FROM '04d3a6e911b92fd9c578f6fa52b56a35' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DROP FUNCTION public.desktop_apply_practice_sync(uuid,uuid,jsonb,jsonb),
    public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb),
    public.desktop_apply_coach_sync(uuid,uuid,jsonb,jsonb),
    public.desktop_practice_sync_patch(jsonb,jsonb),
    public.desktop_division_sync_patch(jsonb,jsonb),
    public.desktop_coach_sync_patch(jsonb,jsonb),
    public.desktop_valid_sync_practice_batch(jsonb),
    public.admin_update_practice_series(uuid,jsonb),
    public.admin_update_coach(uuid,jsonb);
-- 'coach.updated' stays in audit_actions: audit_log rows written before the revert reference it.
COMMIT;
