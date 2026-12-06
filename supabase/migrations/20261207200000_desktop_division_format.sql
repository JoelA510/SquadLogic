-- Share the explicit play format and preserve an unset numeric roster policy.
DO $patch$ DECLARE fn regprocedure='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'af196bf153bf9e826a77e0c9232abae5' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  stmt=replace(stmt,$old$"targetTeamSize": {"type":"integer","minimum":1,"maximum":10000}$old$,$new$"targetTeamSize": {"type":"integer","minimum":1,"maximum":10000},
        "playFormat": {"type":"string","minLength":1,"maxLength":80,"allOf":[{"pattern":"^\\S(?:.*\\S)?$"},{"pattern":"^[^\\u0000-\\u001f\\u007f-\\u009f]+$"}]}$new$);
  stmt=replace(stmt,$old$"required": ["minRosterSize","maxRosterSize","targetTeamSize"]$old$,$new$"oneOf": [{"required": ["minRosterSize","maxRosterSize","targetTeamSize"]},{"required":["playFormat"],"maxProperties":1}]$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9d47eb4e77685480689d67bcf5913abe' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_projection(uuid,text,uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '4792fc3e37d80eb65ba50c0e837f613b' THEN RAISE EXCEPTION 'Unexpected desktop_registration_projection body'; END IF;
  stmt=replace(stmt,$old$    IF p_relation NOT IN ('players','coaches','divisions')$old$,$new$    IF p_relation='divisions' THEN
        SELECT to_jsonb(d.play_format) INTO branch FROM public.divisions d WHERE d.organization_id=p_org AND d.id=p_id AND d.play_format IS NOT NULL;
        IF FOUND THEN out=jsonb_set(out,'{rosterLimits}',coalesce(nullif(out->'rosterLimits','null'::jsonb),'{}')||jsonb_build_object('playFormat',branch)); END IF;
    END IF;
    IF p_relation NOT IN ('players','coaches','divisions')$new$);
  stmt=replace(stmt,$old$    IF NOT FOUND THEN RETURN p_current; END IF;$old$,$new$    IF NOT FOUND THEN RETURN out; END IF;$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3acea0124e795f806d055d6c37c7add7' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'bad3526411e3ac8b20a08d93360e0068' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_registrations body'; END IF;
  stmt=replace(stmt,$old$INSERT INTO public.divisions(id,organization_id,season_settings_id,name,min_roster_size$old$,$new$INSERT INTO public.divisions(id,organization_id,season_settings_id,name,play_format,min_roster_size$new$);
  stmt=replace(stmt,$old$VALUES(dest,p_org,season_id,p->>'name',(sz->>'minRosterSize')$old$,$new$VALUES(dest,p_org,season_id,p->>'name',sz->>'playFormat',(sz->>'minRosterSize')$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '89ff36ba6f4809733528cedb6e0d9c25' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_division_sync_patch(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '63ddc0cc1f2bf14b0ff2aa4db521849d' THEN RAISE EXCEPTION 'Unexpected desktop_division_sync_patch body'; END IF;
  stmt=replace(stmt,$old$OR jsonb_typeof(before_limits) IS DISTINCT FROM 'object' OR jsonb_typeof(after_limits) IS DISTINCT FROM 'object'$old$,$new$OR jsonb_typeof(before_limits) NOT IN ('null','object') OR jsonb_typeof(after_limits) NOT IN ('null','object')
    OR (before_limits?'minRosterSize' AND NOT after_limits?'minRosterSize')$new$);
  stmt=replace(stmt,$old$  RETURN after_limits;$old$,$new$  RETURN coalesce(nullif(after_limits,'null'::jsonb),jsonb_build_object('playFormat',null));$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd56be65d496dd72e7cf0e23d28668d4c' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'da5783a87036118f9e022b35ac9d9dbb' THEN RAISE EXCEPTION 'Unexpected desktop_apply_division_sync body'; END IF;
  stmt=replace(stmt,$old$  PERFORM public.admin_upsert_division_settings($old$,$new$  IF limits?'minRosterSize' AND (nullif(prior->'rosterLimits','null'::jsonb)-'playFormat') IS DISTINCT FROM (limits-'playFormat') THEN
    PERFORM public.admin_upsert_division_settings($new$);
  stmt=replace(stmt,$old$target.min_teams,target.max_teams,target.plays_games);$old$,$new$target.min_teams,target.max_teams,target.plays_games);
  END IF;
  IF target.play_format IS DISTINCT FROM limits->>'playFormat' THEN
    UPDATE public.divisions SET play_format=limits->>'playFormat' WHERE organization_id=org AND id=target.id;
    PERFORM public.record_audit_event(org,'settings.updated','division',target.id,jsonb_build_object('setting','division.play_format','before',target.play_format,'after',limits->>'playFormat'));
  END IF;$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'de0207ebb54891b9afb4c0bb21f0e579' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '498629a9ce19652c6f19fa727595a49e' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$old$IF item.proposal#>>'{after,action}'='setPlayerDivision' AND NOT EXISTS($old$,$new$IF item.proposal#>>'{after,action}'='saveDivisionRosterLimits' AND EXISTS(
                    SELECT FROM jsonb_array_elements(s.review->'changes') d
                     WHERE d->>'kind'='division' AND d->>'id'=item.proposal#>>'{after,changes,divisionId}'
                       AND (d->>'blockedReason' IS NOT NULL OR ((d->>'conflict')::boolean AND NOT (d->>'id')::uuid=ANY(selected)))) THEN
                    kept=kept+1; CONTINUE;
                END IF;
                IF item.proposal#>>'{after,action}'='setPlayerDivision' AND NOT EXISTS($new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '5f6d25321f1dc2dd91bdb47e27baa3ae' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;
