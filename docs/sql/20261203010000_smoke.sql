DO $smoke$
BEGIN
    IF (SELECT count(*) FROM pg_trigger WHERE tgfoid='public.capture_league_record_version()'::regprocedure
        AND tgenabled='O' AND NOT tgisinternal) <> 7 THEN
        RAISE EXCEPTION 'The seven fixture and roster history sources are required';
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.league_record_versions'::regclass)
       OR NOT (SELECT reloptions @> ARRAY['security_invoker=true'] FROM pg_class WHERE oid='public.league_revision_counters'::regclass) THEN
        RAISE EXCEPTION 'Organization history requires row-level security';
    END IF;
END;
$smoke$;
