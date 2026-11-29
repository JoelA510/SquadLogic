-- Export established cross-deployment identity mappings before withdrawing this protocol.
BEGIN;
LOCK TABLE public.desktop_record_lineages,public.desktop_imported_history,public.desktop_imported_operations,
    public.desktop_season_origins,public.desktop_availability_origins,public.desktop_change_commands,
    public.desktop_game_transfer_runs,public.desktop_game_transfer_clocks,public.desktop_practice_locks IN SHARE MODE;
DO $guard$ BEGIN
 IF EXISTS (SELECT FROM public.desktop_game_transfer_runs) OR EXISTS(SELECT FROM public.desktop_game_transfer_clocks)
    OR EXISTS(SELECT FROM public.desktop_practice_locks)
    OR EXISTS (SELECT FROM public.desktop_record_lineages) OR EXISTS (SELECT FROM public.desktop_change_commands)
    OR EXISTS (SELECT FROM public.desktop_imported_history) OR EXISTS (SELECT FROM public.desktop_imported_operations)
    OR EXISTS (SELECT FROM public.desktop_season_origins) OR EXISTS (SELECT FROM public.desktop_availability_origins) THEN
    RAISE EXCEPTION 'Preserve the transferred league identities, season selections and original records before reverting desktop snapshots.';
 END IF;
END $guard$;
DROP FUNCTION public.desktop_begin_organization_snapshot(uuid);
DROP FUNCTION public.desktop_read_organization_snapshot(uuid,uuid,uuid,integer);
DROP FUNCTION public.desktop_core_projection(uuid,uuid);
DROP FUNCTION public.desktop_roster_coach_date(jsonb,uuid,uuid,text);
DROP FUNCTION public.desktop_schedule_review_rows(uuid);
DROP FUNCTION public.desktop_tbd_supported(uuid);
DROP FUNCTION public.desktop_availability_projection(uuid,text,uuid,jsonb);
DROP FUNCTION public.desktop_facility_projection(uuid,text,uuid,jsonb);
DROP FUNCTION public.desktop_facility_tombstones(uuid);
DROP FUNCTION public.desktop_registration_roster_record(public.scheduler_runs);
DROP FUNCTION public.desktop_registration_projection(uuid,text,uuid,jsonb);
DROP FUNCTION public.desktop_game_slot_times(public.game_slots,text);
DROP FUNCTION public.desktop_unique_slot_instant(timestamp,text);
DROP FUNCTION public.desktop_show_hosted_run(public.scheduler_runs);
DROP TABLE public.desktop_game_transfer_runs;
DROP TABLE public.desktop_game_transfer_clocks;
DROP FUNCTION public.desktop_run_receipt(public.scheduler_runs);
DROP FUNCTION public.desktop_fixture_source_key(uuid);
DROP FUNCTION public.desktop_schedule_related_key(uuid,text);
DROP TRIGGER desktop_explicit_season_status ON public.season_settings;
DROP FUNCTION public.desktop_mark_explicit_season_status();
DROP TABLE public.desktop_season_origins;
DROP FUNCTION public.desktop_availability_rows(uuid);
DO $remove$
DECLARE t record;
BEGIN
 FOR t IN SELECT ns.nspname,c.relname FROM pg_trigger g JOIN pg_class c ON c.oid=g.tgrelid JOIN pg_namespace ns ON ns.oid=c.relnamespace
    WHERE ns.nspname='public' AND g.tgname='capture_desktop_revision' AND g.tgfoid='public.desktop_touch_domain_record()'::regprocedure
 LOOP EXECUTE format('DROP TRIGGER capture_desktop_revision ON %I.%I',t.nspname,t.relname); END LOOP;
END $remove$;
DROP FUNCTION public.desktop_touch_domain_record();
DROP FUNCTION public.desktop_record_version_touch(uuid,text,uuid);
DROP FUNCTION public.desktop_record_lineage(uuid,text,uuid);
DROP TABLE public.desktop_imported_history;
DROP TABLE public.desktop_imported_operations;
DROP TABLE public.desktop_availability_origins;
DROP TABLE public.desktop_practice_locks;
DROP TABLE public.desktop_change_commands;
DROP TABLE public.desktop_league_snapshot_records,public.desktop_league_snapshots,public.desktop_record_editors,public.desktop_record_lineages,public.desktop_league_lineages;
COMMIT;
