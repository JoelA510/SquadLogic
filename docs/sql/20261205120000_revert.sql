-- Keep pg_jsonschema and the ordinary league records.
-- A populated sidecar carries original local evidence. An operator must retain
-- that evidence before reverting a deployment that already accepted a transfer.
BEGIN;
LOCK TABLE public.desktop_registration_origins,public.desktop_imported_roster_runs,public.desktop_imported_operations IN SHARE MODE;
DO $guard$
BEGIN
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_registration_roster_record(public.scheduler_runs)')) IS DISTINCT FROM '2a01f3d573c87a4a265b661437a11c41'
       OR (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_registration_projection(uuid,text,uuid,jsonb)')) IS DISTINCT FROM '4792fc3e37d80eb65ba50c0e837f613b'
       THEN RAISE EXCEPTION 'Registration projection changed. Review this rollback before continuing.'; END IF;
    IF EXISTS (SELECT FROM public.desktop_registration_origins) OR EXISTS (SELECT FROM public.desktop_imported_roster_runs)
       OR EXISTS (SELECT FROM public.desktop_imported_operations WHERE content#>>'{receipt,operationKind}' IN ('registrations','coaches')) THEN
       RAISE EXCEPTION 'The deployment holds original desktop registration evidence. Preserve and review it before rolling back.'; END IF;
END;
$guard$;
CREATE OR REPLACE FUNCTION public.desktop_registration_roster_record(r public.scheduler_runs) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT NULL::jsonb $fn$;
CREATE OR REPLACE FUNCTION public.desktop_registration_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $fn$ SELECT p_current $fn$;
DROP TRIGGER desktop_registration_edited ON public.players;
DROP TRIGGER desktop_registration_edited ON public.coaches;
DROP TRIGGER desktop_registration_play_up_answered ON public.players;
DROP TRIGGER desktop_registration_child_edited ON public.coach_team_requests;
DROP TRIGGER desktop_registration_origin_removed ON public.players;
DROP TRIGGER desktop_registration_origin_removed ON public.coaches;
DROP TRIGGER desktop_registration_origin_removed ON public.divisions;
DROP FUNCTION public.desktop_registration_edited(),
    public.desktop_registration_play_up_answered(),
    public.desktop_registration_origin_removed(),
    public.desktop_registration_child_edited(),
    public.desktop_registration_kind(jsonb),
    public.desktop_registration_valid_batch(jsonb),
    public.desktop_registration_ref(jsonb,text,text,text),
    public.desktop_registration_team_frame(jsonb,jsonb,text,text),
    public.desktop_registration_history_graph(jsonb,jsonb),
    public.desktop_registration_diagnostics_graph(jsonb,jsonb),
    public.desktop_check_registration_graph(uuid,jsonb),
    public.desktop_host_roster(jsonb,jsonb,uuid),
    public.desktop_registration_run_hash(public.scheduler_runs),
    public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean);
DROP TABLE public.desktop_imported_roster_runs,public.desktop_registration_origins;
COMMIT;
