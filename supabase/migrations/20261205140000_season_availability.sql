-- Hosted slots created before seasonal sharing remain available organization-wide.
-- A portable league retains its origin season even when its availability is shared.
CREATE TABLE public.availability_scopes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    origin_season_id uuid NOT NULL,
    mode text NOT NULL CHECK (mode IN ('origin','selected','organization')),
    UNIQUE (id,organization_id),
    FOREIGN KEY (origin_season_id,organization_id) REFERENCES public.season_settings(id,organization_id)
      DEFERRABLE INITIALLY DEFERRED
);
CREATE TABLE public.availability_scope_seasons (
    scope_id uuid NOT NULL, organization_id uuid NOT NULL, season_id uuid NOT NULL,
    PRIMARY KEY (scope_id,season_id),
    FOREIGN KEY (scope_id,organization_id) REFERENCES public.availability_scopes(id,organization_id) ON DELETE CASCADE,
    FOREIGN KEY (season_id,organization_id) REFERENCES public.season_settings(id,organization_id) ON DELETE CASCADE
);
ALTER TABLE public.availability_scopes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.availability_scope_seasons ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.availability_scopes,public.availability_scope_seasons FROM PUBLIC,anon,authenticated,service_role;
DO $ddl$
DECLARE rel text;
BEGIN
 FOREACH rel IN ARRAY ARRAY['practice_slots','game_slots','field_blackouts'] LOOP
   EXECUTE format('ALTER TABLE public.%I ADD COLUMN availability_scope_id uuid,
       ADD FOREIGN KEY (availability_scope_id,organization_id) REFERENCES public.availability_scopes(id,organization_id)',rel);
   EXECUTE format('CREATE INDEX %I ON public.%I(availability_scope_id,organization_id) WHERE availability_scope_id IS NOT NULL',rel||'_availability_scope',rel);
 END LOOP;
END $ddl$;
ALTER TABLE public.field_subunits ADD CONSTRAINT field_subunits_scoped_ground UNIQUE(id,organization_id,field_id);
ALTER TABLE public.game_slots ADD COLUMN field_subunit_id uuid,
    ADD FOREIGN KEY (field_subunit_id,organization_id,field_id) REFERENCES public.field_subunits(id,organization_id,field_id);
-- An imported lighting request can belong to a season that shares another season's slot.
-- Existing organization-wide lighting keeps its historical interpretation.
ALTER TABLE public.practice_lighting_overrides ADD COLUMN origin_season_id uuid,
    ADD FOREIGN KEY (origin_season_id,organization_id) REFERENCES public.season_settings(id,organization_id);
CREATE INDEX lighting_origin_season ON public.practice_lighting_overrides(organization_id,origin_season_id)
    WHERE origin_season_id IS NOT NULL;
CREATE INDEX game_slots_subunit ON public.game_slots(field_subunit_id) WHERE field_subunit_id IS NOT NULL;

CREATE FUNCTION public.availability_scope_allows(p_org uuid,p_scope uuid,p_season uuid,p_reserved boolean,p_first date,p_last date,p_civil boolean)
RETURNS boolean LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $body$
 SELECT p_scope IS NULL OR EXISTS (SELECT FROM public.availability_scopes s
   JOIN public.season_settings a ON a.id=s.origin_season_id AND a.organization_id=s.organization_id
   JOIN public.season_settings b ON b.id=p_season AND b.organization_id=s.organization_id
   WHERE s.id=p_scope AND s.organization_id=p_org AND (s.origin_season_id=p_season OR (NOT p_reserved
     AND num_nonnulls(a.season_start,a.season_end,a.timezone,b.season_start,b.season_end,b.timezone)=6
     AND (NOT p_civil OR a.timezone=b.timezone) AND (p_first IS NULL OR p_first<=b.season_end)
     AND (p_last IS NULL OR p_last>=b.season_start)
     AND (s.mode='organization' OR (s.mode='selected' AND EXISTS (SELECT FROM public.availability_scope_seasons m
       WHERE m.scope_id=s.id AND m.organization_id=s.organization_id AND m.season_id=p_season))))));
$body$;
REVOKE ALL ON FUNCTION public.availability_scope_allows(uuid,uuid,uuid,boolean,date,date,boolean) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.get_season_availability_exclusions(p_organization_id uuid,p_season_settings_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $body$
DECLARE result jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_org_member(p_organization_id) THEN
   RAISE EXCEPTION 'Organization membership required' USING ERRCODE='42501'; END IF;
 IF NOT EXISTS(SELECT FROM public.season_settings WHERE id=p_season_settings_id AND organization_id=p_organization_id) THEN
   RAISE EXCEPTION 'Choose a season in this organization' USING ERRCODE='22023'; END IF;
 SELECT jsonb_build_object(
   'practiceSlots',ARRAY(SELECT id FROM public.practice_slots WHERE organization_id=p_organization_id AND availability_scope_id IS NOT NULL AND
      NOT public.availability_scope_allows(p_organization_id,availability_scope_id,p_season_settings_id,division_id IS NOT NULL,valid_from,valid_until,true) ORDER BY id),
   'gameSlots',ARRAY(SELECT id FROM public.game_slots WHERE organization_id=p_organization_id AND availability_scope_id IS NOT NULL AND
      NOT public.availability_scope_allows(p_organization_id,availability_scope_id,p_season_settings_id,division_id IS NOT NULL,slot_date,slot_date,true) ORDER BY id),
   'blackouts',ARRAY(SELECT id FROM public.field_blackouts WHERE organization_id=p_organization_id AND availability_scope_id IS NOT NULL AND
      NOT public.availability_scope_allows(p_organization_id,availability_scope_id,p_season_settings_id,false,blackout_from,blackout_until,start_minutes IS NOT NULL) ORDER BY id)
 ) INTO result;
 RETURN result;
END $body$;
REVOKE ALL ON FUNCTION public.get_season_availability_exclusions(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.get_season_availability_exclusions(uuid,uuid) TO authenticated;

-- Every booking writer, including imports and manual moves, goes through these
-- relations. A stale preview cannot place a team in another season's slot.
CREATE FUNCTION public.check_fixture_availability_season() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $body$
DECLARE season uuid; slots uuid[]; incompatible boolean;
BEGIN
 -- Serialize the eligibility check with changes to the same organization's sharing.
 IF NOT pg_try_advisory_xact_lock_shared(hashtextextended('fixture-availability:'||NEW.organization_id::text,0)) THEN
   RAISE EXCEPTION 'Field availability is being updated. Refresh the schedule and try again.' USING ERRCODE='40001';
 END IF;
 IF TG_TABLE_NAME='game_assignments' THEN
   season=NEW.season_settings_id;
   SELECT EXISTS(SELECT FROM public.game_slots s WHERE s.organization_id=NEW.organization_id
     AND s.id IN (NEW.game_slot_id,NEW.slot_id) AND NOT public.availability_scope_allows(NEW.organization_id,s.availability_scope_id,season,s.division_id IS NOT NULL,s.slot_date,s.slot_date,true))
     INTO incompatible;
 ELSE
   IF TG_TABLE_NAME='practice_lighting_overrides' THEN
     IF NEW.status NOT IN ('requested','approved') THEN RETURN NEW; END IF;
     IF NEW.origin_season_id IS NULL THEN
       SELECT coalesce(d.season_settings_id,a.origin_season_id) INTO NEW.origin_season_id
       FROM public.practice_slots s LEFT JOIN public.divisions d ON d.id=s.division_id AND d.organization_id=s.organization_id
       LEFT JOIN public.availability_scopes a ON a.id=s.availability_scope_id AND a.organization_id=s.organization_id
       WHERE s.id=NEW.practice_slot_id AND s.organization_id=NEW.organization_id;
     END IF;
     season=NEW.origin_season_id; slots=ARRAY[NEW.practice_slot_id];
   ELSIF TG_TABLE_NAME='practice_exceptions' THEN
     -- Withdrawing a dated exception removes a reservation.
     IF NEW.withdrawn_at IS NOT NULL THEN RETURN NEW; END IF;
     season=NEW.season_settings_id; slots=ARRAY[NEW.practice_slot_id];
     IF NEW.cause_kind='blackout' AND EXISTS(SELECT FROM public.field_blackouts b WHERE b.organization_id=NEW.organization_id AND b.id=NEW.cause_id
        AND NOT public.availability_scope_allows(NEW.organization_id,b.availability_scope_id,season,false,b.blackout_from,b.blackout_until,b.start_minutes IS NOT NULL)) THEN
       RAISE EXCEPTION 'This field closure applies to a different season.' USING ERRCODE='23514'; END IF;
   ELSE
     SELECT d.season_settings_id INTO season FROM public.teams t JOIN public.divisions d ON d.id=t.division_id AND d.organization_id=t.organization_id
       WHERE t.id=NEW.team_id AND t.organization_id=NEW.organization_id;
     slots=ARRAY[NEW.practice_slot_id,NEW.slot_id];
   END IF;
   SELECT EXISTS(SELECT FROM public.practice_slots s WHERE s.organization_id=NEW.organization_id AND s.id=ANY(slots)
     AND NOT public.availability_scope_allows(NEW.organization_id,s.availability_scope_id,season,s.division_id IS NOT NULL,s.valid_from,s.valid_until,true)) INTO incompatible;
 END IF;
 IF incompatible THEN RAISE EXCEPTION 'This time slot is unavailable in the selected season. Choose another slot.' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $body$;
REVOKE ALL ON FUNCTION public.check_fixture_availability_season() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER zz_check_game_season_scope BEFORE INSERT OR UPDATE OF game_slot_id,slot_id,season_settings_id,organization_id
 ON public.game_assignments FOR EACH ROW EXECUTE FUNCTION public.check_fixture_availability_season();
CREATE TRIGGER zz_check_practice_season_scope BEFORE INSERT OR UPDATE OF practice_slot_id,slot_id,team_id,organization_id
 ON public.practice_assignments FOR EACH ROW EXECUTE FUNCTION public.check_fixture_availability_season();
CREATE TRIGGER zz_check_lighting_season_scope BEFORE INSERT OR UPDATE OF practice_slot_id,origin_season_id,organization_id,status
 ON public.practice_lighting_overrides FOR EACH ROW EXECUTE FUNCTION public.check_fixture_availability_season();
CREATE TRIGGER zz_check_dated_practice_scope BEFORE INSERT OR UPDATE OF practice_slot_id,season_settings_id,organization_id,cause_kind,cause_id,withdrawn_at
 ON public.practice_exceptions FOR EACH ROW EXECUTE FUNCTION public.check_fixture_availability_season();

-- Sharing edits may replace several grants in one transaction. Inspect their final
-- state, including bookings that committed while the administrator was reviewing.
CREATE FUNCTION public.check_existing_scoped_bookings() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE org uuid;
BEGIN
 org = CASE WHEN TG_OP='DELETE' THEN OLD.organization_id ELSE NEW.organization_id END;
 -- Two administrators can each book and change sharing in the same transaction.
 -- Refuse an overlapping commit promptly so neither waits to upgrade a shared lock.
 IF NOT pg_try_advisory_xact_lock(hashtextextended('fixture-availability:'||org::text,0)) THEN
   RAISE EXCEPTION 'Another administrator is booking or sharing this availability. Refresh and try again.' USING ERRCODE='40001';
 END IF;
 IF EXISTS (
   SELECT FROM public.game_assignments g
     JOIN public.game_slots s ON s.organization_id=g.organization_id AND s.id IN (g.game_slot_id,g.slot_id)
     WHERE g.organization_id=org AND s.availability_scope_id IS NOT NULL
       AND NOT public.availability_scope_allows(org,s.availability_scope_id,g.season_settings_id,s.division_id IS NOT NULL,s.slot_date,s.slot_date,true)
 ) OR EXISTS (
   SELECT FROM public.practice_assignments p JOIN public.teams t ON t.organization_id=p.organization_id AND t.id=p.team_id
     JOIN public.divisions d ON d.organization_id=t.organization_id AND d.id=t.division_id
     JOIN public.practice_slots s ON s.organization_id=p.organization_id AND s.id IN (p.practice_slot_id,p.slot_id)
     WHERE p.organization_id=org AND s.availability_scope_id IS NOT NULL
       AND NOT public.availability_scope_allows(org,s.availability_scope_id,d.season_settings_id,s.division_id IS NOT NULL,s.valid_from,s.valid_until,true)
 ) OR EXISTS (
   SELECT FROM public.practice_exceptions e JOIN public.practice_slots s ON s.organization_id=e.organization_id AND s.id=e.practice_slot_id
     WHERE e.organization_id=org AND e.withdrawn_at IS NULL AND s.availability_scope_id IS NOT NULL
       AND NOT public.availability_scope_allows(org,s.availability_scope_id,e.season_settings_id,s.division_id IS NOT NULL,s.valid_from,s.valid_until,true)
 ) OR EXISTS (
   SELECT FROM public.practice_lighting_overrides o JOIN public.practice_slots s ON s.organization_id=o.organization_id AND s.id=o.practice_slot_id
     WHERE o.organization_id=org AND o.status IN ('requested','approved') AND s.availability_scope_id IS NOT NULL AND (
       (o.origin_season_id IS NOT NULL AND NOT public.availability_scope_allows(org,s.availability_scope_id,o.origin_season_id,s.division_id IS NOT NULL,s.valid_from,s.valid_until,true))
       OR (o.origin_season_id IS NULL AND EXISTS(SELECT FROM public.season_settings season WHERE season.organization_id=org
         AND season.season_start IS NOT NULL AND season.season_end IS NOT NULL AND season.season_start<=season.season_end
         AND o."window" && daterange(season.season_start,season.season_end,'[]')
         AND NOT public.availability_scope_allows(org,s.availability_scope_id,season.id,s.division_id IS NOT NULL,s.valid_from,s.valid_until,true))))
 ) OR EXISTS (
   SELECT FROM public.practice_exceptions e JOIN public.field_blackouts b ON b.organization_id=e.organization_id AND b.id=e.cause_id
     WHERE e.organization_id=org AND e.withdrawn_at IS NULL AND e.cause_kind='blackout' AND b.availability_scope_id IS NOT NULL
       AND NOT public.availability_scope_allows(org,b.availability_scope_id,e.season_settings_id,false,b.blackout_from,b.blackout_until,b.start_minutes IS NOT NULL)
 ) THEN
   RAISE EXCEPTION 'A saved game or practice still uses this availability. Move that booking before changing its season access.' USING ERRCODE='23514';
 END IF;
 RETURN NULL;
END
$function$;
REVOKE ALL ON FUNCTION public.check_existing_scoped_bookings() FROM PUBLIC,anon,authenticated,service_role;
CREATE CONSTRAINT TRIGGER retain_scoped_game_bookings AFTER UPDATE OF availability_scope_id,division_id,slot_date
 ON public.game_slots DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.availability_scope_id IS NOT NULL)
 EXECUTE FUNCTION public.check_existing_scoped_bookings();
CREATE CONSTRAINT TRIGGER retain_scoped_practice_bookings AFTER UPDATE OF availability_scope_id,division_id,valid_from,valid_until
 ON public.practice_slots DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.availability_scope_id IS NOT NULL)
 EXECUTE FUNCTION public.check_existing_scoped_bookings();
CREATE CONSTRAINT TRIGGER retain_scoped_blackout_bookings AFTER UPDATE OF availability_scope_id,blackout_from,blackout_until,start_minutes
 ON public.field_blackouts DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.availability_scope_id IS NOT NULL)
 EXECUTE FUNCTION public.check_existing_scoped_bookings();
