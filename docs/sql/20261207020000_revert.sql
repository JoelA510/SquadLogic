BEGIN;
LOCK TABLE public.desktop_evaluation_origins IN SHARE MODE;
DO $$ BEGIN
  IF EXISTS(SELECT FROM public.desktop_evaluation_origins) THEN
    RAISE EXCEPTION 'Export the accepted evaluation history before rollback';
  END IF;
END $$;
DO $change$
DECLARE target regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '2995bf6c8eeac8bb5975dd1174887369' THEN RAISE EXCEPTION 'Unexpected original desktop_apply_organization_changes body'; END IF;
  definition=replace(definition,$fragment$public.desktop_schedule_review_kind(item.proposal->'after') OR public.desktop_evaluation_kind(item.proposal->'after')$fragment$,$fragment$public.desktop_schedule_review_kind(item.proposal->'after')$fragment$);
  definition=replace(definition,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_evaluations(p_organization_id,s.family_id,portfolio,true);$fragment$,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,s.family_id,portfolio,true);$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '12ea25d468d40642532d7b2afe5ff8e1' THEN RAISE EXCEPTION 'Unexpected resulting desktop_apply_organization_changes body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'bde1d81a376fcb70ebee3d831dffa49e' THEN RAISE EXCEPTION 'Unexpected original desktop_preview_organization_changes body'; END IF;
  definition=replace(definition,$fragment$public.desktop_schedule_review_kind(incoming) OR public.desktop_evaluation_kind(incoming)$fragment$,$fragment$public.desktop_schedule_review_kind(incoming)$fragment$);
  definition=replace(definition,$fragment$public.desktop_schedule_review_kind(o) OR public.desktop_evaluation_kind(o)$fragment$,$fragment$public.desktop_schedule_review_kind(o)$fragment$);
  definition=replace(definition,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_evaluations(p_organization_id,p_family_id,portfolio,false);$fragment$,$fragment$PERFORM public.desktop_transfer_schedule_reviews(p_organization_id,p_family_id,portfolio,false);$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '0fa1db68369e64ce1db7b4402d5a6002' THEN RAISE EXCEPTION 'Unexpected resulting desktop_preview_organization_changes body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_begin_organization_snapshot(uuid)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '9c152baf92c55ea7ff3908b74f7c99ea' THEN RAISE EXCEPTION 'Unexpected original desktop_begin_organization_snapshot body'; END IF;
  definition=replace(definition,$fragment$    IF EXISTS(SELECT FROM public.evaluation_runs e WHERE e.organization_id=p_organization_id AND public.desktop_evaluation_receipt(e) IS NULL)
      OR EXISTS(SELECT FROM (SELECT organization_id,evaluation_run_id FROM public.evaluation_metrics WHERE organization_id=p_organization_id
        UNION ALL SELECT organization_id,evaluation_run_id FROM public.evaluation_findings WHERE organization_id=p_organization_id
        UNION ALL SELECT organization_id,evaluation_run_id FROM public.evaluation_run_events WHERE organization_id=p_organization_id) c
        WHERE NOT EXISTS(SELECT FROM public.evaluation_runs e WHERE e.organization_id=c.organization_id AND e.id=c.evaluation_run_id))
      THEN unhandled=array_append(unhandled,'unavailable or unfinished evaluation reports'); END IF;
    IF cardinality(unhandled)>0$fragment$,$fragment$    IF cardinality(unhandled)>0$fragment$);
  definition=replace(definition,$fragment$'player_buddies','schedule_evaluations'$fragment$,$fragment$'player_buddies','evaluation_runs','schedule_evaluations'$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '5e239a97f4cbeadbf40104ed05330e74' THEN RAISE EXCEPTION 'Unexpected resulting desktop_begin_organization_snapshot body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '3e8e77d4f0ad132e24638a1c412d7bca' THEN RAISE EXCEPTION 'Unexpected original desktop_core_projection body'; END IF;
  definition=replace(definition,$fragment$    SELECT 'evaluation_runs',e.id,public.desktop_evaluation_receipt(e),e.updated_at FROM public.evaluation_runs e WHERE e.organization_id=p_org
    UNION ALL
    SELECT * FROM public.desktop_schedule_review_rows(p_org)$fragment$,$fragment$    SELECT * FROM public.desktop_schedule_review_rows(p_org)$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '230e22bc609595e4ebb23d35a9736a01' THEN RAISE EXCEPTION 'Unexpected resulting desktop_core_projection body'; END IF;
END
$change$;
DO $change$
DECLARE target regprocedure='public.desktop_record_lineage(uuid,text,uuid)'::regprocedure; definition text=pg_get_functiondef(target);
BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'd87c086e4d589939074d4b45e9ceeca5' THEN RAISE EXCEPTION 'Unexpected original desktop_record_lineage body'; END IF;
  definition=replace(definition,$fragment$AND r.local_id=$3),CASE WHEN $2='evaluation_runs' THEN public.desktop_schedule_related_key($3,'hosted-evaluation') ELSE $3 END)$fragment$,$fragment$AND r.local_id=$3),$3)$fragment$);
  EXECUTE definition;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'd6541c39fe0819c52456b840429910c1' THEN RAISE EXCEPTION 'Unexpected resulting desktop_record_lineage body'; END IF;
END
$change$;
DROP TRIGGER capture_desktop_evaluation_events ON public.evaluation_run_events;
DROP TRIGGER capture_desktop_evaluation_findings ON public.evaluation_findings;
DROP TRIGGER capture_desktop_evaluation_metrics ON public.evaluation_metrics;
DROP FUNCTION public.desktop_transfer_evaluations(uuid,uuid,jsonb,boolean),public.desktop_evaluation_kind(jsonb);
DROP FUNCTION public.desktop_evaluation_receipt(public.evaluation_runs),public.desktop_valid_evaluation_outcome(jsonb);
DROP TABLE public.desktop_evaluation_origins;
COMMIT;
