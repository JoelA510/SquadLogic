-- An organization change is private to its authenticated reviewer until confirmed.
CREATE TABLE public.desktop_sync_reviews (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    actor_id uuid NOT NULL, operation_id uuid NOT NULL,family_id uuid NOT NULL,base_revision bigint NOT NULL,
    request_digest bytea NOT NULL, expires_at timestamptz NOT NULL,
    state text NOT NULL DEFAULT 'review' CHECK(state IN ('review','applied','canceled')),
    review jsonb NOT NULL, decisions jsonb NOT NULL, adopt_family boolean NOT NULL,
    overrides uuid[],receipt jsonb, UNIQUE(organization_id,actor_id,operation_id)
);
ALTER TABLE public.desktop_sync_reviews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_sync_reviews FROM PUBLIC,anon,authenticated,service_role;
CREATE INDEX desktop_sync_reviews_expire_idx ON public.desktop_sync_reviews(expires_at) WHERE state='review';
INSERT INTO public.audit_actions(action) VALUES ('league.sync_applied') ON CONFLICT DO NOTHING;

-- A desktop-origin league brings its own first season. Create only the
-- organization and membership, with the same self-service admin as web onboarding.
CREATE TABLE public.desktop_destination_receipts (
    actor_id uuid NOT NULL, operation_id uuid NOT NULL,
    organization_id uuid NOT NULL UNIQUE REFERENCES public.organizations(id) ON DELETE CASCADE,
    original_name text NOT NULL, original_slug text NOT NULL, original_timezone text NOT NULL,
    PRIMARY KEY(actor_id,operation_id)
);
ALTER TABLE public.desktop_destination_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_destination_receipts FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_create_transfer_destination(p_operation_id uuid,p_name text,p_slug text,p_timezone text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE actor uuid=auth.uid(); r public.desktop_destination_receipts%rowtype; dest uuid;
BEGIN
    IF actor IS NULL THEN RAISE EXCEPTION 'Sign in before creating an organization.' USING ERRCODE='42501'; END IF;
    p_name=btrim(p_name); p_slug=btrim(p_slug); p_timezone=btrim(p_timezone);
    IF p_operation_id IS NULL OR p_name IS NULL OR p_slug IS NULL OR length(p_name) NOT BETWEEN 3 AND 100 OR p_name~'[[:cntrl:]]'
        OR length(p_slug) NOT BETWEEN 3 AND 50 OR p_slug!~'^[a-z0-9]+(-[a-z0-9]+)*$' OR NOT EXISTS(SELECT FROM pg_timezone_names WHERE name=p_timezone) THEN
        RAISE EXCEPTION 'Choose a valid organization name, slug, and time zone.' USING ERRCODE='22023'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('desktop_destination:'||actor::text||p_operation_id::text,0));
    SELECT * INTO r FROM public.desktop_destination_receipts WHERE actor_id=actor AND operation_id=p_operation_id;
    IF FOUND THEN
        IF NOT public.is_org_admin(r.organization_id) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
        IF (r.original_name,r.original_slug,r.original_timezone) IS DISTINCT FROM (p_name,p_slug,p_timezone) THEN
            RAISE EXCEPTION 'This creation request already belongs to a different organization setup.' USING ERRCODE='22023'; END IF;
        RETURN r.organization_id;
    END IF;
    INSERT INTO public.organizations(name,slug,contact_info) VALUES(p_name,p_slug,jsonb_build_object('timezone',p_timezone)) RETURNING id INTO dest;
    INSERT INTO public.organization_members(organization_id,profile_id,role) VALUES(dest,actor,'admin');
    INSERT INTO public.desktop_destination_receipts VALUES(actor,p_operation_id,dest,p_name,p_slug,p_timezone);
    PERFORM public.record_audit_event(dest,'settings.updated','organization',dest,jsonb_build_object('action','desktop_transfer_destination','creator',actor,'timezone',p_timezone));
    RETURN dest;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_create_transfer_destination(uuid,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_create_transfer_destination(uuid,text,text,text) TO authenticated;

-- SQL NULL denotes a missing field; JSON null is an explicit value. An array is
-- considered one field, so two independently reordered rosters always demand review.
CREATE FUNCTION public.desktop_merge_fields(p_base jsonb,p_current jsonb,p_incoming jsonb,p_path text[] DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $fn$
DECLARE k text; part jsonb; fields jsonb='[]'; merged jsonb=p_current; conflict boolean=false;
BEGIN
    IF cardinality(p_path)>16 THEN RAISE EXCEPTION 'This record exceeds the supported nesting depth' USING ERRCODE='22023'; END IF;
    IF p_incoming IS NOT DISTINCT FROM p_base OR p_current IS NOT DISTINCT FROM p_incoming THEN
        RETURN jsonb_build_object('value',p_current,'present',p_current IS NOT NULL,'fields',fields,'conflict',false);
    END IF;
    IF p_path<>ARRAY['data','score'] AND jsonb_typeof(p_base)='object' AND jsonb_typeof(p_current)='object' AND jsonb_typeof(p_incoming)='object' THEN
        FOR k IN SELECT DISTINCT name FROM (SELECT jsonb_object_keys(p_base) name UNION ALL SELECT jsonb_object_keys(p_current)
            UNION ALL SELECT jsonb_object_keys(p_incoming)) keys ORDER BY name LOOP
            part=public.desktop_merge_fields(p_base->k,p_current->k,p_incoming->k,array_append(p_path,k));
            IF (part->>'present')::boolean THEN merged=jsonb_set(merged,ARRAY[k],part->'value',true); ELSE merged=merged-k; END IF;
            fields=fields||(part->'fields');
            conflict=conflict OR (part->>'conflict')::boolean;
        END LOOP;
    ELSE
        conflict=p_current IS DISTINCT FROM p_base;
        merged=p_incoming;
        fields=jsonb_build_array(jsonb_build_object('field',coalesce(nullif(array_to_string(p_path,'.'),''),'Record'),
            'before',p_current,'incoming',p_incoming,'beforePresent',p_current IS NOT NULL,'incomingPresent',p_incoming IS NOT NULL,'conflict',conflict));
    END IF;
    RETURN jsonb_build_object('value',merged,'present',merged IS NOT NULL,'fields',fields,'conflict',conflict);
END;
$fn$;

CREATE FUNCTION public.desktop_valid_sync_team(p jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE ref constant text='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; staff jsonb=p->'staff';
BEGIN
    IF jsonb_typeof(p)<>'object' OR p->>'kind' IS DISTINCT FROM 'team' OR NOT(p ?& ARRAY['division','name','players','locked'])
        OR p-ARRAY['kind','division','name','players','locked','staff','external']<>'{}'::jsonb
        OR jsonb_typeof(p->'name')<>'string' OR length(btrim(p->>'name')) NOT BETWEEN 1 AND 160 OR (p->>'name')~'[[:cntrl:]]'
        OR (p->>'division') !~ ref OR jsonb_typeof(p->'division')<>'string' OR jsonb_typeof(p->'locked')<>'boolean'
        OR (p ? 'external' AND jsonb_typeof(p->'external')<>'boolean') OR jsonb_typeof(p->'players')<>'array' THEN RETURN false; END IF;
    IF jsonb_array_length(p->'players')>10000 OR EXISTS(SELECT FROM jsonb_array_elements(p->'players') a WHERE jsonb_typeof(a)<>'string' OR (a#>>'{}') !~ ref)
        OR (SELECT count(DISTINCT a) FROM jsonb_array_elements(p->'players') a)<>jsonb_array_length(p->'players') THEN RETURN false; END IF;
    IF staff IS NOT NULL THEN
      IF jsonb_typeof(staff)<>'object' OR staff-ARRAY['leadCoachId','assistantCoachIds']<>'{}'::jsonb OR NOT(staff ?& ARRAY['leadCoachId','assistantCoachIds'])
        OR (staff->'leadCoachId'<>'null'::jsonb AND coalesce((staff->>'leadCoachId')~ref,false) IS NOT TRUE)
        OR jsonb_typeof(staff->'assistantCoachIds')<>'array' THEN RETURN false; END IF;
      IF jsonb_array_length(staff->'assistantCoachIds')>1000 OR EXISTS(SELECT FROM jsonb_array_elements(staff->'assistantCoachIds') a
          WHERE jsonb_typeof(a)<>'string' OR (a#>>'{}') !~ ref OR a=staff->'leadCoachId') THEN RETURN false; END IF;
    END IF;
    RETURN true;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_sync_team(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_valid_team_history(p jsonb, family uuid)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $fn$
DECLARE c jsonb=p->'changes'; frame jsonb; ref constant text='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
BEGIN
    IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR p->>'kind' IS DISTINCT FROM 'history' OR p->>'action' IS DISTINCT FROM 'changeTeam'
       OR p->>'league' IS DISTINCT FROM family::text OR NOT (p ?& ARRAY['actor','revision','occurred','changes'])
       OR p-ARRAY['kind','action','actor','revision','occurred','changes','league']<>'{}'::jsonb OR coalesce((p->>'actor')~ref,false) IS NOT TRUE
       OR jsonb_typeof(p->'revision')<>'number' OR coalesce((p->>'revision')~'^[1-9][0-9]{0,17}$',false) IS NOT TRUE
       OR coalesce((p->>'occurred')~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$',false) IS NOT TRUE
       OR NOT pg_input_is_valid(p->>'occurred','timestamptz') OR jsonb_typeof(c) IS DISTINCT FROM 'object'
       OR NOT(c ?& ARRAY['action','seasonId','divisionId','entityId','before','after'])
       OR c-ARRAY['action','seasonId','divisionId','entityId','before','after']<>'{}'::jsonb
       OR coalesce(c->>'action','') NOT IN ('team.renamed','team.locked','team.unlocked')
       OR EXISTS(SELECT FROM unnest(ARRAY['seasonId','divisionId','entityId']) k WHERE coalesce((c->>k)~ref,false) IS NOT TRUE)
    THEN RETURN false; END IF;
    FOREACH frame IN ARRAY ARRAY[c->'before',c->'after'] LOOP
      IF jsonb_typeof(frame) IS DISTINCT FROM 'object' OR NOT(frame ?& ARRAY['name','locked'])
        OR frame-ARRAY['name','locked']<>'{}'::jsonb OR jsonb_typeof(frame->'name')<>'string' OR jsonb_typeof(frame->'locked')<>'boolean'
        OR length(btrim(frame->>'name')) NOT BETWEEN 1 AND 160 OR (frame->>'name')~'[[:cntrl:]]' THEN RETURN false; END IF;
    END LOOP;
    RETURN CASE c->>'action' WHEN 'team.renamed' THEN c#>'{before,locked}'=c#>'{after,locked}' AND c#>'{before,name}'<>c#>'{after,name}'
      ELSE c#>'{before,name}'=c#>'{after,name}' AND c#>'{before,locked}'<>c#>'{after,locked}'
        AND (c#>>'{after,locked}')::boolean=(c->>'action'='team.locked') END;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_team_history(jsonb,uuid) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_valid_game_score(v jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
    SELECT CASE WHEN v='null'::jsonb THEN true WHEN jsonb_typeof(v)<>'object' THEN false ELSE
      v ?& ARRAY['homeScore','awayScore'] AND v-ARRAY['homeScore','awayScore']='{}'::jsonb AND NOT EXISTS(
      SELECT FROM jsonb_each(v) a(k,n) WHERE CASE WHEN jsonb_typeof(n)<>'number' OR (n#>>'{}')!~'^[0-9]{1,5}$' THEN true ELSE (n#>>'{}')::integer>32767 END) END;
$fn$;
CREATE FUNCTION public.desktop_valid_game_record(p jsonb,family uuid) RETURNS boolean LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE d jsonb=p->'data'; c jsonb=p->'changes'; stamp constant text='^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$';
BEGIN
    IF p->>'kind'='history' THEN
      RETURN coalesce(p->>'action'='changeSchedule.scoreGame' AND p->>'league'=family::text
        AND p-ARRAY['kind','action','league','actor','revision','occurred','changes']='{}'::jsonb AND pg_input_is_valid(p->>'actor','uuid')
        AND jsonb_typeof(p->'revision')='number' AND (p->>'revision')~'^[1-9][0-9]{0,17}$'
        AND (p->>'occurred')~stamp AND pg_input_is_valid(p->>'occurred','timestamptz')
        AND jsonb_typeof(c)='object' AND c-ARRAY['id','seasonId','before','after']='{}'::jsonb
        AND pg_input_is_valid(c->>'seasonId','uuid') AND pg_input_is_valid(c->>'id','uuid')
        AND public.desktop_valid_game_score(c->'before') AND public.desktop_valid_game_score(c->'after'),false);
    END IF;
    RETURN coalesce(p->>'kind'='schedule' AND p-ARRAY['kind','season','data']='{}'::jsonb AND pg_input_is_valid(p->>'season','uuid')
      AND jsonb_typeof(d)='object' AND d->>'entry'='game'
      AND d-ARRAY['entry','division','homeTeam','awayTeam','slot','week','start','end','published','score']='{}'::jsonb
      AND d ?& ARRAY['division','homeTeam','awayTeam','slot','week','start','end','published','score']
      AND NOT EXISTS(SELECT FROM unnest(ARRAY['division','homeTeam','awayTeam','slot']) k WHERE NOT coalesce(pg_input_is_valid(d->>k,'uuid'),false))
      AND d->>'homeTeam'<>d->>'awayTeam' AND jsonb_typeof(d->'week')='number' AND (d->>'week')~'^[1-9][0-9]{0,4}$'
      AND (d->>'start')~stamp AND (d->>'end')~stamp AND pg_input_is_valid(d->>'start','timestamptz') AND pg_input_is_valid(d->>'end','timestamptz')
      AND jsonb_typeof(d->'published')='boolean' AND public.desktop_valid_game_score(d->'score'),false);
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_game_score(jsonb),public.desktop_valid_game_record(jsonb,uuid) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_transfer_games(p_org uuid,p_family uuid,p_records jsonb,p_write boolean)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE records jsonb; mapped jsonb; runs jsonb='{}'; row_data record; d jsonb; slot jsonb; season text; zone text;
    slot_row public.game_slots%rowtype; host_season uuid; holder uuid; dest uuid; start_at timestamptz; end_at timestamptz; n integer=0;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_org_admin(p_org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    IF p_family IS NULL OR p_write IS NULL OR jsonb_typeof(p_records) IS DISTINCT FROM 'array' OR jsonb_array_length(p_records)>100000 THEN
      RAISE EXCEPTION 'Review the complete game schedule transfer' USING ERRCODE='22023'; END IF;
    SELECT jsonb_object_agg(r->>'lineage',r->'content') INTO records FROM jsonb_array_elements(p_records) r;
    IF records->p_family::text->>'kind' IS DISTINCT FROM 'league' THEN RAISE EXCEPTION 'The games must belong to this league' USING ERRCODE='22023'; END IF;
    IF p_write THEN SELECT jsonb_object_agg(lineage::text,local_id::text) INTO mapped FROM public.desktop_record_lineages WHERE organization_id=p_org; END IF;
    FOR row_data IN SELECT key,value FROM jsonb_each(records) WHERE value->>'kind'='schedule' AND value#>>'{data,entry}'='game' ORDER BY key LOOP
      d=row_data.value->'data'; season=row_data.value->>'season'; slot=records->(d->>'slot');
      IF NOT public.desktop_valid_game_record(row_data.value,p_family) OR records->season->>'kind' IS DISTINCT FROM 'season'
        OR records->season->>'league' IS DISTINCT FROM p_family::text
        OR records->(d->>'division')->>'kind' IS DISTINCT FROM 'division' OR records->(d->>'division')->>'season' IS DISTINCT FROM season
        OR EXISTS(SELECT FROM unnest(ARRAY[d->>'homeTeam',d->>'awayTeam']) t(key)
          WHERE records->t.key->>'kind' IS DISTINCT FROM 'team' OR records->t.key->>'division' IS DISTINCT FROM d->>'division')
        OR slot->>'kind' IS DISTINCT FROM 'facility' OR slot#>>'{data,kind}' IS DISTINCT FROM 'gameSlot'
        OR (slot#>>'{data,division_id}' IS NOT NULL AND slot#>>'{data,division_id}' IS DISTINCT FROM d->>'division')
        OR (slot->>'season' IS DISTINCT FROM season AND coalesce(slot#>>'{sharing,mode}','origin')<>'organization'
          AND NOT (coalesce(slot#>>'{sharing,mode}','origin')='selected' AND coalesce(slot#>'{sharing,seasonIds}','[]'::jsonb) ? season))
        OR (d->>'week')::integer>32767 THEN
        RAISE EXCEPTION 'A game needs both original teams, their season division and an available dated game slot.' USING ERRCODE='22023'; END IF;
      zone=records->(slot->>'season')#>>'{settings,timeZone}';
      start_at=public.desktop_unique_slot_instant((slot#>>'{data,slot_date}')::date+(slot#>>'{data,start_time}')::time,zone);
      end_at=public.desktop_unique_slot_instant((slot#>>'{data,slot_date}')::date+(slot#>>'{data,end_time}')::time,zone);
      IF start_at IS DISTINCT FROM (d->>'start')::timestamptz OR end_at IS DISTINCT FROM (d->>'end')::timestamptz OR start_at>=end_at THEN
        RAISE EXCEPTION 'The game kickoff and finish must agree with the reviewed field slot.' USING ERRCODE='22023'; END IF;
      IF d->'score'<>'null' AND NOT public.org_flag(p_org,'score_entry',false) THEN
        RAISE EXCEPTION 'This league includes saved results. Turn on score entry in the destination organization settings, then review again.' USING ERRCODE='55000'; END IF;
      IF p_write THEN
        host_season=(mapped->>season)::uuid; holder=(runs->>season)::uuid;
        IF holder IS NULL THEN
          IF EXISTS(SELECT FROM public.current_game_runs WHERE organization_id=p_org AND season_settings_id=host_season) THEN
            RAISE EXCEPTION 'The destination season already has a game schedule. Review it again.' USING ERRCODE='40001'; END IF;
          INSERT INTO public.scheduler_runs(organization_id,season_id,season_settings_id,run_type,status,created_by,started_at,completed_at,parameters)
            VALUES(p_org,host_season,host_season,'game','completed',auth.uid(),statement_timestamp(),statement_timestamp(),'{"source":"desktopTransfer"}') RETURNING id INTO holder;
          INSERT INTO public.desktop_game_transfer_runs(organization_id,run_id,initial_receipt)
            SELECT p_org,r.id,public.desktop_run_receipt(r) FROM public.scheduler_runs r WHERE r.organization_id=p_org AND r.id=holder;
          runs=runs||jsonb_build_object(season,holder);
        END IF;
        dest=gen_random_uuid();
        SELECT * INTO STRICT slot_row FROM public.game_slots WHERE organization_id=p_org AND id=(mapped->>(d->>'slot'))::uuid;
        INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(p_org,'game_assignments',dest,row_data.key::uuid);
        INSERT INTO public.game_assignments(id,organization_id,season_settings_id,run_id,game_slot_id,slot_id,field_id,home_team_id,away_team_id,
            division,week_index,start,"end",assignment_source,published,published_at,published_by)
          VALUES(dest,p_org,host_season,holder,slot_row.id,slot_row.id,slot_row.field_id,(mapped->>(d->>'homeTeam'))::uuid,
            (mapped->>(d->>'awayTeam'))::uuid,records->(d->>'division')->>'name',(d->>'week')::smallint,start_at,end_at,'manual',
            (d->>'published')::boolean,CASE WHEN (d->>'published')::boolean THEN statement_timestamp() END,CASE WHEN (d->>'published')::boolean THEN auth.uid() END);
        INSERT INTO public.desktop_game_transfer_clocks VALUES(p_org,dest,d->>'start',d->>'end');
        IF d->'score'<>'null' THEN
          PERFORM public.update_game_score(p_org,dest,(d#>>'{score,homeScore}')::smallint,(d#>>'{score,awayScore}')::smallint,
              jsonb_build_object('source','desktopTransfer')); END IF;
      END IF;
      n=n+1;
    END LOOP;
    RETURN n;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_transfer_games(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_valid_transfer_season(p jsonb,family uuid)
RETURNS boolean LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE life jsonb=p->'lifecycle'; clock jsonb=p->'settings'; m int; d int;
BEGIN
    IF jsonb_typeof(p)<>'object' OR p->>'kind' IS DISTINCT FROM 'season' OR p->>'league' IS DISTINCT FROM family::text
        OR p-ARRAY['kind','league','name','year','lifecycle','settings']<>'{}'::jsonb OR jsonb_typeof(p->'name') IS DISTINCT FROM 'string'
        OR length(btrim(p->>'name')) NOT BETWEEN 1 AND 160 OR p->>'name'~'[[:cntrl:]]'
        OR jsonb_typeof(p->'year') IS DISTINCT FROM 'number' OR (p->>'year')!~'^[0-9]{4}$' OR (p->>'year')::int NOT BETWEEN 1900 AND 2200
        OR jsonb_typeof(life) IS DISTINCT FROM 'object' OR NOT(life ?& ARRAY['status','inferred','cutoffMode','cutoffMonth','cutoffDay'])
        OR life-ARRAY['status','inferred','cutoffMode','cutoffMonth','cutoffDay']<>'{}'::jsonb
        OR coalesce(life->>'status','') NOT IN ('draft','active','completed') OR jsonb_typeof(life->'inferred')<>'boolean'
        OR coalesce(life->>'cutoffMode','') NOT IN ('school_year_aug_jul','birth_year','custom') THEN RETURN false; END IF;
    IF life->>'cutoffMode'='custom' THEN
        IF jsonb_typeof(life->'cutoffMonth')<>'number' OR jsonb_typeof(life->'cutoffDay')<>'number'
          OR (life->>'cutoffMonth')!~'^[0-9]{1,2}$' OR (life->>'cutoffDay')!~'^[0-9]{1,2}$' THEN RETURN false; END IF;
        m=(life->>'cutoffMonth')::int; d=(life->>'cutoffDay')::int;
        IF m NOT BETWEEN 1 AND 12 OR d NOT BETWEEN 1 AND (CASE WHEN m=2 THEN 29 WHEN m IN (4,6,9,11) THEN 30 ELSE 31 END) THEN RETURN false; END IF;
    ELSIF life->'cutoffMonth'<>'null'::jsonb OR life->'cutoffDay'<>'null'::jsonb THEN RETURN false; END IF;
    IF clock IS NULL THEN RETURN true; END IF;
    IF jsonb_typeof(clock)<>'object' OR NOT(clock ?& ARRAY['timeZone','startDate','endDate'])
       OR clock-ARRAY['timeZone','startDate','endDate']<>'{}'::jsonb OR NOT EXISTS(SELECT FROM pg_timezone_names WHERE name=clock->>'timeZone') THEN RETURN false; END IF;
    IF clock->'startDate'='null'::jsonb AND clock->'endDate'='null'::jsonb THEN RETURN true; END IF;
    RETURN coalesce((clock->>'startDate')~'^\d{4}-\d{2}-\d{2}$' AND (clock->>'endDate')~'^\d{4}-\d{2}-\d{2}$'
      AND pg_input_is_valid(clock->>'startDate','date') AND pg_input_is_valid(clock->>'endDate','date')
      AND (clock->>'startDate')<=(clock->>'endDate'),false);
END;
$fn$;

CREATE FUNCTION public.desktop_valid_family_record(p jsonb,family uuid)
RETURNS boolean LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE c jsonb=p->'changes'; a jsonb=c->'after'; hseason jsonb;
BEGIN
    CASE p->>'kind'
    WHEN 'league' THEN RETURN jsonb_typeof(p->'name')='string' AND length(btrim(p->>'name')) BETWEEN 1 AND 160
       AND p->>'name'!~'[[:cntrl:]]' AND coalesce(pg_input_is_valid(p->>'activeSeason','uuid'),false)
       AND p-ARRAY['kind','name','activeSeason']='{}'::jsonb;
    WHEN 'season' THEN RETURN public.desktop_valid_transfer_season(p,family);
    WHEN 'history' THEN
       IF p->>'action' IS DISTINCT FROM 'createLeague' OR p->>'league' IS DISTINCT FROM family::text
          OR p-ARRAY['kind','action','league','actor','revision','occurred','changes']<>'{}'::jsonb
          OR NOT coalesce(pg_input_is_valid(p->>'actor','uuid'),false)
          OR jsonb_typeof(p->'revision') IS DISTINCT FROM 'number' OR (p->>'revision')!~'^(0|[1-9][0-9]{0,17})$'
          OR coalesce((p->>'occurred')~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$',false) IS NOT TRUE
          OR NOT pg_input_is_valid(p->>'occurred','timestamptz') OR jsonb_typeof(c) IS DISTINCT FROM 'object'
          OR c->'before' IS DISTINCT FROM 'null'::jsonb OR c-ARRAY['before','after']<>'{}'::jsonb
          OR jsonb_typeof(a) IS DISTINCT FROM 'object'
          OR a-ARRAY['id','name','seasonId','seasonName','seasonYear','revision','ageCutoffMode','ageCutoffMonth','ageCutoffDay','status','statusInferred','timeZone','startDate','endDate']<>'{}'::jsonb
          OR a->>'id' IS DISTINCT FROM family::text OR NOT coalesce(pg_input_is_valid(a->>'seasonId','uuid'),false)
          OR jsonb_typeof(a->'name') IS DISTINCT FROM 'string' OR length(btrim(a->>'name')) NOT BETWEEN 1 AND 160 OR a->>'name'~'[[:cntrl:]]'
          OR a->'revision' IS DISTINCT FROM p->'revision' OR a->>'ageCutoffMode' IS DISTINCT FROM 'school_year_aug_jul' THEN RETURN false; END IF;
       hseason=jsonb_build_object('kind','season','league',family,'name',a->'seasonName','year',a->'seasonYear',
         'lifecycle',jsonb_build_object('status',coalesce(a->'status','"draft"'),'inferred',coalesce(a->'statusInferred','true'),
         'cutoffMode',a->'ageCutoffMode','cutoffMonth',a->'ageCutoffMonth','cutoffDay',a->'ageCutoffDay'));
       IF coalesce(a->>'timeZone',a->>'startDate',a->>'endDate') IS NOT NULL THEN hseason=hseason||jsonb_build_object('settings',
          jsonb_build_object('timeZone',a->'timeZone','startDate',a->'startDate','endDate',a->'endDate')); END IF;
       RETURN public.desktop_valid_transfer_season(hseason,family);
    ELSE RETURN false;
    END CASE;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_valid_transfer_season(jsonb,uuid),public.desktop_valid_family_record(jsonb,uuid) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_preview_organization_changes(p_organization_id uuid,p_operation_id uuid,p_family_id uuid,p_base_revision bigint,p_changes jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE
    actor uuid=auth.uid(); previous public.desktop_sync_reviews%rowtype; snap jsonb; frozen uuid;
    row record; current_content jsonb; original jsonb; incoming jsonb; value jsonb; entry jsonb; version jsonb;
    changes jsonb[]='{}'; proposed jsonb[]='{}'; kind text; label text; action text; blocked text;
    digest bytea; adoption boolean; preview_id uuid=gen_random_uuid(); expires timestamptz=statement_timestamp()+interval '30 minutes'; review jsonb; portfolio jsonb;
BEGIN
    IF actor IS NULL OR NOT public.is_org_admin(p_organization_id) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    IF p_operation_id IS NULL OR p_family_id IS NULL OR p_base_revision IS NULL OR p_base_revision<0
      OR jsonb_typeof(p_changes) IS DISTINCT FROM 'array' OR octet_length(p_changes::text)>32*1024*1024 THEN
        RAISE EXCEPTION 'Reopen the league and submit a bounded change preview' USING ERRCODE='22023'; END IF;
    IF jsonb_array_length(p_changes) NOT BETWEEN 1 AND 100000 OR EXISTS(SELECT FROM jsonb_array_elements(p_changes) a
        WHERE jsonb_typeof(a)<>'object' OR NOT(a ?& ARRAY['lineage','base','incoming']) OR a-ARRAY['lineage','base','incoming']<>'{}'::jsonb
        OR jsonb_typeof(a->'base') NOT IN ('object','null') OR jsonb_typeof(a->'incoming') NOT IN ('object','null')
        OR nullif(a->>'lineage','') IS NULL OR (a->'base'='null' AND a->'incoming'='null')) THEN
        RAISE EXCEPTION 'One or more proposed records have an invalid change description' USING ERRCODE='22023'; END IF;
    IF (SELECT count(DISTINCT (a->>'lineage')::uuid) FROM jsonb_array_elements(p_changes) a)<>jsonb_array_length(p_changes) THEN
        RAISE EXCEPTION 'Each record must be listed exactly once' USING ERRCODE='22023'; END IF;
    digest=sha256(convert_to(p_changes::text,'UTF8'));
    PERFORM pg_advisory_xact_lock(hashtextextended('desktop_sync:'||p_organization_id::text||actor::text||p_operation_id::text,0));
    SELECT * INTO previous FROM public.desktop_sync_reviews WHERE organization_id=p_organization_id AND actor_id=actor AND operation_id=p_operation_id;
    IF FOUND THEN
        IF (previous.family_id,previous.base_revision,previous.request_digest) IS DISTINCT FROM (p_family_id,p_base_revision,digest) THEN
            RAISE EXCEPTION 'This operation belongs to another set of changes' USING ERRCODE='22023'; END IF;
        IF previous.state<>'review' OR previous.expires_at<=statement_timestamp() THEN RAISE EXCEPTION 'This review has ended. Start a new review.' USING ERRCODE='40001'; END IF;
        RETURN previous.review;
    END IF;
    snap=public.desktop_begin_organization_snapshot(p_organization_id);
    IF (snap->>'revision')::bigint<>p_base_revision THEN RAISE EXCEPTION 'The organization changed. Fetch its current values and review again.' USING ERRCODE='40001'; END IF;
    adoption=(snap->>'familyId')::uuid<>p_family_id;
    IF adoption AND NOT (snap->>'canAdoptFamily')::boolean THEN
        RAISE EXCEPTION 'These leagues have different origins. Download a separate league to preserve both.' USING ERRCODE='22023'; END IF;
    IF adoption AND (
        (SELECT count(*) FROM jsonb_array_elements(p_changes) a WHERE a#>>'{incoming,kind}'='league')<>1
        OR NOT EXISTS(SELECT FROM jsonb_array_elements(p_changes) a JOIN jsonb_array_elements(p_changes) s ON s->>'lineage'=a#>>'{incoming,activeSeason}'
            WHERE a->>'lineage'=p_family_id::text AND a#>>'{incoming,kind}'='league' AND s#>>'{incoming,kind}'='season')
        OR EXISTS(SELECT FROM jsonb_array_elements(p_changes) a WHERE a->'base'<>'null'::jsonb OR a->'incoming'='null'::jsonb OR
            (a#>>'{incoming,action}'='createLeague' AND NOT EXISTS(SELECT FROM jsonb_array_elements(p_changes) s
             WHERE s->>'lineage'=a#>>'{incoming,changes,after,seasonId}' AND s#>>'{incoming,kind}'='season')))
        OR (SELECT count(*) FROM jsonb_array_elements(p_changes) a WHERE a#>>'{incoming,kind}'='season' AND a#>>'{incoming,lifecycle,status}'='active')>1
        OR EXISTS(SELECT FROM jsonb_array_elements(p_changes) a WHERE a#>>'{incoming,kind}'='season' GROUP BY lower(btrim(a#>>'{incoming,name}')) HAVING count(*)>1)
    ) THEN RAISE EXCEPTION 'A new destination needs one complete league with its selected season and distinct seasons.' USING ERRCODE='22023'; END IF;
    IF adoption THEN
        SELECT jsonb_agg(jsonb_build_object('lineage',a->'lineage','content',a->'incoming')) INTO portfolio FROM jsonb_array_elements(p_changes) a;
        PERFORM public.desktop_transfer_registrations(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_facilities(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_availability(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_practice_series(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_games(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,p_family_id,portfolio,false);
    END IF;
    frozen=(snap->>'snapshotId')::uuid;
    FOR row IN SELECT (a->>'lineage')::uuid id,a->'base' base,a->'incoming' incoming FROM jsonb_array_elements(p_changes) AS a LOOP
        SELECT x.content,x.version INTO current_content,version FROM public.desktop_league_snapshot_records x WHERE x.snapshot_id=frozen AND x.lineage=row.id;
        original=nullif(row.base,'null'::jsonb); incoming=nullif(row.incoming,'null'::jsonb);
        IF EXISTS(SELECT FROM (VALUES(original),(incoming)) AS objects(o) WHERE o IS NOT NULL
          AND NOT (adoption AND (public.desktop_registration_kind(o) OR (public.desktop_facility_kind(o) OR public.desktop_availability_kind(o) OR public.desktop_practice_series_kind(o) OR public.desktop_schedule_review_kind(o))))
          AND public.desktop_valid_sync_team(o) IS NOT TRUE AND public.desktop_valid_team_history(o,p_family_id) IS NOT TRUE
          AND public.desktop_valid_family_record(o,p_family_id) IS NOT TRUE AND public.desktop_valid_game_record(o,p_family_id) IS NOT TRUE) THEN
            RAISE EXCEPTION 'This record requires a compatible typed sync operation. No changes were staged.' USING ERRCODE='0A000'; END IF;
        IF EXISTS(SELECT 1 FROM (VALUES(original),(incoming)) AS objects(o) WHERE o IS NOT NULL AND nullif(o->>'kind','') IS NULL) THEN
            RAISE EXCEPTION 'A proposed record is missing its type' USING ERRCODE='22023'; END IF;
        kind=coalesce(current_content,original,incoming)->>'kind';
        label=coalesce(current_content->>'name',incoming->>'name',current_content#>>'{data,name}',incoming#>>'{data,name}',
            current_content#>>'{data,fullName}',incoming#>>'{data,fullName}',nullif(concat_ws(' ',coalesce(current_content,incoming)#>>'{attributes,first_name}',coalesce(current_content,incoming)#>>'{attributes,last_name}'),''),kind);
        value=public.desktop_merge_fields(original,current_content,incoming);
        action=CASE WHEN current_content IS NOT DISTINCT FROM nullif(value->'value','null'::jsonb) THEN 'unchanged'
            WHEN incoming IS NULL THEN 'remove' WHEN current_content IS NULL THEN 'add' ELSE 'update' END;
        blocked=NULL;
        IF coalesce(incoming->>'kind',kind)<>kind OR coalesce(original->>'kind',kind)<>kind THEN
            blocked='A record cannot change type. Keep the existing record and review the incoming league.';
        ELSIF adoption AND action='add' AND (public.desktop_valid_family_record(incoming,p_family_id) OR public.desktop_registration_kind(incoming) OR (public.desktop_facility_kind(incoming) OR public.desktop_availability_kind(incoming) OR public.desktop_practice_series_kind(incoming) OR public.desktop_schedule_review_kind(incoming) OR (incoming->>'kind'='schedule' AND incoming#>>'{data,entry}'='game'))) THEN
            IF incoming->>'action'='createLeague' THEN label='League creation history'; END IF;
        ELSIF kind='schedule' AND action='update' AND current_content#>>'{data,entry}'='game'
             AND (current_content#-'{data,score}')=((value->'value')#-'{data,score}')
             AND original#>'{data,homeTeam}'=current_content#>'{data,homeTeam}' AND original#>'{data,awayTeam}'=current_content#>'{data,awayTeam}' THEN
            label='Game result';
            IF NOT EXISTS(SELECT FROM public.game_assignments g JOIN public.season_settings ss ON ss.organization_id=g.organization_id AND ss.id=g.season_settings_id
               WHERE g.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'game_assignments',g.id)=row.id AND ss.status<>'completed'
               AND (value#>'{value,data,score}'='null' OR (public.org_flag(p_organization_id,'score_entry',false) AND EXISTS(
                 SELECT FROM public.current_game_runs cr WHERE cr.organization_id=p_organization_id AND cr.run_id=g.run_id)))) THEN
              blocked='Select a current game in an editable season and enable score entry to record a result.'; END IF;
        ELSIF kind='history' AND action='add' AND incoming->>'action'='changeSchedule.scoreGame' THEN
            label='Desktop game score history';
            IF NOT EXISTS(SELECT FROM public.game_assignments g WHERE g.organization_id=p_organization_id AND
              public.desktop_record_lineage(p_organization_id,'game_assignments',g.id)::text=incoming#>>'{changes,id}' AND
              public.desktop_record_lineage(p_organization_id,'season_settings',g.season_settings_id)::text=incoming#>>'{changes,seasonId}') THEN
              blocked='The game and its original season must match this history entry.'; END IF;
        ELSIF kind='history' AND action<>'unchanged' THEN
            IF action<>'add' OR NOT EXISTS(SELECT FROM public.teams t JOIN public.divisions d ON d.id=t.division_id AND d.organization_id=t.organization_id
              WHERE t.organization_id=p_organization_id AND public.desktop_record_lineage(p_organization_id,'teams',t.id)::text=incoming#>>'{changes,entityId}'
                AND public.desktop_record_lineage(p_organization_id,'divisions',d.id)::text=incoming#>>'{changes,divisionId}'
                AND public.desktop_record_lineage(p_organization_id,'season_settings',d.season_settings_id)::text=incoming#>>'{changes,seasonId}') THEN
                blocked='Historical entries are immutable and must refer to the same team, division and season.'; END IF;
            label='Desktop team history · '||coalesce(incoming#>>'{changes,after,name}',current_content#>>'{changes,after,name}');
        ELSIF action<>'unchanged' AND (kind<>'team' OR action<>'update' OR (current_content-'name') IS DISTINCT FROM ((value->'value')-'name')) THEN
            blocked='This change requires its matching league operation before the organization can accept it.';
        END IF;
        IF adoption AND (blocked IS NOT NULL OR action<>'add' OR (value->>'conflict')::boolean) THEN
          RAISE EXCEPTION 'The destination cannot yet receive this entire league. No records were staged.' USING ERRCODE='0A000'; END IF;
        entry=jsonb_build_object('id',row.id,'kind',kind,'label',label,'action',action,'conflict',(value->>'conflict')::boolean,
            'fields',value->'fields','previousActor',version->'actorName','previousAt',version->'changedAt','blockedReason',blocked);
        changes=array_append(changes,entry);
        proposed=array_append(proposed,jsonb_build_object('lineage',row.id,'before',current_content,'after',value->'value'));
    END LOOP;
    review=jsonb_build_object('previewId',preview_id,'organizationId',p_organization_id,'baseRevision',p_base_revision::text,'changes',changes,'expiresAt',expires);
    INSERT INTO public.desktop_sync_reviews(id,organization_id,actor_id,operation_id,family_id,base_revision,request_digest,expires_at,review,decisions,adopt_family)
        VALUES(preview_id,p_organization_id,actor,p_operation_id,p_family_id,p_base_revision,digest,expires,review,to_jsonb(proposed),adoption);
    RETURN review;
END;
$fn$;

CREATE FUNCTION public.desktop_cancel_organization_changes(p_organization_id uuid,p_preview_id uuid,p_operation_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE actor uuid=auth.uid();
BEGIN
    IF actor IS NULL OR NOT public.is_org_admin(p_organization_id) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    UPDATE public.desktop_sync_reviews SET state='canceled' WHERE id=p_preview_id AND actor_id=actor AND organization_id=p_organization_id
      AND operation_id=p_operation_id AND state IN ('review','canceled');
    IF NOT FOUND THEN RAISE EXCEPTION 'The original transfer could not be canceled. Check its saved receipt.' USING ERRCODE='P0002'; END IF;
    RETURN jsonb_build_object('status','canceled');
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_merge_fields(jsonb,jsonb,jsonb,text[]),public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb),
    public.desktop_cancel_organization_changes(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb),public.desktop_cancel_organization_changes(uuid,uuid,uuid) TO authenticated;

CREATE FUNCTION public.desktop_apply_organization_changes(p_organization_id uuid,p_preview_id uuid,p_operation_id uuid,p_overrides uuid[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE
    actor uuid=auth.uid(); s public.desktop_sync_reviews%rowtype; selected uuid[]; item record; decision jsonb;
    remote_id uuid; cursor_revision bigint; prior_history bigint; applied integer=0; kept integer=0; acknowledged jsonb[]='{}'; result jsonb;
    portfolio jsonb; adoption_snapshot uuid;
BEGIN
    IF actor IS NULL OR NOT public.is_org_admin(p_organization_id) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    IF p_overrides IS NULL OR array_position(p_overrides,NULL::uuid) IS NOT NULL OR cardinality(p_overrides)>100000 THEN
        RAISE EXCEPTION 'Choose only conflicts listed in this preview' USING ERRCODE='22023'; END IF;
    SELECT coalesce(array_agg(DISTINCT id ORDER BY id),'{}'::uuid[]) INTO selected FROM unnest(p_overrides) id;
    IF cardinality(selected)<>cardinality(p_overrides) THEN RAISE EXCEPTION 'Each selected override must occur only once' USING ERRCODE='22023'; END IF;
    SELECT * INTO s FROM public.desktop_sync_reviews WHERE organization_id=p_organization_id AND actor_id=actor AND operation_id=p_operation_id AND id=p_preview_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reopen the original review to check this operation' USING ERRCODE='P0002'; END IF;
    IF s.state='applied' THEN
        IF s.overrides IS DISTINCT FROM selected THEN RAISE EXCEPTION 'This operation was confirmed with different choices' USING ERRCODE='22023'; END IF;
        RETURN s.receipt;
    END IF;
    IF s.state<>'review' OR s.expires_at<=statement_timestamp() THEN RAISE EXCEPTION 'This review ended. Fetch current values and review again.' USING ERRCODE='40001'; END IF;
    IF EXISTS(SELECT FROM unnest(selected) choice WHERE NOT EXISTS(SELECT FROM jsonb_array_elements(s.review->'changes') r
        WHERE (r->>'id')::uuid=choice AND (r->>'conflict')::boolean AND r->>'blockedReason' IS NULL)) THEN
        RAISE EXCEPTION 'This override is outside the reviewed changes' USING ERRCODE='22023'; END IF;
    -- Refuse a changing base before locking any of its domain rows. The ordinary
    -- writers use compatible shared locks and can commit independently.
    PERFORM pg_advisory_xact_lock(hashtextextended('desktop_snapshot_reader:'||p_organization_id::text,0));
    IF NOT pg_try_advisory_xact_lock(hashtextextended('desktop_snapshot:'||p_organization_id::text,0)) THEN
        RAISE EXCEPTION 'Another administrator is saving changes. Review again after they finish.' USING ERRCODE='40001';
    END IF;
    IF s.adopt_family THEN PERFORM id FROM public.organizations WHERE id=p_organization_id FOR UPDATE; END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(s.review->'changes') r WHERE r->>'kind'='schedule') THEN
        PERFORM pg_advisory_xact_lock(hashtextextended('game_published:'||p_organization_id::text,0));
        PERFORM g.id FROM public.game_assignments g JOIN jsonb_array_elements(s.review->'changes') r ON
          public.desktop_record_lineage(p_organization_id,'game_assignments',g.id)=(r->>'id')::uuid WHERE g.organization_id=p_organization_id AND r->>'kind'='schedule'
          ORDER BY g.id FOR UPDATE OF g;
    END IF;
    PERFORM t.id FROM public.teams t JOIN jsonb_array_elements(s.review->'changes') r ON
        public.desktop_record_lineage(p_organization_id,'teams',t.id)=(r->>'id')::uuid
        WHERE t.organization_id=p_organization_id AND r->>'kind'='team' ORDER BY t.id FOR UPDATE OF t;
    SELECT l.initial_revision+(SELECT count(*) FROM public.desktop_change_commands WHERE organization_id=p_organization_id)
      INTO STRICT cursor_revision FROM public.desktop_league_lineages l WHERE l.organization_id=p_organization_id;
    IF cursor_revision<>s.base_revision THEN RAISE EXCEPTION 'Another administrator changed the organization after your preview. Review again.' USING ERRCODE='40001'; END IF;
    IF s.adopt_family THEN
        IF NOT (public.desktop_begin_organization_snapshot(p_organization_id)->>'canAdoptFamily')::boolean THEN
            RAISE EXCEPTION 'This organization already contains league work. Review a different destination.' USING ERRCODE='40001'; END IF;
        UPDATE public.desktop_league_lineages SET family_id=s.family_id,adopted=true WHERE organization_id=p_organization_id;
    END IF;
    SELECT coalesce(max(revision),0) INTO prior_history FROM public.league_record_versions WHERE organization_id=p_organization_id
      AND transaction_id=pg_current_xact_id() AND command_at=statement_timestamp();
    FOR item IN SELECT r.decision,d.proposal FROM jsonb_array_elements(s.review->'changes') WITH ORDINALITY r(decision,pos)
        JOIN jsonb_array_elements(s.decisions) WITH ORDINALITY d(proposal,pos) USING(pos) ORDER BY r.pos LOOP
        decision=item.decision;
        IF decision->>'blockedReason' IS NOT NULL OR ((decision->>'conflict')::boolean AND NOT ((decision->>'id')::uuid=ANY(selected))) THEN
            kept=kept+1; CONTINUE;
        END IF;
        IF decision->>'action'<>'unchanged' AND NOT (s.adopt_family AND (public.desktop_registration_kind(item.proposal->'after') OR (public.desktop_facility_kind(item.proposal->'after') OR public.desktop_availability_kind(item.proposal->'after') OR public.desktop_practice_series_kind(item.proposal->'after') OR public.desktop_schedule_review_kind(item.proposal->'after') OR (item.proposal->'after'->>'kind'='schedule' AND item.proposal->'after'#>>'{data,entry}'='game')))) THEN
            IF s.adopt_family AND decision->>'kind'='league' THEN
                UPDATE public.organizations SET name=item.proposal#>>'{after,name}' WHERE id=p_organization_id;
            ELSIF s.adopt_family AND decision->>'kind'='season' THEN
                remote_id=gen_random_uuid();
                INSERT INTO public.desktop_record_lineages VALUES(p_organization_id,'season_settings',remote_id,(decision->>'id')::uuid);
                INSERT INTO public.season_settings(id,organization_id,name,season_year,status,age_cutoff_mode,age_cutoff_month,age_cutoff_day,timezone,season_start,season_end)
                  SELECT remote_id,p_organization_id,v->>'name',(v->>'year')::int,CASE WHEN v#>>'{lifecycle,status}'='completed' THEN 'draft' ELSE v#>>'{lifecycle,status}' END,v#>>'{lifecycle,cutoffMode}',
                    (v#>>'{lifecycle,cutoffMonth}')::int,(v#>>'{lifecycle,cutoffDay}')::int,v#>>'{settings,timeZone}',(v#>>'{settings,startDate}')::date,(v#>>'{settings,endDate}')::date
                  FROM (VALUES(item.proposal->'after')) row_data(v);
                INSERT INTO public.desktop_season_origins VALUES(p_organization_id,remote_id,EXISTS(SELECT FROM jsonb_array_elements(s.decisions) a
                  WHERE a->>'lineage'=s.family_id::text AND a#>>'{after,activeSeason}'=decision->>'id'),(item.proposal#>>'{after,lifecycle,inferred}')::boolean);
            ELSIF decision->>'kind'='history' AND decision->>'action'='add' THEN
                INSERT INTO public.desktop_imported_history(organization_id,id,content,accepted_by)
                    VALUES(p_organization_id,(decision->>'id')::uuid,item.proposal->'after',actor);
            ELSIF decision->>'kind'='team' AND decision->>'action'='update' THEN
                SELECT t.id INTO STRICT remote_id FROM public.teams t WHERE t.organization_id=p_organization_id
                    AND public.desktop_record_lineage(p_organization_id,'teams',t.id)=(decision->>'id')::uuid;
                PERFORM public.admin_update_team(remote_id,jsonb_build_object('name',item.proposal#>'{after,name}'));
            ELSIF decision->>'kind'='schedule' AND decision->>'action'='update' THEN
                SELECT g.id INTO STRICT remote_id FROM public.game_assignments g WHERE g.organization_id=p_organization_id AND
                  public.desktop_record_lineage(p_organization_id,'game_assignments',g.id)=(decision->>'id')::uuid;
                PERFORM public.update_game_score(p_organization_id,remote_id,(item.proposal#>>'{after,data,score,homeScore}')::smallint,
                  (item.proposal#>>'{after,data,score,awayScore}')::smallint,jsonb_build_object('desktopOperation',p_operation_id));
            ELSE RAISE EXCEPTION 'The chosen change requires its matching league operation.' USING ERRCODE='0A000'; END IF;
        END IF;
        applied=applied+1;
        acknowledged=array_append(acknowledged,jsonb_build_object('lineage',decision->>'id','content',item.proposal->'after'));
    END LOOP;
    IF s.adopt_family THEN
        SELECT jsonb_agg(jsonb_build_object('lineage',a->'lineage','content',a->'after')) INTO portfolio FROM jsonb_array_elements(s.decisions) a;
        PERFORM public.desktop_transfer_registrations(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_facilities(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_availability(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_practice_series(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_games(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,s.family_id,portfolio,true);
        UPDATE public.season_settings ss SET status='completed' FROM public.desktop_record_lineages m JOIN jsonb_array_elements(portfolio) a
          ON (a->>'lineage')::uuid=m.lineage WHERE m.organization_id=p_organization_id AND m.relation_name='season_settings'
          AND m.local_id=ss.id AND ss.organization_id=p_organization_id AND a#>>'{content,lifecycle,status}'='completed';
        UPDATE public.desktop_season_origins o SET inferred=(a#>>'{content,lifecycle,inferred}')::boolean FROM public.desktop_record_lineages m
          JOIN jsonb_array_elements(portfolio) a ON m.lineage=(a->>'lineage')::uuid WHERE m.organization_id=p_organization_id AND
          m.relation_name='season_settings' AND o.season_id=m.local_id AND o.organization_id=p_organization_id AND a#>>'{content,lifecycle,status}'='completed';
        adoption_snapshot=(public.desktop_begin_organization_snapshot(p_organization_id)->>'snapshotId')::uuid;
        IF EXISTS(SELECT FROM jsonb_array_elements(portfolio) a FULL JOIN (SELECT lineage,content FROM public.desktop_league_snapshot_records
          WHERE organization_id=p_organization_id AND snapshot_id=adoption_snapshot) c ON (a->>'lineage')::uuid=c.lineage
          WHERE a->'content' IS DISTINCT FROM c.content) THEN
          RAISE EXCEPTION 'The hosted copy could not reproduce all reviewed league records. The transfer was rolled back.' USING ERRCODE='22023'; END IF;
    END IF;
    SELECT l.initial_revision+(SELECT count(*) FROM public.desktop_change_commands WHERE organization_id=p_organization_id)
      INTO STRICT cursor_revision FROM public.desktop_league_lineages l WHERE l.organization_id=p_organization_id;
    UPDATE public.league_record_versions SET source='sync' WHERE organization_id=p_organization_id AND actor_id=actor
        AND revision>prior_history AND transaction_id=pg_current_xact_id() AND command_at=statement_timestamp();
    result=jsonb_build_object('organizationId',p_organization_id,'operationId',p_operation_id,'revision',cursor_revision::text,'applied',applied,'kept',kept,'acknowledged',acknowledged);
    PERFORM public.record_audit_event(p_organization_id,'league.sync_applied','desktop_sync_reviews',s.id,
        jsonb_build_object('operationId',p_operation_id,'baseRevision',s.base_revision::text,'revision',cursor_revision::text,'applied',applied,'kept',kept,'overrides',selected));
    UPDATE public.desktop_sync_reviews SET state='applied',overrides=selected,receipt=result
        WHERE id=s.id AND organization_id=p_organization_id AND actor_id=actor;
    RETURN result;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[]) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[]) TO authenticated;
