-- An exception belongs to the player's registered division for this season.
ALTER TABLE public.players ADD COLUMN age_exception boolean NOT NULL DEFAULT false,
  ADD CONSTRAINT player_age_exception_needs_division CHECK (NOT age_exception OR division_id IS NOT NULL);
CREATE FUNCTION public.clear_moved_player_age_exception() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
  IF (OLD.season_settings_id,OLD.division_id) IS DISTINCT FROM (NEW.season_settings_id,NEW.division_id) THEN NEW.age_exception=false; END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.clear_moved_player_age_exception() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER clear_moved_player_age_exception BEFORE UPDATE OF season_settings_id,division_id ON public.players
 FOR EACH ROW EXECUTE FUNCTION public.clear_moved_player_age_exception();

CREATE FUNCTION public.admin_set_player_age_exception(p_organization_id uuid,p_season_id uuid,p_player_id uuid,p_division_id uuid,p_enabled boolean) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE prior boolean;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN RAISE EXCEPTION 'Organization administration access required.' USING ERRCODE='42501'; END IF;
  IF p_enabled IS NULL THEN RAISE EXCEPTION 'Choose whether to grant or remove the exception.' USING ERRCODE='22023'; END IF;
  SELECT p.age_exception INTO prior FROM public.players p
    JOIN public.divisions d ON d.id=p.division_id AND d.organization_id=p.organization_id AND d.season_settings_id=p.season_settings_id
    JOIN public.season_settings s ON s.id=p.season_settings_id AND s.organization_id=p.organization_id
    WHERE p.id=p_player_id AND p.organization_id=p_organization_id AND s.id=p_season_id AND s.status<>'completed' AND d.id=p_division_id
    FOR UPDATE OF p FOR SHARE OF s,d;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a player registered in this division and editable season.' USING ERRCODE='22023'; END IF;
  IF prior IS DISTINCT FROM p_enabled THEN
    UPDATE public.players SET age_exception=p_enabled WHERE id=p_player_id AND organization_id=p_organization_id;
    PERFORM public.record_audit_event(p_organization_id,'player.updated','players',p_player_id,jsonb_build_object('setting','age_exception','seasonId',p_season_id,'divisionId',p_division_id,'before',prior,'after',p_enabled));
  END IF;
  RETURN p_enabled;
