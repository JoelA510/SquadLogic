-- Reviewed desktop assignment of an existing unassigned player in its season.
DO $change$ DECLARE fn regprocedure='public.desktop_registration_kind(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'a237855008b3ebbafb2afe843945cb52' THEN RAISE EXCEPTION 'Unexpected desktop_registration_kind body'; END IF;
  stmt=replace(stmt,$part$'setPlayerStatus','applyPeople'$part$,$part$'setPlayerStatus','setPlayerDivision','applyPeople'$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7d5ba9ed95ab27ead08c8fc1f4dd57cd' THEN RAISE EXCEPTION 'Failed to update desktop_registration_kind'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '4de549cf3cf5f92c0a1d8bf2d44f87b7' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  stmt=replace(stmt,$part$    "setPlayerStatus": {$part$,$part$    "setPlayerDivision": {
      "type": "object",
      "properties": {
        "action": {"const":"player.division_assigned"},
        "seasonId": {"$ref":"#/definitions/id"},
        "playerId": {"$ref":"#/definitions/id"},
        "before": {"type":"null"},
        "after": {"type":"object","properties":{"divisionId":{"$ref":"#/definitions/id"}},"required":["divisionId"],"additionalProperties":false}
      },
      "required": ["action","seasonId","playerId","before","after"],
      "additionalProperties": false
    },
    "setPlayerStatus": {$part$);
  stmt=replace(stmt,$part$            "setPlayerStatus",$part$,$part$            "setPlayerDivision",
            "setPlayerStatus",$part$);
  stmt=replace(stmt,$part$          "if": {"properties":{"action":{"const":"setPlayerStatus"}}},$part$,$part$          "if": {"properties":{"action":{"const":"setPlayerDivision"}}},
          "then": {"properties":{"changes":{"$ref":"#/definitions/setPlayerDivision"}}}
        },
        {
          "if": {"properties":{"action":{"const":"setPlayerStatus"}}},$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'af196bf153bf9e826a77e0c9232abae5' THEN RAISE EXCEPTION 'Failed to update desktop_before_web_job_registration_valid_batch'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_registration_history_graph(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '5251f5470582e3955f21ef649619d915' THEN RAISE EXCEPTION 'Unexpected desktop_registration_history_graph body'; END IF;
  stmt=replace(stmt,$part$      WHEN 'setPlayerStatus' THEN$part$,$part$      WHEN 'setPlayerDivision' THEN
        RETURN public.desktop_registration_ref(records,c->>'playerId','player',s)
           AND public.desktop_registration_ref(records,c#>>'{after,divisionId}','division',s);
      WHEN 'setPlayerStatus' THEN$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '458b07042767ca0496b659a474354a15' THEN RAISE EXCEPTION 'Failed to update desktop_registration_history_graph'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_player_sync_patch(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7a719e386278d0e376754cdd65efb542' THEN RAISE EXCEPTION 'Unexpected desktop_player_sync_patch body'; END IF;
  stmt=replace(stmt,$part$  IF prior->>'kind'$part$,$part$  IF prior->'division' IS DISTINCT FROM proposal->'division' THEN
    IF prior->'division' IS DISTINCT FROM 'null'::jsonb OR proposal->>'division' IS NULL
       OR nullif(btrim(after_attrs->>'division_name'),'') IS NULL THEN RETURN NULL; END IF;
    patch=jsonb_build_object('division_id',proposal->'division');
    -- Compare the remaining registration using the same strict rules as an enrollment edit.
    prior=jsonb_set(prior,'{division}',proposal->'division');
    before_attrs=before_attrs||jsonb_build_object('division_name',after_attrs->'division_name');
  END IF;
  IF prior->>'kind'$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd5588f5063990c6755609cdeda599918' THEN RAISE EXCEPTION 'Failed to update desktop_player_sync_patch'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_apply_player_sync(uuid,uuid,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'dc89fa1c1e6228c6d809e717ea0c17e9' THEN RAISE EXCEPTION 'Unexpected desktop_apply_player_sync body'; END IF;
  stmt=replace(stmt,$part$target uuid;$part$,$part$target uuid; destination uuid;$part$);
  stmt=replace(stmt,$part$  PERFORM public.admin_update_player(target,patch);$part$,$part$  IF patch?'division_id' THEN
    SELECT d.id INTO STRICT destination FROM public.players p
      JOIN public.divisions d ON d.organization_id=p.organization_id AND d.season_settings_id=p.season_settings_id
      WHERE p.id=target AND p.organization_id=org AND p.division_id IS NULL AND p.team_id IS NULL
        AND public.desktop_record_lineage(org,'divisions',d.id)::text=proposal->>'division'
        AND d.name=proposal#>>'{attributes,division_name}' FOR SHARE OF d;
    patch=jsonb_set(patch,'{division_id}',to_jsonb(destination));
  END IF;
  PERFORM public.admin_update_player(target,patch);$part$);
  stmt=replace(stmt,$part$original_time=excluded.original_time;$part$,$part$original_time=excluded.original_time,
      requested_division=CASE WHEN destination IS NULL THEN desktop_registration_origins.requested_division ELSE excluded.requested_division END,
      omitted_player_keys=CASE WHEN destination IS NULL THEN desktop_registration_origins.omitted_player_keys
        ELSE array_remove(desktop_registration_origins.omitted_player_keys,'division_name') END;$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '39880df71abca6adb5f38073f9c26a56' THEN RAISE EXCEPTION 'Failed to update desktop_apply_player_sync'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9816d2ef32f164dc9ad50b18efb67141' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$o->>'action'='setPlayerStatus'$part$,$part$o->>'action' IN ('setPlayerStatus','setPlayerDivision')$part$);
  stmt=replace(stmt,$part$                blocked='The player must belong to an editable season.';$part$,$part$                blocked='The player must belong to an editable season.';
            ELSIF current_content->'division' IS DISTINCT FROM value#>'{value,division}' AND NOT EXISTS(
              SELECT FROM public.players p JOIN public.divisions d ON d.organization_id=p.organization_id AND d.season_settings_id=p.season_settings_id
              WHERE p.organization_id=p_organization_id AND p.division_id IS NULL AND p.team_id IS NULL
                AND public.desktop_record_lineage(p_organization_id,'players',p.id)=row.id
                AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=value#>>'{value,division}'
                AND d.name=value#>>'{value,attributes,division_name}') THEN
                blocked='Choose an existing division in the unassigned player''s season.';$part$);
  stmt=replace(stmt,$part$        ELSIF kind='history' AND action='add' AND incoming->>'action'='setPlayerStatus' THEN$part$,$part$        ELSIF kind='history' AND action='add' AND incoming->>'action'='setPlayerDivision' THEN
            label='Desktop division assignment history';
            IF incoming->>'league' IS DISTINCT FROM p_family_id::text OR NOT EXISTS(
              SELECT FROM public.players p JOIN public.divisions d ON d.organization_id=p.organization_id AND d.season_settings_id=p.season_settings_id
              WHERE p.organization_id=p_organization_id
                AND public.desktop_record_lineage(p_organization_id,'players',p.id)::text=incoming#>>'{changes,playerId}'
                AND public.desktop_record_lineage(p_organization_id,'season_settings',p.season_settings_id)::text=incoming#>>'{changes,seasonId}'
                AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,after,divisionId}'
                AND (p.division_id=d.id OR (p.division_id IS NULL AND EXISTS(
                  SELECT FROM jsonb_array_elements(p_changes) ch WHERE ch->>'lineage'=incoming#>>'{changes,playerId}'
                    AND ch#>>'{incoming,division}'=incoming#>>'{changes,after,divisionId}'
                    AND public.desktop_player_sync_patch(ch->'base',ch->'incoming')?'division_id')))) THEN
                blocked='The division history must match the selected player, season and division assignment.';
            END IF;
        ELSIF kind='history' AND action='add' AND incoming->>'action'='setPlayerStatus' THEN$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7cf61b2fa1c46e6dec84557c9791cbeb' THEN RAISE EXCEPTION 'Failed to update desktop_preview_organization_changes'; END IF;
END $change$;

DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '22538535d931c1f3b1ca77023269183c' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$USING(pos) ORDER BY r.pos LOOP$part$,$part$USING(pos)
        ORDER BY CASE WHEN NOT s.adopt_family AND d.proposal#>>'{after,action}'='setPlayerDivision' THEN 1 ELSE 0 END,r.pos LOOP$part$);
  stmt=replace(stmt,$part$            ELSIF decision->>'kind'='history' AND decision->>'action'='add' THEN$part$,$part$            ELSIF decision->>'kind'='history' AND decision->>'action'='add' THEN
                IF item.proposal#>>'{after,action}'='setPlayerDivision' AND NOT EXISTS(
                  SELECT FROM public.players p JOIN public.divisions d ON d.id=p.division_id AND d.organization_id=p.organization_id
                  WHERE p.organization_id=p_organization_id
                    AND public.desktop_record_lineage(p_organization_id,'players',p.id)::text=item.proposal#>>'{after,changes,playerId}'
                    AND public.desktop_record_lineage(p_organization_id,'season_settings',p.season_settings_id)::text=item.proposal#>>'{after,changes,seasonId}'
                    AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=item.proposal#>>'{after,changes,after,divisionId}') THEN
                    -- A reviewed player conflict may have been kept. Its proposed history stays local.
                    kept=kept+1; CONTINUE;
                END IF;$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '95940b9c9b0e9b6dc76aac1cfca1729f' THEN RAISE EXCEPTION 'Failed to update desktop_apply_organization_changes'; END IF;
END $change$;
