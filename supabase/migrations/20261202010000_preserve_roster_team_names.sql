-- Keep a renamed team on an ordinary roster save. The previous body and the installed result are both checked.
BEGIN;

DO $change$
DECLARE
    proc regprocedure := to_regprocedure('public.persist_team_schedule(jsonb,jsonb,jsonb)');
    definition text;
BEGIN
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = proc)
        IS DISTINCT FROM '4759bd4b7b484b7f1c3827e213d21994' THEN
        RAISE EXCEPTION 'Unexpected body for persist_team_schedule(jsonb,jsonb,jsonb)';
    END IF;
    definition := replace(pg_get_functiondef(proc), chr(13), '');
    definition := replace(definition, $before$    v_run_type := COALESCE(NULLIF(run_data->>'run_type', ''), 'team');$before$, $after$    IF EXISTS (
        SELECT 1 FROM jsonb_array_elements(teams) AS item(value)
         WHERE item.value ? 'preserve_existing_name'
           AND jsonb_typeof(item.value->'preserve_existing_name') IS DISTINCT FROM 'boolean'
    ) THEN
        RAISE EXCEPTION 'preserve_existing_name must be a boolean' USING ERRCODE = '22023';
    END IF;

    v_run_type := COALESCE(NULLIF(run_data->>'run_type', ''), 'team');$after$);
    definition := replace(definition, $before$id, division_id, coach_id, name, notes, assistant_coach_ids
          FROM ($before$, $after$id, division_id, coach_id, name, notes, assistant_coach_ids, preserve_existing_name
          FROM ($after$);
    definition := replace(definition, $before$            NULLIF(item.value->>'notes', '') AS notes,$before$, $after$            NULLIF(item.value->>'notes', '') AS notes,
            (item.value->'preserve_existing_name') = 'true'::jsonb AS preserve_existing_name,$after$);
    definition := replace(definition, $before$            name = EXCLUDED.name,$before$, $after$            name = CASE WHEN v_team.preserve_existing_name THEN public.teams.name ELSE EXCLUDED.name END,$after$);
    EXECUTE definition;
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = proc)
        IS DISTINCT FROM '6f1719cdb57b3a1842e8239a2cdc25e9' THEN
        RAISE EXCEPTION 'Unexpected result for persist_team_schedule(jsonb,jsonb,jsonb)';
    END IF;
END
$change$;

COMMIT;
