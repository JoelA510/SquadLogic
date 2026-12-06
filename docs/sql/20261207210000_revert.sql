DO $$ BEGIN IF EXISTS(SELECT FROM public.divisions WHERE cardinality(import_aliases)>0) THEN RAISE EXCEPTION 'Preserve division import names before reverting'; END IF; END $$;
DO $patch$ DECLARE fn regprocedure='public.weekly_field_context(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '0c28389bc0671770d02e86ba9b88b278' THEN RAISE EXCEPTION 'Unexpected weekly_field_context body'; END IF;
  stmt=replace(stmt,$old$'divisions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name,'importAliases',to_jsonb(import_aliases)$old$,$new$'divisions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '0c0dd14663670f0da4cc19ef62c8ff46' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.rollover_division_columns()'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'e438281ce41b412dd06fb1bfc008f532' THEN RAISE EXCEPTION 'Unexpected rollover_division_columns body'; END IF;
  stmt=replace(stmt,$old$'name', 'import_aliases', 'gender_policy', 'max_roster_size'$old$,$new$'name', 'gender_policy', 'max_roster_size'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3d9ae5b059e14ecd9f812574051890bf' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.finalize_import_job(uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '03c533a19e7c5fceacb840b8f630dcf2' THEN RAISE EXCEPTION 'Unexpected finalize_import_job body'; END IF;
  stmt=replace(stmt,$old$OR lower(divisions.name) = lower(COALESCE(p.derived_division_name, ''))
                  OR divisions.id=CASE WHEN p.division_id_text IS NULL AND NOT EXISTS(SELECT FROM public.divisions exact WHERE exact.organization_id=p.organization_id AND exact.season_settings_id=v_season_settings_id AND lower(exact.name)=lower(coalesce(p.explicit_division_name,p.derived_division_name)))
                      THEN public.division_import_alias_target(p.organization_id,v_season_settings_id,coalesce(p.explicit_division_name,p.derived_division_name),p.gender) END$old$,$new$OR lower(divisions.name) = lower(COALESCE(p.derived_division_name, ''))$new$);
  stmt=replace(stmt,$old$AND (lower(x.name) = lower(d.name) OR EXISTS(SELECT FROM unnest(x.import_aliases) a WHERE lower(a)=lower(d.name)))$old$,$new$AND lower(x.name) = lower(d.name)$new$);
  stmt=replace(stmt,$old$(lower(divisions.name) = lower(COALESCE(p.explicit_division_name, ''))) DESC,
                (CASE WHEN p.division_id_text IS NULL AND p.explicit_division_name IS NOT NULL
                  AND NOT EXISTS(SELECT FROM public.divisions exact WHERE exact.organization_id=p.organization_id AND exact.season_settings_id=v_season_settings_id AND lower(exact.name)=lower(p.explicit_division_name))
                  THEN divisions.id=public.division_import_alias_target(p.organization_id,v_season_settings_id,p.explicit_division_name,p.gender) ELSE false END) DESC NULLS LAST,$old$,$new$(lower(divisions.name) = lower(COALESCE(p.explicit_division_name, ''))) DESC,$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '88663c9364a5340d2fa7b5bb11077819' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.upsert_division_for_import(uuid,uuid,text,text,integer,integer,date,date)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '002236d1335e2b86a5ece7092b7bf6e0' THEN RAISE EXCEPTION 'Unexpected upsert_division_for_import body'; END IF;
  stmt=replace(stmt,$old$  SELECT d.* INTO v_division FROM public.divisions d WHERE d.organization_id=p_organization_id AND d.season_settings_id=p_season_settings_id AND lower(d.name)=lower(btrim(p_name)) FOR UPDATE;
  IF NOT FOUND THEN
    SELECT d.* INTO v_division FROM public.divisions d WHERE d.organization_id=p_organization_id AND d.season_settings_id=p_season_settings_id AND
       d.id=public.division_import_alias_target(p_organization_id,p_season_settings_id,p_name,p_gender) FOR UPDATE;
  END IF;
  IF FOUND THEN p_name=v_division.name; END IF;
  INSERT INTO public.divisions AS d$old$,$new$  INSERT INTO public.divisions AS d$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'c5f08835a68496c840a2a4f73eb16983' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '348848680d8b51a32be91020566ca13b' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$old$IF item.proposal#>>'{after,action}' IN ('saveDivisionRosterLimits','renameDivision') AND EXISTS($old$,$new$IF item.proposal#>>'{after,action}'='saveDivisionRosterLimits' AND EXISTS($new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '5f6d25321f1dc2dd91bdb47e27baa3ae' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3da045aa3aae03c89771054bebdae69e' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$old$blocked='The division must belong to an editable season.';
            ELSIF EXISTS(SELECT FROM public.divisions d JOIN public.divisions other ON other.organization_id=d.organization_id AND other.season_settings_id=d.season_settings_id AND other.id<>d.id
               WHERE d.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)=row.id AND lower(other.name)=lower(value#>>'{value,name}')) THEN
                blocked='Another division in this season already uses that name.';$old$,$new$blocked='The division must belong to an editable season.';$new$);
  stmt=replace(stmt,$old$AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,divisionId}' AND (incoming->>'action'<>'renameDivision' OR public.desktop_record_lineage(p_organization_id,'season_settings',ss.id)::text=incoming#>>'{changes,seasonId}')) THEN$old$,$new$AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,divisionId}') THEN$new$);
  stmt=replace(stmt,$old$        ELSIF kind='history' AND action='add' AND incoming->>'action' IN ('saveDivisionRosterLimits','renameDivision') THEN$old$,$new$        ELSIF kind='history' AND action='add' AND incoming->>'action'='saveDivisionRosterLimits' THEN$new$);
  stmt=replace(stmt,$old$IN ('applyPeople','saveDivisionRosterLimits','renameDivision')$old$,$new$IN ('applyPeople','saveDivisionRosterLimits')$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b13e085b3f813501a78915de6007ec37' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9c975dfcce140b92cdd04318ef574b0f' THEN RAISE EXCEPTION 'Unexpected desktop_apply_division_sync body'; END IF;
  stmt=replace(stmt,$old$  IF limits?'divisionIdentity' THEN
    IF EXISTS(SELECT FROM public.divisions d WHERE d.organization_id=org AND d.season_settings_id=target.season_settings_id AND d.id<>target.id AND lower(d.name)=lower(limits#>>'{divisionIdentity,name}')) THEN RAISE EXCEPTION 'Another division in this season already has that name.' USING ERRCODE='22023'; END IF;
    UPDATE public.divisions SET name=limits#>>'{divisionIdentity,name}',gender_policy=(limits#>>'{divisionIdentity,gender}')::public.gender_policy_enum,
      min_age=coalesce(target.min_age, retained.ages[1]), max_age=coalesce(target.max_age, retained.ages[2]),
      import_aliases=ARRAY(SELECT n FROM jsonb_array_elements_text(limits#>'{divisionIdentity,aliases}') n)
      FROM (SELECT CASE WHEN target.name IS DISTINCT FROM limits#>>'{divisionIdentity,name}' THEN public.division_import_name_ages(target.name) END AS ages) retained
      WHERE organization_id=org AND id=target.id;
    PERFORM public.record_audit_event(org,'settings.updated','division',target.id,jsonb_build_object('setting','division.identity','before',prior->'name','after',limits#>'{divisionIdentity,name}'));
    limits=limits-'divisionIdentity';
    IF limits='{}' THEN RETURN; END IF;
    SELECT * INTO STRICT target FROM public.divisions WHERE organization_id=org AND id=target.id;
  END IF;
  IF limits?'minRosterSize'$old$,$new$  IF limits?'minRosterSize'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'de0207ebb54891b9afb4c0bb21f0e579' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_division_sync_patch(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'cb9f540ea5408be5fba109e15a849930' THEN RAISE EXCEPTION 'Unexpected desktop_division_sync_patch body'; END IF;
  stmt=replace(stmt,$old$  RETURN coalesce(nullif(after_limits,'null'::jsonb),jsonb_build_object('playFormat',null))
    || CASE WHEN identity_changes='{}' THEN '{}'::jsonb ELSE jsonb_build_object('divisionIdentity',identity_changes) END;$old$,$new$  RETURN coalesce(nullif(after_limits,'null'::jsonb),jsonb_build_object('playFormat',null));$new$);
  stmt=replace(stmt,$old$  IF before_limits IS NOT DISTINCT FROM after_limits THEN
    IF identity_changes='{}' THEN RETURN '{}'; END IF;
    RETURN jsonb_build_object('divisionIdentity',identity_changes);
  END IF;$old$,$new$  IF before_limits IS NOT DISTINCT FROM after_limits THEN RETURN '{}'::jsonb; END IF;$new$);
  stmt=replace(stmt,$old$OR identity_changes IS NULL$old$,$new$OR (prior-'rosterLimits') IS DISTINCT FROM (proposal-'rosterLimits')$new$);
  stmt=replace(stmt,$old$after_limits jsonb=proposal->'rosterLimits'; identity_changes jsonb=public.desktop_division_identity_patch(prior,proposal);$old$,$new$after_limits jsonb=proposal->'rosterLimits';$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd56be65d496dd72e7cf0e23d28668d4c' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7c4f3deb5cf8edaecb6fa28a3725b2c9' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_registrations body'; END IF;
  stmt=replace(stmt,$old$p->>'name',ARRAY(SELECT a FROM jsonb_array_elements_text(coalesce(p->'importAliases','[]')) a),sz->>'playFormat',(sz->>'minRosterSize')$old$,$new$p->>'name',sz->>'playFormat',(sz->>'minRosterSize')$new$);
  stmt=replace(stmt,$old$season_settings_id,name,import_aliases,play_format,min_roster_size$old$,$new$season_settings_id,name,play_format,min_roster_size$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '89ff36ba6f4809733528cedb6e0d9c25' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_projection(uuid,text,uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '25cdcc96b33cf1db776933b2cbf6022f' THEN RAISE EXCEPTION 'Unexpected desktop_registration_projection body'; END IF;
  stmt=replace(stmt,$old$    IF p_relation='divisions' THEN
        SELECT to_jsonb(d.import_aliases) INTO branch FROM public.divisions d WHERE d.organization_id=p_org AND d.id=p_id AND cardinality(d.import_aliases)>0;
        IF FOUND THEN out=out||jsonb_build_object('importAliases',branch); END IF;
        SELECT to_jsonb(d.play_format)$old$,$new$    IF p_relation='divisions' THEN
        SELECT to_jsonb(d.play_format)$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3acea0124e795f806d055d6c37c7add7' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_history_graph(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f02f42bbf74d5d9d11cd95c640f50745' THEN RAISE EXCEPTION 'Unexpected desktop_registration_history_graph body'; END IF;
  stmt=replace(stmt,$old$      WHEN 'renameDivision' THEN
        RETURN d IS NOT NULL AND s IS NOT NULL AND c#>>'{after,genderPolicy}' IS NOT NULL
          AND NOT EXISTS(SELECT FROM (VALUES(c->'before'),(c->'after')) x(image) WHERE NOT public.valid_division_import_aliases(x.image->>'name',ARRAY(SELECT n FROM jsonb_array_elements_text(x.image->'importAliases') n)));
      WHEN 'saveDivisionRosterLimits' THEN$old$,$new$      WHEN 'saveDivisionRosterLimits' THEN$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '458b07042767ca0496b659a474354a15' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_kind(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f12d0b200f7dee93faa17a4f22a994c2' THEN RAISE EXCEPTION 'Unexpected desktop_registration_kind body'; END IF;
  stmt=replace(stmt,$old$'createDivision','renameDivision','applyRegistrations'$old$,$new$'createDivision','applyRegistrations'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7d5ba9ed95ab27ead08c8fc1f4dd57cd' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'be5d2dea038b2eeb60e3738b33242ab7' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  stmt=replace(stmt,$old$          "if": {"properties":{"action":{"const":"renameDivision"}}},
          "then": {"properties":{"changes":{"type":"object","additionalProperties":false,"properties":{"divisionId":{"$ref":"#/definitions/id"},"seasonId":{"$ref":"#/definitions/id"},"before":{"type":"object","required":["name","genderPolicy","importAliases"],"additionalProperties":false,"properties":{"name":{"$ref":"#/definitions/name"},"genderPolicy":{"enum":[null,"coed","boys","girls"]},"importAliases":{"type":"array","uniqueItems":true,"items":{"$ref":"#/definitions/name"}}}},"after":{"type":"object","required":["name","genderPolicy","importAliases"],"additionalProperties":false,"properties":{"name":{"$ref":"#/definitions/name"},"genderPolicy":{"enum":[null,"coed","boys","girls"]},"importAliases":{"type":"array","uniqueItems":true,"items":{"$ref":"#/definitions/name"}}}}},"required":["divisionId","seasonId","before","after"]}}}
        },
        {
          "if": {"properties":{"action":{"const":"createDivision"}}},$old$,$new$          "if": {"properties":{"action":{"const":"createDivision"}}},$new$);
  stmt=replace(stmt,$old$        "action": {
          "enum": [
            "createDivision",
            "renameDivision",$old$,$new$        "action": {
          "enum": [
            "createDivision",$new$);
  stmt=replace(stmt,$old$"kind": {"enum":["division"]},
        "importAliases": {"type":"array","uniqueItems":true,"items":{"$ref":"#/definitions/name"}},$old$,$new$"kind": {"enum":["division"]},$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9d47eb4e77685480689d67bcf5913abe' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DROP TRIGGER preserve_division_import_names ON public.divisions;
DROP FUNCTION public.preserve_division_import_names();
DO $patch$ DECLARE fn regprocedure='public.division_age_rule_differs(public.divisions,public.divisions)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9dc126218d9ea4297a3ca09caa2e633b' THEN RAISE EXCEPTION 'Unexpected division_age_rule_differs body'; END IF;
  stmt=replace(stmt,$old$            -- A rename may spell out the same bounds previously supplied by the old U-name.
            AND NOT (
                p_old.name IS DISTINCT FROM p_new.name
                AND p_new.min_age IS NOT NULL AND p_new.max_age IS NOT NULL
                AND p_new.min_age IS NOT DISTINCT FROM coalesce(p_old.min_age,(public.division_import_name_ages(p_old.name))[1])
                AND p_new.max_age IS NOT DISTINCT FROM coalesce(p_old.max_age,(public.division_import_name_ages(p_old.name))[2])
            )
            AND (
                p_old.min_age IS DISTINCT FROM p_new.min_age$old$,$new$            AND (
                p_old.min_age IS DISTINCT FROM p_new.min_age$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'ed8e84fdf51153da022b74913bc4d898' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DROP FUNCTION public.division_import_name_ages(text);
DROP FUNCTION public.desktop_division_identity_patch(jsonb,jsonb);
DROP FUNCTION public.division_import_alias_target(uuid,uuid,text,text);
ALTER TABLE public.divisions DROP CONSTRAINT divisions_import_aliases_valid;
ALTER TABLE public.divisions DROP COLUMN import_aliases;
DROP FUNCTION public.valid_division_import_aliases(text,text[]);
