BEGIN;
LOCK TABLE public.practice_slots,public.game_slots,public.field_blackouts,public.practice_lighting_overrides,public.availability_scopes,public.availability_scope_seasons IN SHARE MODE;
DO $check$
BEGIN
 IF EXISTS(SELECT FROM public.practice_lighting_overrides WHERE origin_season_id IS NOT NULL) OR EXISTS(SELECT FROM public.availability_scopes) OR EXISTS(SELECT FROM public.game_slots WHERE field_subunit_id IS NOT NULL) THEN
   RAISE EXCEPTION 'Export and review the saved season limits and game field sections before reverting.'; END IF;
END $check$;
DO $estate$
DECLARE target regprocedure='public.field_bookings(uuid,uuid,date,text)'::regprocedure; body text;
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'26e74ca73a38983c617eb0eb3f895d25' THEN
    RAISE EXCEPTION 'Unexpected field_bookings body before removing game sections'; END IF;
  body=pg_get_functiondef(target);
  body=replace(body,$old$s.id IN (ga.game_slot_id, ga.slot_id)
                         AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, s.field_subunit_id)$old$,$new$s.id IN (ga.game_slot_id, ga.slot_id)
                         AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, NULL)$new$);
  body=replace(body,$old$s.id IN (ga.game_slot_id, ga.slot_id)
                      AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, s.field_subunit_id)$old$,$new$s.id IN (ga.game_slot_id, ga.slot_id)
                      AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, NULL)$new$);
  body=replace(body,$old$    -- A practice slot can name a section of its parent field.
$old$,$new$    -- **The one arm that a sub-surface scope can reach directly.**
    -- `practice_slots.field_subunit_id` is the only column in the schema that
    -- names a sub-surface, so it is the only arm passing a non-NULL fifth
    -- argument. At field and location scope it is judged by its `field_id`
    -- exactly as before -- a slot scoped to a HALF pitch still carries the
    -- parent's field_id, which is NOT NULL.
$new$);
  body=replace(body,$old$           p_scope <> 'subunit' AND EXISTS (SELECT 1 FROM public.game_slots s$old$,$new$           EXISTS (SELECT 1 FROM public.game_slots s$new$);
  body=replace(body,$old$           p_scope <> 'subunit',
           gs.field_id$old$,$new$           true,
           gs.field_id$new$);
  body=replace(body,$old$gs.field_id, gs.field_subunit_id)$old$,$new$gs.field_id, NULL)$new$);
  EXECUTE body;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'a9dd763364ca22805eb9ac61467440bc' THEN
    RAISE EXCEPTION 'Incomplete field_bookings replacement'; END IF;
END $estate$;

DO $estate$
DECLARE target regprocedure='public.rollback_field_import_job(uuid)'::regprocedure; body text;
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'37c5713be9bb27b28e5e2ad65bea9d1f' THEN
    RAISE EXCEPTION 'Unexpected rollback_field_import_job body before removing game sections'; END IF;
  body=pg_get_functiondef(target);
  body=replace(body,$old$                -- Either slot type can book a section. Report the refusal against
                -- the import row so the administrator can resolve it and retry.
                IF EXISTS (SELECT 1 FROM public.field_bookings(
                    v_job.organization_id, v_record.target_id, NULL, 'subunit'))$old$,$new$                -- **A COMPLETE cut, not a narrower guard.** The cascade closure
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
                )$new$);
  EXECUTE body;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target)<>'35bda37f9deb3e41bd2cf2cc9c554498' THEN
    RAISE EXCEPTION 'Incomplete rollback_field_import_job replacement'; END IF;
END $estate$;

DROP TRIGGER zz_check_lighting_season_scope ON public.practice_lighting_overrides;
ALTER TABLE public.practice_lighting_overrides DROP COLUMN origin_season_id;
DROP TRIGGER zz_check_game_season_scope ON public.game_assignments;
DROP TRIGGER retain_scoped_game_bookings ON public.game_slots;
DROP TRIGGER retain_scoped_practice_bookings ON public.practice_slots;
DROP TRIGGER retain_scoped_blackout_bookings ON public.field_blackouts;
DROP TRIGGER retain_season_bookings ON public.season_settings;
DROP TRIGGER retain_sharing_bookings ON public.availability_scopes;
DROP TRIGGER retain_selected_bookings ON public.availability_scope_seasons;
DROP FUNCTION public.check_existing_scoped_bookings();
DROP TRIGGER zz_check_practice_season_scope ON public.practice_assignments;
DROP TRIGGER zz_check_dated_practice_scope ON public.practice_exceptions;
DROP FUNCTION public.check_fixture_availability_season(),public.get_season_availability_exclusions(uuid,uuid),public.availability_scope_allows(uuid,uuid,uuid,boolean,date,date,boolean);
ALTER TABLE public.practice_slots DROP COLUMN availability_scope_id;
ALTER TABLE public.game_slots DROP COLUMN availability_scope_id,DROP COLUMN field_subunit_id;
ALTER TABLE public.field_blackouts DROP COLUMN availability_scope_id;
ALTER TABLE public.field_subunits DROP CONSTRAINT field_subunits_scoped_ground;
DROP TABLE public.availability_scope_seasons, public.availability_scopes;
COMMIT;
