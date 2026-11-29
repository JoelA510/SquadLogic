-- Preserve the reviewed schedule and its before/after evidence. The live fixtures are owned
-- by the ordinary game and practice calendars. A review refers to their portable lineages.
CREATE TABLE public.desktop_schedule_reviews (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    id uuid NOT NULL, content jsonb NOT NULL CHECK(content->>'kind'='schedule' AND content#>>'{data,entry}' IN ('run','exceptions')),
    accepted_by uuid NOT NULL, accepted_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    accepted_revision bigint NOT NULL,
    PRIMARY KEY(organization_id,id)
);
ALTER TABLE public.desktop_schedule_reviews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_schedule_reviews FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER capture_desktop_revision AFTER INSERT ON public.desktop_schedule_reviews
    FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_domain_record('organization_id','desktop_schedule_reviews','id');

-- Per-unit identities and ordering have no columns on a hosted practice shortage.
-- A hosted row groups that team's missing practices; the calendar and exports read it normally.
CREATE TABLE public.desktop_tbd_origins (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    tbd_id uuid PRIMARY KEY REFERENCES public.schedule_tbd(id) ON DELETE CASCADE,
    initial_row jsonb NOT NULL, items jsonb NOT NULL, positions integer[] NOT NULL
);
ALTER TABLE public.desktop_tbd_origins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_tbd_origins FROM PUBLIC,anon,authenticated,service_role;

DO $guard$ BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_tbd_supported(uuid)'))
    IS DISTINCT FROM md5(' SELECT NOT EXISTS(SELECT FROM public.schedule_tbd WHERE organization_id=p_org) ') THEN
    RAISE EXCEPTION 'Unexpected TIME TBD snapshot guard'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.desktop_tbd_supported(p_org uuid) RETURNS boolean
LANGUAGE sql STABLE SET search_path='' AS $fn$
  SELECT NOT EXISTS(SELECT FROM public.schedule_tbd t LEFT JOIN public.desktop_tbd_origins o
      ON o.organization_id=t.organization_id AND o.tbd_id=t.id WHERE t.organization_id=p_org AND
      (jsonb_typeof(t.detail)<>'object' OR t.detail-ARRAY['division','target','held']<>'{}' OR
       (t.run_id IS NOT NULL AND NOT EXISTS(SELECT FROM public.desktop_game_transfer_runs r WHERE r.organization_id=p_org AND r.run_id=t.run_id)) OR
       (o.tbd_id IS NULL AND t.detail<>'{}')));
$fn$;

-- The portable record groups a season's outstanding fixtures. Attribute a normal
-- hosted edit to that group even when the edited row was removed or changed seasons.
CREATE FUNCTION public.desktop_touch_tbd_group() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE old_group uuid; new_group uuid;
BEGIN
  IF TG_OP<>'INSERT' THEN old_group=public.desktop_schedule_related_key(public.desktop_record_lineage(OLD.organization_id,'season_settings',OLD.season_settings_id),
    CASE OLD.kind WHEN 'game' THEN 'games' ELSE 'practices' END); END IF;
  IF TG_OP<>'DELETE' THEN new_group=public.desktop_schedule_related_key(public.desktop_record_lineage(NEW.organization_id,'season_settings',NEW.season_settings_id),
    CASE NEW.kind WHEN 'game' THEN 'games' ELSE 'practices' END); END IF;
  IF old_group IS NOT NULL AND (old_group IS DISTINCT FROM new_group OR OLD.organization_id IS DISTINCT FROM NEW.organization_id) THEN
    PERFORM public.desktop_record_version_touch(OLD.organization_id,'desktop_schedule_reviews',old_group); END IF;
  IF new_group IS NOT NULL THEN PERFORM public.desktop_record_version_touch(NEW.organization_id,'desktop_schedule_reviews',new_group); END IF;
  RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_touch_tbd_group() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER capture_desktop_tbd_group AFTER INSERT OR UPDATE OR DELETE ON public.schedule_tbd
  FOR EACH ROW EXECUTE FUNCTION public.desktop_touch_tbd_group();

CREATE FUNCTION public.desktop_tbd_items(p_org uuid)
RETURNS TABLE(season uuid,schedule_kind text,sort_position bigint,host_id uuid,unit integer,item jsonb)
LANGUAGE sql STABLE SET search_path='' AS $fn$
  SELECT public.desktop_record_lineage(p_org,'season_settings',t.season_settings_id),CASE t.kind WHEN 'game' THEN 'games' ELSE 'practices' END,
    coalesce(o.positions[n.i]::bigint,2147483648::bigint),t.id,n.i,
    CASE WHEN o.initial_row=to_jsonb(t) AND original.payload IS NOT NULL THEN original.payload ELSE
      jsonb_build_object('id',coalesce(original.payload->>'id',CASE WHEN n.i=1 THEN t.id ELSE public.desktop_schedule_related_key(t.id,'practice-unit-'||n.i) END::text),
        'divisionId',public.desktop_record_lineage(p_org,'divisions',t.division_id),'reason',t.reason)
      || CASE WHEN t.kind='game' THEN
        jsonb_build_object('weekIndex',t.week_index,'homeTeamId',public.desktop_record_lineage(p_org,'teams',t.home_team_id),
          'awayTeamId',public.desktop_record_lineage(p_org,'teams',t.away_team_id))
        || CASE WHEN t.game_date IS NOT NULL THEN jsonb_build_object('date',t.game_date) ELSE '{}'::jsonb END
        || CASE WHEN t.external_ref IS NOT NULL THEN jsonb_build_object('externalRef',t.external_ref) ELSE '{}'::jsonb END
      ELSE jsonb_build_object('teamId',public.desktop_record_lineage(p_org,'teams',t.team_id))
        || CASE WHEN original.payload ? 'unitId' AND o.initial_row->>'team_id'=t.team_id::text THEN jsonb_build_object('unitId',original.payload->'unitId') ELSE '{}'::jsonb END
      END
      || CASE WHEN t.reason=o.initial_row->>'reason' AND (t.kind<>'practice' OR o.initial_row->>'team_id'=t.team_id::text)
        THEN coalesce(original.payload,'{}')-ARRAY['id','divisionId','reason','weekIndex','homeTeamId','awayTeamId','teamId','unitId','date','externalRef'] ELSE '{}'::jsonb END
    END
  FROM public.schedule_tbd t LEFT JOIN public.desktop_tbd_origins o ON o.tbd_id=t.id AND o.organization_id=p_org
    CROSS JOIN LATERAL generate_series(1,CASE t.kind WHEN 'game' THEN 1 ELSE t.missing_count END) n(i)
    CROSS JOIN LATERAL (SELECT o.items->(n.i-1) AS payload) original
  WHERE t.organization_id=p_org;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_tbd_items(uuid) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_transfer_tbd(p_org uuid,host_season uuid,d jsonb,mapped jsonb,p_write boolean)
RETURNS void LANGUAGE plpgsql SET search_path='' AS $fn$
DECLARE g record; item jsonb; saved public.schedule_tbd%rowtype; game boolean=d->>'scheduleKind'='games'; source_run uuid;
BEGIN
  IF EXISTS(SELECT FROM jsonb_array_elements(d->'unplaced') a GROUP BY a->>'id' HAVING count(*)>1) THEN
    RAISE EXCEPTION 'The same TIME TBD fixture appears twice.' USING ERRCODE='22023'; END IF;
  IF game AND p_write THEN SELECT run_id INTO source_run FROM public.current_game_runs WHERE organization_id=p_org AND season_settings_id=host_season; END IF;
  FOR g IN SELECT CASE WHEN game THEN (a->>'homeTeamId')||'/'||(a->>'awayTeamId')||'/'||(a->>'weekIndex') ELSE a->>'teamId' END AS booking,
    jsonb_agg(a ORDER BY ord) AS items,array_agg(ord::integer ORDER BY ord) AS positions FROM jsonb_array_elements(d->'unplaced') WITH ORDINALITY x(a,ord)
    GROUP BY 1 LOOP
    item=g.items->0;
    IF (game AND (jsonb_array_length(g.items)<>1 OR item->>'weekIndex' IS NULL OR (item->>'weekIndex')::int>255
        OR item->>'homeTeamId'=item->>'awayTeamId' OR item->>'reason' NOT IN ('unknown-team','division-mismatch','duplicate-matchup','coach-coaches-both-teams','coach-scheduling-conflict','no-slot-available','imported-without-time')
        OR length(item->>'externalRef')>40 OR btrim(item->>'externalRef')<>item->>'externalRef')) OR
        (NOT game AND (jsonb_array_length(g.items)>7 OR item->>'reason' NOT IN ('no-slot-available','no-live-date','coach-preference','practice-length','not-enough-days','not-scheduled-yet'))) THEN
        RAISE EXCEPTION 'The destination cannot represent this TIME TBD reason, week, matching key or count.' USING ERRCODE='22023'; END IF;
    IF NOT game AND EXISTS(SELECT FROM jsonb_array_elements(g.items) x WHERE x->>'reason'<>item->>'reason') THEN
      RAISE EXCEPTION 'The destination records one shortage reason per team. Review these different practice reasons before transfer.' USING ERRCODE='0A000'; END IF;
    IF p_write THEN
      INSERT INTO public.schedule_tbd(organization_id,season_settings_id,kind,division_id,home_team_id,away_team_id,team_id,week_index,
        missing_count,reason,external_ref,game_date,run_id)
      VALUES(p_org,host_season,CASE WHEN game THEN 'game' ELSE 'practice' END,(mapped->>(item->>'divisionId'))::uuid,
        CASE WHEN game THEN (mapped->>(item->>'homeTeamId'))::uuid END,CASE WHEN game THEN (mapped->>(item->>'awayTeamId'))::uuid END,
        CASE WHEN NOT game THEN (mapped->>(item->>'teamId'))::uuid END,CASE WHEN game THEN (item->>'weekIndex')::smallint END,
        CASE WHEN NOT game THEN jsonb_array_length(g.items) END,item->>'reason',item->>'externalRef',(item->>'date')::date,source_run)
      RETURNING * INTO saved;
      INSERT INTO public.desktop_tbd_origins VALUES(p_org,saved.id,to_jsonb(saved),g.items,g.positions);
    END IF;
  END LOOP;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_transfer_tbd(uuid,uuid,jsonb,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

DO $guard$ BEGIN
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_schedule_review_rows(uuid)'))
       IS DISTINCT FROM md5(' SELECT NULL::text,NULL::uuid,NULL::jsonb,NULL::timestamptz WHERE false ') THEN
       RAISE EXCEPTION 'Unexpected desktop schedule review projection'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.desktop_schedule_review_rows(p_org uuid)
RETURNS TABLE(relation_name text,host_id uuid,content jsonb,edited_at timestamptz)
LANGUAGE sql STABLE SET search_path='' AS $fn$
    WITH head AS (SELECT l.initial_revision+(SELECT count(*) FROM public.desktop_change_commands WHERE organization_id=p_org) AS revision
      FROM public.desktop_league_lineages l WHERE organization_id=p_org)
    , shortages AS MATERIALIZED (SELECT i.season,i.schedule_kind,jsonb_agg(i.item ORDER BY i.sort_position,i.host_id,i.unit) AS items
      FROM public.desktop_tbd_items(p_org) i GROUP BY i.season,i.schedule_kind)
    SELECT 'desktop_schedule_reviews',r.id,CASE WHEN r.content#>>'{data,entry}'='exceptions' THEN jsonb_set(r.content,'{data,unplaced}',coalesce(s.items,'[]'))
      WHEN r.content#>'{data,ready}'='true' AND head.revision<>r.accepted_revision THEN jsonb_set(r.content,'{data,ready}','false') ELSE r.content END,r.accepted_at
    FROM public.desktop_schedule_reviews r CROSS JOIN head LEFT JOIN shortages s
      ON r.content->>'season'=s.season::text AND r.content#>>'{data,scheduleKind}'=s.schedule_kind
    WHERE r.organization_id=p_org
    UNION ALL
    SELECT 'desktop_schedule_reviews',public.desktop_schedule_related_key(s.season,s.schedule_kind),
      jsonb_build_object('kind','schedule','season',s.season,'data',jsonb_build_object('entry','exceptions','scheduleKind',s.schedule_kind,'unplaced',s.items,'byes','[]'::jsonb)),
      (SELECT min(t.created_at) FROM public.schedule_tbd t WHERE t.organization_id=p_org AND public.desktop_record_lineage(p_org,'season_settings',t.season_settings_id)=s.season)
    FROM shortages s WHERE NOT EXISTS(SELECT FROM public.desktop_schedule_reviews r WHERE r.organization_id=p_org AND r.id=public.desktop_schedule_related_key(s.season,s.schedule_kind));
$fn$;

CREATE FUNCTION public.desktop_schedule_review_kind(p jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
    SELECT coalesce((p->>'kind'='schedule' AND p#>>'{data,entry}' IN ('run','exceptions')) OR
        (p->>'kind'='history' AND p->>'action' IN ('changeSchedule.stage','changeSchedule.apply','changeSchedule.scoreGame','saveSeasonSettings')),false)
$fn$;
CREATE FUNCTION public.desktop_valid_schedule_review_batch(p jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
    SELECT extensions.jsonb_matches_schema($schema$
{
  "$schema":"http://json-schema.org/draft-07/schema#",
  "type":"array","maxItems":100000,
  "items":{"oneOf":[{"$ref":"#/definitions/schedule"},{"$ref":"#/definitions/clockEvent"},{"$ref":"#/definitions/stageEvent"},{"$ref":"#/definitions/applyEvent"}]},
  "definitions":{
    "id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},
    "date": {"type":"string","format":"date","pattern":"^\\d{4}-\\d{2}-\\d{2}$"},
    "at": {"type":"string","format":"date-time","pattern":"^\\d{4}-\\d{2}-\\d{2}T.*(Z|[+-]\\d{2}:\\d{2})$"},
    "week": {"type":"integer","minimum":1,"maximum":32767},
    "score": {"type":"object","additionalProperties":false,"properties":{"homeScore":{"type":"integer","minimum":0,"maximum":32767},"awayScore":{"type":"integer","minimum":0,"maximum":32767}},"required":["homeScore","awayScore"]},
    "clock": {"type":"object","additionalProperties":false,"properties":{"timeZone":{"type":"string","minLength":1,"maxLength":160},"startDate":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]},"endDate":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]}},"required":["timeZone","startDate","endDate"]},
    "game": {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/definitions/id"},"divisionId":{"$ref":"#/definitions/id"},"homeTeamId":{"$ref":"#/definitions/id"},"awayTeamId":{"$ref":"#/definitions/id"},"slotId":{"$ref":"#/definitions/id"},"weekIndex":{"$ref":"#/definitions/week"},"start":{"$ref":"#/definitions/at"},"end":{"$ref":"#/definitions/at"},"published":{"type":"boolean"},"scored":{"type":"boolean"}},"required":["id","divisionId","homeTeamId","awayTeamId","slotId","weekIndex","start","end","published","scored"]},
    "historicalGame": {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/definitions/id"},"divisionId":{"$ref":"#/definitions/id"},"homeTeamId":{"$ref":"#/definitions/id"},"awayTeamId":{"$ref":"#/definitions/id"},"slotId":{"$ref":"#/definitions/id"},"weekIndex":{"$ref":"#/definitions/week"},"start":{"$ref":"#/definitions/at"},"end":{"$ref":"#/definitions/at"},"published":{"type":"boolean"},"scored":{"type":"boolean"},"score":{"anyOf":[{"$ref":"#/definitions/score"},{"type":"null"}]}},"required":["id","divisionId","homeTeamId","awayTeamId","slotId","weekIndex","start","end","published","scored"]},
    "practice": {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/definitions/id"},"divisionId":{"$ref":"#/definitions/id"},"teamId":{"$ref":"#/definitions/id"},"slotId":{"$ref":"#/definitions/id"},"firstDate":{"$ref":"#/definitions/date"},"lastDate":{"$ref":"#/definitions/date"},"locked":{"type":"boolean"}},"required":["id","divisionId","teamId","slotId","firstDate","lastDate","locked"]},
    "bye": {"type":"object","additionalProperties":false,"properties":{"teamId":{"$ref":"#/definitions/id"},"divisionId":{"$ref":"#/definitions/id"},"weekIndex":{"$ref":"#/definitions/week"}},"required":["teamId","divisionId","weekIndex"]},
    "absence": {"type":"object","additionalProperties":false,"properties":{"id":{"$ref":"#/definitions/id"},"divisionId":{"$ref":"#/definitions/id"},"homeTeamId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"awayTeamId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"teamId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"weekIndex":{"anyOf":[{"$ref":"#/definitions/week"},{"type":"null"}]},"unitId":{"type":["string","null"],"maxLength":96,"pattern":"^[a-zA-Z0-9:_./-]+$"},"date":{"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]},"externalRef":{"type":["string","null"],"maxLength":160,"pattern":"^[^\\u0000-\\u001F\\u007F]+$"},"reason":{"type":"string","pattern":"^[a-z0-9-]{1,80}$"},"rules":{"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":500},"dimensions":{"type":"array","items":{"enum":["weekday","start_time","venue"]},"maxItems":3}},"required":["id","divisionId","reason"]},
    "finding": {"type":"object","additionalProperties":false,"properties":{"code":{"type":"string","pattern":"^[A-Za-z0-9_.-]{1,80}$"},"teamId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"recordId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"slotId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"rules":{"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":500},"dimensions":{"type":"array","items":{"enum":["weekday","start_time","venue"]},"maxItems":3},"level":{"enum":["must","prefer"]}},"required":["code"]},
    "gamesReview": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"games"},"assignments":{"type":"array","items":{"$ref":"#/definitions/game"},"maxItems":100000},"unplaced":{"type":"array","items":{"$ref":"#/definitions/absence"},"maxItems":100000},"byes":{"type":"array","items":{"$ref":"#/definitions/bye"},"maxItems":100000},"findings":{"type":"array","items":{"$ref":"#/definitions/finding"},"maxItems":100000}},"required":["kind","assignments","unplaced","byes","findings"]},
    "gamesState": {"type":"object","additionalProperties":false,"properties":{"assignments":{"type":"array","items":{"$ref":"#/definitions/historicalGame"},"maxItems":100000},"unplaced":{"type":"array","items":{"$ref":"#/definitions/absence"},"maxItems":100000},"byes":{"type":"array","items":{"$ref":"#/definitions/bye"},"maxItems":100000}},"required":["assignments","unplaced","byes"]},
    "gamesRun": {"type":"object","additionalProperties":false,"properties":{"entry":{"const":"run"},"scheduleKind":{"const":"games"},"stageRevision":{"type":"integer","minimum":0,"maximum":9007199254740991},"appliedRevision":{"anyOf":[{"type":"integer","minimum":0,"maximum":9007199254740991},{"type":"null"}]},"status":{"enum":["applied","superseded","staged"]},"ready":{"type":"boolean"},"review":{"$ref":"#/definitions/gamesReview"}},"required":["entry","scheduleKind","stageRevision","appliedRevision","status","ready","review"]},
    "gamesApply": {"type":"object","additionalProperties":false,"properties":{"seasonId":{"$ref":"#/definitions/id"},"runId":{"$ref":"#/definitions/id"},"kind":{"const":"games"},"before":{"$ref":"#/definitions/gamesState"},"after":{"$ref":"#/definitions/gamesState"}},"required":["seasonId","runId","kind","before","after"]},
    "practicesReview": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"practices"},"assignments":{"type":"array","items":{"$ref":"#/definitions/practice"},"maxItems":100000},"unplaced":{"type":"array","items":{"$ref":"#/definitions/absence"},"maxItems":100000},"byes":{"type":"array","items":{"$ref":"#/definitions/bye"},"maxItems":100000},"findings":{"type":"array","items":{"$ref":"#/definitions/finding"},"maxItems":100000},"asOf":{"$ref":"#/definitions/date"}},"required":["kind","assignments","unplaced","byes","findings"]},
    "practicesState": {"type":"object","additionalProperties":false,"properties":{"assignments":{"type":"array","items":{"$ref":"#/definitions/practice"},"maxItems":100000},"unplaced":{"type":"array","items":{"$ref":"#/definitions/absence"},"maxItems":100000},"byes":{"type":"array","items":{"$ref":"#/definitions/bye"},"maxItems":100000}},"required":["assignments","unplaced","byes"]},
    "practicesRun": {"type":"object","additionalProperties":false,"properties":{"entry":{"const":"run"},"scheduleKind":{"const":"practices"},"stageRevision":{"type":"integer","minimum":0,"maximum":9007199254740991},"appliedRevision":{"anyOf":[{"type":"integer","minimum":0,"maximum":9007199254740991},{"type":"null"}]},"status":{"enum":["applied","superseded","staged"]},"ready":{"type":"boolean"},"review":{"$ref":"#/definitions/practicesReview"}},"required":["entry","scheduleKind","stageRevision","appliedRevision","status","ready","review"]},
    "practicesApply": {"type":"object","additionalProperties":false,"properties":{"seasonId":{"$ref":"#/definitions/id"},"runId":{"$ref":"#/definitions/id"},"kind":{"const":"practices"},"before":{"$ref":"#/definitions/practicesState"},"after":{"$ref":"#/definitions/practicesState"}},"required":["seasonId","runId","kind","before","after"]},
    "exceptions": {"type":"object","additionalProperties":false,"properties":{"entry":{"const":"exceptions"},"scheduleKind":{"enum":["games","practices"]},"unplaced":{"type":"array","items":{"$ref":"#/definitions/absence"},"maxItems":100000},"byes":{"type":"array","items":{"$ref":"#/definitions/bye"},"maxItems":100000}},"required":["entry","scheduleKind","unplaced","byes"]},
    "schedule": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"schedule"},"season":{"$ref":"#/definitions/id"},"data":{"oneOf":[{"$ref":"#/definitions/gamesRun"},{"$ref":"#/definitions/practicesRun"},{"$ref":"#/definitions/exceptions"}]}},"required":["kind","season","data"]},
    "clockEvent": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"history"},"league":{"$ref":"#/definitions/id"},"actor":{"$ref":"#/definitions/id"},"revision":{"type":"integer","minimum":1,"maximum":9007199254740991},"occurred":{"$ref":"#/definitions/at"},"action":{"const":"saveSeasonSettings"},"changes":{"type":"object","additionalProperties":false,"properties":{"seasonId":{"$ref":"#/definitions/id"},"before":{"anyOf":[{"$ref":"#/definitions/clock"},{"type":"null"}]},"after":{"$ref":"#/definitions/clock"}},"required":["seasonId","before","after"]}},"required":["kind","league","actor","revision","occurred","action","changes"]},
    "stageEvent": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"history"},"league":{"$ref":"#/definitions/id"},"actor":{"$ref":"#/definitions/id"},"revision":{"type":"integer","minimum":1,"maximum":9007199254740991},"occurred":{"$ref":"#/definitions/at"},"action":{"const":"changeSchedule.stage"},"changes":{"type":"object","additionalProperties":false,"properties":{"seasonId":{"$ref":"#/definitions/id"},"kind":{"enum":["games","practices"]},"after":{"type":"object","additionalProperties":false,"properties":{"runId":{"$ref":"#/definitions/id"},"status":{"const":"staged"}},"required":["runId","status"]}},"required":["seasonId","kind","after"]}},"required":["kind","league","actor","revision","occurred","action","changes"]},
    "applyEvent": {"type":"object","additionalProperties":false,"properties":{"kind":{"const":"history"},"league":{"$ref":"#/definitions/id"},"actor":{"$ref":"#/definitions/id"},"revision":{"type":"integer","minimum":1,"maximum":9007199254740991},"occurred":{"$ref":"#/definitions/at"},"action":{"const":"changeSchedule.apply"},"changes":{"oneOf":[{"$ref":"#/definitions/gamesApply"},{"$ref":"#/definitions/practicesApply"}]}},"required":["kind","league","actor","revision","occurred","action","changes"]}
  }
}
$schema$::json,p)
$fn$;

