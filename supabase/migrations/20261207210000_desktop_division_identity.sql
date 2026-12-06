-- Past import names belong to the division and continue to identify it in its season.
ALTER TABLE public.divisions ADD COLUMN import_aliases text[] NOT NULL DEFAULT '{}';

CREATE FUNCTION public.valid_division_import_aliases(current_name text,aliases text[]) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $$
 SELECT NOT EXISTS(SELECT FROM unnest(aliases) a WHERE a IS NULL OR char_length(a) NOT BETWEEN 1 AND 160
   OR btrim(a)<>a OR a~'[[:cntrl:]]' OR lower(a)=lower(current_name))
 AND cardinality(aliases)=(SELECT count(DISTINCT lower(a)) FROM unnest(aliases) a)
$$;
ALTER TABLE public.divisions ADD CONSTRAINT divisions_import_aliases_valid CHECK(public.valid_division_import_aliases(name,import_aliases));

-- Match the U-number convention used by the placement and scheduling clients.
CREATE FUNCTION public.division_import_name_ages(source_name text) RETURNS integer[]
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $$
 SELECT ARRAY[min(m[1]::integer),max(m[1]::integer)]
 FROM regexp_matches(source_name,'u\s*0*([0-9]{1,2})','gi') m
 HAVING count(*)>0
