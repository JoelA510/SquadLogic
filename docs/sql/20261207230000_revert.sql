-- Restore the previous function and retain its existing trigger and grants.
BEGIN;
DO $guard$
BEGIN
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc
        WHERE oid = 'public.check_password_length_on_auth_users()'::regprocedure)
        IS DISTINCT FROM 'be542a1cf4ef8cf2f7d7aa6eecc7d80d' THEN
        RAISE EXCEPTION 'Unexpected password trigger function definition';
    END IF;
END;
$guard$;

CREATE OR REPLACE FUNCTION public.check_password_length_on_auth_users()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    pwd_len INT;
BEGIN
    -- An anonymous sign-in sets no password, so there is none to measure. INSERT only: an anonymous
    -- user who later sets one is an UPDATE of encrypted_password and is checked below.
    IF TG_OP = 'INSERT' AND NEW.is_anonymous IS TRUE THEN
        RETURN NEW;
    END IF;

    -- Only check if the encrypted_password has changed (implies a new password is being set).
    -- IS DISTINCT FROM, not <>: an anonymous user's password is NULL until they set one.
    IF (TG_OP = 'UPDATE' AND NEW.encrypted_password IS DISTINCT FROM OLD.encrypted_password) OR (TG_OP = 'INSERT') THEN
        -- Extract password_length from raw_user_meta_data
        pwd_len := (NEW.raw_user_meta_data->>'password_length')::INT;

        -- Enforce minimum length of 12
        IF pwd_len IS NULL OR pwd_len < 12 THEN
            RAISE EXCEPTION 'Security Policy Violation: Password must be at least 12 characters. (Database Enforcement)';
        END IF;
    END IF;

    RETURN NEW;
EXCEPTION
    WHEN OTHERS THEN
        RAISE EXCEPTION 'Security Policy Violation: Invalid password metadata or length. Detail: %', SQLERRM;
END;
$$;
DO $guard$
BEGIN
    IF (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc
        WHERE oid = 'public.check_password_length_on_auth_users()'::regprocedure)
        IS DISTINCT FROM 'd156d38126cd29737b3f596bf8b2a5e1' THEN
        RAISE EXCEPTION 'Unexpected password trigger function definition';
    END IF;
END;
$guard$;
COMMIT;
