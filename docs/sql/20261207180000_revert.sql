-- Preserve completed confirmations so a subsequent migration cannot apply them twice.
DO $guard$ BEGIN IF EXISTS(SELECT FROM public.weekly_field_receipts) THEN
 RAISE EXCEPTION 'Preserve field import confirmations before reverting this migration.';
END IF; END $guard$;
DROP FUNCTION public.review_weekly_field_import(uuid,uuid,text,jsonb,uuid,text);
DROP FUNCTION public.write_weekly_field_row(uuid,public.season_settings,jsonb,jsonb);
DROP FUNCTION public.weekly_field_context(uuid,uuid);
DROP TABLE public.weekly_field_receipts;