END $$;
REVOKE ALL ON FUNCTION public.admin_set_player_age_exception(uuid,uuid,uuid,uuid,boolean) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.admin_set_player_age_exception(uuid,uuid,uuid,uuid,boolean) TO authenticated;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_edited()'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '4d929213caf475e43392a62c78f405db' THEN RAISE EXCEPTION 'Unexpected desktop_registration_edited body'; END IF;
  stmt=replace(stmt,$old$WHEN 'players' THEN ARRAY['division_id','first_name'$old$,$new$WHEN 'players' THEN ARRAY['age_exception','division_id','first_name'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '428b2e442599ff476c114b8f619b0adc' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_kind(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f12d0b200f7dee93faa17a4f22a994c2' THEN RAISE EXCEPTION 'Unexpected desktop_registration_kind body'; END IF;
  stmt=replace(stmt,$old$'setPlayerDivision','applyPeople'$old$,$new$'setPlayerDivision','setPlayerAgeException','applyPeople'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'c296d8025814c7fcd4f2952e97057071' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'be5d2dea038b2eeb60e3738b33242ab7' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  stmt=replace(stmt,$old$    "setPlayerDivision": {$old$,$new$    "setPlayerAgeException": {"type":"object","properties":{"seasonId":{"$ref":"#/definitions/id"},"divisionId":{"$ref":"#/definitions/id"},"playerId":{"$ref":"#/definitions/id"},"before":{"type":"boolean"},"after":{"type":"boolean"}},"required":["seasonId","divisionId","playerId","before","after"],"additionalProperties":false},
    "setPlayerDivision": {$new$);
  stmt=replace(stmt,$old$            "setPlayerDivision",$old$,$new$            "setPlayerDivision",
            "setPlayerAgeException",$new$);
  stmt=replace(stmt,$old$        {
          "if": {"properties":{"action":{"const":"setPlayerDivision"}}},$old$,$new$        {"if":{"properties":{"action":{"const":"setPlayerAgeException"}}},"then":{"properties":{"changes":{"$ref":"#/definitions/setPlayerAgeException"}}}},
        {
          "if": {"properties":{"action":{"const":"setPlayerDivision"}}},$new$);
  stmt=replace(stmt,$old$        "rating": {"type":"integer","minimum":1,"maximum":5}$old$,$new$        "ageExceptionDivision": {"$ref":"#/definitions/id"},
        "rating": {"type":"integer","minimum":1,"maximum":5}$new$);
  stmt=replace(stmt,$old$              "heldSeat": {"type":"boolean"},$old$,$new$              "heldSeat": {"type":"boolean"},
              "ageExceptionApplied": {"type":"boolean"},$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'a850de839dc86410cbdaead943ee0b92' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_history_graph(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f02f42bbf74d5d9d11cd95c640f50745' THEN RAISE EXCEPTION 'Unexpected desktop_registration_history_graph body'; END IF;
  stmt=replace(stmt,$old$      WHEN 'setPlayerDivision' THEN$old$,$new$      WHEN 'setPlayerAgeException' THEN
        RETURN public.desktop_registration_ref(records,c->>'playerId','player',s)
          AND public.desktop_registration_ref(records,c->>'divisionId','division',s)
          AND c->'before' IS DISTINCT FROM c->'after';
      WHEN 'setPlayerDivision' THEN$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '2591f8fdbbfc57167247161888f65a9d' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_check_registration_graph(uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '74183e60c67dc9b56ed1dce7a855bbb2' THEN RAISE EXCEPTION 'Unexpected desktop_check_registration_graph body'; END IF;
  stmt=replace(stmt,$old$        IF div_id IS NOT NULL AND NOT$old$,$new$        IF p->>'kind'='player' AND p?'ageExceptionDivision' AND p->>'ageExceptionDivision' IS DISTINCT FROM div_id THEN
           RAISE EXCEPTION 'The age exception must refer to the registered division.' USING ERRCODE='22023';
        END IF;
        IF div_id IS NOT NULL AND NOT$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '92496e95faab54e1a2be26078075d621' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_projection(uuid,text,uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '25cdcc96b33cf1db776933b2cbf6022f' THEN RAISE EXCEPTION 'Unexpected desktop_registration_projection body'; END IF;
  stmt=replace(stmt,$old$    IF p_relation='divisions' THEN$old$,$new$    IF p_relation='players' AND EXISTS(SELECT FROM public.players p WHERE p.organization_id=p_org AND p.id=p_id AND p.age_exception) THEN
        out=out||jsonb_build_object('ageExceptionDivision',out->'division');
    END IF;
    IF p_relation='divisions' THEN$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '58ff859c1e974d2743cf420c55778325' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7c4f3deb5cf8edaecb6fa28a3725b2c9' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_registrations body'; END IF;
  stmt=replace(stmt,$old$mutual_buddy_code,custom_attributes,rating)$old$,$new$mutual_buddy_code,custom_attributes,rating,age_exception)$new$);
  stmt=replace(stmt,$old$coalesce(attrs->'custom_attributes','{}'),(p->>'rating')::int);$old$,$new$coalesce(attrs->'custom_attributes','{}'),(p->>'rating')::int,p?'ageExceptionDivision');$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '2b73662609eb6c3d8d84b0ad4e13250c' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_player_sync_patch(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd5588f5063990c6755609cdeda599918' THEN RAISE EXCEPTION 'Unexpected desktop_player_sync_patch body'; END IF;
  stmt=replace(stmt,$old$  IF prior->'division' IS DISTINCT FROM proposal->'division' THEN$old$,$new$  IF proposal?'ageExceptionDivision' AND proposal->>'ageExceptionDivision' IS DISTINCT FROM proposal->>'division' THEN RETURN NULL; END IF;
  IF prior->'ageExceptionDivision' IS DISTINCT FROM proposal->'ageExceptionDivision' THEN
    patch=jsonb_build_object('age_exception',proposal?'ageExceptionDivision');
  END IF;
  IF prior->'division' IS DISTINCT FROM proposal->'division' THEN$new$);
  stmt=replace(stmt,$old$patch=jsonb_build_object('division_id'$old$,$new$patch=patch||jsonb_build_object('division_id'$new$);
  stmt=replace(stmt,$old$prior-ARRAY['modifiedBy','modifiedAt','rating','attributes']$old$,$new$prior-ARRAY['modifiedBy','modifiedAt','rating','attributes','ageExceptionDivision']$new$);
  stmt=replace(stmt,$old$proposal-ARRAY['modifiedBy','modifiedAt','rating','attributes']$old$,$new$proposal-ARRAY['modifiedBy','modifiedAt','rating','attributes','ageExceptionDivision']$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9527cb414f947a699387ad5a059e838f' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_player_sync(uuid,uuid,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '39880df71abca6adb5f38073f9c26a56' THEN RAISE EXCEPTION 'Unexpected desktop_apply_player_sync body'; END IF;
  stmt=replace(stmt,$old$  PERFORM public.admin_update_player(target,patch);$old$,$new$  IF patch-'age_exception'<>'{}' THEN PERFORM public.admin_update_player(target,patch-'age_exception'); END IF;
  IF patch?'age_exception' THEN
    PERFORM public.admin_set_player_age_exception(org,p.season_settings_id,p.id,p.division_id,(patch->>'age_exception')::boolean)
       FROM public.players p WHERE p.id=target AND p.organization_id=org;
  END IF;$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'aec1fa3ba1353abab79cb5afc20d9c45' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3da045aa3aae03c89771054bebdae69e' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$old$o->>'action' IN ('setPlayerStatus','setPlayerDivision')$old$,$new$o->>'action' IN ('setPlayerStatus','setPlayerDivision','setPlayerAgeException')$new$);
  stmt=replace(stmt,$old$        ELSIF kind='history' AND action='add' AND incoming->>'action'='setPlayerDivision' THEN$old$,$new$        ELSIF kind='history' AND action='add' AND incoming->>'action'='setPlayerAgeException' THEN
            label='Player age exception history';
            IF incoming->>'league' IS DISTINCT FROM p_family_id::text OR incoming#>'{changes,before}' IS NOT DISTINCT FROM incoming#>'{changes,after}' OR NOT EXISTS(
              SELECT FROM public.players p JOIN public.season_settings ss ON ss.id=p.season_settings_id AND ss.organization_id=p.organization_id
              JOIN public.divisions d ON d.organization_id=p.organization_id AND d.season_settings_id=ss.id
              WHERE p.organization_id=p_organization_id AND ss.status<>'completed' AND public.desktop_record_lineage(p_organization_id,'players',p.id)::text=incoming#>>'{changes,playerId}'
                AND public.desktop_record_lineage(p_organization_id,'season_settings',ss.id)::text=incoming#>>'{changes,seasonId}'
                AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,divisionId}'
                AND (p.division_id=d.id OR EXISTS(SELECT FROM jsonb_array_elements(p_changes) ch WHERE ch->>'lineage'=incoming#>>'{changes,playerId}' AND ch#>>'{incoming,division}'=incoming#>>'{changes,divisionId}'))) THEN
              blocked='Review the age exception with its registered player and division.';
            ELSIF EXISTS (
              WITH images AS (
                SELECT coalesce(ch->'base',held.content) AS prior,coalesce(ch->'incoming',held.content) AS next_image
                FROM public.desktop_league_snapshot_records held
                LEFT JOIN jsonb_array_elements(p_changes) ch ON ch->>'lineage'=held.lineage::text
                WHERE held.organization_id=p_organization_id AND held.snapshot_id=frozen AND held.lineage::text=incoming#>>'{changes,playerId}'
              ), events AS (
                SELECT ch->'incoming' AS h,(ch#>>'{incoming,revision}')::bigint AS rev FROM jsonb_array_elements(p_changes) ch
                WHERE ch#>>'{incoming,action}'='setPlayerAgeException' AND ch#>>'{incoming,changes,playerId}'=incoming#>>'{changes,playerId}'
                  AND ch#>>'{incoming,changes,divisionId}'=incoming#>>'{changes,divisionId}'
                  AND NOT EXISTS(SELECT FROM public.desktop_league_snapshot_records known WHERE known.organization_id=p_organization_id AND known.snapshot_id=frozen AND known.lineage::text=ch->>'lineage')
              ), ordered AS (
                SELECT h,rev,lead(rev) OVER w AS following,lag(h#>'{changes,after}',1,to_jsonb(coalesce(prior->>'ageExceptionDivision','')=incoming#>>'{changes,divisionId}')) OVER w AS previous_value,
                  to_jsonb(coalesce(next_image->>'ageExceptionDivision','')=incoming#>>'{changes,divisionId}') AS final_value
                FROM images CROSS JOIN events WINDOW w AS (ORDER BY rev)
              ) SELECT FROM ordered o WHERE o.h#>'{changes,before}' IS DISTINCT FROM o.previous_value OR o.following=o.rev
                OR (o.following IS NULL AND o.h#>'{changes,after}' IS DISTINCT FROM o.final_value)
            ) THEN
              blocked='Review the player and the sequence of age exception changes together.';
            END IF;
        ELSIF kind='history' AND action='add' AND incoming->>'action'='setPlayerDivision' THEN$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'e5df7ccc84d820f1ee53ea8010c3ad78' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '348848680d8b51a32be91020566ca13b' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$old$d.proposal#>>'{after,action}'='setPlayerDivision' THEN 1$old$,$new$d.proposal#>>'{after,action}' IN ('setPlayerDivision','setPlayerAgeException') THEN 1$new$);
  stmt=replace(stmt,$old$                IF item.proposal#>>'{after,action}'='setPlayerDivision' AND NOT EXISTS($old$,$new$                IF item.proposal#>>'{after,action}'='setPlayerAgeException' AND EXISTS(
                    SELECT FROM jsonb_array_elements(s.review->'changes') d WHERE d->>'kind'='player'
                     AND d->>'id'=item.proposal#>>'{after,changes,playerId}' AND
                     (d->>'blockedReason' IS NOT NULL OR ((d->>'conflict')::boolean AND NOT (d->>'id')::uuid=ANY(selected)))) THEN
                   kept=kept+1; CONTINUE;
                END IF;
                IF item.proposal#>>'{after,action}'='setPlayerDivision' AND NOT EXISTS($new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '5ca1d9fa2efb351bb485041844d6812d' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;
