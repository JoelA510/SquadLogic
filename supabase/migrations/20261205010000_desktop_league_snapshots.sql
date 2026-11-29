-- A desktop download is a frozen, authenticated projection of the league's ordinary records.
CREATE TABLE public.desktop_league_lineages (
    organization_id uuid PRIMARY KEY REFERENCES public.organizations(id) ON DELETE CASCADE,
    family_id uuid NOT NULL,
    adopted boolean NOT NULL DEFAULT false,
    -- Preserve the last reviewed revision when upgrading a populated private pilot.
    initial_revision bigint NOT NULL DEFAULT 0 CHECK(initial_revision>=0),
    prior_league_activity boolean NOT NULL DEFAULT false
);
-- A command owns its event until commit. Independent writers never update the
-- same counter. COUNT of visible events advances even when commits arrive out of order.
CREATE TABLE public.desktop_change_commands (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    transaction_id xid8 NOT NULL, command_at timestamptz NOT NULL,
    league_activity boolean NOT NULL,
    PRIMARY KEY(organization_id,transaction_id,command_at)
);
ALTER TABLE public.desktop_change_commands ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_change_commands FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE public.desktop_record_lineages (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    relation_name text NOT NULL, local_id uuid NOT NULL, lineage uuid NOT NULL,
    PRIMARY KEY(organization_id,relation_name,local_id), UNIQUE(organization_id,lineage)
);
CREATE TABLE public.desktop_record_editors (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    relation_name text NOT NULL,local_id uuid NOT NULL,revision bigint NOT NULL,
    last_transaction xid8 NOT NULL,last_command timestamptz NOT NULL,
    actor_id uuid,actor_name text,changed_at timestamptz NOT NULL,
    PRIMARY KEY(organization_id,relation_name,local_id)
);
-- The desktop season picker may point at a draft or completed season independently
-- of the league's active registration season.
CREATE TABLE public.desktop_season_origins (
    organization_id uuid NOT NULL, season_id uuid NOT NULL, selected boolean NOT NULL,
    inferred boolean NOT NULL, PRIMARY KEY(organization_id,season_id),
    FOREIGN KEY(season_id,organization_id) REFERENCES public.season_settings(id,organization_id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX desktop_one_selected_season ON public.desktop_season_origins(organization_id) WHERE selected;
ALTER TABLE public.desktop_season_origins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_season_origins FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.desktop_mark_explicit_season_status() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
    UPDATE public.desktop_season_origins SET inferred=false WHERE organization_id=NEW.organization_id AND season_id=NEW.id AND inferred;
    RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_mark_explicit_season_status() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER desktop_explicit_season_status AFTER UPDATE OF status ON public.season_settings
    FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION public.desktop_mark_explicit_season_status();
CREATE TABLE public.desktop_league_snapshots (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    actor_id uuid NOT NULL, family_id uuid NOT NULL, revision bigint NOT NULL,
    expires_at timestamptz NOT NULL, record_count integer NOT NULL DEFAULT 0,can_adopt boolean NOT NULL DEFAULT false,
    UNIQUE(id,organization_id)
);
CREATE INDEX desktop_league_snapshots_expiry ON public.desktop_league_snapshots(expires_at);
-- Every hosted practice is protected on regeneration. A local administrator can
-- also explicitly lock a series against manual changes. Retain that distinction
-- when opening a transferred series again on a disconnected device.
CREATE TABLE public.desktop_practice_locks (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    assignment_id uuid PRIMARY KEY REFERENCES public.practice_assignments(id) ON DELETE CASCADE,
    locked boolean NOT NULL
);
ALTER TABLE public.desktop_practice_locks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_practice_locks FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE public.desktop_league_snapshot_records (
    snapshot_id uuid NOT NULL, organization_id uuid NOT NULL, lineage uuid NOT NULL,content jsonb NOT NULL,
    version jsonb NOT NULL, PRIMARY KEY(snapshot_id,lineage),
    FOREIGN KEY(snapshot_id,organization_id) REFERENCES public.desktop_league_snapshots(id,organization_id) ON DELETE CASCADE
);
ALTER TABLE public.desktop_league_lineages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.desktop_record_lineages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.desktop_record_editors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.desktop_league_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.desktop_league_snapshot_records ENABLE ROW LEVEL SECURITY;
-- Offline evidence has no equivalent hosted row. Its stated local author and the
-- organization administrator who accepted it are separate identities.
CREATE TABLE public.desktop_imported_history (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    id uuid NOT NULL,content jsonb NOT NULL CHECK (content->>'kind'='history'),
    accepted_by uuid NOT NULL,accepted_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    PRIMARY KEY(organization_id,id)
);
ALTER TABLE public.desktop_imported_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_imported_history FROM PUBLIC,anon,authenticated,service_role;
-- An offline operation receipt describes the original import or export. The
-- administrator accepting the transfer is a separate authenticated person.
CREATE TABLE public.desktop_imported_operations (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    id uuid NOT NULL,content jsonb NOT NULL CHECK(content->>'kind'='operationReceipt'),
    accepted_by uuid NOT NULL,accepted_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    PRIMARY KEY(organization_id,id)
);
ALTER TABLE public.desktop_imported_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_imported_operations FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE public.desktop_availability_origins (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    relation_name text NOT NULL CHECK(relation_name IN ('game_slots','practice_slots','field_blackouts')),
    local_id uuid NOT NULL, season_id uuid NOT NULL REFERENCES public.season_settings(id) ON DELETE CASCADE,
    PRIMARY KEY(organization_id,relation_name,local_id)
);
ALTER TABLE public.desktop_availability_origins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_availability_origins FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON public.desktop_league_lineages, public.desktop_record_lineages, public.desktop_record_editors,
    public.desktop_league_snapshots,public.desktop_league_snapshot_records FROM PUBLIC,anon,authenticated,service_role;

-- A native lineage may have a different primary key at each destination. Existing hosted
-- records keep their UUID until a reviewed cross-deployment operation establishes a mapping.
CREATE FUNCTION public.desktop_record_lineage(org uuid,relation_name text,local_id uuid)
RETURNS uuid LANGUAGE sql STABLE STRICT SET search_path='' AS $fn$
    SELECT coalesce((SELECT r.lineage FROM public.desktop_record_lineages r
        WHERE r.organization_id=$1 AND r.relation_name=$2 AND r.local_id=$3),$3)
$fn$;

CREATE FUNCTION public.desktop_record_version_touch(p_org uuid,p_relation text,p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE actor uuid=auth.uid(); writer xid8=pg_current_xact_id(); command_time timestamptz=statement_timestamp();
BEGIN
    IF p_org IS NULL OR p_id IS NULL OR NOT EXISTS(SELECT FROM public.organizations WHERE id=p_org) THEN RETURN; END IF;
    IF NOT pg_try_advisory_xact_lock_shared(hashtextextended('desktop_snapshot:'||p_org::text,0)) THEN
        RAISE EXCEPTION 'A desktop transfer is reviewing this organization. Retry the change.' USING ERRCODE='40001';
    END IF;
    INSERT INTO public.desktop_change_commands AS c(organization_id,transaction_id,command_at,league_activity)
        VALUES(p_org,writer,command_time,p_relation<>'organizations')
      ON CONFLICT(organization_id,transaction_id,command_at) DO UPDATE SET league_activity=true
        WHERE NOT c.league_activity AND EXCLUDED.league_activity;
    INSERT INTO public.desktop_record_editors AS e(organization_id,relation_name,local_id,revision,last_transaction,last_command,actor_id,actor_name,changed_at)
        VALUES(p_org,p_relation,p_id,1,writer,command_time,actor,(SELECT p.full_name FROM public.profiles p WHERE p.id=actor),clock_timestamp())
      ON CONFLICT(organization_id,relation_name,local_id) DO UPDATE SET
        revision=e.revision+((e.last_transaction,e.last_command) IS DISTINCT FROM (writer,command_time))::integer,
        last_transaction=writer,last_command=command_time,actor_id=EXCLUDED.actor_id,
        actor_name=EXCLUDED.actor_name,changed_at=EXCLUDED.changed_at;
END;
$fn$;
CREATE FUNCTION public.desktop_touch_domain_record() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE old_org uuid;new_org uuid;old_id uuid;new_id uuid;
BEGIN
    IF TG_OP<>'INSERT' THEN
        old_org=(to_jsonb(OLD)->>TG_ARGV[0])::uuid; old_id=(to_jsonb(OLD)->>TG_ARGV[2])::uuid;
    END IF;
    IF TG_OP<>'DELETE' THEN
        new_org=(to_jsonb(NEW)->>TG_ARGV[0])::uuid; new_id=(to_jsonb(NEW)->>TG_ARGV[2])::uuid;
    END IF;
    IF old_id IS NOT NULL AND (old_org,old_id) IS DISTINCT FROM (new_org,new_id) THEN
        PERFORM public.desktop_record_version_touch(old_org,TG_ARGV[1],old_id);
    END IF;
    IF new_id IS NOT NULL THEN PERFORM public.desktop_record_version_touch(new_org,TG_ARGV[1],new_id); END IF;
    RETURN NULL;
END;
$fn$;
DO $install$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['season_settings','divisions','players','coaches','teams','locations','fields','field_subunits',
      'practice_slots','game_slots','field_blackouts','field_blackout_windows','facility_permits','practice_assignments',
      'practice_exceptions','game_assignments','schedule_tbd','programs','scoped_settings','coach_practice_preferences',
      'coach_team_requests','scheduler_runs','publication_baselines','field_equipment_requirements',
      'field_availability_profiles','field_availability_scenarios','field_availability_profile_formats','field_availability_scenario_members',
      'import_jobs','import_application_records','practice_lighting_overrides','evaluation_runs','schedule_evaluations'] LOOP
        EXECUTE format('CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OR DELETE ON public.%I
          FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record(%L,%L,%L)',t,'organization_id',t,'id');
    END LOOP;
END;
$install$;
CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OF name,settings,feature_flags ON public.organizations
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('id','organizations','id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT ON public.desktop_imported_history
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','desktop_imported_history','id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT ON public.desktop_imported_operations
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','desktop_imported_operations','id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OR DELETE ON public.team_players
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','teams','team_id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OR DELETE ON public.player_buddies
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','players','player_id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OR DELETE ON public.organization_heat_settings
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','organization_heat_settings','organization_id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OR DELETE ON public.team_coach_assignments
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','teams','team_id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OR DELETE ON public.game_scores
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','game_assignments','game_id');
CREATE TRIGGER capture_desktop_revision AFTER INSERT OR UPDATE OR DELETE ON public.facility_permit_scopes
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','facility_permits','permit_id');
REVOKE ALL ON FUNCTION public.desktop_record_lineage(uuid,text,uuid),public.desktop_record_version_touch(uuid,text,uuid),
    public.desktop_touch_domain_record() FROM PUBLIC,anon,authenticated,service_role;

-- Keep the download privilege on the RPC. Every page rechecks the actor's membership and expiry.
CREATE FUNCTION public.desktop_read_organization_snapshot(p_organization_id uuid,p_snapshot_id uuid,p_after uuid DEFAULT NULL,p_limit integer DEFAULT 100)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $fn$
DECLARE s public.desktop_league_snapshots%rowtype; result jsonb;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Choose a page size between 1 and 100' USING ERRCODE='22023'; END IF;
    SELECT * INTO s FROM public.desktop_league_snapshots WHERE id=p_snapshot_id AND organization_id=p_organization_id
        AND actor_id=auth.uid() AND expires_at>statement_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'This download expired or is unavailable. Start a new organization download.' USING ERRCODE='P0002'; END IF;
    IF p_after IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.desktop_league_snapshot_records WHERE snapshot_id=s.id AND lineage=p_after) THEN
        RAISE EXCEPTION 'The page cursor does not belong to this snapshot' USING ERRCODE='22023';
    END IF;
    WITH candidates AS MATERIALIZED (SELECT lineage,content,version FROM public.desktop_league_snapshot_records WHERE snapshot_id=s.id AND organization_id=s.organization_id
        AND (p_after IS NULL OR lineage>p_after) ORDER BY lineage LIMIT p_limit+1),
    page AS MATERIALIZED (SELECT * FROM candidates ORDER BY lineage LIMIT p_limit),
    referenced AS (SELECT DISTINCT a.id FROM page p CROSS JOIN LATERAL (VALUES
      (p.content->>'actor'),(p.content->>'modifiedBy'),(p.content#>>'{data,modifiedBy}'),(p.content#>>'{before,modifiedBy}'),
      (p.content#>>'{rule,createdBy}'),(p.content#>>'{rule,modifiedBy}'),(p.content#>>'{baseline,recordedBy}'),
      (p.content#>>'{data,createdBy}'),(p.content#>>'{data,requestedBy}'),
      (p.content#>>'{data,decidedBy}'),(p.content#>>'{data,withdrawnBy}'),(p.content#>>'{data,publishedBy}'),
      (p.content#>>'{data,score,updatedBy}'),(p.content#>>'{receipt,actor}')) a(id) WHERE a.id IS NOT NULL),
    editors AS (SELECT DISTINCT ON (r.version->>'actorId') r.version->>'actorId' id,r.version->>'actorName' name
        FROM public.desktop_league_snapshot_records r WHERE r.snapshot_id=s.id AND r.organization_id=s.organization_id
        AND r.version->>'actorId' IN (SELECT id FROM referenced)
        ORDER BY r.version->>'actorId',(r.version->>'revision')::bigint DESC,r.lineage),
    actors AS (SELECT a.id,coalesce(e.name,CASE WHEN a.id='00000000-0000-4000-8000-000000000001' THEN 'Original editor unrecorded'
      WHEN EXISTS(SELECT FROM public.desktop_league_snapshot_records r WHERE r.snapshot_id=s.id AND r.content->>'kind'='history' AND r.content->>'actor'=a.id)
      THEN 'Imported desktop profile' ELSE 'Organization administrator' END) name FROM referenced a LEFT JOIN editors e USING(id))
    SELECT jsonb_build_object('snapshotId',s.id,'revision',s.revision::text,'recordCount',s.record_count,
        'records',coalesce((SELECT jsonb_agg(jsonb_build_object('lineage',lineage,'content',content) ORDER BY lineage) FROM page),'[]'::jsonb),
        'versions',coalesce((SELECT jsonb_agg(version ORDER BY lineage) FROM page),'[]'::jsonb),
        'actors',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name) ORDER BY id) FROM actors),'[]'::jsonb),
        'nextAfter',CASE WHEN (SELECT count(*) FROM candidates)>p_limit THEN (SELECT lineage FROM page ORDER BY lineage DESC LIMIT 1) END) INTO result;
    RETURN result;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_read_organization_snapshot(uuid,uuid,uuid,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_read_organization_snapshot(uuid,uuid,uuid,integer) TO authenticated;

-- Only allowlisted player/coach values enter a download. Each branch reads the same
-- relational rows used by hosted administration. The collection never depends on what
-- the downloading administrator happened to open in the web interface.
CREATE FUNCTION public.desktop_availability_rows(p_org uuid)
RETURNS TABLE(relation_name text,host_id uuid,division_id uuid,anchor_date date,content jsonb,edited_at timestamptz)
LANGUAGE sql STABLE SET search_path='' AS $fn$
    SELECT 'practice_slots',s.id,s.division_id,s.valid_from,jsonb_build_object('kind','practiceSlot','id',public.desktop_record_lineage(p_org,'practice_slots',s.id),
      'field_id',public.desktop_record_lineage(p_org,'fields',s.field_id),'field_subunit_id',public.desktop_record_lineage(p_org,'field_subunits',s.field_subunit_id),
      'division_id',public.desktop_record_lineage(p_org,'divisions',s.division_id),'capacity',s.capacity,'day_of_week',s.day_of_week,
      'start_time',to_char(s.start_time,'HH24:MI'),'end_time',to_char(s.end_time,'HH24:MI'),'valid_from',s.valid_from,'valid_until',s.valid_until)
        ||jsonb_strip_nulls(jsonb_build_object('label',s.label)),s.updated_at
    FROM public.practice_slots s WHERE s.organization_id=p_org
    UNION ALL
    SELECT 'game_slots',s.id,s.division_id,coalesce(s.slot_date,(s.start AT TIME ZONE 'UTC')::date),jsonb_build_object('kind','gameSlot','id',public.desktop_record_lineage(p_org,'game_slots',s.id),
      'field_id',public.desktop_record_lineage(p_org,'fields',s.field_id),'field_subunit_id',NULL,'division_id',public.desktop_record_lineage(p_org,'divisions',s.division_id),
      'capacity',s.capacity,'slot_date',s.slot_date,'start_time',to_char(s.start_time,'HH24:MI'),'end_time',to_char(s.end_time,'HH24:MI'),'week_index',s.week_index),s.updated_at
    FROM public.game_slots s WHERE s.organization_id=p_org
    UNION ALL
    SELECT 'field_blackouts',b.id,NULL,b.blackout_from,jsonb_build_object('kind','blackout','id',public.desktop_record_lineage(p_org,'field_blackouts',b.id),
      'scope',CASE WHEN b.field_id IS NULL THEN 'location' ELSE 'field' END,
      'scopeId',coalesce(public.desktop_record_lineage(p_org,'fields',b.field_id),public.desktop_record_lineage(p_org,'locations',b.location_id)),
      'blackoutFrom',b.blackout_from,'blackoutUntil',b.blackout_until,'allDay',b.start_minutes IS NULL,'startMinutes',b.start_minutes,'endMinutes',b.end_minutes,
      'reason',b.reason,'note',b.note),b.updated_at FROM public.field_blackouts b WHERE b.organization_id=p_org;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_availability_rows(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- A clock change may give a wall time zero or two instants. Compare the
-- offsets on both sides of the date, including half-hour transitions.
CREATE FUNCTION public.desktop_unique_slot_instant(wall timestamp,zone text) RETURNS timestamptz
LANGUAGE sql STABLE STRICT SET search_path='' AS $fn$
    WITH anchor AS (SELECT wall AT TIME ZONE zone AS instant),
    candidates AS (SELECT DISTINCT (wall-((x AT TIME ZONE zone)-(x AT TIME ZONE 'UTC'))) AT TIME ZONE 'UTC' AS value
      FROM anchor CROSS JOIN LATERAL (VALUES(instant-interval '2 days'),(instant),(instant+interval '2 days')) dates(x))
    SELECT CASE WHEN count(*)=1 THEN min(value) END FROM candidates WHERE value AT TIME ZONE zone=wall;
$fn$;
CREATE FUNCTION public.desktop_game_slot_times(s public.game_slots,zone text) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE a timestamp; b timestamp; start_instant timestamptz; end_instant timestamptz;
BEGIN
    IF num_nonnulls(s.start,s."end")=1 THEN RETURN NULL; END IF;
    a=coalesce(s.start AT TIME ZONE zone,s.slot_date+s.start_time);
    b=coalesce(s."end" AT TIME ZONE zone,s.slot_date+s.end_time);
    IF a IS NULL OR b IS NULL OR a>=b OR a::date<>b::date OR extract(second FROM a)<>0 OR extract(second FROM b)<>0
       OR a::date<>s.slot_date OR a::time<>s.start_time OR b::time<>s.end_time THEN RETURN NULL; END IF;
    start_instant=public.desktop_unique_slot_instant(a,zone); end_instant=public.desktop_unique_slot_instant(b,zone);
    IF start_instant IS NULL OR end_instant IS NULL OR s.start<>start_instant OR s."end"<>end_instant THEN RETURN NULL; END IF;
    RETURN jsonb_build_object('slot_date',a::date,'start_time',to_char(a,'HH24:MI'),'end_time',to_char(b,'HH24:MI'));
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_unique_slot_instant(timestamp,text),public.desktop_game_slot_times(public.game_slots,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_schedule_related_key(fixture uuid,purpose text) RETURNS uuid
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
    SELECT encode(set_byte(set_byte(v,6,(get_byte(v,6)&15)|128),8,(get_byte(v,8)&63)|128),'hex')::uuid FROM (
      SELECT substring(sha256(convert_to('SquadLogic schedule exceptions/'||fixture::text||'/'||purpose,'UTF8')),1,16) v) digest;
$fn$;
CREATE FUNCTION public.desktop_fixture_source_key(fixture uuid) RETURNS uuid
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT public.desktop_schedule_related_key(fixture,'hosted-fixture-source');
$fn$;
REVOKE ALL ON FUNCTION public.desktop_schedule_related_key(uuid,text) FROM PUBLIC,anon,authenticated,service_role;

-- Refuse the entire download when a run needs evidence unknown to the receiving
-- version. Only closed, typed fields cross the desktop boundary.
CREATE FUNCTION public.desktop_run_receipt(r public.scheduler_runs) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE args jsonb=coalesce(r.parameters,'{}'); result jsonb=coalesce(r.results,'{}'); metrics jsonb=coalesce(r.metrics,'{}');
    summary jsonb=coalesce(result->'summary','{}'); warnings jsonb=coalesce(result->'warnings','[]'); nj jsonb=coalesce(result->'not_judged','[]');
    season uuid=coalesce(r.season_settings_id,r.season_id); method text; mapped_season uuid;
    code constant text='^[A-Za-z0-9_.-]{1,96}$';
BEGIN
    IF r.status NOT IN ('completed','failed','completed_with_warnings','needs_manual_review') OR season IS NULL OR
      (r.season_settings_id IS NOT NULL AND r.season_id IS NOT NULL AND r.season_settings_id<>r.season_id) OR NOT EXISTS(
        SELECT FROM public.season_settings s WHERE s.organization_id=r.organization_id AND s.id=season)
      OR jsonb_typeof(args)<>'object' OR jsonb_typeof(result)<>'object' OR jsonb_typeof(summary)<>'object' OR jsonb_typeof(metrics)<>'object'
      OR jsonb_typeof(nj)<>'array' OR jsonb_typeof(warnings)<>'array' THEN RETURN NULL; END IF;
    IF args-ARRAY['source','import_job_id','arrive_published','previous_run_id','generationMode','teamCount','slotCount','practiceOnlyTeamCount']<>'{}'::jsonb
      OR result-ARRAY['summary','warnings','unscheduled','not_judged','import_job_id','terminationReason']<>'{}'::jsonb
      OR summary-ARRAY['totalAssignments','source']<>'{}'::jsonb OR coalesce(result->'unscheduled','[]')<>'[]'::jsonb OR warnings<>'[]'::jsonb
      OR jsonb_array_length(nj)>128 OR EXISTS(SELECT FROM jsonb_array_elements(nj) x WHERE jsonb_typeof(x)<>'string' OR (x#>>'{}')!~code)
      OR (SELECT count(DISTINCT v) FROM jsonb_array_elements(nj) v)<>jsonb_array_length(nj)
      OR EXISTS(SELECT FROM jsonb_each(metrics) m(k,v) WHERE k NOT IN ('restarts','bestScore','elapsedMs','seedScore','iterations','improvement','progress','generatedTeams','assignedPlayers','overflowPlayers') OR jsonb_typeof(v)<>'number')
      OR EXISTS(SELECT FROM (VALUES(args->'teamCount'),(args->'slotCount'),(args->'practiceOnlyTeamCount'),(summary->'totalAssignments')) counts(v)
        WHERE v IS NOT NULL AND (jsonb_typeof(v)<>'number' OR (v#>>'{}')!~'^[0-9]{1,9}$'))
      OR EXISTS(SELECT FROM (VALUES(args->'source'),(args->'generationMode'),(summary->'source'),(result->'terminationReason')) labels(v)
        WHERE v IS NOT NULL AND v<>'null'::jsonb AND (jsonb_typeof(v)<>'string' OR (v#>>'{}')!~code))
      OR EXISTS(SELECT FROM (VALUES(args->'import_job_id'),(args->'previous_run_id')) ids(v)
        WHERE v IS NOT NULL AND v<>'null'::jsonb AND NOT coalesce(pg_input_is_valid(v#>>'{}','uuid'),false))
      OR (args ? 'arrive_published' AND jsonb_typeof(args->'arrive_published')<>'boolean')
      OR (result ? 'import_job_id' AND result->'import_job_id' IS DISTINCT FROM args->'import_job_id')
      OR r.started_at>r.completed_at THEN RETURN NULL; END IF;
    mapped_season=public.desktop_record_lineage(r.organization_id,'season_settings',season);
    method=coalesce(args->>'source',args->>'generationMode','unrecorded');
    IF method='import' AND ((args->>'import_job_id') IS NULL OR (summary->>'source') IS DISTINCT FROM 'import') THEN RETURN NULL; END IF;
    RETURN jsonb_build_object('kind','operationReceipt','season',mapped_season,'receipt',jsonb_build_object(
      'operationKind','scheduler','source','hosted','status',CASE r.status WHEN 'completed_with_warnings' THEN 'completedWithWarnings' WHEN 'needs_manual_review' THEN 'needsFix' ELSE r.status END,
      'createdAt',to_char(r.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),'completedAt',to_char(r.completed_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'actor',r.created_by,'sourceLabel',NULL,'totalRows',NULL,'processedRows',NULL,'counts',jsonb_build_object('created',NULL,'updated',NULL,'unchanged',NULL,'unmatched',NULL,'warnings',NULL,'errors',NULL,'deleted',NULL,'restored',NULL,'blocked',NULL),
      'effectSet',jsonb_build_object('kind','unavailable','reason','sourceOnly'),'outcome',jsonb_build_object('kind','schedulerRun','scope',r.run_type,'method',method,'seasonSettingsId',mapped_season,
      'startedAt',to_char(r.started_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),'updatedAt',to_char(r.updated_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'parameters',jsonb_build_object('source',args->'source','importJobId',public.desktop_record_lineage(r.organization_id,'import_jobs',(args->>'import_job_id')::uuid),'arrivePublished',args->'arrive_published',
        'previousRunId',public.desktop_record_lineage(r.organization_id,'scheduler_runs',(args->>'previous_run_id')::uuid))||jsonb_strip_nulls(args-ARRAY['source','import_job_id','arrive_published','previous_run_id']),
      'metrics',metrics,'terminationReason',result->'terminationReason','summary',jsonb_build_object('totalAssignments',summary->'totalAssignments','source',summary->'source'),'warnings',warnings,'notJudged',nj)));
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_fixture_source_key(uuid),public.desktop_run_receipt(public.scheduler_runs) FROM PUBLIC,anon,authenticated,service_role;

-- A game imported from a local league needs a current hosted run even when
-- its source did not have one. Expose the run's own receipt once a subsequent
-- hosted edit, new fixture, or successor run makes it part of the league history.
CREATE TABLE public.desktop_game_transfer_runs (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    run_id uuid PRIMARY KEY REFERENCES public.scheduler_runs(id) ON DELETE CASCADE,
    initial_receipt jsonb NOT NULL
);
ALTER TABLE public.desktop_game_transfer_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_game_transfer_runs FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE public.desktop_game_transfer_clocks (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    game_id uuid PRIMARY KEY REFERENCES public.game_assignments(id) ON DELETE CASCADE,
    original_start text NOT NULL, original_end text NOT NULL
);
ALTER TABLE public.desktop_game_transfer_clocks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_game_transfer_clocks FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.desktop_show_hosted_run(r public.scheduler_runs) RETURNS boolean
LANGUAGE sql STABLE STRICT SET search_path='' AS $fn$
  SELECT NOT EXISTS(SELECT FROM public.desktop_game_transfer_runs t JOIN public.current_game_runs cr
    ON cr.organization_id=t.organization_id AND cr.run_id=t.run_id
    WHERE t.organization_id=r.organization_id AND t.run_id=r.id AND t.initial_receipt=public.desktop_run_receipt(r)
      AND NOT EXISTS(SELECT FROM public.game_assignments g WHERE g.organization_id=r.organization_id AND g.run_id=r.id
        AND NOT EXISTS(SELECT FROM public.desktop_record_lineages m WHERE m.organization_id=g.organization_id
          AND m.relation_name='game_assignments' AND m.local_id=g.id)))
$fn$;
REVOKE ALL ON FUNCTION public.desktop_show_hosted_run(public.scheduler_runs) FROM PUBLIC,anon,authenticated,service_role;

-- A later migration supplies native registration provenance and exact roster runs.
CREATE FUNCTION public.desktop_registration_roster_record(r public.scheduler_runs) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT NULL::jsonb $fn$;
CREATE FUNCTION public.desktop_registration_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT p_current $fn$;
REVOKE ALL ON FUNCTION public.desktop_registration_roster_record(public.scheduler_runs),public.desktop_registration_projection(uuid,text,uuid,jsonb)
  FROM PUBLIC,anon,authenticated,service_role;

-- Later typed facility transfer preserves scope, optional fields and removed closures.
CREATE FUNCTION public.desktop_facility_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT p_current $fn$;
CREATE FUNCTION public.desktop_availability_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT p_current $fn$;
REVOKE ALL ON FUNCTION public.desktop_availability_projection(uuid,text,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.desktop_facility_tombstones(p_org uuid)
RETURNS TABLE(relation_name text,host_id uuid,content jsonb,edited_at timestamptz)
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT NULL::text,NULL::uuid,NULL::jsonb,NULL::timestamptz WHERE false $fn$;
REVOKE ALL ON FUNCTION public.desktop_facility_projection(uuid,text,uuid,jsonb),public.desktop_facility_tombstones(uuid)
  FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_tbd_supported(p_org uuid) RETURNS boolean
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT NOT EXISTS(SELECT FROM public.schedule_tbd WHERE organization_id=p_org) $fn$;
REVOKE ALL ON FUNCTION public.desktop_tbd_supported(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.desktop_schedule_review_rows(p_org uuid)
RETURNS TABLE(relation_name text,host_id uuid,content jsonb,edited_at timestamptz)
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT NULL::text,NULL::uuid,NULL::jsonb,NULL::timestamptz WHERE false $fn$;
REVOKE ALL ON FUNCTION public.desktop_schedule_review_rows(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- A local roster without a separate appointment date first proves that the coach
-- held the role on the day of the saved review. Derive it from the portable evidence
-- so the date survives a second deployment. Never infer it from the transfer clock.
CREATE FUNCTION public.desktop_roster_coach_date(p_history jsonb,p_team uuid,p_coach uuid,p_role text)
RETURNS date LANGUAGE sql STABLE STRICT SET search_path='' AS $fn$
  WITH frames AS (
    SELECT (h->>'revision')::bigint revision, ((h->>'occurred')::timestamptz AT TIME ZONE 'UTC')::date observed,
      CASE p_role WHEN 'lead' THEN coalesce(t->>'leadCoachId'=p_coach::text,false)
        WHEN 'assistant' THEN coalesce(t->'assistantCoachIds','[]'::jsonb) ? p_coach::text ELSE false END held
    FROM jsonb_array_elements(p_history) h
    CROSS JOIN LATERAL (
      SELECT v FROM jsonb_array_elements(CASE WHEN h->>'action'='saveRoster' THEN h#>'{changes,after}' ELSE '[]'::jsonb END) v
        WHERE v->>'id'=p_team::text
      UNION ALL SELECT h#>'{changes,after}' WHERE h->>'action'='setTeamCoaches' AND h#>>'{changes,entityId}'=p_team::text
    ) frame(t)
    WHERE h->>'kind'='history'
  )
  SELECT (array_agg(observed ORDER BY revision) FILTER(WHERE held))[1]
    FROM frames HAVING bool_or(held) AND NOT EXISTS (
      SELECT FROM frames f WHERE NOT f.held AND f.revision>(SELECT min(revision) FROM frames WHERE held))
$fn$;
REVOKE ALL ON FUNCTION public.desktop_roster_coach_date(jsonb,uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_core_projection(p_org uuid,p_family uuid)
RETURNS TABLE(relation_name text,host_id uuid,content jsonb,edited_at timestamptz)
LANGUAGE sql STABLE SET search_path='' AS $fn$
    WITH chosen AS (SELECT s.id FROM public.season_settings s LEFT JOIN public.desktop_season_origins o ON
      o.organization_id=s.organization_id AND o.season_id=s.id WHERE s.organization_id=p_org
      ORDER BY coalesce(o.selected,false) DESC,(s.status='active') DESC, s.season_year DESC NULLS LAST,s.created_at DESC,s.id LIMIT 1),
    editor AS (SELECT * FROM public.desktop_record_editors WHERE organization_id=p_org),
    visible_runs AS MATERIALIZED (SELECT r.* FROM public.scheduler_runs r
      WHERE r.organization_id=p_org AND public.desktop_show_hosted_run(r))
    SELECT 'organizations',o.id,jsonb_build_object('kind','league','name',o.name,'activeSeason',public.desktop_record_lineage(p_org,'season_settings',s.id)),o.updated_at
      FROM public.organizations o CROSS JOIN chosen s WHERE o.id=p_org
    UNION ALL
    SELECT 'season_settings',s.id,jsonb_build_object('kind','season','league',p_family,'name',s.name,'year',s.season_year,
      'lifecycle',jsonb_build_object('status',s.status,'inferred',coalesce(o.inferred,false),'cutoffMode',s.age_cutoff_mode,'cutoffMonth',s.age_cutoff_month,'cutoffDay',s.age_cutoff_day)) ||
      CASE WHEN s.season_start IS NULL AND s.season_end IS NULL AND s.timezone IS NULL THEN '{}'::jsonb
        ELSE jsonb_build_object('settings',jsonb_build_object('timeZone',s.timezone,'startDate',s.season_start,'endDate',s.season_end)) END,s.updated_at
      FROM public.season_settings s LEFT JOIN public.desktop_season_origins o ON o.organization_id=s.organization_id AND o.season_id=s.id WHERE s.organization_id=p_org
    UNION ALL
    SELECT 'divisions',d.id,jsonb_build_object('kind','division','season',public.desktop_record_lineage(p_org,'season_settings',d.season_settings_id),'name',d.name,
      'rosterLimits',CASE WHEN num_nonnulls(d.min_roster_size,d.max_roster_size,d.target_team_size)>0 THEN jsonb_build_object('minRosterSize',d.min_roster_size,'maxRosterSize',d.max_roster_size,'targetTeamSize',d.target_team_size) END,
      'eligibility',jsonb_build_object('minAge',d.min_age,'maxAge',d.max_age,'genderPolicy',d.gender_policy,'birthdateStart',d.birthdate_start,'birthdateEnd',d.birthdate_end),
      'scheduleRules',jsonb_strip_nulls(jsonb_build_object('practicesPerWeek',d.practices_per_week,'practiceOnly',NOT d.plays_games,
        'practiceMinutes',d.practice_minutes,'practicePairs',nullif(to_jsonb(public.division_practice_pairs(d)),'[]'::jsonb)))),d.updated_at
      FROM public.divisions d WHERE d.organization_id=p_org
    UNION ALL
    SELECT 'players',p.id,jsonb_build_object('kind','player','season',public.desktop_record_lineage(p_org,'season_settings',coalesce(p.season_settings_id,d.season_settings_id)),
      'division',public.desktop_record_lineage(p_org,'divisions',p.division_id),'externalId',p.external_registration_id,
      'attributes',jsonb_build_object('first_name',p.first_name,'last_name',p.last_name,'preferred_name',p.preferred_name,
        'external_registration_id',p.external_registration_id,'division_name',d.name,'natural_age',p.natural_age,'gender',p.gender,'grade',p.grade,
        'status',p.status,'skill_tier',p.skill_tier,'years_played',p.years_played,'play_up_requested',p.play_up_requested,
        'willing_to_coach',p.willing_to_coach,'buddy_request',p.buddy_request,'mutual_buddy_code',p.mutual_buddy_code,
        'custom_attributes',coalesce((SELECT jsonb_object_agg(k,v) FROM jsonb_each(p.custom_attributes) a(k,v)
          WHERE k IN ('team_name','team_age','team_gender','coaching_answer') AND jsonb_typeof(v)='string'),'{}'::jsonb)),
      'modifiedBy',coalesce(e.actor_id,'00000000-0000-4000-8000-000000000001'::uuid),'modifiedAt',coalesce(e.changed_at,p.updated_at,p.created_at))
      ||jsonb_strip_nulls(jsonb_build_object('rating',p.rating)),p.updated_at
      FROM public.players p LEFT JOIN public.divisions d ON d.organization_id=p_org AND d.id=p.division_id
      LEFT JOIN editor e ON e.relation_name='players' AND e.local_id=p.id WHERE p.organization_id=p_org
    UNION ALL
    SELECT 'coaches',c.id,jsonb_build_object('kind','coach','season',public.desktop_record_lineage(p_org,'season_settings',c.season_settings_id),'data',jsonb_build_object(
      'fullName',c.full_name,'email',c.email,'status',c.status,'certifications',c.certifications,'canCoachMultipleTeams',c.can_coach_multiple_teams,
      'childPlayerIds',coalesce((SELECT jsonb_agg(public.desktop_record_lineage(p_org,'players',x.id) ORDER BY x.id) FROM
        (SELECT c.player_id AS id WHERE c.player_id IS NOT NULL UNION SELECT req.player_id FROM public.coach_team_requests req
          WHERE req.organization_id=p_org AND req.coach_id=c.id AND req.player_id IS NOT NULL) x),'[]'::jsonb),
      'modifiedBy',coalesce(e.actor_id,'00000000-0000-4000-8000-000000000001'::uuid),'modifiedAt',coalesce(e.changed_at,c.updated_at,c.created_at))),c.updated_at
      FROM public.coaches c LEFT JOIN editor e ON e.relation_name='coaches' AND e.local_id=c.id WHERE c.organization_id=p_org
    UNION ALL
    SELECT 'teams',t.id,jsonb_build_object('kind','team','division',public.desktop_record_lineage(p_org,'divisions',t.division_id),
      'name',t.name,'locked',false,'players',coalesce((SELECT jsonb_agg(public.desktop_record_lineage(p_org,'players',tp.player_id) ORDER BY tp.added_at,tp.player_id)
         FROM public.team_players tp WHERE tp.organization_id=p_org AND tp.team_id=t.id),'[]'::jsonb))
      ||CASE WHEN t.is_external THEN '{"external":true}'::jsonb ELSE '{}'::jsonb END
      ||CASE WHEN t.coach_id IS NULL AND coalesce(cardinality(t.assistant_coach_ids),0)=0 THEN '{}'::jsonb
        ELSE jsonb_build_object('staff',jsonb_build_object('leadCoachId',public.desktop_record_lineage(p_org,'coaches',t.coach_id),'assistantCoachIds',
          coalesce((SELECT jsonb_agg(public.desktop_record_lineage(p_org,'coaches',coach) ORDER BY ord) FROM unnest(t.assistant_coach_ids) WITH ORDINALITY AS a(coach,ord)),'[]'::jsonb))) END,t.updated_at
      FROM public.teams t WHERE t.organization_id=p_org
    UNION ALL
    SELECT 'locations',l.id,jsonb_build_object('kind','facility','season',NULL,'data',jsonb_build_object('kind','location',
      'id',public.desktop_record_lineage(p_org,'locations',l.id),'name',l.name,'lighting_available',l.lighting_available,'latitude',l.latitude,'longitude',l.longitude)
        ||jsonb_strip_nulls(jsonb_build_object('address',l.address,'effective_to',l.effective_to))),l.updated_at
      FROM public.locations l WHERE l.organization_id=p_org
    UNION ALL
    SELECT 'fields',f.id,jsonb_build_object('kind','facility','season',NULL,'data',jsonb_build_object('kind','field','id',public.desktop_record_lineage(p_org,'fields',f.id),
      'location_id',public.desktop_record_lineage(p_org,'locations',f.location_id),'name',f.name,'supports_halves',f.supports_halves,'surface_type',f.surface_type,
      'size',f.size,'priority_rating',f.priority_rating,'active',f.active)
        ||jsonb_strip_nulls(jsonb_build_object('max_age',f.max_age,'effective_to',f.effective_to))),f.updated_at FROM public.fields f WHERE f.organization_id=p_org
    UNION ALL
    SELECT 'field_subunits',u.id,jsonb_build_object('kind','subfield','field',public.desktop_record_lineage(p_org,'fields',u.field_id),
      'label',u.label,'active',u.label='Full' OR f.supports_halves)||jsonb_strip_nulls(jsonb_build_object('effectiveTo',u.effective_to)),greatest(u.updated_at,f.updated_at)
      FROM public.field_subunits u JOIN public.fields f ON f.id=u.field_id AND f.organization_id=u.organization_id WHERE u.organization_id=p_org
    UNION ALL
    SELECT * FROM public.desktop_schedule_review_rows(p_org)
    UNION ALL
    SELECT 'desktop_imported_history',h.id,h.content,h.accepted_at FROM public.desktop_imported_history h WHERE h.organization_id=p_org
    UNION ALL
    SELECT 'desktop_imported_operations',o.id,o.content,o.accepted_at FROM public.desktop_imported_operations o WHERE o.organization_id=p_org
    UNION ALL
    SELECT * FROM public.desktop_facility_tombstones(p_org)
    UNION ALL
    SELECT 'scheduler_runs',r.id,coalesce(public.desktop_registration_roster_record(r::public.scheduler_runs),public.desktop_run_receipt(r::public.scheduler_runs)),r.updated_at FROM visible_runs r
    UNION ALL
    SELECT 'fixture_sources',public.desktop_fixture_source_key(public.desktop_record_lineage(p_org,f.relation,f.id)),jsonb_build_object('kind','fixtureSource',
      'season',public.desktop_record_lineage(p_org,'season_settings',coalesce(r.season_settings_id,r.season_id)),
      'fixture',public.desktop_record_lineage(p_org,f.relation,f.id),'run',public.desktop_record_lineage(p_org,'scheduler_runs',r.id)),f.updated_at
      FROM (SELECT 'game_assignments' relation,g.id,g.run_id,g.updated_at FROM public.game_assignments g
          JOIN public.current_game_runs cr ON cr.organization_id=g.organization_id AND cr.run_id=g.run_id WHERE g.organization_id=p_org
        UNION ALL SELECT 'practice_assignments',id,run_id,updated_at FROM public.practice_assignments WHERE organization_id=p_org) f
      JOIN visible_runs r ON r.id=f.run_id
    UNION ALL
    SELECT 'coach_practice_preferences',p.id,jsonb_build_object('kind','practicePreference','season',public.desktop_record_lineage(p_org,'season_settings',d.season_settings_id),
      'rule',jsonb_build_object('id',public.desktop_record_lineage(p_org,'coach_practice_preferences',p.id),'teamId',public.desktop_record_lineage(p_org,'teams',p.team_id),
        'coachId',public.desktop_record_lineage(p_org,'coaches',p.coach_id),'level',p.level,'requestedLevel',p.requested_level,'mustDecision',p.must_decision,
        'source',p.source,'status',p.status,'weekdays',p.weekdays,'startMinutes',p.start_minutes,'venueIds',
        (SELECT jsonb_agg(public.desktop_record_lineage(p_org,'locations',venue) ORDER BY ord) FROM unnest(p.venue_ids) WITH ORDINALITY AS v(venue,ord)),
        'keepWeekday',p.keep_weekday,'keepStart',p.keep_start,'keepVenue',p.keep_venue,'coachPriority',p.coach_priority,'effectiveFrom',p.effective_from,'effectiveTo',p.effective_to,
        'createdAt',to_char(p.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
        'createdBy',coalesce(p.created_by,'00000000-0000-4000-8000-000000000001'::uuid),
        'modifiedAt',to_char(greatest(p.created_at,p.updated_at,p.decided_at) AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
        'modifiedBy',coalesce(CASE WHEN p.updated_at IS NOT NULL AND p.updated_at>=coalesce(p.decided_at,p.created_at) THEN p.updated_by
          WHEN p.decided_at IS NOT NULL THEN p.decided_by ELSE p.created_by END,'00000000-0000-4000-8000-000000000001'::uuid))),
      greatest(p.created_at,p.updated_at,p.decided_at)
    FROM public.coach_practice_preferences p JOIN public.teams t ON t.organization_id=p_org AND t.id=p.team_id
      JOIN public.divisions d ON d.organization_id=p_org AND d.id=t.division_id WHERE p.organization_id=p_org
    UNION ALL
    SELECT 'game_assignments',g.id,jsonb_build_object('kind','schedule','season',public.desktop_record_lineage(p_org,'season_settings',d.season_settings_id),'data',jsonb_build_object(
      'entry','game','division',public.desktop_record_lineage(p_org,'divisions',d.id),'homeTeam',public.desktop_record_lineage(p_org,'teams',g.home_team_id),
      'awayTeam',public.desktop_record_lineage(p_org,'teams',g.away_team_id),'slot',public.desktop_record_lineage(p_org,'game_slots',coalesce(g.game_slot_id,g.slot_id)),
      'week',g.week_index,'start',CASE WHEN clk.original_start::timestamptz=g.start THEN clk.original_start
        ELSE to_char(g.start AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') END,
      'end',CASE WHEN clk.original_end::timestamptz=g."end" THEN clk.original_end ELSE to_char(g."end" AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') END,
      'published',g.published,'score',CASE WHEN s.game_id IS NOT NULL THEN jsonb_build_object('homeScore',s.score_home,'awayScore',s.score_away) END)),greatest(g.updated_at,s.updated_at)
    FROM public.game_assignments g JOIN public.teams h ON h.organization_id=p_org AND h.id=g.home_team_id
      JOIN public.divisions d ON d.organization_id=p_org AND d.id=h.division_id
      JOIN public.current_game_runs cr ON cr.organization_id=p_org AND cr.run_id=g.run_id
      LEFT JOIN public.desktop_game_transfer_clocks clk ON clk.organization_id=p_org AND clk.game_id=g.id
      LEFT JOIN public.game_scores s ON s.organization_id=p_org AND s.game_id=g.id WHERE g.organization_id=p_org
    UNION ALL
    SELECT 'game_file_keys',public.desktop_schedule_related_key(public.desktop_record_lineage(p_org,'game_assignments',g.id),'schedule-file-key'),
      jsonb_build_object('kind','scheduleFileKey','fixture',public.desktop_record_lineage(p_org,'game_assignments',g.id),
        'season',public.desktop_record_lineage(p_org,'season_settings',cr.season_settings_id),'externalRef',g.external_ref),g.updated_at
      FROM public.game_assignments g JOIN public.current_game_runs cr ON cr.run_id=g.run_id AND cr.organization_id=g.organization_id
      WHERE g.organization_id=p_org AND g.external_ref IS NOT NULL
    UNION ALL
    SELECT 'game_assignments',g.id,jsonb_build_object('kind','historicalGame','season',public.desktop_record_lineage(p_org,'season_settings',coalesce(r.season_settings_id,r.season_id)),
      'run',public.desktop_record_lineage(p_org,'scheduler_runs',r.id),'data',jsonb_build_object(
        'homeTeam',public.desktop_record_lineage(p_org,'teams',g.home_team_id),'awayTeam',public.desktop_record_lineage(p_org,'teams',g.away_team_id),'divisionLabel',g.division,
        'gameSlot',public.desktop_record_lineage(p_org,'game_slots',g.game_slot_id),'slot',public.desktop_record_lineage(p_org,'game_slots',g.slot_id),
        'field',public.desktop_record_lineage(p_org,'fields',g.field_id),'week',g.week_index,'start',g.start,'end',g."end",'assignmentSource',g.assignment_source,
        'externalRef',g.external_ref,'importJobId',public.desktop_record_lineage(p_org,'import_jobs',g.import_job_id),'published',g.published,
        'publishedAt',g.published_at,'publishedBy',g.published_by,'createdAt',g.created_at,'updatedAt',g.updated_at,
        'score',CASE WHEN s.game_id IS NOT NULL THEN jsonb_build_object('homeScore',s.score_home,'awayScore',s.score_away,
          'createdAt',s.created_at,'updatedAt',s.updated_at,'updatedBy',s.updated_by,'scoreRevision',s.score_revision) END)),greatest(g.updated_at,s.updated_at)
      FROM public.game_assignments g JOIN public.scheduler_runs r ON r.id=g.run_id AND r.organization_id=p_org AND r.run_type='game'
      LEFT JOIN public.game_scores s ON s.organization_id=p_org AND s.game_id=g.id WHERE g.organization_id=p_org
        AND NOT EXISTS(SELECT FROM public.current_game_runs cr WHERE cr.organization_id=p_org AND cr.run_id=g.run_id)
    UNION ALL
    SELECT 'practice_assignments',p.id,jsonb_build_object('kind','schedule','season',public.desktop_record_lineage(p_org,'season_settings',d.season_settings_id),'data',jsonb_build_object(
      'entry','practice','division',public.desktop_record_lineage(p_org,'divisions',d.id),'team',public.desktop_record_lineage(p_org,'teams',p.team_id),
      'slot',public.desktop_record_lineage(p_org,'practice_slots',coalesce(p.practice_slot_id,p.slot_id)),
      'firstDate',lower(p.effective_date_range),'lastDate',upper(p.effective_date_range)-1,
      'locked',coalesce((SELECT l.locked FROM public.desktop_practice_locks l WHERE l.organization_id=p_org AND l.assignment_id=p.id),true))),p.updated_at
    FROM public.practice_assignments p JOIN public.teams t ON t.organization_id=p_org AND t.id=p.team_id
      JOIN public.divisions d ON d.organization_id=p_org AND d.id=t.division_id WHERE p.organization_id=p_org
    UNION ALL
    SELECT 'practice_exceptions',e.id,jsonb_build_object('kind','practiceException','season',public.desktop_record_lineage(p_org,'season_settings',e.season_settings_id),'data',jsonb_build_object(
      'id',public.desktop_record_lineage(p_org,'practice_exceptions',e.id),'teamId',public.desktop_record_lineage(p_org,'teams',e.team_id),'practiceId',public.desktop_record_lineage(p_org,'practice_assignments',e.assignment_id),
      'firstDate',lower(e."window"),'lastDate',upper(e."window")-1,'kind',e.kind,'slotId',public.desktop_record_lineage(p_org,'practice_slots',e.practice_slot_id),
      'reason',e.tbd_reason,'causeKind',e.cause_kind,'causeId',coalesce((SELECT m.lineage FROM public.desktop_record_lineages m WHERE m.organization_id=p_org AND m.local_id=e.cause_id AND
        m.relation_name=ANY(CASE e.cause_kind WHEN 'blackout' THEN ARRAY['field_blackouts'] WHEN 'retirement' THEN ARRAY['locations','fields','field_subunits'] ELSE '{}'::text[] END)),e.cause_id),
      'createdBy',coalesce(e.created_by,'00000000-0000-4000-8000-000000000001'::uuid),'createdAt',to_char(e.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'withdrawnBy',e.withdrawn_by,'withdrawnAt',to_char(e.withdrawn_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'))),greatest(e.created_at,e.withdrawn_at)
    FROM public.practice_exceptions e WHERE e.organization_id=p_org
    UNION ALL
    SELECT 'practice_lighting_overrides',o.id,jsonb_build_object('kind','practiceLighting','season',public.desktop_record_lineage(p_org,'season_settings',coalesce(d.season_settings_id,a.season_id)),'data',jsonb_build_object(
      'id',public.desktop_record_lineage(p_org,'practice_lighting_overrides',o.id),'originSeasonId',public.desktop_record_lineage(p_org,'season_settings',coalesce(d.season_settings_id,a.season_id)),
      'slotId',public.desktop_record_lineage(p_org,'practice_slots',o.practice_slot_id),'firstDate',lower(o."window"),'lastDate',upper(o."window")-1,'kind',o.kind,'status',o.status,
      'requestedBy',o.requested_by,'requestedAt',to_char(o.requested_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'decidedBy',o.decided_by,'decidedAt',to_char(o.decided_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'withdrawnBy',o.withdrawn_by,'withdrawnAt',to_char(o.withdrawn_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'))),greatest(o.requested_at,o.decided_at,o.withdrawn_at)
    FROM public.practice_lighting_overrides o JOIN public.practice_slots sl ON sl.id=o.practice_slot_id AND sl.organization_id=p_org
      LEFT JOIN public.divisions d ON d.id=sl.division_id AND d.organization_id=p_org
      LEFT JOIN public.desktop_availability_origins a ON a.organization_id=p_org AND a.relation_name='practice_slots' AND a.local_id=sl.id WHERE o.organization_id=p_org
    UNION ALL
    SELECT 'publication_baselines',b.id,jsonb_build_object('kind','publication','season',NULL,'baseline',jsonb_build_object(
      'originVersion',b.baseline_version,'recordedBy',b.recorded_by,'recordedAt',b.recorded_at,
      'document',jsonb_build_object('version',b.document_version,'snapshotId',b.snapshot_id,'label',b.label,'channel',b.channel,'publishedAt',b.published_at,'publishedBy',b.published_by,'notes',b.notes,'columns',b.export_columns,'rows',b.export_rows,'digest',b.digest),
      'teamIds',coalesce((SELECT jsonb_object_agg(t.id::text,public.desktop_record_lineage(p_org,'teams',t.id)) FROM public.teams t
          WHERE t.organization_id=p_org AND t.id::text IN (SELECT r->>'Team ID' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb),
      'fieldIds',coalesce((SELECT jsonb_object_agg(f.id::text,public.desktop_record_lineage(p_org,'fields',f.id)) FROM public.fields f
          WHERE f.organization_id=p_org AND f.id::text IN (SELECT r->>'Field' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb))),b.recorded_at
      FROM public.publication_baselines b WHERE b.organization_id=p_org
    UNION ALL
    SELECT a.relation_name,a.host_id,jsonb_build_object('kind','facility','data',a.content ||
      CASE WHEN g.id IS NULL THEN '{}'::jsonb ELSE public.desktop_game_slot_times(g,ss.timezone) END,'season',
      public.desktop_record_lineage(p_org,'season_settings',coalesce(d.season_settings_id,o.season_id)))
      || CASE WHEN a.division_id IS NULL THEN '{"sharing":{"mode":"organization","seasonIds":[]}}'::jsonb ELSE '{}'::jsonb END,a.edited_at
      FROM public.desktop_availability_rows(p_org) a LEFT JOIN public.divisions d ON d.organization_id=p_org AND d.id=a.division_id
      LEFT JOIN public.desktop_availability_origins o ON o.organization_id=p_org AND o.relation_name=a.relation_name AND o.local_id=a.host_id
      LEFT JOIN public.game_slots g ON a.relation_name='game_slots' AND g.id=a.host_id AND g.organization_id=p_org
      LEFT JOIN public.season_settings ss ON ss.id=coalesce(d.season_settings_id,o.season_id) AND ss.organization_id=p_org;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_core_projection(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_begin_organization_snapshot(p_organization_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE
    l public.desktop_league_lineages%rowtype; s public.desktop_league_snapshots%rowtype;
    inserted integer; t text; occupied boolean; unhandled text[]='{}'; cursor_revision bigint; has_activity boolean;
    unknown_actor constant uuid='00000000-0000-4000-8000-000000000001';
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    -- A second desktop download can queue behind another short snapshot. Only an
    -- actual domain writer should cause the administrator to retry the download.
    PERFORM pg_advisory_xact_lock(hashtextextended('desktop_snapshot_reader:'||p_organization_id::text,0));
    IF NOT pg_try_advisory_xact_lock(hashtextextended('desktop_snapshot:'||p_organization_id::text,0)) THEN
        RAISE EXCEPTION 'Another administrator is saving changes. Retry the organization download.' USING ERRCODE='40001';
    END IF;
    INSERT INTO public.desktop_league_lineages(organization_id,family_id) VALUES(p_organization_id,p_organization_id) ON CONFLICT DO NOTHING;
    SELECT * INTO STRICT l FROM public.desktop_league_lineages WHERE organization_id=p_organization_id;
    SELECT l.initial_revision+count(*),l.prior_league_activity OR coalesce(bool_or(league_activity),false) INTO cursor_revision,has_activity
      FROM public.desktop_change_commands WHERE organization_id=p_organization_id;
    -- Do not advertise a full league if this protocol cannot represent an existing
    -- workflow. A new projector removes its corresponding refusal in the same release.
    FOREACH t IN ARRAY ARRAY['field_blackout_windows',
      'facility_permits',
      'field_availability_profiles','field_availability_scenarios','field_equipment_requirements',
      'import_jobs','import_application_records','player_buddies','evaluation_runs','schedule_evaluations','organization_heat_settings'] LOOP
        EXECUTE format('SELECT EXISTS(SELECT FROM public.%I WHERE organization_id=$1)',t) INTO occupied USING p_organization_id;
        IF occupied THEN unhandled=array_append(unhandled,t); END IF;
    END LOOP;
    IF EXISTS(SELECT FROM public.scheduler_runs r WHERE r.organization_id=p_organization_id AND coalesce(public.desktop_registration_roster_record(r),public.desktop_run_receipt(r)) IS NULL) THEN
      unhandled=array_append(unhandled,'in-progress or unsupported scheduler evidence'); END IF;
    -- The current desktop contract can reproduce an open appointment evidenced by its
    -- original local roster. Other dated or superseded appointments require the history format.
    IF EXISTS(WITH evidence AS MATERIALIZED (
        SELECT coalesce(jsonb_agg(content),'[]') AS items FROM public.desktop_imported_history
        WHERE organization_id=p_organization_id AND content->>'action' IN ('saveRoster','setTeamCoaches'))
      SELECT FROM public.team_coach_assignments a CROSS JOIN evidence h WHERE a.organization_id=p_organization_id
      AND (a.started_via<>'desktop_first_transfer' OR a.effective_to IS NOT NULL OR a.effective_from IS DISTINCT FROM
        public.desktop_roster_coach_date(h.items,public.desktop_record_lineage(p_organization_id,'teams',a.team_id),
          public.desktop_record_lineage(p_organization_id,'coaches',a.coach_id),a.role))) THEN
      unhandled=array_append(unhandled,'dated coaching assignments'); END IF;
    IF EXISTS(SELECT FROM public.teams t WHERE t.organization_id=p_organization_id AND t.division_id IS NULL) THEN unhandled=array_append(unhandled,'teams with no season division'); END IF;
    IF EXISTS(SELECT FROM public.game_assignments g LEFT JOIN public.scheduler_runs r ON r.id=g.run_id AND r.organization_id=g.organization_id
      WHERE g.organization_id=p_organization_id AND (r.id IS NULL OR r.run_type<>'game' OR
        (g.season_settings_id IS NOT NULL AND g.season_settings_id IS DISTINCT FROM coalesce(r.season_settings_id,r.season_id)) OR
        EXISTS(SELECT FROM public.teams t JOIN public.divisions d ON d.id=t.division_id WHERE t.id IN (g.home_team_id,g.away_team_id)
          AND (t.organization_id<>g.organization_id OR d.organization_id<>g.organization_id OR d.season_settings_id IS DISTINCT FROM coalesce(r.season_settings_id,r.season_id))) OR
        EXISTS(SELECT FROM public.game_slots sl WHERE sl.id IN (g.game_slot_id,g.slot_id) AND sl.organization_id<>g.organization_id) OR
        EXISTS(SELECT FROM public.fields f WHERE f.id=g.field_id AND f.organization_id<>g.organization_id) OR
        (g.division IS NOT NULL AND (char_length(g.division)>160 OR btrim(g.division)='' OR g.division~'[[:cntrl:]]')))) THEN
      unhandled=array_append(unhandled,'games with an unresolved season, division label or originating game run'); END IF;
    IF EXISTS(SELECT FROM public.game_assignments g
      LEFT JOIN public.teams h ON h.id=g.home_team_id AND h.organization_id=g.organization_id
      LEFT JOIN public.teams a ON a.id=g.away_team_id AND a.organization_id=g.organization_id
      LEFT JOIN public.divisions d ON d.id=h.division_id AND d.organization_id=g.organization_id
      LEFT JOIN public.game_slots slot ON slot.id=coalesce(g.game_slot_id,g.slot_id) AND slot.organization_id=g.organization_id
      JOIN public.current_game_runs cr ON cr.run_id=g.run_id AND cr.organization_id=g.organization_id
      WHERE g.organization_id=p_organization_id AND (h.id IS NULL OR a.id IS NULL OR h.id=a.id OR h.division_id IS DISTINCT FROM a.division_id OR d.season_settings_id IS NULL
        OR (g.season_settings_id IS NOT NULL AND d.season_settings_id<>g.season_settings_id) OR slot.id IS NULL OR
        (g.game_slot_id IS NOT NULL AND g.slot_id IS NOT NULL AND g.game_slot_id<>g.slot_id) OR (g.field_id IS NOT NULL AND g.field_id<>slot.field_id)
        OR (slot.division_id IS NOT NULL AND slot.division_id<>d.id) OR num_nonnulls(g.start,g."end",g.week_index)<>3 OR g.start>=g."end" OR g.week_index<1
        OR (coalesce(slot.start,(slot.slot_date+slot.start_time) AT TIME ZONE (SELECT ss.timezone FROM public.season_settings ss WHERE ss.id=d.season_settings_id AND ss.organization_id=g.organization_id)),
            coalesce(slot."end",(slot.slot_date+slot.end_time) AT TIME ZONE (SELECT ss.timezone FROM public.season_settings ss WHERE ss.id=d.season_settings_id AND ss.organization_id=g.organization_id))) IS DISTINCT FROM (g.start,g."end"))) THEN
       unhandled=array_append(unhandled,'games with unresolved fixture identity, slots or import references'); END IF;
    IF EXISTS(SELECT FROM public.practice_assignments p LEFT JOIN public.teams t ON t.id=p.team_id AND t.organization_id=p.organization_id
      LEFT JOIN public.divisions d ON d.id=t.division_id AND d.organization_id=p.organization_id
      LEFT JOIN public.practice_slots slot ON slot.id=coalesce(p.practice_slot_id,p.slot_id) AND slot.organization_id=p.organization_id
      WHERE p.organization_id=p_organization_id AND (d.season_settings_id IS NULL OR slot.id IS NULL
        OR (p.run_id IS NOT NULL AND NOT EXISTS(SELECT FROM public.scheduler_runs r WHERE r.id=p.run_id AND r.organization_id=p.organization_id
          AND r.run_type='practice' AND coalesce(r.season_settings_id,r.season_id)=d.season_settings_id))
        OR (p.practice_slot_id IS NOT NULL AND p.slot_id IS NOT NULL AND p.practice_slot_id<>p.slot_id) OR (slot.division_id IS NOT NULL AND slot.division_id<>d.id)
        OR (p.field_id IS NOT NULL AND p.field_id<>slot.field_id) OR lower(p.effective_date_range) IS NULL OR upper(p.effective_date_range) IS NULL)) THEN
       unhandled=array_append(unhandled,'practices with an unresolved team, slot or date range'); END IF;
    IF EXISTS(SELECT FROM public.practice_assignments p JOIN public.practice_slots slot
      ON slot.organization_id=p.organization_id AND slot.id=coalesce(p.practice_slot_id,p.slot_id)
      WHERE p.organization_id=p_organization_id AND (lower(p.effective_date_range)<slot.valid_from OR upper(p.effective_date_range)-1>slot.valid_until)) THEN
      unhandled=array_append(unhandled,'practice series starting before or ending after their weekly slot availability'); END IF;
    IF EXISTS(SELECT FROM public.coach_practice_preferences p LEFT JOIN public.teams t ON t.id=p.team_id AND t.organization_id=p.organization_id
      LEFT JOIN public.divisions d ON d.id=t.division_id AND d.organization_id=p.organization_id
      LEFT JOIN public.coaches c ON c.id=p.coach_id AND c.organization_id=p.organization_id
      WHERE p.organization_id=p_organization_id AND (d.season_settings_id IS NULL OR c.id IS NULL OR c.season_settings_id IS DISTINCT FROM d.season_settings_id
      OR EXISTS(SELECT FROM unnest(p.venue_ids) venue WHERE NOT EXISTS(SELECT FROM public.locations loc WHERE loc.id=venue AND loc.organization_id=p.organization_id)))) THEN
       unhandled=array_append(unhandled,'practice preferences with an unresolved coach, venue or team'); END IF;
    IF EXISTS(SELECT FROM public.field_subunits u WHERE u.organization_id=p_organization_id AND u.label NOT IN ('Full','Half A','Half B')) THEN
       unhandled=array_append(unhandled,'custom field-section labels'); END IF;
    IF EXISTS(SELECT FROM public.practice_exceptions e LEFT JOIN public.practice_assignments p ON p.id=e.assignment_id AND p.organization_id=e.organization_id
      LEFT JOIN public.teams t ON t.id=e.team_id AND t.organization_id=e.organization_id LEFT JOIN public.divisions d ON d.id=t.division_id AND d.organization_id=e.organization_id
      WHERE e.organization_id=p_organization_id AND (p.team_id IS DISTINCT FROM e.team_id OR d.season_settings_id IS DISTINCT FROM e.season_settings_id OR lower(e."window") IS NULL
        OR (e.withdrawn_by IS NULL)<>(e.withdrawn_at IS NULL) OR (e.kind='relocated' AND NOT EXISTS(SELECT FROM public.practice_slots sl WHERE sl.organization_id=e.organization_id AND sl.id=e.practice_slot_id)))) THEN
       unhandled=array_append(unhandled,'practice exceptions with unresolved team, dates, author or slot'); END IF;
    IF EXISTS(SELECT FROM public.practice_lighting_overrides o WHERE o.organization_id=p_organization_id AND
      (o.requested_by IS NULL OR o.requested_at IS NULL OR o.decided_by=o.requested_by OR o.decided_at<o.requested_at OR o.withdrawn_at<greatest(o.requested_at,o.decided_at)
       OR NOT EXISTS(SELECT FROM public.practice_slots sl WHERE sl.organization_id=o.organization_id AND sl.id=o.practice_slot_id))) THEN
       unhandled=array_append(unhandled,'lighting requests with unresolved actors, times or slot'); END IF;
    IF EXISTS(SELECT FROM public.programs p WHERE p.organization_id=p_organization_id AND NOT p.is_default) THEN unhandled=array_append(unhandled,'programs'); END IF;
    IF EXISTS(SELECT FROM public.scoped_settings x WHERE x.organization_id=p_organization_id AND x.key<>'practice_pairs') THEN unhandled=array_append(unhandled,'scoped_settings'); END IF;
    IF EXISTS(SELECT FROM public.season_settings x WHERE x.organization_id=p_organization_id AND (x.season_year IS NULL
        OR (x.season_start IS NULL)<>(x.season_end IS NULL)
        OR (x.season_start IS NOT NULL AND x.timezone IS NULL))) THEN
      unhandled=array_append(unhandled,'season settings'); END IF;
    IF EXISTS(SELECT FROM public.divisions d WHERE d.organization_id=p_organization_id AND
        (d.season_settings_id IS NULL OR num_nonnulls(d.min_roster_size,d.target_team_size,d.max_roster_size) NOT IN (0,3))) THEN
      unhandled=array_append(unhandled,'division configuration'); END IF;
    IF EXISTS(SELECT FROM public.players p LEFT JOIN public.divisions d ON d.id=p.division_id AND d.organization_id=p_organization_id
        WHERE p.organization_id=p_organization_id AND (p.status NOT IN ('active','waitlist','pending','inactive') OR coalesce(p.season_settings_id,d.season_settings_id) IS NULL)) THEN
      unhandled=array_append(unhandled,'player seasons or registration statuses'); END IF;
    IF EXISTS(SELECT FROM public.coaches c WHERE c.organization_id=p_organization_id AND (c.season_settings_id IS NULL OR c.email IS NULL)) THEN
      unhandled=array_append(unhandled,'coach registration'); END IF;
    IF NOT public.desktop_tbd_supported(p_organization_id) THEN unhandled=array_append(unhandled,'TIME TBD records with unresolved source details'); END IF;
    IF cardinality(unhandled)>0 THEN RAISE EXCEPTION 'The offline format cannot yet transfer these league records: %. The organization has not changed.',array_to_string(unhandled,', ') USING ERRCODE='0A000'; END IF;
    -- Hosted unrestricted slots have league scope. Give each one a stable original
    -- season for the local clock and identity, even after another season becomes active.
    INSERT INTO public.desktop_availability_origins(organization_id,relation_name,local_id,season_id)
      SELECT p_organization_id,a.relation_name,a.host_id,origin.id FROM public.desktop_availability_rows(p_organization_id) a
      CROSS JOIN LATERAL (SELECT ss.id FROM public.season_settings ss WHERE ss.organization_id=p_organization_id
        ORDER BY (a.anchor_date BETWEEN ss.season_start AND ss.season_end) DESC NULLS LAST, (ss.timezone IS NOT NULL) DESC,
          ss.created_at,ss.id LIMIT 1) origin
      WHERE a.division_id IS NULL ON CONFLICT DO NOTHING;
    IF EXISTS(SELECT FROM public.desktop_availability_rows(p_organization_id) a
      LEFT JOIN public.divisions d ON d.id=a.division_id AND d.organization_id=p_organization_id
      LEFT JOIN public.desktop_availability_origins o ON o.organization_id=p_organization_id AND o.relation_name=a.relation_name AND o.local_id=a.host_id
      LEFT JOIN public.season_settings ss ON ss.id=coalesce(d.season_settings_id,o.season_id) AND ss.organization_id=p_organization_id
      LEFT JOIN public.game_slots g ON a.relation_name='game_slots' AND g.id=a.host_id AND g.organization_id=p_organization_id
      WHERE ss.id IS NULL OR (g.id IS NOT NULL AND public.desktop_game_slot_times(g,ss.timezone) IS NULL))
      OR EXISTS(SELECT FROM public.practice_slots p WHERE p.organization_id=p_organization_id AND (extract(second FROM p.start_time)<>0 OR extract(second FROM p.end_time)<>0))
      OR EXISTS(SELECT FROM public.game_slots g WHERE g.organization_id=p_organization_id AND (extract(second FROM g.start_time)<>0 OR extract(second FROM g.end_time)<>0)) THEN
      RAISE EXCEPTION 'A field slot has no matching season clock, uses fractional minutes, or lacks a stable season. Review its dates and times.' USING ERRCODE='0A000'; END IF;
    DELETE FROM public.desktop_league_snapshots WHERE id IN (SELECT id FROM public.desktop_league_snapshots
      WHERE expires_at<statement_timestamp() ORDER BY expires_at LIMIT 8 FOR UPDATE SKIP LOCKED);
    INSERT INTO public.desktop_league_snapshots(organization_id,actor_id,family_id,revision,expires_at)
      VALUES(p_organization_id,auth.uid(),l.family_id,cursor_revision,statement_timestamp()+interval '1 hour') RETURNING * INTO s;
    WITH projected AS MATERIALIZED (SELECT p.*,CASE WHEN p.relation_name='organizations' THEN l.family_id
        ELSE public.desktop_record_lineage(p_organization_id,p.relation_name,p.host_id) END lineage
      FROM public.desktop_core_projection(p_organization_id,l.family_id) p),
    editors AS MATERIALIZED (
      SELECT relation_name,local_id,revision,actor_id,actor_name,changed_at FROM public.desktop_record_editors WHERE organization_id=p_organization_id
      UNION ALL
      SELECT 'fixture_sources',public.desktop_fixture_source_key(public.desktop_record_lineage(p_organization_id,relation_name,local_id)),revision,actor_id,actor_name,changed_at
        FROM public.desktop_record_editors WHERE organization_id=p_organization_id AND relation_name IN ('game_assignments','practice_assignments')
      UNION ALL
      SELECT 'game_file_keys',public.desktop_schedule_related_key(public.desktop_record_lineage(p_organization_id,relation_name,local_id),'schedule-file-key'),revision,actor_id,actor_name,changed_at
        FROM public.desktop_record_editors WHERE organization_id=p_organization_id AND relation_name='game_assignments')
    INSERT INTO public.desktop_league_snapshot_records(snapshot_id,organization_id,lineage,content,version)
      SELECT s.id,p_organization_id,p.lineage,public.desktop_availability_projection(p_organization_id,p.relation_name,p.host_id,public.desktop_facility_projection(p_organization_id,p.relation_name,p.host_id,public.desktop_registration_projection(p_organization_id,p.relation_name,p.host_id,p.content))),jsonb_build_object('lineage',p.lineage,'revision',coalesce(e.revision,0)::text,
        'actorId',coalesce(e.actor_id,unknown_actor),'actorName',CASE WHEN e.actor_id IS NULL THEN 'Original editor unrecorded'
          ELSE coalesce(nullif(e.actor_name,''),'Organization administrator') END,
        'changedAt',coalesce(e.changed_at,p.edited_at),'origin','server')
      FROM projected p LEFT JOIN editors e ON e.relation_name=p.relation_name AND e.local_id=p.host_id;
    GET DIAGNOSTICS inserted=ROW_COUNT;
    IF inserted>100000 THEN RAISE EXCEPTION 'This download exceeds the supported 100,000-record limit' USING ERRCODE='54000'; END IF;
    UPDATE public.desktop_league_snapshots SET record_count=inserted,can_adopt=inserted=0 AND NOT l.adopted AND NOT has_activity
      AND NOT EXISTS(SELECT FROM public.audit_log a WHERE a.organization_id=p_organization_id AND coalesce(a.resource_type,'') NOT IN ('organization','organizations','organization_members','organization_invites'))
      WHERE id=s.id RETURNING * INTO s;
    RETURN jsonb_build_object('snapshotId',s.id,'organizationId',s.organization_id,'familyId',s.family_id,'revision',s.revision::text,
        'expiresAt',s.expires_at,'schemaVersion',1,'archiveSchemaVersion',16,'recordCount',s.record_count,'canAdoptFamily',s.can_adopt);
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_begin_organization_snapshot(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_begin_organization_snapshot(uuid) TO authenticated;
