CREATE TABLE public.desktop_hosted_run_origins (
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  run_id uuid NOT NULL REFERENCES public.scheduler_runs(id) ON DELETE CASCADE,
  original_actor uuid, PRIMARY KEY(organization_id,run_id)
);
ALTER TABLE public.desktop_hosted_run_origins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_hosted_run_origins FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_translate_league_ref(org uuid,relation text,id uuid,links jsonb,generator boolean DEFAULT false) RETURNS uuid
LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE result uuid;
BEGIN
  IF id IS NULL THEN RETURN NULL; END IF;
  IF links IS NULL THEN
    IF relation='organizations' THEN
      IF id<>org THEN RAISE EXCEPTION 'This scheduling report names another organization.' USING ERRCODE='22023'; END IF;
      SELECT family_id INTO result FROM public.desktop_league_lineages WHERE organization_id=org;
      RETURN coalesce(result,org);
    END IF;
    RETURN public.desktop_record_lineage(org,relation,id);
  END IF;
  -- Facilities can be shared across seasons. Dated people, teams and runs must name the reviewed season.
  IF (links->'recordSeasons'->>id::text) IS NOT NULL AND (links->'recordSeasons'->>id::text)<>links->>'reviewSeason' THEN
    RAISE EXCEPTION 'The scheduling review refers to a record from another season.' USING ERRCODE='22023';
  END IF;
  result=(links#>>ARRAY[relation,id::text])::uuid;
  IF result IS NULL AND generator THEN RETURN id; END IF;
  IF result IS NULL THEN RAISE EXCEPTION 'The scheduling review needs a record from its original league (%).',relation USING ERRCODE='22023'; END IF;
  RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_translate_league_ref(uuid,text,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_hosted_run_kind(p jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
  SELECT coalesce(p->>'kind'='operationReceipt' AND p#>>'{receipt,outcome,kind}'='schedulerRun',false)
$fn$;
REVOKE ALL ON FUNCTION public.desktop_hosted_run_kind(jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- Immutable attribution crosses deployments separately from the accepting account.
CREATE FUNCTION public.desktop_received_run_actor(r public.scheduler_runs,p jsonb) RETURNS jsonb
LANGUAGE sql STABLE STRICT SET search_path='' AS $fn$
  SELECT coalesce((SELECT jsonb_set(p,'{receipt,actor}',coalesce(to_jsonb(o.original_actor),'null')) FROM public.desktop_hosted_run_origins o
    WHERE o.organization_id=r.organization_id AND o.run_id=r.id),p)
$fn$;
REVOKE ALL ON FUNCTION public.desktop_received_run_actor(public.scheduler_runs,jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_transfer_hosted_runs(org uuid,family uuid,portfolio jsonb,p_write boolean) RETURNS integer
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE records jsonb; links jsonb; item record; p jsonb; receipt jsonb; o jsonb; args jsonb; doc jsonb; schema jsonb;
  r public.scheduler_runs; submitted integer=0; actor uuid=auth.uid();
BEGIN
  IF actor IS NULL OR NOT public.is_org_admin(org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  IF family IS NULL OR p_write IS NULL OR jsonb_typeof(portfolio) IS DISTINCT FROM 'array' OR jsonb_array_length(portfolio)>100000 THEN
    RAISE EXCEPTION 'Review a complete league.' USING ERRCODE='22023'; END IF;
  SELECT jsonb_object_agg(x->>'lineage',x->'content') INTO records FROM jsonb_array_elements(portfolio) x;
  IF NOT EXISTS (SELECT FROM jsonb_each(records) x WHERE public.desktop_hosted_run_kind(x.value)) THEN RETURN 0; END IF;
  IF p_write THEN
    INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage)
      SELECT org,'scheduler_runs',gen_random_uuid(),x.key::uuid FROM jsonb_each(records) x WHERE public.desktop_hosted_run_kind(x.value);
    SELECT jsonb_object_agg(by_relation.rel,by_relation.ids) INTO links FROM (
      SELECT m.relation_name rel,jsonb_object_agg(m.lineage::text,m.local_id::text) ids FROM public.desktop_record_lineages m
        WHERE m.organization_id=org GROUP BY m.relation_name) by_relation;
  ELSE
    -- Validate the typed references against reviewed identities before the destination gets any rows.
    SELECT jsonb_object_agg(rel,ids) INTO links FROM (
      SELECT rel,jsonb_object_agg(key,key) ids FROM (
        SELECT x.key,CASE x.value->>'kind'
          WHEN 'season' THEN 'season_settings' WHEN 'division' THEN 'divisions' WHEN 'player' THEN 'players'
          WHEN 'coach' THEN 'coaches' WHEN 'team' THEN 'teams' WHEN 'rosterRun' THEN 'scheduler_runs'
          WHEN 'operationReceipt' THEN CASE WHEN public.desktop_hosted_run_kind(x.value) THEN 'scheduler_runs' WHEN x.value#>>'{receipt,operationKind}'='registrations' THEN 'import_jobs' END
          WHEN 'facility' THEN CASE x.value#>>'{data,kind}' WHEN 'field' THEN 'fields' WHEN 'practiceSlot' THEN 'practice_slots' WHEN 'gameSlot' THEN 'game_slots' END
          WHEN 'schedule' THEN CASE x.value#>>'{data,entry}' WHEN 'practice' THEN 'practice_assignments' WHEN 'game' THEN 'game_assignments' END END rel
        FROM jsonb_each(records) x) types WHERE rel IS NOT NULL GROUP BY rel) ids;
  END IF;
  links=coalesce(links,'{}')||jsonb_build_object('organizations',jsonb_build_object(family::text,org));
  links=links||jsonb_build_object('recordSeasons',coalesce((SELECT jsonb_object_agg(x.key,
    CASE x.value->>'kind' WHEN 'season' THEN x.key WHEN 'team' THEN records->(x.value->>'division')->>'season' ELSE x.value->>'season' END)
    FROM jsonb_each(records) x WHERE x.value->>'kind' IN ('season','division','team','player','coach','schedule','rosterRun','operationReceipt')), '{}'));
  FOR item IN SELECT key,value FROM jsonb_each(records) WHERE public.desktop_hosted_run_kind(value) LOOP
    p=item.value; receipt=p->'receipt'; o=receipt->'outcome'; args=o->'parameters';
    links=jsonb_set(links,'{reviewSeason}',p->'season');
    IF NOT extensions.jsonb_matches_schema($envelope${
  "type": "object",
  "additionalProperties": false,
  "properties": {
    "kind": {
      "const": "operationReceipt"
    },
    "season": {
      "$ref": "#/definitions/id"
    },
    "receipt": {
      "$ref": "#/definitions/receipt"
    }
  },
  "required": [
    "kind",
    "season",
    "receipt"
  ],
  "definitions": {
    "id": {
      "type": "string",
      "pattern": "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
    },
    "code": {
      "type": "string",
      "pattern": "^[A-Za-z0-9_.-]{1,96}$"
    },
    "count": {
      "type": "integer",
      "minimum": 0,
      "maximum": 999999999
    },
    "clock": {
      "type": "string",
      "format": "date-time",
      "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\\.[0-9]{6}Z$"
    },
    "receipt": {
      "type": "object",
      "additionalProperties": false,
      "properties": {
        "operationKind": {
          "const": "scheduler"
        },
        "source": {
          "const": "hosted"
        },
        "status": {
          "enum": [
            "completed",
            "completedWithWarnings",
            "failed",
            "needsFix"
          ]
        },
        "createdAt": {
          "$ref": "#/definitions/clock"
        },
        "completedAt": {
          "anyOf": [
            {
              "$ref": "#/definitions/clock"
            },
            {
              "type": "null"
            }
          ]
        },
        "actor": {
          "anyOf": [
            {
              "$ref": "#/definitions/id"
            },
            {
              "type": "null"
            }
          ]
        },
        "sourceLabel": {
          "type": "null"
        },
        "totalRows": {
          "type": "null"
        },
        "processedRows": {
          "type": "null"
        },
        "counts": {
          "const": {
            "created": null,
            "updated": null,
            "unchanged": null,
            "unmatched": null,
            "warnings": null,
            "errors": null,
            "deleted": null,
            "restored": null,
            "blocked": null
          }
        },
        "effectSet": {
          "const": {
            "kind": "unavailable",
            "reason": "sourceOnly"
          }
        },
        "outcome": {
          "$ref": "#/definitions/outcome"
        }
      },
      "required": [
        "operationKind",
        "source",
        "status",
        "createdAt",
        "completedAt",
        "actor",
        "sourceLabel",
        "totalRows",
        "processedRows",
        "counts",
        "effectSet",
        "outcome"
      ]
    },
    "outcome": {
      "type": "object",
      "additionalProperties": false,
      "properties": {
        "kind": {
          "const": "schedulerRun"
        },
        "scope": {
          "enum": [
            "team",
            "practice",
            "game"
          ]
        },
        "method": {
          "$ref": "#/definitions/code"
        },
        "seasonSettingsId": {
          "$ref": "#/definitions/id"
        },
        "startedAt": {
          "anyOf": [
            {
              "$ref": "#/definitions/clock"
            },
            {
              "type": "null"
            }
          ]
        },
        "updatedAt": {
          "$ref": "#/definitions/clock"
        },
        "parameters": {
          "type": "object",
          "additionalProperties": false,
          "properties": {
            "source": {
              "anyOf": [
                {
                  "$ref": "#/definitions/code"
                },
                {
                  "type": "null"
                }
              ]
            },
            "importJobId": {
              "anyOf": [
                {
                  "$ref": "#/definitions/id"
                },
                {
                  "type": "null"
                }
              ]
            },
            "arrivePublished": {
              "anyOf": [
                {
                  "type": "boolean"
                },
                {
                  "type": "null"
                }
              ]
            },
            "previousRunId": {
              "anyOf": [
                {
                  "$ref": "#/definitions/id"
                },
                {
                  "type": "null"
                }
              ]
            },
            "organizationId": {
              "$ref": "#/definitions/id"
            },
            "generationMode": {
              "$ref": "#/definitions/code"
            },
            "teamCount": {
              "$ref": "#/definitions/count"
            },
            "slotCount": {
              "$ref": "#/definitions/count"
            },
            "practiceOnlyTeamCount": {
              "$ref": "#/definitions/count"
            }
          },
          "required": [
            "source",
            "importJobId",
            "arrivePublished",
            "previousRunId"
          ]
        },
        "metrics": {
          "type": "object",
          "additionalProperties": false,
          "properties": {
            "restarts": {
              "type": "number"
            },
            "bestScore": {
              "type": "number"
            },
            "elapsedMs": {
              "type": "number"
            },
            "seedScore": {
              "type": "number"
            },
            "iterations": {
              "type": "number"
            },
            "improvement": {
              "type": "number"
            },
            "progress": {
              "type": "number"
            },
            "generatedTeams": {
              "type": "number"
            },
            "assignedPlayers": {
              "type": "number"
            },
            "overflowPlayers": {
              "type": "number"
            }
          }
        },
        "terminationReason": {
          "anyOf": [
            {
              "$ref": "#/definitions/code"
            },
            {
              "type": "null"
            }
          ]
        },
        "summary": {
          "type": "object",
          "additionalProperties": false,
          "properties": {
            "totalAssignments": {
              "anyOf": [
                {
                  "$ref": "#/definitions/count"
                },
                {
                  "type": "null"
                }
              ]
            },
            "source": {
              "anyOf": [
                {
                  "$ref": "#/definitions/code"
                },
                {
                  "type": "null"
                }
              ]
            }
          },
          "required": [
            "totalAssignments",
            "source"
          ]
        },
        "warnings": {
          "const": []
        },
        "notJudged": {
          "type": "array",
          "uniqueItems": true,
          "maxItems": 128,
          "items": {
            "$ref": "#/definitions/code"
          }
        },
        "gameReview": {
          "type": "object"
        },
        "practiceReview": {
          "type": "object"
        },
        "teamReview": {
          "type": "object"
        }
      },
      "required": [
        "kind",
        "scope",
        "method",
        "seasonSettingsId",
        "startedAt",
        "updatedAt",
        "parameters",
        "metrics",
        "terminationReason",
        "summary",
        "warnings",
        "notJudged"
      ]
    }
  }
}$envelope$::json,p)
      OR (SELECT count(*) FROM jsonb_object_keys(o) k WHERE k IN ('teamReview','practiceReview','gameReview'))>1
      OR o->>'method' IS DISTINCT FROM coalesce(args->>'source',args->>'generationMode','unrecorded') THEN
      RAISE EXCEPTION 'Review the original fields and method of the scheduling report.' USING ERRCODE='22023'; END IF;
    IF p#>>'{receipt,operationKind}' IS DISTINCT FROM 'scheduler' OR receipt->>'source' IS DISTINCT FROM 'hosted'
      OR records->(p->>'season')->>'league' IS DISTINCT FROM family::text OR o->>'seasonSettingsId' IS DISTINCT FROM p->>'season'
      OR coalesce(o->>'scope','') NOT IN ('game','practice','team') OR coalesce(receipt->>'status','') NOT IN ('completed','completedWithWarnings','failed','needsFix')
      OR receipt->>'createdAt' IS NULL OR o->>'updatedAt' IS NULL OR
      (receipt->>'actor' IS NOT NULL AND NOT pg_input_is_valid(receipt->>'actor','uuid')) THEN
      RAISE EXCEPTION 'The scheduler receipt needs its original season, status and times.' USING ERRCODE='22023'; END IF;
    r.organization_id=org; r.id=public.desktop_translate_league_ref(org,'scheduler_runs',item.key::uuid,links);
    r.season_settings_id=public.desktop_translate_league_ref(org,'season_settings',(p->>'season')::uuid,links);
    r.season_id=r.season_settings_id; r.run_type=o->>'scope';
    r.status=CASE receipt->>'status' WHEN 'completedWithWarnings' THEN 'completed_with_warnings' WHEN 'needsFix' THEN 'needs_manual_review' ELSE receipt->>'status' END;
    r.created_by=actor; r.started_at=(o->>'startedAt')::timestamptz; r.completed_at=(receipt->>'completedAt')::timestamptz;
    r.created_at=(receipt->>'createdAt')::timestamptz; r.updated_at=(o->>'updatedAt')::timestamptz;
    r.parameters=jsonb_strip_nulls((args-ARRAY['importJobId','arrivePublished','previousRunId','organizationId'])||jsonb_build_object(
      'import_job_id',public.desktop_translate_league_ref(org,'import_jobs',(args->>'importJobId')::uuid,links),
      'previous_run_id',public.desktop_translate_league_ref(org,'scheduler_runs',(args->>'previousRunId')::uuid,links),
      'arrive_published',args->'arrivePublished','organizationId',public.desktop_translate_league_ref(org,'organizations',(args->>'organizationId')::uuid,links)));
    r.results=jsonb_strip_nulls(jsonb_build_object('summary',o->'summary','warnings',o->'warnings','not_judged',o->'notJudged','terminationReason',o->'terminationReason')); r.metrics=o->'metrics';
    IF o ? 'teamReview' THEN
      schema=public.desktop_team_report_schema(); doc=o->'teamReview';
      IF r.run_type<>'team' OR NOT extensions.jsonb_matches_schema(schema::json,doc) THEN RAISE EXCEPTION 'Review the saved team report and its assignments.' USING ERRCODE='22023'; END IF;
      doc=public.desktop_team_report_value(org,doc,schema,schema->'definitions',links);
      r.parameters=doc->'parameters'; r.results=doc->'results'; r.metrics=doc->'metrics';
    ELSIF o ? 'practiceReview' THEN
      doc=o->'practiceReview';
      IF r.run_type<>'practice' OR NOT public.desktop_valid_practice_report(doc) THEN RAISE EXCEPTION 'Review the practice report and its references.' USING ERRCODE='22023'; END IF;
      doc=public.desktop_practice_report_ids(org,doc,ARRAY[]::text[],links); r.parameters=doc->'parameters'; r.results=doc->'results';
      IF doc?'optimizerMetrics' THEN r.metrics=doc->'optimizerMetrics'; END IF;
    ELSIF o ? 'gameReview' THEN
      doc=o->'gameReview';
      IF r.run_type<>'game' OR NOT public.desktop_valid_game_review(doc) THEN RAISE EXCEPTION 'Review the saved game report and its fixtures.' USING ERRCODE='22023'; END IF;
      doc=public.desktop_game_review_lineages(org,doc,links);
      IF doc?'metricTerminationReason' THEN r.metrics=r.metrics||jsonb_build_object('terminationReason',doc->'metricTerminationReason'); END IF;
      r.results=r.results||(doc-'metricTerminationReason');
    END IF;
    IF p_write THEN
      -- Round-trip through the same projector as the regular reader before inserting.
      IF jsonb_set(public.desktop_run_receipt(r),'{receipt,actor}',receipt->'actor') IS DISTINCT FROM p THEN
        RAISE EXCEPTION 'The destination cannot reproduce the reviewed % scheduler record.',r.run_type USING ERRCODE='22023'; END IF;
      INSERT INTO public.scheduler_runs(id,organization_id,season_settings_id,season_id,run_type,status,parameters,results,metrics,created_by,started_at,completed_at,created_at,updated_at)
        VALUES(r.id,org,r.season_settings_id,r.season_id,r.run_type,r.status,r.parameters,r.results,r.metrics,actor,r.started_at,r.completed_at,r.created_at,r.updated_at);
      INSERT INTO public.desktop_hosted_run_origins VALUES(org,r.id,(receipt->>'actor')::uuid);
    END IF;
    submitted=submitted+1;
  END LOOP;
  RETURN submitted;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_transfer_hosted_runs(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;


CREATE FUNCTION public.desktop_transfer_fixture_sources(org uuid,family uuid,portfolio jsonb,p_write boolean) RETURNS integer
LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE items jsonb; entry record; p jsonb; fixture jsonb; run jsonb; typ text; dest uuid; target uuid; n integer=0;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_org_admin(org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
  IF family IS NULL OR p_write IS NULL OR jsonb_typeof(portfolio) IS DISTINCT FROM 'array' OR jsonb_array_length(portfolio)>100000 THEN
    RAISE EXCEPTION 'Review a complete league.' USING ERRCODE='22023'; END IF;
  SELECT jsonb_object_agg(v->>'lineage',v->'content') INTO items FROM jsonb_array_elements(portfolio) v;
  FOR entry IN SELECT key,value FROM jsonb_each(items) WHERE value->>'kind'='fixtureSource' LOOP
    p=entry.value; fixture=items->(p->>'fixture'); run=items->(p->>'run'); typ=fixture#>>'{data,entry}';
    IF p-ARRAY['kind','run','fixture','season']<>'{}' OR p->>'season' IS NULL OR p->>'fixture' IS NULL OR p->>'run' IS NULL
      OR items->(p->>'season')->>'league' IS DISTINCT FROM family::text
      OR fixture->>'kind' IS DISTINCT FROM 'schedule' OR coalesce(typ,'') NOT IN ('game','practice')
      OR fixture->>'season' IS DISTINCT FROM p->>'season' OR run->>'season' IS DISTINCT FROM p->>'season'
      OR public.desktop_hosted_run_kind(run) IS NOT TRUE OR run#>>'{receipt,outcome,scope}' IS DISTINCT FROM typ
      OR public.desktop_fixture_source_key((p->>'fixture')::uuid) IS DISTINCT FROM entry.key::uuid THEN
      RAISE EXCEPTION 'The source must identify the original fixture, scheduling run and season.' USING ERRCODE='22023'; END IF;
    IF p_write THEN
      SELECT m.local_id INTO STRICT dest FROM public.desktop_record_lineages m WHERE m.organization_id=org AND m.lineage=(p->>'fixture')::uuid AND
        m.relation_name=CASE typ WHEN 'game' THEN 'game_assignments' ELSE 'practice_assignments' END;
      SELECT m.local_id INTO STRICT target FROM public.desktop_record_lineages m WHERE m.organization_id=org AND m.lineage=(p->>'run')::uuid AND m.relation_name='scheduler_runs';
      IF typ='practice' THEN
        UPDATE public.practice_assignments SET run_id=target WHERE id=dest AND organization_id=org AND (run_id IS NULL OR run_id=target);
        IF NOT FOUND THEN RAISE EXCEPTION 'The practice already belongs to another run.' USING ERRCODE='40001'; END IF;
      ELSIF NOT EXISTS(SELECT FROM public.game_assignments WHERE id=dest AND organization_id=org AND run_id=target) THEN
        RAISE EXCEPTION 'The game was not received under its original run.' USING ERRCODE='22023'; END IF;
    END IF;
    n=n+1;
  END LOOP;
  RETURN n;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_transfer_fixture_sources(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.desktop_team_report_value(org uuid,doc jsonb,shape jsonb,defs jsonb,links jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE child jsonb; result jsonb; field record; relation text; id uuid; family uuid; n text;
BEGIN
  IF doc='null'::jsonb THEN RETURN doc; END IF;
  IF shape ? '$ref' THEN
    n=substr(shape->>'$ref',15);
    RETURN public.desktop_team_report_value(org,doc,defs->n,defs,links);
  END IF;
  IF shape ? 'anyOf' THEN
    RETURN public.desktop_team_report_value(org,doc,shape#>'{anyOf,0}',defs,links);
  END IF;
  relation=shape->>'x-squadlogic-relation';
  IF relation IS NOT NULL THEN
    IF shape ? 'x-squadlogic-generator' AND NOT pg_input_is_valid(doc#>>'{}','uuid') THEN RETURN doc; END IF;
    id=(doc#>>'{}')::uuid;
    RETURN to_jsonb(public.desktop_translate_league_ref(org,relation,id,links,shape ? 'x-squadlogic-generator'));
  END IF;
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_team_report_value(org,a.v,shape->'items',defs,links) ORDER BY a.ord),'[]')
      INTO result FROM jsonb_array_elements(doc) WITH ORDINALITY a(v,ord);
    RETURN result;
  END IF;
  IF jsonb_typeof(doc)='object' THEN
    result='{}';
    FOR field IN SELECT * FROM jsonb_each(doc) LOOP
      child=coalesce(shape->'properties'->field.key,shape->'additionalProperties');
      IF jsonb_typeof(child) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'The report contains an unrecognized field.' USING ERRCODE='22023'; END IF;
      result=result||jsonb_build_object(field.key,public.desktop_team_report_value(org,field.value,child,defs,links));
    END LOOP;
    RETURN result;
  END IF;
  RETURN doc;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_team_report_value(uuid,jsonb,jsonb,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.desktop_practice_report_ids(org uuid,doc jsonb,loc text[],links jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE row record; relation text; result jsonb; key text; family uuid;
BEGIN
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_practice_report_ids(org,x.v,loc||ARRAY['[]'],links) ORDER BY x.pos),'[]') INTO result
      FROM jsonb_array_elements(doc) WITH ORDINALITY x(v,pos);
    RETURN result;
  END IF;
  IF jsonb_typeof(doc)<>'object' THEN RETURN doc; END IF;
  result='{}';
  FOR row IN SELECT * FROM jsonb_each(doc) LOOP
    key=row.key;
    IF loc=ARRAY['results','coachLoad'] THEN
      key=public.desktop_translate_league_ref(org,'coaches',row.key::uuid,links)::text;
    END IF;
    relation=CASE WHEN loc=ARRAY['results','assignments','[]'] AND key='id' THEN 'practice_assignments'
      WHEN loc=ARRAY['results','assignments','[]'] AND key='teamId' THEN 'teams'
      WHEN key='slotId' AND loc IN (ARRAY['results','assignments','[]'],ARRAY['results','slotUtilization','[]'],ARRAY['results','edgeEvaluation','slotUtilization','[]']) THEN 'practice_slots'
      WHEN key='baseSlotId' AND loc IN (ARRAY['results','baseSlotDistribution','[]'],ARRAY['results','underutilizedBaseSlots','[]']) THEN 'practice_slots'
      WHEN key='baseSlotId' AND loc[1:2]=ARRAY['results','divisionBaseSlotDistribution'] AND loc[4:5]=ARRAY['baseSlots','[]'] THEN 'practice_slots' END;
    IF loc=ARRAY['parameters'] AND key='organizationId' THEN
      result=result||jsonb_build_object(key,public.desktop_translate_league_ref(org,'organizations',(row.value#>>'{}')::uuid,links));
    ELSIF relation IS NOT NULL THEN
      result=result||jsonb_build_object(key,public.desktop_translate_league_ref(org,relation,(row.value#>>'{}')::uuid,links));
    ELSE
      result=result||jsonb_build_object(key,public.desktop_practice_report_ids(org,row.value,loc||ARRAY[row.key],links));
    END IF;
  END LOOP;
  RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_practice_report_ids(uuid,jsonb,text[],jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.desktop_game_review_lineages(org uuid,doc jsonb,links jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE entry record; mapped jsonb=doc; relation text;
BEGIN
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_game_review_lineages(org,a.v,links) ORDER BY a.pos),'[]') INTO mapped
      FROM jsonb_array_elements(doc) WITH ORDINALITY a(v,pos);
  ELSIF jsonb_typeof(doc)='object' THEN
    FOR entry IN SELECT * FROM jsonb_each(doc) LOOP
      relation=CASE entry.key WHEN 'homeTeamId' THEN 'teams' WHEN 'awayTeamId' THEN 'teams' WHEN 'teamId' THEN 'teams'
        WHEN 'slotId' THEN 'game_slots' WHEN 'fieldId' THEN 'fields' END;
      IF relation IS NOT NULL AND entry.value<>'null' THEN
        mapped=jsonb_set(mapped,ARRAY[entry.key],to_jsonb(public.desktop_translate_league_ref(org,relation,(entry.value#>>'{}')::uuid,links)));
      ELSIF jsonb_typeof(entry.value) IN ('array','object') THEN
        mapped=jsonb_set(mapped,ARRAY[entry.key], public.desktop_game_review_lineages(org,entry.value,links));
      END IF;
    END LOOP;
  END IF;
  RETURN mapped;
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_game_review_lineages(uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $change$ DECLARE fn regprocedure='public.desktop_team_report_value(uuid,jsonb,jsonb,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '657d3d05b715c609241be24903b03ba8' THEN RAISE EXCEPTION 'Unexpected desktop_team_report_value body'; END IF;
  stmt=replace(stmt,$part$
DECLARE child jsonb; result jsonb; field record; relation text; id uuid; family uuid; n text;
BEGIN
  IF doc='null'::jsonb THEN RETURN doc; END IF;
  IF shape ? '$ref' THEN
    n=substr(shape->>'$ref',15);
    RETURN public.desktop_team_report_value(org,doc,defs->n,defs);
  END IF;
  IF shape ? 'anyOf' THEN
    RETURN public.desktop_team_report_value(org,doc,shape#>'{anyOf,0}',defs);
  END IF;
  relation=shape->>'x-squadlogic-relation';
  IF relation IS NOT NULL THEN
    IF shape ? 'x-squadlogic-generator' AND NOT pg_input_is_valid(doc#>>'{}','uuid') THEN RETURN doc; END IF;
    id=(doc#>>'{}')::uuid;
    IF relation='organizations' THEN
      IF id<>org THEN RAISE EXCEPTION 'The saved team review names another organization.' USING ERRCODE='22023'; END IF;
      SELECT family_id INTO family FROM public.desktop_league_lineages WHERE organization_id=org;
      RETURN to_jsonb(coalesce(family,org));
    END IF;
    RETURN to_jsonb(public.desktop_record_lineage(org,relation,id));
  END IF;
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_team_report_value(org,a.v,shape->'items',defs) ORDER BY a.ord),'[]')
      INTO result FROM jsonb_array_elements(doc) WITH ORDINALITY a(v,ord);
    RETURN result;
  END IF;
  IF jsonb_typeof(doc)='object' THEN
    result='{}';
    FOR field IN SELECT * FROM jsonb_each(doc) LOOP
      child=coalesce(shape->'properties'->field.key,shape->'additionalProperties');
      IF jsonb_typeof(child) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'The report contains an unrecognized field.' USING ERRCODE='22023'; END IF;
      result=result||jsonb_build_object(field.key,public.desktop_team_report_value(org,field.value,child,defs));
    END LOOP;
    RETURN result;
  END IF;
  RETURN doc;
END $part$,$part$
BEGIN
  RETURN public.desktop_team_report_value(org,doc,shape,defs,NULL::jsonb);
END $part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'd2efc83fbe9118f47a2cd0a902028819' THEN RAISE EXCEPTION 'Unexpected desktop_team_report_value body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_practice_report_ids(uuid,jsonb,text[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'ac6f4b2013d1dd0c808e2dbcf5a680b5' THEN RAISE EXCEPTION 'Unexpected desktop_practice_report_ids body'; END IF;
  stmt=replace(stmt,$part$
DECLARE row record; relation text; result jsonb; key text; family uuid;
BEGIN
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_practice_report_ids(org,x.v,loc||ARRAY['[]']) ORDER BY x.pos),'[]') INTO result
      FROM jsonb_array_elements(doc) WITH ORDINALITY x(v,pos);
    RETURN result;
  END IF;
  IF jsonb_typeof(doc)<>'object' THEN RETURN doc; END IF;
  result='{}';
  FOR row IN SELECT * FROM jsonb_each(doc) LOOP
    key=row.key;
    IF loc=ARRAY['results','coachLoad'] THEN
      key=public.desktop_record_lineage(org,'coaches',row.key::uuid)::text;
    END IF;
    relation=CASE WHEN loc=ARRAY['results','assignments','[]'] AND key='id' THEN 'practice_assignments'
      WHEN loc=ARRAY['results','assignments','[]'] AND key='teamId' THEN 'teams'
      WHEN key='slotId' AND loc IN (ARRAY['results','assignments','[]'],ARRAY['results','slotUtilization','[]'],ARRAY['results','edgeEvaluation','slotUtilization','[]']) THEN 'practice_slots'
      WHEN key='baseSlotId' AND loc IN (ARRAY['results','baseSlotDistribution','[]'],ARRAY['results','underutilizedBaseSlots','[]']) THEN 'practice_slots'
      WHEN key='baseSlotId' AND loc[1:2]=ARRAY['results','divisionBaseSlotDistribution'] AND loc[4:5]=ARRAY['baseSlots','[]'] THEN 'practice_slots' END;
    IF loc=ARRAY['parameters'] AND key='organizationId' THEN
      SELECT family_id INTO family FROM public.desktop_league_lineages WHERE organization_id=org;
      result=result||jsonb_build_object(key,coalesce(family,org));
    ELSIF relation IS NOT NULL THEN
      result=result||jsonb_build_object(key,public.desktop_record_lineage(org,relation,(row.value#>>'{}')::uuid));
    ELSE
      result=result||jsonb_build_object(key,public.desktop_practice_report_ids(org,row.value,loc||ARRAY[row.key]));
    END IF;
  END LOOP;
  RETURN result;
END $part$,$part$
BEGIN
  RETURN public.desktop_practice_report_ids(org,doc,loc,NULL::jsonb);
END $part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'abe560cf120b575ae44325acbc203c1d' THEN RAISE EXCEPTION 'Unexpected desktop_practice_report_ids body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_game_review_lineages(uuid,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '2300a9781698dbd5849254a77a6346f8' THEN RAISE EXCEPTION 'Unexpected desktop_game_review_lineages body'; END IF;
  stmt=replace(stmt,$part$
DECLARE entry record; mapped jsonb=doc; relation text;
BEGIN
  IF jsonb_typeof(doc)='array' THEN
    SELECT coalesce(jsonb_agg(public.desktop_game_review_lineages(org,a.v) ORDER BY a.pos),'[]') INTO mapped
      FROM jsonb_array_elements(doc) WITH ORDINALITY a(v,pos);
  ELSIF jsonb_typeof(doc)='object' THEN
    FOR entry IN SELECT * FROM jsonb_each(doc) LOOP
      relation=CASE entry.key WHEN 'homeTeamId' THEN 'teams' WHEN 'awayTeamId' THEN 'teams' WHEN 'teamId' THEN 'teams'
        WHEN 'slotId' THEN 'game_slots' WHEN 'fieldId' THEN 'fields' END;
      IF relation IS NOT NULL AND entry.value<>'null' THEN
        mapped=jsonb_set(mapped,ARRAY[entry.key],to_jsonb(public.desktop_record_lineage(org,relation,(entry.value#>>'{}')::uuid)));
      ELSIF jsonb_typeof(entry.value) IN ('array','object') THEN
        mapped=jsonb_set(mapped,ARRAY[entry.key], public.desktop_game_review_lineages(org,entry.value));
      END IF;
    END LOOP;
  END IF;
  RETURN mapped;
END $part$,$part$
BEGIN
  RETURN public.desktop_game_review_lineages(org,doc,NULL::jsonb);
END $part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '9fb4aaa7df62acde211a709e8438a55f' THEN RAISE EXCEPTION 'Unexpected desktop_game_review_lineages body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_core_projection(uuid,uuid)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '192650f900b5624ceae6eb5c9d7d4b52' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
  stmt=replace(stmt,$part$public.desktop_run_receipt(r::public.scheduler_runs)),r.updated_at$part$,$part$public.desktop_received_run_actor(r::public.scheduler_runs,public.desktop_run_receipt(r::public.scheduler_runs))),r.updated_at$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7076783c56e6491b5d91123d6f1aaabc' THEN RAISE EXCEPTION 'Unexpected desktop_core_projection body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_transfer_games(uuid,uuid,jsonb,boolean)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f5e28e8c02c1de145d0c78b2d99048c7' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_games body'; END IF;
  stmt=replace(stmt,$part$host_season=(mapped->>season)::uuid; holder=(runs->>season)::uuid;$part$,$part$host_season=(mapped->>season)::uuid;
        SELECT (mapped->>(link.value->>'run'))::uuid INTO holder FROM jsonb_each(records) link
          WHERE link.value->>'kind'='fixtureSource' AND link.value->>'fixture'=row_data.key;
        holder=coalesce(holder,(runs->>season)::uuid);$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'ccd1d5dd8954198dcafe42fc55b089a4' THEN RAISE EXCEPTION 'Unexpected desktop_transfer_games body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_preview_organization_changes(uuid,uuid,uuid,bigint,jsonb)'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '7b4195eb0ed5fc62ac55bdafb3376efb' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_games(p_organization_id,p_family_id,portfolio,false);$part$,$part$PERFORM public.desktop_transfer_hosted_runs(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_games(p_organization_id,p_family_id,portfolio,false);
        PERFORM public.desktop_transfer_fixture_sources(p_organization_id,p_family_id,portfolio,false);$part$);
  stmt=replace(stmt,$part$public.desktop_evaluation_kind(o)$part$,$part$(public.desktop_evaluation_kind(o) OR public.desktop_hosted_run_kind(o) OR o->>'kind'='fixtureSource')$part$);
  stmt=replace(stmt,$part$public.desktop_evaluation_kind(incoming)$part$,$part$(public.desktop_evaluation_kind(incoming) OR public.desktop_hosted_run_kind(incoming) OR incoming->>'kind'='fixtureSource')$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'f3dd36d7ec01e7b6a12ddef59b19a4ed' THEN RAISE EXCEPTION 'Unexpected desktop_preview_organization_changes body'; END IF;
END $change$;
DO $change$ DECLARE fn regprocedure='public.desktop_apply_organization_changes(uuid,uuid,uuid,uuid[])'::regprocedure; stmt text=pg_get_functiondef(fn); BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM '24113ea4ebf144fd9dd01071761415ae' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
  stmt=replace(stmt,$part$PERFORM public.desktop_transfer_games(p_organization_id,s.family_id,portfolio,true);$part$,$part$PERFORM public.desktop_transfer_hosted_runs(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_games(p_organization_id,s.family_id,portfolio,true);
        PERFORM public.desktop_transfer_fixture_sources(p_organization_id,s.family_id,portfolio,true);$part$);
  stmt=replace(stmt,$part$public.desktop_evaluation_kind(item.proposal->'after')$part$,$part$(public.desktop_evaluation_kind(item.proposal->'after') OR public.desktop_hosted_run_kind(item.proposal->'after') OR item.proposal->'after'->>'kind'='fixtureSource')$part$);
  EXECUTE stmt;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'abb226931de12c10c145e2618deaa7c5' THEN RAISE EXCEPTION 'Unexpected desktop_apply_organization_changes body'; END IF;
END $change$;

-- Run origins are durable evidence when a later schedule import is undone.
DO $rollback$ DECLARE fn regprocedure='public.rollback_game_import_job(uuid)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'b1ed6c6ae7ad6f878ad7c6163a24ab0d' THEN RAISE EXCEPTION 'Unexpected game rollback definition'; END IF;
  EXECUTE replace(pg_get_functiondef(fn),$before$AND NOT EXISTS (SELECT 1 FROM public.desktop_imported_roster_runs roster WHERE roster.run_id = sr.id)$before$,$after$AND NOT EXISTS (SELECT 1 FROM public.desktop_imported_roster_runs roster WHERE roster.run_id = sr.id)
       AND NOT EXISTS (SELECT 1 FROM public.desktop_hosted_run_origins origin WHERE origin.run_id = sr.id)$after$);
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=fn) IS DISTINCT FROM 'a3fcb0151025d96f11c4c8a7b9dd2ea5' THEN RAISE EXCEPTION 'The two game rollback passes disagree'; END IF;
END $rollback$;
