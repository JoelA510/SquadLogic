-- A review or receipt lets an administrator recover a pending or interrupted transfer.
BEGIN;
LOCK TABLE public.desktop_sync_reviews,public.desktop_destination_receipts IN SHARE MODE;
DO $guard$ BEGIN
    IF EXISTS(SELECT FROM public.desktop_sync_reviews) OR EXISTS(SELECT FROM public.desktop_destination_receipts) THEN
        RAISE EXCEPTION 'Preserve existing destination and synchronization receipts before reverting reviewed transfers.'; END IF;
END $guard$;
DROP FUNCTION public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[]);
DROP FUNCTION public.desktop_cancel_organization_changes(uuid,uuid,uuid);
DROP FUNCTION public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb);
DROP FUNCTION public.desktop_valid_sync_team(jsonb);
DROP FUNCTION public.desktop_transfer_games(uuid,uuid,jsonb,boolean);
DROP FUNCTION public.desktop_valid_game_record(jsonb,uuid);
DROP FUNCTION public.desktop_valid_game_score(jsonb);
DROP FUNCTION public.desktop_valid_family_record(jsonb,uuid);
DROP FUNCTION public.desktop_valid_transfer_season(jsonb,uuid);
DROP FUNCTION public.desktop_valid_team_history(jsonb,uuid);
DROP FUNCTION public.desktop_merge_fields(jsonb,jsonb,jsonb,text[]);
DROP TABLE public.desktop_sync_reviews;
DROP FUNCTION public.desktop_create_transfer_destination(uuid,text,text,text);
DROP TABLE public.desktop_destination_receipts;
-- Existing audit entries retain their registered action.
COMMIT;
