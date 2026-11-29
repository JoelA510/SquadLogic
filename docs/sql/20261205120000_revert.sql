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
DO $write_intent$
DECLARE target regprocedure='public.finalize_import_job(uuid,jsonb)'::regprocedure; definition text;
BEGIN
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '88663c9364a5340d2fa7b5bb11077819' THEN RAISE EXCEPTION 'Unexpected finalize_import_job body'; END IF;
    definition=replace(pg_get_functiondef(target),chr(13),'');
    definition=replace(definition,$part$    ), (SELECT jsonb_object_agg(m.player_id::text, de.play_up_requested)
        FROM existing_matches m JOIN deduped_external de ON de.staging_id=m.staging_id
        WHERE de.play_up_requested IS NOT NULL)
    INTO v_result, v_play_up_answers;

    IF v_play_up_answers IS NOT NULL THEN
        UPDATE public.players p SET play_up_requested=a.value::boolean
        FROM jsonb_each_text(v_play_up_answers) a WHERE p.id=a.key::uuid AND p.organization_id=v_job.organization_id;
    END IF;$part$,$part$    )
    INTO v_result;$part$);
    definition=replace(definition,$part$            -- Apply the available play-up answers to the matched players below.
$part$,$part$            play_up_requested = COALESCE(de.play_up_requested, p.play_up_requested),
$part$);
    definition=replace(definition,$part$    v_created_divisions integer := 0;
    v_play_up_answers jsonb;$part$,$part$    v_created_divisions integer := 0;$part$);
    EXECUTE definition;
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '4cd431c8d42791bed185b6a60e22e111' THEN RAISE EXCEPTION 'Unexpected finalize_import_job body'; END IF;
END $write_intent$;
DO $write_intent$
DECLARE target regprocedure='public.apply_player_patch(uuid,jsonb)'::regprocedure; definition text;
BEGIN
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '1d8aaf794fce37bbd30970ae55a898c3' THEN RAISE EXCEPTION 'Unexpected apply_player_patch body'; END IF;
    definition=replace(pg_get_functiondef(target),chr(13),'');
    definition=replace(definition,$part$    IF p_sanitized->>'play_up_requested' IS NOT NULL THEN
        UPDATE public.players SET play_up_requested=(p_sanitized->>'play_up_requested')::boolean WHERE id=p_player_id;
    END IF;

    -- team_players is the relational source of truth$part$,$part$    -- team_players is the relational source of truth$part$);
    definition=replace(definition,$part$        -- Only an explicit play-up answer updates its import provenance below.
$part$,$part$        play_up_requested = COALESCE(CASE WHEN p_sanitized ? 'play_up_requested' THEN (p_sanitized->>'play_up_requested')::boolean END, p.play_up_requested),
$part$);
    EXECUTE definition;
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '05d6a2dc61a8c1919292e28d8f3b7eb9' THEN RAISE EXCEPTION 'Unexpected apply_player_patch body'; END IF;
END $write_intent$;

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
