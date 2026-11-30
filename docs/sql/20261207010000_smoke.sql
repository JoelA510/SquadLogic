DO $smoke$ BEGIN
  IF has_function_privilege('authenticated','public.desktop_hosted_registration_receipt(public.import_jobs)','EXECUTE') OR
     public.desktop_valid_registration_review('{"notes":"unrecognized"}') THEN RAISE EXCEPTION 'Unexpected hosted registration receipt contract'; END IF;
END $smoke$;
