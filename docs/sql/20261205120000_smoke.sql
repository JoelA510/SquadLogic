DO $check$
DECLARE sig text;
BEGIN
    FOREACH sig IN ARRAY ARRAY[
        'public.desktop_check_registration_graph(uuid,jsonb)','public.desktop_registration_valid_batch(jsonb)',
        'public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean)','public.desktop_registration_projection(uuid,text,uuid,jsonb)',
        'public.desktop_registration_roster_record(public.scheduler_runs)'
    ] LOOP
        IF to_regprocedure(sig) IS NULL OR has_function_privilege('authenticated',sig,'EXECUTE')
           OR has_function_privilege('service_role',sig,'EXECUTE') OR has_function_privilege('anon',sig,'EXECUTE') THEN
           RAISE EXCEPTION 'A private registration helper is absent or directly callable: %',sig; END IF;
    END LOOP;
    IF (SELECT count(*) FROM pg_class WHERE oid IN ('public.desktop_registration_origins'::regclass,'public.desktop_imported_roster_runs'::regclass) AND relrowsecurity)<>2
       OR has_table_privilege('authenticated','public.desktop_registration_origins','SELECT')
       OR has_table_privilege('anon','public.desktop_imported_roster_runs','INSERT') THEN
       RAISE EXCEPTION 'Desktop registration origin and run metadata must remain organization scoped and private'; END IF;
    IF NOT public.desktop_registration_valid_batch('[{"kind":"division","season":"4b111111-0000-4000-9000-000000000002","name":"Synthetic","rosterLimits":null}]')
       OR public.desktop_registration_valid_batch('[{"kind":"player","unlisted_example":true}]') THEN
       RAISE EXCEPTION 'The closed registration validator is unavailable'; END IF;
END;
$check$;