CREATE CONSTRAINT TRIGGER retain_season_bookings AFTER UPDATE OF season_start,season_end,timezone ON public.season_settings
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_existing_scoped_bookings();
CREATE CONSTRAINT TRIGGER retain_sharing_bookings AFTER UPDATE OF mode,origin_season_id ON public.availability_scopes
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_existing_scoped_bookings();
CREATE CONSTRAINT TRIGGER retain_selected_bookings AFTER UPDATE OR DELETE ON public.availability_scope_seasons
 DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_existing_scoped_bookings();

-- Games and their assigned slots now participate in section retirement and import rollback.
DO $estate$
DECLARE target regprocedure='public.field_bookings(uuid,uuid,date,text)'::regprocedure; body text;
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'a9dd763364ca22805eb9ac61467440bc' THEN
    RAISE EXCEPTION 'Unexpected field_bookings body before adding game sections'; END IF;
  body=pg_get_functiondef(target);
  body=replace(body,$old$gs.field_id, NULL)$old$,$new$gs.field_id, gs.field_subunit_id)$new$);
  body=replace(body,$old$           true,
           gs.field_id$old$,$new$           p_scope <> 'subunit',
           gs.field_id$new$);
  body=replace(body,$old$           EXISTS (SELECT 1 FROM public.game_slots s$old$,$new$           p_scope <> 'subunit' AND EXISTS (SELECT 1 FROM public.game_slots s$new$);
  body=replace(body,$old$    -- **The one arm that a sub-surface scope can reach directly.**
    -- `practice_slots.field_subunit_id` is the only column in the schema that
    -- names a sub-surface, so it is the only arm passing a non-NULL fifth
    -- argument. At field and location scope it is judged by its `field_id`
    -- exactly as before -- a slot scoped to a HALF pitch still carries the
    -- parent's field_id, which is NOT NULL.
$old$,$new$    -- A practice slot can name a section of its parent field.
$new$);
  body=replace(body,$old$s.id IN (ga.game_slot_id, ga.slot_id)
                      AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, NULL)$old$,$new$s.id IN (ga.game_slot_id, ga.slot_id)
                      AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, s.field_subunit_id)$new$);
  body=replace(body,$old$s.id IN (ga.game_slot_id, ga.slot_id)
                         AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, NULL)$old$,$new$s.id IN (ga.game_slot_id, ga.slot_id)
                         AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, s.field_subunit_id)$new$);
  EXECUTE body;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'26e74ca73a38983c617eb0eb3f895d25' THEN
    RAISE EXCEPTION 'Incomplete field_bookings replacement'; END IF;
