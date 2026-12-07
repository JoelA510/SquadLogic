DO $guard$
BEGIN
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc
        WHERE oid = 'public.check_password_length_on_auth_users()'::regprocedure)
        IS DISTINCT FROM 'be542a1cf4ef8cf2f7d7aa6eecc7d80d' THEN
        RAISE EXCEPTION 'Unexpected password trigger function definition';
    END IF;
END;
$guard$;

DO $check$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
        WHERE t.tgrelid = 'auth.users'::regclass AND t.tgname = 'check_password_length_trigger'
          AND p.oid = 'public.check_password_length_on_auth_users()'::regprocedure
          AND NOT p.prosecdef AND t.tgenabled = 'O'
          AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
    ) THEN
        RAISE EXCEPTION 'Unexpected auth.users trigger binding or privileges';
    END IF;
END;
$check$;
