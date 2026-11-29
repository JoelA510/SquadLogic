DO $smoke$ BEGIN
      IF NOT has_function_privilege('authenticated','public.desktop_publication_comparison_ids(uuid,uuid)','EXECUTE')
        OR has_function_privilege('anon','public.desktop_publication_comparison_ids(uuid,uuid)','EXECUTE') OR has_table_privilege('authenticated','public.desktop_publication_origins','SELECT') OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.desktop_publication_origins'::regclass)
        OR has_function_privilege('anon','public.desktop_transfer_publications(uuid,uuid,jsonb,boolean)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected publication transfer access'; END IF;
    END $smoke$;
