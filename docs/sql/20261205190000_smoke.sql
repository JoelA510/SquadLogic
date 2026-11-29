DO $smoke$ BEGIN
  IF NOT public.desktop_valid_tbd_detail('game','{"division":"U10"}') OR
     NOT public.desktop_valid_tbd_detail('practice','{"target":2,"held":1}') OR
     public.desktop_valid_tbd_detail('practice','{"target":1,"held":2}') OR
     public.desktop_valid_tbd_detail('game','{"held":1}') OR
     has_function_privilege('authenticated','public.desktop_valid_tbd_detail(text,jsonb)','EXECUTE') THEN
    RAISE EXCEPTION 'TIME TBD source detail contract changed'; END IF;
END $smoke$;