CREATE FUNCTION public.desktop_check_schedule_frame(frame jsonb, schedule_kind text, season text, records jsonb)
RETURNS void LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE item jsonb; d text; t text; slot jsonb;
BEGIN
    FOR item IN SELECT value FROM jsonb_array_elements(coalesce(frame->'assignments','[]')) LOOP
        d=item->>'divisionId'; slot=records->(item->>'slotId');
        IF records->d->>'kind' IS DISTINCT FROM 'division' OR records->d->>'season' IS DISTINCT FROM season
            OR slot->>'kind' IS DISTINCT FROM 'facility' OR slot#>>'{data,kind}' IS DISTINCT FROM (CASE schedule_kind WHEN 'games' THEN 'gameSlot' ELSE 'practiceSlot' END)
            OR (slot->>'season' IS DISTINCT FROM season AND coalesce(slot#>>'{sharing,mode}','origin')<>'organization'
                AND NOT (coalesce(slot#>>'{sharing,mode}','origin')='selected' AND coalesce(slot#>'{sharing,seasonIds}','[]') ? season)) THEN
            RAISE EXCEPTION 'A scheduling review names a division or field slot outside its season.' USING ERRCODE='22023'; END IF;
        FOREACH t IN ARRAY (CASE WHEN schedule_kind='games' THEN ARRAY[item->>'homeTeamId',item->>'awayTeamId'] ELSE ARRAY[item->>'teamId'] END) LOOP
            IF records->t->>'kind' IS DISTINCT FROM 'team' OR records->t->>'division' IS DISTINCT FROM d THEN
                RAISE EXCEPTION 'A scheduling review names a team outside its division.' USING ERRCODE='22023'; END IF;
        END LOOP;
        IF (schedule_kind='games' AND (item->>'homeTeamId'=item->>'awayTeamId' OR (item->>'start')::timestamptz>=(item->>'end')::timestamptz))
            OR (schedule_kind='practices' AND item->>'firstDate'>item->>'lastDate') THEN
            RAISE EXCEPTION 'A scheduled assignment has inconsistent teams or dates.' USING ERRCODE='22023'; END IF;
    END LOOP;
    IF EXISTS(SELECT FROM jsonb_array_elements(coalesce(frame->'assignments','[]')) a GROUP BY a->>'id' HAVING count(*)>1) THEN
        RAISE EXCEPTION 'A scheduling review repeats a fixture.' USING ERRCODE='22023'; END IF;
    FOR item IN SELECT value FROM jsonb_array_elements(frame->'byes') LOOP
        d=item->>'divisionId'; t=item->>'teamId';
        IF schedule_kind<>'games' OR records->d->>'kind' IS DISTINCT FROM 'division' OR records->d->>'season' IS DISTINCT FROM season
          OR records->t->>'kind' IS DISTINCT FROM 'team' OR records->t->>'division' IS DISTINCT FROM d THEN
            RAISE EXCEPTION 'A bye must name a game team from this season.' USING ERRCODE='22023'; END IF;
    END LOOP;
    FOR item IN SELECT value FROM jsonb_array_elements(frame->'unplaced') LOOP
        d=item->>'divisionId';
        IF records->d->>'kind' IS DISTINCT FROM 'division' OR records->d->>'season' IS DISTINCT FROM season THEN
          RAISE EXCEPTION 'An unscheduled fixture names another season.' USING ERRCODE='22023'; END IF;
        FOREACH t IN ARRAY (CASE WHEN schedule_kind='games' THEN ARRAY[item->>'homeTeamId',item->>'awayTeamId'] ELSE ARRAY[item->>'teamId'] END) LOOP
          IF records->t->>'kind' IS DISTINCT FROM 'team' OR records->t->>'division' IS DISTINCT FROM d THEN
            RAISE EXCEPTION 'An unscheduled fixture names a team outside its division.' USING ERRCODE='22023'; END IF;
        END LOOP;
    END LOOP;
END;
$fn$;

CREATE FUNCTION public.desktop_transfer_schedule_reviews(p_org uuid,p_family uuid,p_records jsonb,p_write boolean)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE records jsonb; batch jsonb; entry record; p jsonb; d jsonb; c jsonb; reference jsonb; snap jsonb;
    season text; k text; actor uuid=auth.uid(); anchor bigint; mapped jsonb; n integer=0;
BEGIN
    IF actor IS NULL OR NOT public.is_org_admin(p_org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    IF p_family IS NULL OR p_write IS NULL OR jsonb_typeof(p_records) IS DISTINCT FROM 'array' OR jsonb_array_length(p_records)>100000 THEN
      RAISE EXCEPTION 'Review the complete scheduled league' USING ERRCODE='22023'; END IF;
    SELECT jsonb_object_agg(r->>'lineage',r->'content'),coalesce(jsonb_agg(r->'content') FILTER (WHERE public.desktop_schedule_review_kind(r->'content')
      AND r#>>'{content,action}' IS DISTINCT FROM 'changeSchedule.scoreGame'),'[]') INTO records,batch FROM jsonb_array_elements(p_records) r;
    IF records->p_family::text->>'kind' IS DISTINCT FROM 'league' OR NOT public.desktop_valid_schedule_review_batch(batch) THEN
      RAISE EXCEPTION 'A scheduling review contains unsupported fields or values.' USING ERRCODE='22023'; END IF;
    IF p_write THEN
      SELECT jsonb_object_agg(lineage::text,local_id::text) INTO mapped FROM public.desktop_record_lineages WHERE organization_id=p_org;
      SELECT initial_revision+(SELECT count(*) FROM public.desktop_change_commands WHERE organization_id=p_org) INTO STRICT anchor
        FROM public.desktop_league_lineages WHERE organization_id=p_org;
    END IF;
    FOR entry IN SELECT key,value FROM jsonb_each(records) WHERE public.desktop_schedule_review_kind(value) LOOP
        p=entry.value; d=p->'data'; c=p->'changes';
        season=coalesce(p->>'season',c->>'seasonId'); k=coalesce(d->>'scheduleKind',c->>'kind');
        IF records->season->>'kind' IS DISTINCT FROM 'season' OR records->season->>'league' IS DISTINCT FROM p_family::text
          OR (p->>'kind'='history' AND p->>'league' IS DISTINCT FROM p_family::text) THEN
          RAISE EXCEPTION 'A scheduling record belongs to another league or season.' USING ERRCODE='22023'; END IF;
        IF d->>'entry'='run' THEN
          IF (d->>'status'='applied')<>(d->'appliedRevision'<>'null') OR (d->>'appliedRevision')::bigint<=(d->>'stageRevision')::bigint
            OR ((d->>'ready')::boolean AND d->>'status'<>'staged') THEN
            RAISE EXCEPTION 'A saved review has inconsistent status or revision numbers.' USING ERRCODE='22023'; END IF;
          PERFORM public.desktop_check_schedule_frame(d->'review',k,season,records);
        ELSIF d->>'entry'='exceptions' THEN
          IF public.desktop_schedule_related_key(season::uuid,k)<>entry.key::uuid THEN
            RAISE EXCEPTION 'The season and schedule type must match the byes and unplaced fixtures.' USING ERRCODE='22023'; END IF;
          PERFORM public.desktop_check_schedule_frame(d,k,season,records);
          PERFORM public.desktop_transfer_tbd(p_org,(mapped->>season)::uuid,d,mapped,p_write);
        ELSIF p->>'action'='saveSeasonSettings' THEN
          FOR snap IN SELECT x FROM (VALUES(c->'before'),(c->'after')) v(x) WHERE x<>'null' LOOP
            IF NOT EXISTS(SELECT FROM pg_timezone_names WHERE name=snap->>'timeZone') OR (snap->>'startDate' IS NULL)<>(snap->>'endDate' IS NULL)
              OR snap->>'startDate'>snap->>'endDate' THEN RAISE EXCEPTION 'The season history needs its original time zone and dates.' USING ERRCODE='22023'; END IF;
          END LOOP;
        ELSIF p->>'action'='changeSchedule.scoreGame' THEN
          reference=records->(c->>'id');
          IF NOT public.desktop_valid_game_record(p,p_family) OR reference->>'season' IS DISTINCT FROM season
            OR reference#>>'{data,entry}' IS DISTINCT FROM 'game' THEN RAISE EXCEPTION 'The score history names a different game or season.' USING ERRCODE='22023'; END IF;
        ELSE
          reference=records->coalesce(c->>'runId',c#>>'{after,runId}');
          IF reference->>'season' IS DISTINCT FROM season OR reference#>>'{data,entry}' IS DISTINCT FROM 'run'
            OR reference#>>'{data,scheduleKind}' IS DISTINCT FROM k THEN
            RAISE EXCEPTION 'The schedule history must identify its original review in this season.' USING ERRCODE='22023'; END IF;
          IF p->>'action'='changeSchedule.apply' THEN
            IF reference#>>'{data,status}'<>'applied' OR reference#>'{data,appliedRevision}' IS DISTINCT FROM p->'revision' THEN
              RAISE EXCEPTION 'The applied review does not match its original history.' USING ERRCODE='22023'; END IF;
            PERFORM public.desktop_check_schedule_frame(c->'before',k,season,records);
            PERFORM public.desktop_check_schedule_frame(c->'after',k,season,records);
          ELSIF reference#>'{data,stageRevision}' IS DISTINCT FROM p->'revision' THEN
            RAISE EXCEPTION 'The staged review does not match its original revision.' USING ERRCODE='22023'; END IF;
        END IF;
        IF p_write THEN
          IF p->>'kind'='history' THEN INSERT INTO public.desktop_imported_history(organization_id,id,content,accepted_by) VALUES(p_org,entry.key::uuid,p,actor);
          ELSE INSERT INTO public.desktop_schedule_reviews(organization_id,id,content,accepted_by,accepted_revision) VALUES(p_org,entry.key::uuid,p,actor,anchor); END IF;
        END IF;
        n=n+1;
    END LOOP;
    RETURN n;
END;
$fn$;
REVOKE ALL ON FUNCTION public.desktop_schedule_review_kind(jsonb),public.desktop_valid_schedule_review_batch(jsonb),
    public.desktop_check_schedule_frame(jsonb,text,text,jsonb),public.desktop_transfer_schedule_reviews(uuid,uuid,jsonb,boolean)
    FROM PUBLIC,anon,authenticated,service_role;
