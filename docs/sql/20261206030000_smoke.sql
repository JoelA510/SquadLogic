DO $check$ BEGIN
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.rollback_game_import_job(uuid)'::regprocedure) IS DISTINCT FROM 'b1ed6c6ae7ad6f878ad7c6163a24ab0d' THEN
        RAISE EXCEPTION 'Transferred game and roster history guards are missing';
    END IF;
END $check$;
