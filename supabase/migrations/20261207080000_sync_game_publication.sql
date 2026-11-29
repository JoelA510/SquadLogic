-- Preserve game identity while applying the publication and score an administrator reviewed.
DO $change$ DECLARE fn regprocedure='public.desktop_valid_game_record(jsonb,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'cd34f4950502433d5a62c6b184fcb1d1' THEN RAISE EXCEPTION 'Unexpected desktop_valid_game_record body'; END IF;
  stmt=replace(stmt,$part$      RETURN coalesce(p->>'action'='changeSchedule.scoreGame' AND p->>'league'=family::text$part$,$part$      RETURN coalesce(p->>'action' IN ('changeSchedule.scoreGame','changeSchedule.publishGame') AND p->>'league'=family::text$part$);
  stmt=replace(stmt,$part$AND public.desktop_valid_game_score(c->'before') AND public.desktop_valid_game_score(c->'after'),false);$part$,$part$AND CASE WHEN p->>'action'='changeSchedule.scoreGame' THEN public.desktop_valid_game_score(c->'before') AND public.desktop_valid_game_score(c->'after')
          ELSE jsonb_typeof(c->'before')='object' AND jsonb_typeof(c->'after')='object'
            AND (c->'before')-'published'='{}' AND (c->'after')-'published'='{}'
            AND jsonb_typeof(c#>'{before,published}')='boolean' AND jsonb_typeof(c#>'{after,published}')='boolean'
            AND c#>'{before,published}'<>c#>'{after,published}' END,false);$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'baa916ca1b80fc085a78df91b8c2c973' THEN RAISE EXCEPTION 'Unexpected desktop_valid_game_record body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f1e02f3fccbaa52f7cc509901bba3ed1' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$        ELSIF kind='schedule' AND action='update' AND current_content#>>'{data,entry}'='game'$part$,$part$        ELSIF kind='schedule' AND action='update' AND current_content#>>'{data,entry}'='game'
            AND current_content#>'{data,published}' IS DISTINCT FROM value#>'{value,data,published}'
            AND (current_content#-'{data,published}'#-'{data,score}')=((value->'value')#-'{data,published}'#-'{data,score}')
            AND original#>'{data,homeTeam}'=current_content#>'{data,homeTeam}' AND original#>'{data,awayTeam}'=current_content#>'{data,awayTeam}' THEN
            IF (value#>>'{value,data,published}')::boolean THEN label='Publish game';
            ELSE
                label='Remove published game protection';
                value=jsonb_set(value,'{conflict}','true');
            END IF;
            IF NOT EXISTS(SELECT FROM public.game_assignments g JOIN public.season_settings ss ON ss.organization_id=g.organization_id AND ss.id=g.season_settings_id
               JOIN public.current_game_runs cr ON cr.organization_id=g.organization_id AND cr.run_id=g.run_id
               WHERE g.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'game_assignments',g.id)=row.id
               AND ss.status<>'completed') THEN blocked='Select a game on the current schedule of an editable season.';
            ELSIF current_content#>'{data,score}' IS DISTINCT FROM value#>'{value,data,score}' AND value#>'{value,data,score}'<>'null'::jsonb
               AND NOT public.org_flag(p_organization_id,'score_entry',false) THEN blocked='Enable score entry before sending the reviewed result.';
            END IF;
        ELSIF kind='schedule' AND action='update' AND current_content#>>'{data,entry}'='game'$part$);
  stmt=replace(stmt,$part$ELSIF kind='history' AND action='add' AND incoming->>'action'='changeSchedule.scoreGame' THEN
            label='Desktop game score history';$part$,$part$ELSIF kind='history' AND action='add' AND incoming->>'action' IN ('changeSchedule.scoreGame','changeSchedule.publishGame') THEN
            label=CASE incoming->>'action' WHEN 'changeSchedule.scoreGame' THEN 'Desktop game score history' ELSE 'Desktop game publication history' END;$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3e0c7a555fbfc7a66cde6dc7d4986b3e' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '6e7e430304213648e858e021790e50a6' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$                PERFORM public.update_game_score(p_organization_id,remote_id,(item.proposal#>>'{after,data,score,homeScore}')::smallint,
                  (item.proposal#>>'{after,data,score,awayScore}')::smallint,jsonb_build_object('desktopOperation',p_operation_id));$part$,$part$                IF item.proposal#>'{before,data,published}' IS DISTINCT FROM item.proposal#>'{after,data,published}' THEN
                    IF (item.proposal#>>'{after,data,published}')::boolean THEN
                        PERFORM public.admin_set_games_published(p_organization_id,ARRAY[remote_id],true);
                    ELSE
                        -- Offline versions did not collect a reason code. The accepting administrator
                        -- separately approved removal of protection in the reviewed sync.
                        PERFORM public.admin_set_games_published(p_organization_id,ARRAY[remote_id],false,'other','Approved during desktop synchronization.');
                    END IF;
                END IF;
                IF item.proposal#>'{before,data,score}' IS DISTINCT FROM item.proposal#>'{after,data,score}' THEN
                    PERFORM public.update_game_score(p_organization_id,remote_id,(item.proposal#>>'{after,data,score,homeScore}')::smallint,
                  (item.proposal#>>'{after,data,score,awayScore}')::smallint,jsonb_build_object('desktopOperation',p_operation_id));
                END IF;$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f9f08a3fa377ffce9ba3123cafbd6d96' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
