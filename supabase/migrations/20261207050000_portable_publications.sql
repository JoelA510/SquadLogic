-- Keep the original publication metadata alongside the ordinary immutable baseline.
-- The destination's receipt names the receiving administrator and its own version.
CREATE TABLE public.desktop_publication_origins (
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  baseline_id uuid NOT NULL REFERENCES public.publication_baselines(id) ON DELETE CASCADE,
  metadata jsonb NOT NULL CHECK (metadata#>'{baseline,document}' IS NULL),
  PRIMARY KEY(organization_id,baseline_id)
);
ALTER TABLE public.desktop_publication_origins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_publication_origins FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_publication_projection(org uuid,id uuid,p jsonb) RETURNS jsonb
LANGUAGE sql STABLE STRICT SET search_path='' AS $fn$
  SELECT coalesce((SELECT jsonb_set(o.metadata,'{baseline,document}',p#>'{baseline,document}') FROM public.desktop_publication_origins o
    WHERE o.organization_id=org AND o.baseline_id=id),p);
$fn$;
REVOKE ALL ON FUNCTION public.desktop_publication_projection(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- The archived document and digest remain the source's. Ordinary league readers
-- translate its published identifiers only when comparing it with their local schedule.
CREATE FUNCTION public.desktop_publication_comparison_ids(p_organization_id uuid,p_baseline_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $fn$
DECLARE metadata jsonb; teams jsonb; fields jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_member(p_organization_id) THEN
    RAISE EXCEPTION 'Organization membership required' USING ERRCODE='42501';
  END IF;
  SELECT o.metadata->'baseline' INTO STRICT metadata FROM public.publication_baselines b
    LEFT JOIN public.desktop_publication_origins o ON o.organization_id=b.organization_id AND o.baseline_id=b.id
    WHERE b.organization_id=p_organization_id AND b.id=p_baseline_id;
  SELECT coalesce(jsonb_object_agg(a.key,coalesce(m.local_id,a.value::uuid)::text),'{}') INTO teams
    FROM jsonb_each_text(metadata->'teamIds') a LEFT JOIN public.desktop_record_lineages m
    ON m.organization_id=p_organization_id AND m.relation_name='teams' AND m.lineage=a.value::uuid;
  SELECT coalesce(jsonb_object_agg(a.key,coalesce(m.local_id,a.value::uuid)::text),'{}') INTO fields
    FROM jsonb_each_text(metadata->'fieldIds') a LEFT JOIN public.desktop_record_lineages m
    ON m.organization_id=p_organization_id AND m.relation_name='fields' AND m.lineage=a.value::uuid;
  RETURN jsonb_build_object('teamIds',teams,'fieldIds',fields);
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_publication_comparison_ids(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.desktop_publication_comparison_ids(uuid,uuid) TO authenticated;

-- publicationDigest hashes a compact array of ordered cell strings over UTF-16 code units.
CREATE FUNCTION public.desktop_publication_digest(doc jsonb) RETURNS text
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE canonical text; hi bigint=2166136261; lo bigint=2166136261 # 1542469173; cp integer; unit integer;
BEGIN
  SELECT '['||string_agg('['||r.cells||']',',' ORDER BY r.pos)||']' INTO canonical
    FROM (SELECT rowdata.pos,string_agg((rowdata.v->col.k)::text,',' ORDER BY col.pos) AS cells
      FROM jsonb_array_elements(doc->'rows') WITH ORDINALITY rowdata(v,pos)
      CROSS JOIN jsonb_array_elements_text(doc->'columns') WITH ORDINALITY col(k,pos) GROUP BY rowdata.pos) r;
  FOR cp IN SELECT ascii(c) FROM regexp_split_to_table(canonical,'') c LOOP
    IF cp>65535 THEN
      unit=55296+((cp-65536)>>10);
      hi=((hi # unit)*16777619)&4294967295; lo=((lo # unit)*16777619)&4294967295;
      cp=56320+((cp-65536)&1023);
    END IF;
    hi=((hi # cp)*16777619)&4294967295; lo=((lo # cp)*16777619)&4294967295;
  END LOOP;
  RETURN lpad(to_hex(hi),8,'0')||lpad(to_hex(lo),8,'0');
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_publication_digest(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_transfer_publications(org uuid,family uuid,portfolio jsonb,p_write boolean) RETURNS integer
LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $fn$
DECLARE records jsonb; item record; p jsonb; b jsonb; doc jsonb; aliases jsonb; col text; target text; result jsonb; received integer=0;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  IF family IS NULL OR p_write IS NULL OR jsonb_typeof(portfolio) IS DISTINCT FROM 'array' OR jsonb_array_length(portfolio)>100000 THEN
    RAISE EXCEPTION 'Review the complete season and its publications.' USING ERRCODE='22023'; END IF;
  SELECT jsonb_object_agg(r->>'lineage',r->'content') INTO records FROM jsonb_array_elements(portfolio) r;
  FOR item IN SELECT key,value FROM jsonb_each(records) WHERE value->>'kind'='publication'
    ORDER BY (value#>>'{baseline,originVersion}')::bigint,key LOOP
    p=item.value; b=p->'baseline'; doc=b->'document';
    IF p-ARRAY['kind','season','baseline']<>'{}' OR NOT (p ?& ARRAY['kind','season','baseline'])
      OR (p->'season'<>'null' AND (records->(p->>'season')->>'kind' IS DISTINCT FROM 'season' OR records->(p->>'season')->>'league' IS DISTINCT FROM family::text))
      OR jsonb_typeof(b) IS DISTINCT FROM 'object' OR b-ARRAY['originVersion','recordedBy','recordedAt','document','teamIds','fieldIds']<>'{}'
      OR NOT (b ?& ARRAY['originVersion','recordedBy','recordedAt','document','teamIds'])
      OR jsonb_typeof(b->'originVersion') IS DISTINCT FROM 'number' OR (b->>'originVersion') !~ '^[1-9][0-9]{0,17}$'
      OR (b->'recordedBy'<>'null' AND NOT pg_input_is_valid(b->>'recordedBy','uuid'))
      OR coalesce(b->>'recordedAt','') !~ 'T.*(Z|[+-][0-9]{2}:[0-9]{2})$' OR NOT pg_input_is_valid(b->>'recordedAt','timestamptz')
      OR public.publication_baseline_document_problem(doc) IS NOT NULL THEN
       RAISE EXCEPTION 'Review the saved publication, its original version, author, season and recorded time.' USING ERRCODE='22023'; END IF;
    IF octet_length(doc::text)>48*1024*1024 OR jsonb_array_length(doc->'rows')>100000
      OR EXISTS(SELECT FROM jsonb_array_elements_text(doc->'columns') c WHERE c<>ALL(ARRAY['Team ID','Team Name','Division','Coaches','Coach Emails','Event Type','Opponent','Role','Start','End','Field','Slot','Notes','Coach Name','Coach Email','Assistant Coaches']))
      OR public.desktop_publication_digest(doc) IS DISTINCT FROM doc->>'digest' THEN
      RAISE EXCEPTION 'The published rows, columns or digest differ from a supported league publication.' USING ERRCODE='22023'; END IF;
    FOR col,target,aliases IN SELECT * FROM (VALUES('Team ID','team',b->'teamIds'),('Field','field',coalesce(b->'fieldIds','{}'))) a LOOP
      IF jsonb_typeof(aliases) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Review the publication references.' USING ERRCODE='22023'; END IF;
      IF EXISTS(SELECT FROM jsonb_each_text(aliases) a WHERE NOT coalesce(pg_input_is_valid(a.value,'uuid'),false)
        OR NOT EXISTS(SELECT FROM jsonb_array_elements(doc->'rows') rowdata WHERE rowdata->>col=a.key)
        OR (CASE target WHEN 'team' THEN records->a.value->>'kind' ELSE records->a.value#>>'{data,kind}' END) IS DISTINCT FROM target)
        OR EXISTS(SELECT FROM jsonb_each_text(aliases) a GROUP BY a.value HAVING count(*)>1) THEN
        RAISE EXCEPTION 'A publication reference does not match its original row and league record.' USING ERRCODE='22023'; END IF;
    END LOOP;
    IF p_write THEN
      result=public.admin_publish_schedule_baseline(org,doc);
      INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage) VALUES(org,'publication_baselines',(result->>'id')::uuid,item.key::uuid);
      INSERT INTO public.desktop_publication_origins VALUES(org,(result->>'id')::uuid,p#-'{baseline,document}');
    END IF;
    received=received+1;
  END LOOP;
  RETURN received;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_transfer_publications(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

DO $change$ DECLARE fn regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '3e8e77d4f0ad132e24638a1c412d7bca' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
  stmt=replace(stmt,$part$jsonb_build_object('kind','publication','season',NULL,'baseline',jsonb_build_object(
      'originVersion',b.baseline_version,'recordedBy',b.recorded_by,'recordedAt',b.recorded_at,
      'document',jsonb_build_object('version',b.document_version,'snapshotId',b.snapshot_id,'label',b.label,'channel',b.channel,'publishedAt',b.published_at,'publishedBy',b.published_by,'notes',b.notes,'columns',b.export_columns,'rows',b.export_rows,'digest',b.digest),
      'teamIds',coalesce((SELECT jsonb_object_agg(t.id::text,public.desktop_record_lineage(p_org,'teams',t.id)) FROM public.teams t
          WHERE t.organization_id=p_org AND t.id::text IN (SELECT r->>'Team ID' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb),
      'fieldIds',coalesce((SELECT jsonb_object_agg(f.id::text,public.desktop_record_lineage(p_org,'fields',f.id)) FROM public.fields f
          WHERE f.organization_id=p_org AND f.id::text IN (SELECT r->>'Field' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb)))$part$,$part$public.desktop_publication_projection(p_org,b.id,jsonb_build_object('kind','publication','season',NULL,'baseline',jsonb_build_object(
      'originVersion',b.baseline_version,'recordedBy',b.recorded_by,'recordedAt',b.recorded_at,
      'document',jsonb_build_object('version',b.document_version,'snapshotId',b.snapshot_id,'label',b.label,'channel',b.channel,'publishedAt',b.published_at,'publishedBy',b.published_by,'notes',b.notes,'columns',b.export_columns,'rows',b.export_rows,'digest',b.digest),
      'teamIds',coalesce((SELECT jsonb_object_agg(t.id::text,public.desktop_record_lineage(p_org,'teams',t.id)) FROM public.teams t
          WHERE t.organization_id=p_org AND t.id::text IN (SELECT r->>'Team ID' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb),
      'fieldIds',coalesce((SELECT jsonb_object_agg(f.id::text,public.desktop_record_lineage(p_org,'fields',f.id)) FROM public.fields f
          WHERE f.organization_id=p_org AND f.id::text IN (SELECT r->>'Field' FROM jsonb_array_elements(b.export_rows) r)),'{}'::jsonb))))$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '192650f900b5624ceae6eb5c9d7d4b52' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'bde1d81a376fcb70ebee3d831dffa49e' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,p_family_id,portfolio,false);$part$,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_publications(p_organization_id,p_family_id,portfolio,false);$part$);
  stmt=replace(stmt,$part$public.desktop_evaluation_kind(o)$part$,$part$(public.desktop_evaluation_kind(o) OR o->>'kind'='publication')$part$);
  stmt=replace(stmt,$part$public.desktop_evaluation_kind(incoming)$part$,$part$(public.desktop_evaluation_kind(incoming) OR incoming->>'kind'='publication')$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7b4195eb0ed5fc62ac55bdafb3376efb' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '2995bf6c8eeac8bb5975dd1174887369' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,s.family_id,portfolio,true);$part$,$part$PERFORM public.desktop_transfer_evaluations(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_publications(p_organization_id,s.family_id,portfolio,true);$part$);
  stmt=replace(stmt,$part$public.desktop_evaluation_kind(item.proposal->'after')$part$,$part$(public.desktop_evaluation_kind(item.proposal->'after') OR item.proposal->'after'->>'kind'='publication')$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '24113ea4ebf144fd9dd01071761415ae' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;
