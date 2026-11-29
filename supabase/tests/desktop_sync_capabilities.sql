BEGIN;
SELECT plan(4);
SET LOCAL ROLE anon;
SELECT is(public.desktop_sync_capabilities(),
  '{"product":"SquadLogic","protocolVersion":1,"snapshotSchemaVersion":1,"archiveSchemaVersion":16,"capabilities":["organization_snapshot","reviewed_apply","version_restore"]}'::jsonb,
  'a signed-out desktop can discover precisely the public compatibility contract');
SELECT ok(NOT has_function_privilege('anon','public.desktop_begin_organization_snapshot(uuid)','EXECUTE'),
  'discovery does not grant a league download');
RESET ROLE;
REVOKE EXECUTE ON FUNCTION public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[]) FROM authenticated;
SELECT is(public.desktop_sync_capabilities()->'capabilities','["organization_snapshot","version_restore"]'::jsonb,
  'a broken apply permission is visible to the operator before sign-in');
ALTER FUNCTION public.desktop_read_organization_snapshot(uuid,uuid,uuid,integer) RENAME TO held_snapshot_reader;
SELECT is(public.desktop_sync_capabilities()->'capabilities','["version_restore"]'::jsonb,
  'an incomplete snapshot migration cannot advertise a working download');
SELECT * FROM finish();
ROLLBACK;
