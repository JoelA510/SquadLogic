DO $smoke$
BEGIN
    IF (SELECT count(*) FROM pg_trigger WHERE tgfoid='public.capture_league_record_version()'::regprocedure
        AND tgenabled='O' AND NOT tgisinternal) <> 7 THEN
        RAISE EXCEPTION 'The seven fixture and roster history sources are required';
    END IF;
    IF (SELECT count(*) FROM pg_class WHERE oid IN ('public.league_record_versions'::regclass,
        'public.league_revision_counters'::regclass) AND relrowsecurity) <> 2 THEN
        RAISE EXCEPTION 'Organization history requires row-level security';
    END IF;
END;
$smoke$;
