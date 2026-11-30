DO $smoke$
DECLARE reclaim text = prosrc FROM pg_proc
    WHERE oid = 'public.desktop_reclaim_staged_permit_objects(uuid,uuid)'::regprocedure;
  releasable text = prosrc FROM pg_proc
    WHERE oid = 'public.desktop_permit_object_releasable(uuid,text,uuid)'::regprocedure;
BEGIN
  IF NOT has_function_privilege('authenticated','public.desktop_reclaim_staged_permit_objects(uuid,uuid)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_reclaim_staged_permit_objects(uuid,uuid)','EXECUTE')
     OR has_function_privilege('service_role','public.desktop_reclaim_staged_permit_objects(uuid,uuid)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.desktop_permit_object_releasable(uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('anon','public.desktop_permit_object_releasable(uuid,text,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Tidying facility documents must stay with signed-in administrators';
  END IF;
  -- A record is forgotten only once Storage no longer holds its object.
  IF position('storage.objects' IN reclaim) = 0 OR position('LIMIT 100' IN reclaim) = 0 THEN
    RAISE EXCEPTION 'The reclaim does not keep its record until the object is gone';
  END IF;
  IF position('desktop_staged_permit_files' IN releasable) = 0 THEN
    RAISE EXCEPTION 'An abandoned staged document cannot be tidied by another administrator';
  END IF;
END $smoke$;
