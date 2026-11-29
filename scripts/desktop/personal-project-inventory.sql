-- The one-time fork bootstrap accepts only an unused Supabase application destination.
-- Return aggregate counts. User records, object names and file paths stay private.
WITH public_objects AS (
    SELECT 'pg_class'::regclass AS classid, c.oid
    FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace
    UNION ALL
    SELECT 'pg_proc'::regclass, p.oid
    FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
    UNION ALL
    SELECT 'pg_type'::regclass, t.oid
    FROM pg_type t WHERE t.typnamespace = 'public'::regnamespace
)
SELECT
    (SELECT count(*)::int FROM public_objects o WHERE NOT EXISTS (
        SELECT 1 FROM pg_depend d WHERE d.classid = o.classid AND d.objid = o.oid
            AND d.deptype IN ('e','i')
    )) AS public_objects,
    (SELECT count(*)::int FROM pg_namespace n WHERE n.nspname !~ '^pg_'
        AND n.nspname NOT IN ('information_schema','public','auth','storage','realtime',
            '_realtime','extensions','graphql','graphql_public','vault','pgbouncer',
            'supabase_functions','supabase_migrations','cron','net','pgsodium','pgsodium_masks')
    ) AS unexpected_schemas,
    (SELECT count(*)::int FROM auth.users) AS accounts,
    (SELECT count(*)::int FROM storage.buckets) AS storage_buckets,
    (SELECT count(*)::int FROM storage.objects) AS stored_objects;
