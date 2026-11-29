-- Capture changes made through existing hosted writers as well as desktop sync.
-- The transaction that writes a fixture or a roster also writes its history.
CREATE TABLE public.league_record_versions (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    revision bigint GENERATED ALWAYS AS IDENTITY CHECK (revision > 0),
    transaction_id xid8 NOT NULL,
    command_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    kind text NOT NULL CHECK (kind IN ('game','score','practice','practiceException','team','membership','unplaced')),
    record_id uuid NOT NULL,
    related_id uuid,
    previous_value jsonb,
    current_value jsonb,
    previous_labels jsonb NOT NULL DEFAULT '{}',
    current_labels jsonb NOT NULL DEFAULT '{}',
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    actor_id uuid,
    actor_name text,
    source text NOT NULL DEFAULT 'server' CHECK (source IN ('server','restore','sync','import')),
    source_revision bigint,
    PRIMARY KEY (organization_id,revision),
    CHECK (previous_value IS DISTINCT FROM current_value)
);
CREATE INDEX league_record_versions_entity_idx
    ON public.league_record_versions (organization_id,kind,record_id,revision DESC);
CREATE INDEX league_record_versions_command_idx
    ON public.league_record_versions (organization_id,transaction_id,command_at,kind,record_id);
CREATE INDEX league_record_versions_player_idx
    ON public.league_record_versions (organization_id,related_id,revision DESC) WHERE kind='membership';
CREATE INDEX league_record_versions_practice_exception_idx
    ON public.league_record_versions (organization_id,related_id,revision DESC) WHERE kind='practiceException';
-- Each committed version adds one to the organization watermark. Sequence IDs
-- identify individual events and may commit out of allocation order. A later
-- commit therefore invalidates a review even when its ID is below the current max.
CREATE VIEW public.league_revision_counters WITH (security_invoker=true) AS
 SELECT organization_id,count(*) AS revision FROM public.league_record_versions GROUP BY organization_id;
ALTER TABLE public.league_record_versions ENABLE ROW LEVEL SECURITY;
CREATE POLICY league_record_versions_admin_read ON public.league_record_versions FOR SELECT TO authenticated
    USING (public.is_org_admin(organization_id));
REVOKE ALL ON public.league_revision_counters, public.league_record_versions FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.league_revision_counters, public.league_record_versions TO authenticated, service_role;

-- Trigger-only helpers. The columns named at installation are the complete payload
-- contract. Timestamp churn, calendar links, free-form team notes and unrelated
-- player information never become fixture or roster versions.
CREATE FUNCTION public.league_version_values(p_row jsonb,p_fields text[])
RETURNS jsonb LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $function$
    SELECT jsonb_object_agg(item.key,item.value)
    FROM jsonb_each(p_row) AS item WHERE item.key=ANY(p_fields);
