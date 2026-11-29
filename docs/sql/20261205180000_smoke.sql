DO $check$ DECLARE signature text; BEGIN
    FOREACH signature IN ARRAY ARRAY['public.desktop_run_receipt(public.scheduler_runs)','public.desktop_basic_run_receipt(public.scheduler_runs)',
        'public.desktop_game_review_lineages(uuid,jsonb)','public.desktop_valid_game_review(jsonb)','public.desktop_base_schedule_review_rows(uuid)',
        'public.desktop_current_game_byes(uuid)','public.desktop_touch_game_byes()'] LOOP
      IF to_regprocedure(signature) IS NULL OR has_function_privilege('anon',signature,'EXECUTE') OR has_function_privilege('authenticated',signature,'EXECUTE') THEN
        RAISE EXCEPTION 'Expected a private portable game review helper: %',signature; END IF;
    END LOOP;
    IF public.desktop_valid_game_review('{"summary":{},"assignments":[],"byes":[],"sharedSlotUsage":[]}') OR
       NOT public.desktop_valid_game_review('{"summary":{"totalGames":0,"scheduledRate":0,"unscheduledMatchups":0,"teamsWithByes":0},"assignments":[],"byes":[],"sharedSlotUsage":[]}') THEN
      RAISE EXCEPTION 'An ordinary empty game review must still carry the statistics the administrator saw.'; END IF;
END $check$;
