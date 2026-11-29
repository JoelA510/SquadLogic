BEGIN;
DROP TRIGGER capture_desktop_game_byes ON public.scheduler_runs;
DROP FUNCTION public.desktop_touch_game_byes();
DO $restore$ DECLARE original regprocedure='public.desktop_base_schedule_review_rows(uuid)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=original) IS DISTINCT FROM 'a9a5db2fd32da4efcf3896533f289190' OR
     (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_schedule_review_rows(uuid)'::regprocedure) IS DISTINCT FROM 'b2a9e0c88250adba927deddb9c243ebf' THEN
    RAISE EXCEPTION 'Unexpected current hosted bye projection before revert'; END IF;
  EXECUTE replace(pg_get_functiondef(original),'FUNCTION public.desktop_base_schedule_review_rows(','FUNCTION public.desktop_schedule_review_rows(');
END $restore$;
DROP FUNCTION public.desktop_base_schedule_review_rows(uuid),public.desktop_current_game_byes(uuid);
DO $restore$ DECLARE original regprocedure='public.desktop_basic_run_receipt(public.scheduler_runs)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=original) IS DISTINCT FROM 'a37fb9cbe489602b4f6b4d2eefd87f3f' OR
     (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure) IS DISTINCT FROM '4af81ccd071c3894f13e9836f8dc8bb6' THEN
    RAISE EXCEPTION 'Unexpected portable game review receipt body before revert'; END IF;
  EXECUTE replace(pg_get_functiondef(original),'FUNCTION public.desktop_basic_run_receipt(','FUNCTION public.desktop_run_receipt(');
END $restore$;
DROP FUNCTION public.desktop_game_review_lineages(uuid,jsonb),public.desktop_valid_game_review(jsonb),public.desktop_basic_run_receipt(public.scheduler_runs);
COMMIT;
