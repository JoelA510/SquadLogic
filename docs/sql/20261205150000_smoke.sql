DO $check$
BEGIN
  IF public.desktop_availability_kind('{"kind":"facility","data":{"kind":"practiceSlot"}}') IS NOT TRUE
      OR public.desktop_availability_kind('{"kind":"team"}') IS NOT FALSE
      OR public.desktop_valid_availability_batch('[{"kind":"facility"}]') IS NOT FALSE
      OR has_function_privilege('authenticated','public.desktop_transfer_availability(uuid,uuid,jsonb,boolean)','EXECUTE')
      OR has_function_privilege('anon','public.desktop_availability_projection(uuid,text,uuid,jsonb)','EXECUTE') THEN
    RAISE EXCEPTION 'Expected the private availability transfer and its closed record contract.';
  END IF;
END $check$;
