DO $smoke$ BEGIN
    IF NOT has_function_privilege('authenticated','public.apply_league_record_restore(uuid,bigint,text,bigint,uuid)','EXECUTE')
        OR has_function_privilege('anon','public.apply_league_record_restore(uuid,bigint,text,bigint,uuid)','EXECUTE')
        OR has_table_privilege('authenticated','public.league_restore_receipts','UPDATE') THEN
        RAISE EXCEPTION 'The reviewed restore requires the signed-in RPC boundary';
    END IF;
END $smoke$;
