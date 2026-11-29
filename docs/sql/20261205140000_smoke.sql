DO $check$
BEGIN
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.availability_scopes'::regclass)
    OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.availability_scope_seasons'::regclass)
    OR has_table_privilege('authenticated','public.availability_scopes','INSERT,UPDATE,DELETE')
    OR has_function_privilege('anon','public.get_season_availability_exclusions(uuid,uuid)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.get_season_availability_exclusions(uuid,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Expected private scope metadata and a member-scoped availability reader.'; END IF;
 IF (SELECT count(*) FROM pg_trigger WHERE tgfoid='public.check_fixture_availability_season()'::regprocedure AND tgenabled='O')<>4 THEN
    RAISE EXCEPTION 'The game, practice, dated-practice and lighting checks must all be active.'; END IF;
 IF (SELECT count(*) FROM pg_trigger WHERE tgfoid='public.check_existing_scoped_bookings()'::regprocedure AND tgenabled='O' AND tgdeferrable)<>6 THEN
    RAISE EXCEPTION 'All sharing, calendar and availability changes must protect saved bookings.'; END IF;
END $check$;
