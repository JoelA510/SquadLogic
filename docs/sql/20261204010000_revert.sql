BEGIN;
LOCK TABLE public.league_restore_receipts IN SHARE MODE;
DO $guard$ BEGIN
 IF EXISTS (SELECT FROM public.league_restore_receipts) THEN
   RAISE EXCEPTION 'Preserve the confirmed restore receipts before reverting.';
 END IF;
END $guard$;
DROP FUNCTION public.apply_league_record_restore(uuid,bigint,text,bigint,uuid);
DROP FUNCTION public.preview_league_record_restore(uuid,bigint,text);
DROP FUNCTION public.league_slot_wall_instant(timestamp,text);
DROP TABLE public.league_restore_receipts;
-- Existing audit events keep their registered action.
COMMIT;
