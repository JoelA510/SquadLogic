BEGIN;
LOCK TABLE public.league_record_versions IN SHARE MODE;
DO $guard$ BEGIN
 IF EXISTS(SELECT FROM public.league_record_versions) THEN
   RAISE EXCEPTION 'Preserve the recorded league versions and revision counters before reverting.';
 END IF;
END $guard$;
DROP TRIGGER before_team_roster_departure ON public.teams;
DROP TRIGGER before_player_roster_departure ON public.players;
DROP FUNCTION public.capture_departing_roster_labels();
DROP TRIGGER capture_unplaced_versions ON public.schedule_tbd;
DROP TRIGGER capture_membership_versions ON public.team_players;
DROP TRIGGER capture_team_versions ON public.teams;
DROP TRIGGER capture_practice_exception_versions ON public.practice_exceptions;
DROP TRIGGER capture_practice_versions ON public.practice_assignments;
DROP TRIGGER capture_score_versions ON public.game_scores;
DROP TRIGGER capture_game_versions ON public.game_assignments;
DROP FUNCTION public.list_league_record_versions(uuid,text,uuid,bigint,integer);
DROP FUNCTION public.capture_league_record_version();
DROP FUNCTION public.append_league_record_version(uuid,text,uuid,uuid,jsonb,jsonb);
DROP FUNCTION public.league_version_labels(uuid,text,jsonb);
DROP FUNCTION public.league_version_values(jsonb,text[]);
DROP VIEW public.league_revision_counters;
DROP TABLE public.league_record_versions;
COMMIT;