$function$;
-- Capture names while they still describe this change. A later rename must
-- not rewrite which team or field an administrator saw in an earlier version.
CREATE FUNCTION public.league_version_labels(org uuid,kind text,row_value jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $function$
  WITH refs AS MATERIALIZED (
    SELECT key,value::uuid id FROM jsonb_each_text(row_value)
      WHERE key IN ('team_id','home_team_id','away_team_id','player_id','coach_id','division_id',
        'field_id','game_slot_id','practice_slot_id','slot_id') AND pg_input_is_valid(value,'uuid')
  ), named AS (
    SELECT r.key,t.name FROM refs r JOIN public.teams t ON t.id=r.id AND t.organization_id=org
      WHERE r.key IN ('team_id','home_team_id','away_team_id')
    UNION ALL SELECT r.key,concat_ws(' ',p.first_name,p.last_name) FROM refs r JOIN public.players p ON p.id=r.id AND p.organization_id=org WHERE r.key='player_id'
    UNION ALL SELECT r.key,c.full_name FROM refs r JOIN public.coaches c ON c.id=r.id AND c.organization_id=org WHERE r.key='coach_id'
    UNION ALL SELECT r.key,d.name FROM refs r JOIN public.divisions d ON d.id=r.id AND d.organization_id=org WHERE r.key='division_id'
    UNION ALL SELECT r.key,f.name FROM refs r JOIN public.fields f ON f.id=r.id AND f.organization_id=org WHERE r.key='field_id'
    UNION ALL SELECT r.key,concat_ws(' · ',f.name,initcap(p.day_of_week::text),to_char(p.start_time,'HH24:MI'))
      FROM refs r JOIN public.practice_slots p ON p.id=r.id AND p.organization_id=org LEFT JOIN public.fields f ON f.id=p.field_id AND f.organization_id=org
      WHERE r.key='practice_slot_id' OR (r.key='slot_id' AND kind='practice')
    UNION ALL SELECT r.key,concat_ws(' · ',f.name,CASE WHEN g.slot_date IS NOT NULL AND g.start_time IS NOT NULL THEN
      g.slot_date::text||' '||to_char(g.start_time,'HH24:MI') ELSE to_char(g.start AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI "UTC"') END)
      FROM refs r JOIN public.game_slots g ON g.id=r.id AND g.organization_id=org LEFT JOIN public.fields f ON f.id=g.field_id AND f.organization_id=org
      WHERE r.key='game_slot_id' OR (r.key='slot_id' AND kind='game'))
  SELECT coalesce(jsonb_object_agg(key,name) FILTER(WHERE nullif(btrim(name),'') IS NOT NULL),'{}') FROM named;
$function$;
REVOKE ALL ON FUNCTION public.league_version_labels(uuid,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
-- The restore preview invokes this as its caller; every lookup uses the
-- ordinary table's read policy as well as the explicit organization scope.
GRANT EXECUTE ON FUNCTION public.league_version_labels(uuid,text,jsonb) TO authenticated;
CREATE FUNCTION public.append_league_record_version(
    p_org uuid,p_kind text,p_record uuid,p_related uuid,p_previous jsonb,p_current jsonb
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    in_progress public.league_record_versions%ROWTYPE;
BEGIN
    IF p_previous IS NOT DISTINCT FROM p_current THEN RETURN; END IF;
    -- During ON DELETE CASCADE the organization itself has already gone.
    IF NOT EXISTS (SELECT 1 FROM public.organizations o WHERE o.id=p_org) THEN RETURN; END IF;
    -- Ordinary independent league writes can proceed together. An exclusive
    -- restore has already compared the league watermark and must finish first.
    IF NOT pg_try_advisory_xact_lock_shared(hashtextextended('league-history:'||p_org::text,0)) THEN
        RAISE EXCEPTION 'A league restore is in progress. Refresh and retry your change.' USING ERRCODE='40001';
    END IF;
    -- A schedule save temporarily detaches a game while swapping slots. A single
    -- command must expose the state before the save and its final outcome.
    SELECT v.* INTO in_progress FROM public.league_record_versions v
    WHERE v.organization_id=p_org AND v.transaction_id=pg_current_xact_id()
        AND v.command_at=statement_timestamp() AND v.kind=p_kind AND v.record_id=p_record
        AND v.related_id IS NOT DISTINCT FROM p_related AND v.actor_id IS NOT DISTINCT FROM auth.uid();
    IF FOUND THEN
        IF in_progress.previous_value IS NOT DISTINCT FROM p_current THEN
            DELETE FROM public.league_record_versions
            WHERE organization_id=p_org AND revision=in_progress.revision;
        ELSE
            UPDATE public.league_record_versions SET current_value=p_current,current_labels=public.league_version_labels(p_org,p_kind,p_current),changed_at=clock_timestamp()
            WHERE organization_id=p_org AND revision=in_progress.revision;
        END IF;
        RETURN;
    END IF;
    INSERT INTO public.league_record_versions
        (organization_id,transaction_id,kind,record_id,related_id,previous_value,current_value,previous_labels,current_labels,actor_id,actor_name)
    VALUES (p_org,pg_current_xact_id(),p_kind,p_record,p_related,p_previous,p_current,
        public.league_version_labels(p_org,p_kind,p_previous),public.league_version_labels(p_org,p_kind,p_current),auth.uid(),
        (SELECT nullif(btrim(p.full_name),'') FROM public.profiles p WHERE p.id=auth.uid()));
END;
$function$;
CREATE FUNCTION public.capture_league_record_version()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    prior jsonb; following jsonb;
    fields text[]=string_to_array(TG_ARGV[3],',');
    prior_key uuid; next_key uuid; prior_related uuid; next_related uuid;
    prior_org uuid; next_org uuid;
BEGIN
    IF TG_OP<>'INSERT' THEN
        prior=to_jsonb(OLD);
        prior_org=OLD.organization_id;
        prior_key=(prior->>TG_ARGV[1])::uuid;
        prior_related=(prior->>TG_ARGV[2])::uuid;
        prior=public.league_version_values(prior,fields);
    END IF;
    IF TG_OP<>'DELETE' THEN
        following=to_jsonb(NEW);
        next_org=NEW.organization_id;
        next_key=(following->>TG_ARGV[1])::uuid;
        next_related=(following->>TG_ARGV[2])::uuid;
        following=public.league_version_values(following,fields);
    END IF;
    IF TG_OP='UPDATE' AND ROW(prior_org,prior_key,prior_related) IS DISTINCT FROM ROW(next_org,next_key,next_related) THEN
        PERFORM public.append_league_record_version(prior_org,TG_ARGV[0],prior_key,prior_related,prior,NULL);
        prior=NULL;
    END IF;
    PERFORM public.append_league_record_version(coalesce(next_org,prior_org),TG_ARGV[0],
        coalesce(next_key,prior_key),CASE WHEN TG_OP='DELETE' THEN prior_related ELSE next_related END,prior,following);
    RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION public.league_version_values(jsonb,text[]),
    public.append_league_record_version(uuid,text,uuid,uuid,jsonb,jsonb),
    public.capture_league_record_version() FROM PUBLIC, anon, authenticated, service_role;

-- The foreign-key cascade runs after the parent vanishes. Record its departing
-- memberships while both names are still visible. The normal membership
-- trigger folds the subsequent delete into this same version.
CREATE FUNCTION public.capture_departing_roster_labels() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE member public.team_players%rowtype;
BEGIN
 FOR member IN SELECT m.* FROM public.team_players m WHERE m.organization_id=OLD.organization_id AND
    ((TG_TABLE_NAME='teams' AND m.team_id=OLD.id) OR (TG_TABLE_NAME='players' AND m.player_id=OLD.id))
    ORDER BY m.team_id,m.player_id FOR UPDATE OF m LOOP
   PERFORM public.append_league_record_version(OLD.organization_id,'membership',member.team_id,member.player_id,
     public.league_version_values(to_jsonb(member),ARRAY['team_id','player_id','role','source']),NULL);
 END LOOP;
 RETURN OLD;
END;
$function$;
REVOKE ALL ON FUNCTION public.capture_departing_roster_labels() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER before_team_roster_departure BEFORE DELETE ON public.teams
FOR EACH ROW EXECUTE FUNCTION public.capture_departing_roster_labels();
CREATE TRIGGER before_player_roster_departure BEFORE DELETE ON public.players
FOR EACH ROW EXECUTE FUNCTION public.capture_departing_roster_labels();

CREATE TRIGGER capture_game_versions AFTER INSERT OR UPDATE OR DELETE ON public.game_assignments
FOR EACH ROW EXECUTE FUNCTION public.capture_league_record_version('game','id','','season_settings_id,game_slot_id,slot_id,field_id,home_team_id,away_team_id,division,week_index,start,end,assignment_source,published,published_at,published_by,external_ref');
CREATE TRIGGER capture_score_versions AFTER INSERT OR UPDATE OR DELETE ON public.game_scores
FOR EACH ROW EXECUTE FUNCTION public.capture_league_record_version('score','game_id','','home_team_id,away_team_id,score_home,score_away');
CREATE TRIGGER capture_practice_versions AFTER INSERT OR UPDATE OR DELETE ON public.practice_assignments
FOR EACH ROW EXECUTE FUNCTION public.capture_league_record_version('practice','id','','team_id,slot_id,practice_slot_id,day_of_week,start_time,end_time,field_id,effective_date_range,source,assigned_via');
CREATE TRIGGER capture_practice_exception_versions AFTER INSERT OR UPDATE OR DELETE ON public.practice_exceptions
FOR EACH ROW EXECUTE FUNCTION public.capture_league_record_version('practiceException','id','assignment_id','team_id,assignment_id,season_settings_id,window,kind,practice_slot_id,tbd_reason,cause_kind,cause_id,withdrawn_at');
CREATE TRIGGER capture_team_versions AFTER INSERT OR UPDATE OR DELETE ON public.teams
FOR EACH ROW EXECUTE FUNCTION public.capture_league_record_version('team','id','','division_id,name,coach_id,assistant_coach_ids,practice_slot_id,is_external');
CREATE TRIGGER capture_membership_versions AFTER INSERT OR UPDATE OR DELETE ON public.team_players
FOR EACH ROW EXECUTE FUNCTION public.capture_league_record_version('membership','team_id','player_id','team_id,player_id,role,source');
CREATE TRIGGER capture_unplaced_versions AFTER INSERT OR UPDATE OR DELETE ON public.schedule_tbd
FOR EACH ROW EXECUTE FUNCTION public.capture_league_record_version('unplaced','id','','season_settings_id,kind,division_id,team_id,home_team_id,away_team_id,week_index,missing_count,reason,game_date,external_ref');

COMMENT ON TABLE public.league_record_versions IS 'Organization-scoped fixture and roster versions from installation forward. A null actor records a write without an authenticated user. Each committed change retains its prior and current allowlisted values.';

CREATE FUNCTION public.list_league_record_versions(
    p_organization_id uuid,p_subject text,p_record_id uuid,p_before_revision bigint DEFAULT NULL,p_limit integer DEFAULT 50
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $function$
DECLARE
    page jsonb; has_more boolean;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501';
    END IF;
    IF p_subject IS NULL OR p_subject NOT IN ('game','practice','team','player') OR p_record_id IS NULL
        OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_before_revision<1 THEN
        RAISE EXCEPTION 'Choose a fixture or roster and a valid history page' USING ERRCODE='22023';
    END IF;
    WITH records AS MATERIALIZED (
        SELECT v.* FROM public.league_record_versions v
        WHERE v.organization_id=p_organization_id AND (p_before_revision IS NULL OR v.revision<p_before_revision)
        AND CASE p_subject
            WHEN 'game' THEN v.record_id=p_record_id AND (v.kind IN ('game','score') OR (v.kind='unplaced' AND coalesce(v.current_value,v.previous_value)->>'kind'='game'))
            WHEN 'practice' THEN (v.record_id=p_record_id AND (v.kind='practice' OR (v.kind='unplaced' AND coalesce(v.current_value,v.previous_value)->>'kind'='practice')))
                OR (v.kind='practiceException' AND v.related_id=p_record_id)
            WHEN 'team' THEN v.kind IN ('team','membership') AND v.record_id=p_record_id
            WHEN 'player' THEN v.kind='membership' AND v.related_id=p_record_id
        END
        ORDER BY v.revision DESC LIMIT p_limit+1
    ), visible AS (
        SELECT * FROM records ORDER BY revision DESC LIMIT p_limit
    )
    SELECT coalesce((SELECT jsonb_agg(jsonb_build_object(
        'revision',revision::text,'kind',kind,'recordId',record_id,'relatedId',related_id,
        'before',previous_value,'after',current_value,'beforeLabels',previous_labels,'afterLabels',current_labels,'actorId',actor_id,'actorName',actor_name,'changedAt',changed_at,
        'source',source,'sourceRevision',source_revision::text)
        ORDER BY revision DESC) FROM visible),'[]'::jsonb), (SELECT count(*)>p_limit FROM records)
    INTO page,has_more;
    RETURN jsonb_build_object('versions',page,'nextBeforeRevision',CASE WHEN has_more THEN page->-1->>'revision' END);
END;
$function$;
REVOKE ALL ON FUNCTION public.list_league_record_versions(uuid,text,uuid,bigint,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.list_league_record_versions(uuid,text,uuid,bigint,integer) TO authenticated,service_role;
