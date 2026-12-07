-- Auth validates passwords. Its database writes also support existing users without length metadata.
BEGIN;
SELECT plan(5);

SELECT lives_ok(
    $$INSERT INTO auth.users (id, email, encrypted_password, is_anonymous)
      VALUES ('e1000000-0000-4000-8000-000000000001', NULL, NULL, true)$$,
    'an anonymous insert, with no email, no metadata and no password, is accepted'
);
SELECT is(
    (SELECT count(*)::int FROM public.profiles
      WHERE id = 'e1000000-0000-4000-8000-000000000001' AND email IS NULL),
    1,
    'on_auth_user_created gave the anonymous user a profile with a NULL email'
);
SELECT lives_ok(
    $$INSERT INTO auth.users (id, email, encrypted_password)
      VALUES ('e1000000-0000-4000-8000-000000000002', 'rotate@example.test', 'before')$$,
    'ordinary signup can store a hash without separate length metadata'
);
SELECT lives_ok(
    $$UPDATE auth.users SET encrypted_password = 'after'
      WHERE id = 'e1000000-0000-4000-8000-000000000002'$$,
    'Auth can rotate the password for an existing account without length metadata'
);
SELECT is(
    (SELECT encrypted_password::text FROM auth.users WHERE id = 'e1000000-0000-4000-8000-000000000002'),
    'after', 'the password write reached the intended row'
);
SELECT * FROM finish();
ROLLBACK;
