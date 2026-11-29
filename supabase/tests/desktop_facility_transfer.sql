BEGIN;
SELECT plan(1);
SELECT ok(to_regprocedure('public.desktop_transfer_facilities(uuid,uuid,jsonb,boolean)') IS NOT NULL AND
  NOT has_function_privilege('authenticated','public.desktop_transfer_facilities(uuid,uuid,jsonb,boolean)','execute'),
  'facilities transfer goes through the reviewed organization operation');
SELECT * FROM finish();
ROLLBACK;
