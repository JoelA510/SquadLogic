DO $smoke$ BEGIN
 IF NOT has_function_privilege('authenticated','public.desktop_begin_organization_snapshot(uuid)','EXECUTE')
  OR has_function_privilege('anon','public.desktop_read_organization_snapshot(uuid,uuid,uuid,integer)','EXECUTE')
  OR has_function_privilege('authenticated','public.desktop_core_projection(uuid,uuid)','EXECUTE')
  OR has_table_privilege('authenticated','public.desktop_league_snapshot_records','SELECT')
  OR has_table_privilege('authenticated','public.desktop_imported_operations','SELECT,INSERT,UPDATE,DELETE')
  OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_imported_operations'::regclass)
  OR EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public'
      AND c.relname IN ('desktop_league_lineages','desktop_change_commands','desktop_practice_locks','desktop_game_transfer_runs','desktop_game_transfer_clocks','desktop_record_lineages','desktop_record_editors','desktop_league_snapshots','desktop_league_snapshot_records')
      AND NOT c.relrowsecurity) THEN RAISE EXCEPTION 'Frozen downloads must require a signed-in scoped reader'; END IF;
END $smoke$;
