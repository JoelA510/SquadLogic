-- Check the exact roster writer CI applied. The pgTAP team_persistence_rpc suite checks its writes.
DO $smoke$
BEGIN
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc
         WHERE oid = to_regprocedure('public.persist_team_schedule(jsonb,jsonb,jsonb)'))
        IS DISTINCT FROM '6f1719cdb57b3a1842e8239a2cdc25e9' THEN
        RAISE EXCEPTION 'The roster writer for preserved team names is missing or has drifted';
    END IF;
END
$smoke$;
