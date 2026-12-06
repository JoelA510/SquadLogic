-- Check that the reviewed finalizer is installed. Behavioral coverage is in pgTAP.
DO $guard$
BEGIN
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc
        WHERE oid = to_regprocedure('public.finalize_import_job(uuid,jsonb)')) IS DISTINCT FROM
      (CASE WHEN to_regclass('public.desktop_registration_origins') IS NULL THEN '4cd431c8d42791bed185b6a60e22e111'
            WHEN to_regprocedure('public.preserve_division_import_names()') IS NOT NULL THEN '03c533a19e7c5fceacb840b8f630dcf2'
            ELSE '88663c9364a5340d2fa7b5bb11077819' END) THEN
        RAISE EXCEPTION 'Unexpected body for finalize_import_job(uuid,jsonb)';
    END IF;
END
$guard$;
