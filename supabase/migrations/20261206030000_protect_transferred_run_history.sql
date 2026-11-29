-- Preserve a reviewed schedule or roster receipt if a later game import is undone.
DO $migration$
DECLARE target regprocedure='public.rollback_game_import_job(uuid)'::regprocedure;
BEGIN
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '220ed4c1f6587ff66f5091464a15e0d2' THEN
        RAISE EXCEPTION 'Unexpected game import rollback definition';
    END IF;
    EXECUTE replace(pg_get_functiondef(target),$before$AND NOT EXISTS (SELECT 1 FROM public.evaluation_runs er WHERE er.scheduler_run_id = sr.id)$before$,$after$AND NOT EXISTS (SELECT 1 FROM public.desktop_game_transfer_runs imported WHERE imported.run_id = sr.id)
       AND NOT EXISTS (SELECT 1 FROM public.desktop_imported_roster_runs roster WHERE roster.run_id = sr.id)
       AND NOT EXISTS (SELECT 1 FROM public.evaluation_runs er WHERE er.scheduler_run_id = sr.id)$after$);
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'b1ed6c6ae7ad6f878ad7c6163a24ab0d' THEN
        RAISE EXCEPTION 'Game import rollback did not update both scheduling-run checks';
    END IF;
END;
$migration$;