END $estate$;

DO $estate$
DECLARE target regprocedure='public.rollback_field_import_job(uuid)'::regprocedure; body text;
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'35bda37f9deb3e41bd2cf2cc9c554498' THEN
    RAISE EXCEPTION 'Unexpected rollback_field_import_job body before adding game sections'; END IF;
  body=pg_get_functiondef(target);
  body=replace(body,$old$                -- **A COMPLETE cut, not a narrower guard.** The cascade closure
                -- from `field_subunits` is `practice_slots` and, through it
                -- only, `practice_assignments`; there is no
                -- `game_slots.field_subunit_id` and no
                -- `practice_assignments.field_subunit_id`. So nothing
                -- downstream can be destroyed without a practice slot on this
                -- subunit existing, and that is what this refuses on.
                -- `docs/sql/20260909000000_smoke.sql` section 2 re-derives the
                -- closure every run, so the day a second edge appears this
                -- argument fails loudly instead of going quietly stale.
                IF EXISTS (
                    SELECT 1 FROM public.practice_slots ps
                    WHERE ps.organization_id = v_job.organization_id
                      AND ps.field_subunit_id = v_record.target_id
                )$old$,$new$                -- Either slot type can book a section. Report the refusal against
                -- the import row so the administrator can resolve it and retry.
                IF EXISTS (SELECT 1 FROM public.field_bookings(
                    v_job.organization_id, v_record.target_id, NULL, 'subunit'))$new$);
  EXECUTE body;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'37c5713be9bb27b28e5e2ad65bea9d1f' THEN
    RAISE EXCEPTION 'Incomplete rollback_field_import_job replacement'; END IF;
END $estate$;