$$;
REVOKE ALL ON FUNCTION public.division_import_name_ages(text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.division_import_name_ages(text) TO authenticated,service_role;

DO $patch$ DECLARE fn regprocedure='public.division_age_rule_differs(public.divisions,public.divisions)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'ed8e84fdf51153da022b74913bc4d898' THEN RAISE EXCEPTION 'Unexpected division_age_rule_differs body'; END IF;
  stmt=replace(stmt,$old$            AND (
                p_old.min_age IS DISTINCT FROM p_new.min_age$old$,$new$            -- A rename may spell out the same bounds previously supplied by the old U-name.
            AND NOT (
                p_old.name IS DISTINCT FROM p_new.name
                AND p_new.min_age IS NOT NULL AND p_new.max_age IS NOT NULL
                AND p_new.min_age IS NOT DISTINCT FROM coalesce(p_old.min_age,(public.division_import_name_ages(p_old.name))[1])
                AND p_new.max_age IS NOT DISTINCT FROM coalesce(p_old.max_age,(public.division_import_name_ages(p_old.name))[2])
            )
            AND (
                p_old.min_age IS DISTINCT FROM p_new.min_age$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9dc126218d9ea4297a3ca09caa2e633b' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

CREATE FUNCTION public.preserve_division_import_names() RETURNS trigger
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE ages integer[];
BEGIN
 IF NEW.name IS DISTINCT FROM OLD.name THEN
   IF NEW.min_age IS NULL OR NEW.max_age IS NULL THEN
     ages=public.division_import_name_ages(OLD.name);
     IF ages IS NOT NULL THEN
       NEW.min_age=coalesce(NEW.min_age,ages[1]);
       NEW.max_age=coalesce(NEW.max_age,ages[2]);
     END IF;
   END IF;
   IF (OLD.min_age IS NULL OR OLD.max_age IS NULL) AND (NEW.min_age<1 OR NEW.max_age>25 OR NEW.min_age>NEW.max_age) THEN
     RAISE EXCEPTION 'Set a valid age band before renaming this division.' USING ERRCODE='22023';
   END IF;
   SELECT coalesce(array_agg(v ORDER BY first_seen),'{}') INTO NEW.import_aliases FROM (
     SELECT (array_agg(v ORDER BY n))[1] v,min(n) first_seen
     FROM unnest(OLD.import_aliases || ARRAY[OLD.name] || NEW.import_aliases) WITH ORDINALITY a(v,n)
     WHERE lower(v)<>lower(NEW.name) GROUP BY lower(v)
   ) names;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.preserve_division_import_names() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER preserve_division_import_names BEFORE UPDATE OF name ON public.divisions
 FOR EACH ROW WHEN (NEW.name IS DISTINCT FROM OLD.name) EXECUTE FUNCTION public.preserve_division_import_names();

CREATE FUNCTION public.division_import_alias_target(org uuid,season uuid,source_label text,gender text) RETURNS uuid
LANGUAGE plpgsql STABLE SET search_path='' AS $$
DECLARE matches uuid[]; policy text;
BEGIN
 IF source_label IS NULL OR btrim(source_label)='' THEN RETURN NULL; END IF;
 policy=CASE lower(btrim(gender)) WHEN 'b' THEN 'boys' WHEN 'm' THEN 'boys' WHEN 'male' THEN 'boys' WHEN 'boy' THEN 'boys' WHEN 'boys' THEN 'boys' WHEN 'men' THEN 'boys'
 WHEN 'f' THEN 'girls' WHEN 'g' THEN 'girls' WHEN 'female' THEN 'girls' WHEN 'girl' THEN 'girls' WHEN 'girls' THEN 'girls' WHEN 'women' THEN 'girls' END;
 SELECT array_agg(d.id ORDER BY d.id) INTO matches FROM public.divisions d WHERE d.organization_id=org AND d.season_settings_id=season
 AND EXISTS(SELECT FROM unnest(d.import_aliases) n WHERE lower(n)=lower(btrim(source_label)));
 IF cardinality(matches)=1 THEN
   IF EXISTS(SELECT FROM public.divisions d WHERE d.organization_id=org AND d.id=matches[1] AND d.gender_policy IN ('boys','girls') AND d.gender_policy::text IS DISTINCT FROM policy) THEN
     RAISE EXCEPTION 'The former division name and registration gender do not agree. Choose the current division explicitly.' USING ERRCODE='22023';
   END IF;
   RETURN matches[1];
 END IF;
 IF cardinality(matches)>1 THEN
   SELECT array_agg(d.id ORDER BY d.id) INTO matches FROM public.divisions d WHERE d.organization_id=org AND d.season_settings_id=season AND d.id=ANY(matches) AND (d.gender_policy IS NULL OR d.gender_policy::text IN ('coed',policy));
   IF policy IS NOT NULL AND cardinality(matches)=1 THEN RETURN matches[1]; END IF;
   RAISE EXCEPTION 'Several divisions use that former name. Select the current division or its ID in the registration file.' USING ERRCODE='22023';
 END IF;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.division_import_alias_target(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_division_identity_patch(prior jsonb,proposal jsonb) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $$
DECLARE supplied text[];
 old_band jsonb=jsonb_strip_nulls(coalesce(prior->'eligibility','{}')-'genderPolicy');
 new_band jsonb=jsonb_strip_nulls(coalesce(proposal->'eligibility','{}')-'genderPolicy');
 ages integer[];
BEGIN
 IF old_band IS DISTINCT FROM new_band THEN
   ages=public.division_import_name_ages(prior->>'name');
   IF prior->>'name'=proposal->>'name' OR ages IS NULL OR new_band IS DISTINCT FROM
      (jsonb_build_object('minAge',ages[1],'maxAge',ages[2]) || old_band) THEN RETURN NULL; END IF;
 END IF;
 IF prior->>'kind'<>'division' OR proposal->>'kind'<>'division'
    OR prior-ARRAY['name','eligibility','importAliases','rosterLimits'] IS DISTINCT FROM proposal-ARRAY['name','eligibility','importAliases','rosterLimits']
    OR public.desktop_registration_valid_batch(jsonb_build_array(proposal)) IS NOT TRUE THEN RETURN NULL; END IF;
 IF (prior->'name',prior#>'{eligibility,genderPolicy}',prior->'importAliases') IS NOT DISTINCT FROM
    (proposal->'name',proposal#>'{eligibility,genderPolicy}',proposal->'importAliases') THEN RETURN '{}'::jsonb; END IF;
 supplied=ARRAY(SELECT v FROM jsonb_array_elements_text(coalesce(proposal->'importAliases','[]')) v);
 IF proposal#>>'{eligibility,genderPolicy}' IS NULL OR NOT public.valid_division_import_aliases(proposal->>'name',supplied) THEN RETURN NULL; END IF;
 RETURN jsonb_build_object('name',proposal->'name','gender',proposal#>'{eligibility,genderPolicy}','aliases',to_jsonb(supplied));
END $$;
REVOKE ALL ON FUNCTION public.desktop_division_identity_patch(jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

DO $patch$ DECLARE fn regprocedure='public.desktop_before_web_job_registration_valid_batch(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9d47eb4e77685480689d67bcf5913abe' THEN RAISE EXCEPTION 'Unexpected desktop_before_web_job_registration_valid_batch body'; END IF;
  stmt=replace(stmt,$old$"kind": {"enum":["division"]},$old$,$new$"kind": {"enum":["division"]},
        "importAliases": {"type":"array","uniqueItems":true,"items":{"$ref":"#/definitions/name"}},$new$);
  stmt=replace(stmt,$old$        "action": {
          "enum": [
            "createDivision",$old$,$new$        "action": {
          "enum": [
            "createDivision",
            "renameDivision",$new$);
  stmt=replace(stmt,$old$          "if": {"properties":{"action":{"const":"createDivision"}}},$old$,$new$          "if": {"properties":{"action":{"const":"renameDivision"}}},
          "then": {"properties":{"changes":{"type":"object","additionalProperties":false,"properties":{"divisionId":{"$ref":"#/definitions/id"},"seasonId":{"$ref":"#/definitions/id"},"before":{"type":"object","required":["name","genderPolicy","importAliases"],"additionalProperties":false,"properties":{"name":{"$ref":"#/definitions/name"},"genderPolicy":{"enum":[null,"coed","boys","girls"]},"importAliases":{"type":"array","uniqueItems":true,"items":{"$ref":"#/definitions/name"}}}},"after":{"type":"object","required":["name","genderPolicy","importAliases"],"additionalProperties":false,"properties":{"name":{"$ref":"#/definitions/name"},"genderPolicy":{"enum":[null,"coed","boys","girls"]},"importAliases":{"type":"array","uniqueItems":true,"items":{"$ref":"#/definitions/name"}}}}},"required":["divisionId","seasonId","before","after"]}}}
        },
        {
          "if": {"properties":{"action":{"const":"createDivision"}}},$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'be5d2dea038b2eeb60e3738b33242ab7' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_kind(jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7d5ba9ed95ab27ead08c8fc1f4dd57cd' THEN RAISE EXCEPTION 'Unexpected desktop_registration_kind body'; END IF;
  stmt=replace(stmt,$old$'createDivision','applyRegistrations'$old$,$new$'createDivision','renameDivision','applyRegistrations'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f12d0b200f7dee93faa17a4f22a994c2' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_history_graph(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '458b07042767ca0496b659a474354a15' THEN RAISE EXCEPTION 'Unexpected desktop_registration_history_graph body'; END IF;
  stmt=replace(stmt,$old$      WHEN 'saveDivisionRosterLimits' THEN$old$,$new$      WHEN 'renameDivision' THEN
        RETURN d IS NOT NULL AND s IS NOT NULL AND c#>>'{after,genderPolicy}' IS NOT NULL
          AND NOT EXISTS(SELECT FROM (VALUES(c->'before'),(c->'after')) x(image) WHERE NOT public.valid_division_import_aliases(x.image->>'name',ARRAY(SELECT n FROM jsonb_array_elements_text(x.image->'importAliases') n)));
      WHEN 'saveDivisionRosterLimits' THEN$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f02f42bbf74d5d9d11cd95c640f50745' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_registration_projection(uuid,text,uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3acea0124e795f806d055d6c37c7add7' THEN RAISE EXCEPTION 'Unexpected desktop_registration_projection body'; END IF;
  stmt=replace(stmt,$old$    IF p_relation='divisions' THEN
        SELECT to_jsonb(d.play_format)$old$,$new$    IF p_relation='divisions' THEN
        SELECT to_jsonb(d.import_aliases) INTO branch FROM public.divisions d WHERE d.organization_id=p_org AND d.id=p_id AND cardinality(d.import_aliases)>0;
        IF FOUND THEN out=out||jsonb_build_object('importAliases',branch); END IF;
        SELECT to_jsonb(d.play_format)$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '25cdcc96b33cf1db776933b2cbf6022f' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '89ff36ba6f4809733528cedb6e0d9c25' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_registrations body'; END IF;
  stmt=replace(stmt,$old$season_settings_id,name,play_format,min_roster_size$old$,$new$season_settings_id,name,import_aliases,play_format,min_roster_size$new$);
  stmt=replace(stmt,$old$p->>'name',sz->>'playFormat',(sz->>'minRosterSize')$old$,$new$p->>'name',ARRAY(SELECT a FROM jsonb_array_elements_text(coalesce(p->'importAliases','[]')) a),sz->>'playFormat',(sz->>'minRosterSize')$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7c4f3deb5cf8edaecb6fa28a3725b2c9' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_division_sync_patch(jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd56be65d496dd72e7cf0e23d28668d4c' THEN RAISE EXCEPTION 'Unexpected desktop_division_sync_patch body'; END IF;
  stmt=replace(stmt,$old$after_limits jsonb=proposal->'rosterLimits';$old$,$new$after_limits jsonb=proposal->'rosterLimits'; identity_changes jsonb=public.desktop_division_identity_patch(prior,proposal);$new$);
  stmt=replace(stmt,$old$OR (prior-'rosterLimits') IS DISTINCT FROM (proposal-'rosterLimits')$old$,$new$OR identity_changes IS NULL$new$);
  stmt=replace(stmt,$old$  IF before_limits IS NOT DISTINCT FROM after_limits THEN RETURN '{}'::jsonb; END IF;$old$,$new$  IF before_limits IS NOT DISTINCT FROM after_limits THEN
    IF identity_changes='{}' THEN RETURN '{}'; END IF;
    RETURN jsonb_build_object('divisionIdentity',identity_changes);
  END IF;$new$);
  stmt=replace(stmt,$old$  RETURN coalesce(nullif(after_limits,'null'::jsonb),jsonb_build_object('playFormat',null));$old$,$new$  RETURN coalesce(nullif(after_limits,'null'::jsonb),jsonb_build_object('playFormat',null))
    || CASE WHEN identity_changes='{}' THEN '{}'::jsonb ELSE jsonb_build_object('divisionIdentity',identity_changes) END;$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'cb9f540ea5408be5fba109e15a849930' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_division_sync(uuid,uuid,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'de0207ebb54891b9afb4c0bb21f0e579' THEN RAISE EXCEPTION 'Unexpected desktop_apply_division_sync body'; END IF;
  stmt=replace(stmt,$old$  IF limits?'minRosterSize'$old$,$new$  IF limits?'divisionIdentity' THEN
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
  IF limits?'minRosterSize'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9c975dfcce140b92cdd04318ef574b0f' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b13e085b3f813501a78915de6007ec37' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$old$IN ('applyPeople','saveDivisionRosterLimits')$old$,$new$IN ('applyPeople','saveDivisionRosterLimits','renameDivision')$new$);
  stmt=replace(stmt,$old$        ELSIF kind='history' AND action='add' AND incoming->>'action'='saveDivisionRosterLimits' THEN$old$,$new$        ELSIF kind='history' AND action='add' AND incoming->>'action' IN ('saveDivisionRosterLimits','renameDivision') THEN$new$);
  stmt=replace(stmt,$old$AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,divisionId}') THEN$old$,$new$AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,divisionId}' AND (incoming->>'action'<>'renameDivision' OR public.desktop_record_lineage(p_organization_id,'season_settings',ss.id)::text=incoming#>>'{changes,seasonId}')) THEN$new$);
  stmt=replace(stmt,$old$blocked='The division must belong to an editable season.';$old$,$new$blocked='The division must belong to an editable season.';
            ELSIF EXISTS(SELECT FROM public.divisions d JOIN public.divisions other ON other.organization_id=d.organization_id AND other.season_settings_id=d.season_settings_id AND other.id<>d.id
               WHERE d.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)=row.id AND lower(other.name)=lower(value#>>'{value,name}')) THEN
                blocked='Another division in this season already uses that name.';$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3da045aa3aae03c89771054bebdae69e' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '5f6d25321f1dc2dd91bdb47e27baa3ae' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$old$IF item.proposal#>>'{after,action}'='saveDivisionRosterLimits' AND EXISTS($old$,$new$IF item.proposal#>>'{after,action}' IN ('saveDivisionRosterLimits','renameDivision') AND EXISTS($new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '348848680d8b51a32be91020566ca13b' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.upsert_division_for_import(uuid,uuid,text,text,integer,integer,date,date)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'c5f08835a68496c840a2a4f73eb16983' THEN RAISE EXCEPTION 'Unexpected upsert_division_for_import body'; END IF;
  stmt=replace(stmt,$old$  INSERT INTO public.divisions AS d$old$,$new$  SELECT d.* INTO v_division FROM public.divisions d WHERE d.organization_id=p_organization_id AND d.season_settings_id=p_season_settings_id AND lower(d.name)=lower(btrim(p_name)) FOR UPDATE;
  IF NOT FOUND THEN
    SELECT d.* INTO v_division FROM public.divisions d WHERE d.organization_id=p_organization_id AND d.season_settings_id=p_season_settings_id AND
       d.id=public.division_import_alias_target(p_organization_id,p_season_settings_id,p_name,p_gender) FOR UPDATE;
  END IF;
  IF FOUND THEN p_name=v_division.name; END IF;
  INSERT INTO public.divisions AS d$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '002236d1335e2b86a5ece7092b7bf6e0' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.finalize_import_job(uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '88663c9364a5340d2fa7b5bb11077819' THEN RAISE EXCEPTION 'Unexpected finalize_import_job body'; END IF;
  stmt=replace(stmt,$old$AND lower(x.name) = lower(d.name)$old$,$new$AND (lower(x.name) = lower(d.name) OR EXISTS(SELECT FROM unnest(x.import_aliases) a WHERE lower(a)=lower(d.name)))$new$);
  stmt=replace(stmt,$old$OR lower(divisions.name) = lower(COALESCE(p.derived_division_name, ''))$old$,$new$OR lower(divisions.name) = lower(COALESCE(p.derived_division_name, ''))
                  OR divisions.id=CASE WHEN p.division_id_text IS NULL AND NOT EXISTS(SELECT FROM public.divisions exact WHERE exact.organization_id=p.organization_id AND exact.season_settings_id=v_season_settings_id AND lower(exact.name)=lower(coalesce(p.explicit_division_name,p.derived_division_name)))
                      THEN public.division_import_alias_target(p.organization_id,v_season_settings_id,coalesce(p.explicit_division_name,p.derived_division_name),p.gender) END$new$);
  stmt=replace(stmt,$old$(lower(divisions.name) = lower(COALESCE(p.explicit_division_name, ''))) DESC,$old$,$new$(lower(divisions.name) = lower(COALESCE(p.explicit_division_name, ''))) DESC,
                (CASE WHEN p.division_id_text IS NULL AND p.explicit_division_name IS NOT NULL
                  AND NOT EXISTS(SELECT FROM public.divisions exact WHERE exact.organization_id=p.organization_id AND exact.season_settings_id=v_season_settings_id AND lower(exact.name)=lower(p.explicit_division_name))
                  THEN divisions.id=public.division_import_alias_target(p.organization_id,v_season_settings_id,p.explicit_division_name,p.gender) ELSE false END) DESC NULLS LAST,$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '03c533a19e7c5fceacb840b8f630dcf2' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.rollover_division_columns()'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3d9ae5b059e14ecd9f812574051890bf' THEN RAISE EXCEPTION 'Unexpected rollover_division_columns body'; END IF;
  stmt=replace(stmt,$old$'name', 'gender_policy', 'max_roster_size'$old$,$new$'name', 'import_aliases', 'gender_policy', 'max_roster_size'$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'e438281ce41b412dd06fb1bfc008f532' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;

DO $patch$ DECLARE fn regprocedure='public.weekly_field_context(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '0c0dd14663670f0da4cc19ef62c8ff46' THEN RAISE EXCEPTION 'Unexpected weekly_field_context body'; END IF;
  stmt=replace(stmt,$old$'divisions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name$old$,$new$'divisions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name,'importAliases',to_jsonb(import_aliases)$new$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '0c28389bc0671770d02e86ba9b88b278' THEN RAISE EXCEPTION 'Unexpected revised function body'; END IF;
END $patch$;
