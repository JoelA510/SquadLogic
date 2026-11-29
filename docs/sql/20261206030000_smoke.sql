DO $check$ BEGIN
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.rollback_game_import_job(uuid)'::regprocedure) IS DISTINCT FROM (CASE WHEN to_regclass('public.desktop_hosted_run_origins') IS NULL THEN 'b1ed6c6ae7ad6f878ad7c6163a24ab0d' ELSE 'a3fcb0151025d96f11c4c8a7b9dd2ea5' END) THEN
        RAISE EXCEPTION 'Transferred game and roster history guards are missing';
    END IF;
END $check$;
