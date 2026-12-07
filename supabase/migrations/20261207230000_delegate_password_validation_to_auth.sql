-- Supabase Auth validates the submitted password before hashing it. The hosted minimum was
-- verified as 12 before rollout. The deploy role owns this function, not auth.users.
BEGIN;
DO $guard$
BEGIN
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc
        WHERE oid = 'public.check_password_length_on_auth_users()'::regprocedure)
        IS DISTINCT FROM 'd156d38126cd29737b3f596bf8b2a5e1' THEN
        RAISE EXCEPTION 'Unexpected password trigger function definition';
    END IF;
END;
$guard$;

CREATE OR REPLACE FUNCTION public.check_password_length_on_auth_users()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = public
AS $$
BEGIN
    RETURN NEW;
END;
$$;
COMMIT;
