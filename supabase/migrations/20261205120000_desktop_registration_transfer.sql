-- Only the reviewed first transfer may populate these ordinary league rows.
-- pg_jsonschema is provided by Supabase PostgreSQL. Leave it installed on rollback
-- because another application feature or an operator may already use it.
CREATE EXTENSION IF NOT EXISTS pg_jsonschema WITH SCHEMA extensions;

-- Local authors may have no identity on this deployment. Never substitute their
-- UUID for a server account. Preserve the source clock text and nullable choices.
CREATE TABLE public.desktop_registration_origins (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    relation_name text NOT NULL CHECK (relation_name IN ('players','coaches','divisions')),
    local_id uuid NOT NULL,
    original_actor uuid, original_time text,
    requested_division text, unknown_play_up boolean NOT NULL DEFAULT false,
    omitted_player_keys text[] NOT NULL DEFAULT '{}',
    omitted_band boolean NOT NULL DEFAULT false, omitted_rules boolean NOT NULL DEFAULT false,
    PRIMARY KEY (organization_id,relation_name,local_id)
);
CREATE TABLE public.desktop_imported_roster_runs (
    organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    run_id uuid PRIMARY KEY REFERENCES public.scheduler_runs(id) ON DELETE CASCADE,
    content jsonb NOT NULL CHECK (content->>'kind'='rosterRun'),
    host_fingerprint bytea NOT NULL
);
ALTER TABLE public.desktop_registration_origins ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.desktop_imported_roster_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.desktop_registration_origins,public.desktop_imported_roster_runs FROM PUBLIC,anon,authenticated,service_role;

-- A web registration edit supersedes the imported attribution. Other edits,
-- such as assigning a player to a team, leave it intact.
CREATE FUNCTION public.desktop_registration_edited() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE changed text[]; relevant text[];
BEGIN
    relevant=CASE TG_TABLE_NAME WHEN 'players' THEN ARRAY['division_id','first_name','last_name','preferred_name','external_registration_id','natural_age','gender','grade','status','skill_tier','years_played','play_up_requested','willing_to_coach','buddy_request','mutual_buddy_code','custom_attributes','rating']
          ELSE ARRAY['full_name','email','status','certifications','can_coach_multiple_teams','player_id'] END;
    SELECT array_agg(k) INTO changed FROM unnest(relevant) k WHERE to_jsonb(OLD)->k IS DISTINCT FROM to_jsonb(NEW)->k;
    IF changed IS NOT NULL THEN
        UPDATE public.desktop_registration_origins SET original_actor=NULL,original_time=NULL,
            unknown_play_up=unknown_play_up AND NOT ('play_up_requested'=ANY(changed)),
            requested_division=CASE WHEN 'division_id'=ANY(changed) THEN
               (SELECT name FROM public.divisions WHERE organization_id=NEW.organization_id AND id=(to_jsonb(NEW)->>'division_id')::uuid) ELSE requested_division END,
            omitted_player_keys=ARRAY(SELECT k FROM unnest(omitted_player_keys) k WHERE NOT(k=ANY(changed))
                AND NOT(k='division_name' AND 'division_id'=ANY(changed)))
          WHERE organization_id=NEW.organization_id AND relation_name=TG_TABLE_NAME AND local_id=NEW.id;
    END IF;
    RETURN NULL;
END;
$fn$;
CREATE TRIGGER desktop_registration_edited AFTER UPDATE ON public.players FOR EACH ROW EXECUTE FUNCTION public.desktop_registration_edited();
CREATE TRIGGER desktop_registration_edited AFTER UPDATE ON public.coaches FOR EACH ROW EXECUTE FUNCTION public.desktop_registration_edited();

-- An administrator can explicitly choose "no" where the local import reported
-- no answer. PostgreSQL's stored false alone cannot distinguish those states.
CREATE FUNCTION public.desktop_registration_play_up_answered() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
    UPDATE public.desktop_registration_origins SET original_actor=NULL,original_time=NULL,unknown_play_up=false,
        omitted_player_keys=array_remove(omitted_player_keys,'play_up_requested')
       WHERE organization_id=NEW.organization_id AND relation_name='players' AND local_id=NEW.id AND unknown_play_up;
    RETURN NULL;
END;
$fn$;
CREATE TRIGGER desktop_registration_play_up_answered AFTER UPDATE OF play_up_requested ON public.players
    FOR EACH ROW EXECUTE FUNCTION public.desktop_registration_play_up_answered();

-- PostgreSQL fires UPDATE OF for every column named by the writer. Keep unanswered
-- registration fields out of that target list, including rows in a mixed reimport.
DO $write_intent$
DECLARE target regprocedure='public.apply_player_patch(uuid,jsonb)'::regprocedure; definition text;
BEGIN
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '05d6a2dc61a8c1919292e28d8f3b7eb9' THEN RAISE EXCEPTION 'Unexpected apply_player_patch body'; END IF;
    definition=replace(pg_get_functiondef(target),chr(13),'');
    definition=replace(definition,$part$        play_up_requested = COALESCE(CASE WHEN p_sanitized ? 'play_up_requested' THEN (p_sanitized->>'play_up_requested')::boolean END, p.play_up_requested),
$part$,$part$        -- Only an explicit play-up answer updates its import provenance below.
$part$);
    definition=replace(definition,$part$    -- team_players is the relational source of truth$part$,$part$    IF p_sanitized->>'play_up_requested' IS NOT NULL THEN
        UPDATE public.players SET play_up_requested=(p_sanitized->>'play_up_requested')::boolean WHERE id=p_player_id;
    END IF;

    -- team_players is the relational source of truth$part$);
    EXECUTE definition;
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '1d8aaf794fce37bbd30970ae55a898c3' THEN RAISE EXCEPTION 'Unexpected apply_player_patch body'; END IF;
END $write_intent$;
DO $write_intent$
DECLARE target regprocedure='public.finalize_import_job(uuid,jsonb)'::regprocedure; definition text;
BEGIN
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '4cd431c8d42791bed185b6a60e22e111' THEN RAISE EXCEPTION 'Unexpected finalize_import_job body'; END IF;
    definition=replace(pg_get_functiondef(target),chr(13),'');
    definition=replace(definition,$part$    v_created_divisions integer := 0;$part$,$part$    v_created_divisions integer := 0;
    v_play_up_answers jsonb;$part$);
    definition=replace(definition,$part$            play_up_requested = COALESCE(de.play_up_requested, p.play_up_requested),
$part$,$part$            -- Apply the available play-up answers to the matched players below.
$part$);
    definition=replace(definition,$part$    )
    INTO v_result;$part$,$part$    ), (SELECT jsonb_object_agg(m.player_id::text, de.play_up_requested)
        FROM existing_matches m JOIN deduped_external de ON de.staging_id=m.staging_id
        WHERE de.play_up_requested IS NOT NULL)
    INTO v_result, v_play_up_answers;

    IF v_play_up_answers IS NOT NULL THEN
        UPDATE public.players p SET play_up_requested=a.value::boolean
        FROM jsonb_each_text(v_play_up_answers) a WHERE p.id=a.key::uuid AND p.organization_id=v_job.organization_id;
    END IF;$part$);
    EXECUTE definition;
    IF (SELECT md5(replace(prosrc,chr(13),'')) FROM pg_proc WHERE oid=target) IS DISTINCT FROM '88663c9364a5340d2fa7b5bb11077819' THEN RAISE EXCEPTION 'Unexpected finalize_import_job body'; END IF;
END $write_intent$;

-- An edit to a child link is an edit to the coach even on the ordinary web
-- form that changes only the separate registration-requests table.
CREATE FUNCTION public.desktop_registration_child_edited() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE org uuid; person uuid;
BEGIN
    FOR org,person IN SELECT DISTINCT t.o,t.c FROM (VALUES
        (CASE WHEN TG_OP<>'INSERT' THEN OLD.organization_id END,CASE WHEN TG_OP<>'INSERT' THEN OLD.coach_id END),
        (CASE WHEN TG_OP<>'DELETE' THEN NEW.organization_id END,CASE WHEN TG_OP<>'DELETE' THEN NEW.coach_id END)) t(o,c) WHERE t.c IS NOT NULL LOOP
        UPDATE public.desktop_registration_origins SET original_actor=NULL,original_time=NULL
          WHERE organization_id=org AND relation_name='coaches' AND local_id=person;
        PERFORM public.desktop_record_version_touch(org,'coaches',person);
    END LOOP;
    RETURN NULL;
END;
$fn$;
CREATE TRIGGER desktop_registration_child_edited AFTER INSERT OR UPDATE OF player_id,coach_id,slot OR DELETE ON public.coach_team_requests
    FOR EACH ROW EXECUTE FUNCTION public.desktop_registration_child_edited();

CREATE FUNCTION public.desktop_registration_origin_removed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
    DELETE FROM public.desktop_registration_origins WHERE organization_id=OLD.organization_id AND relation_name=TG_TABLE_NAME AND local_id=OLD.id;
    RETURN NULL;
END;
$fn$;
CREATE TRIGGER desktop_registration_origin_removed AFTER DELETE ON public.players FOR EACH ROW EXECUTE FUNCTION public.desktop_registration_origin_removed();
CREATE TRIGGER desktop_registration_origin_removed AFTER DELETE ON public.coaches FOR EACH ROW EXECUTE FUNCTION public.desktop_registration_origin_removed();
CREATE TRIGGER desktop_registration_origin_removed AFTER DELETE ON public.divisions FOR EACH ROW EXECUTE FUNCTION public.desktop_registration_origin_removed();
CREATE FUNCTION public.desktop_registration_kind(p jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
    SELECT coalesce(p->>'kind' IN ('division','player','coach','team','rosterRun') OR
        (p->>'kind'='operationReceipt' AND p#>>'{receipt,operationKind}' IN ('registrations','coaches') AND p#>>'{receipt,outcome,kind}'='import') OR
        (p->>'kind'='history' AND p->>'action' IN ('createDivision','applyRegistrations','setPlayerStatus','applyPeople','setTeamCoaches','saveRoster','saveDivisionRosterLimits','saveDivisionAgeBand','changeTeam')),false)
$fn$;

-- The closed wire schema also applies to historical before/after images. In
-- particular their nested player objects cannot carry an unrecognized column.
CREATE FUNCTION public.desktop_registration_valid_batch(p jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path='' AS $fn$
    SELECT extensions.jsonb_matches_schema($schema$
{
  "$schema": "http://json-schema.org/draft-07/schema#",
  "type": "array", "maxItems": 100000,
  "items": {"oneOf": [
    {"$ref":"#/definitions/division"},
    {"$ref":"#/definitions/player"},
    {"$ref":"#/definitions/coach"},
    {"$ref":"#/definitions/team"},
    {"$ref":"#/definitions/rosterRun"},
    {"$ref":"#/definitions/history"},
    {"$ref":"#/definitions/importReceipt"}
  ]},
  "definitions": {
    "id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"},
    "name": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^\\u0000-\\u001F\\u007F]+$","allOf":[{"pattern":"\\S"}]},
    "label": {"type":"string","minLength":1,"maxLength":500,"pattern":"^[^\\u0000-\\u001F\\u007F]+$","allOf":[{"pattern":"\\S"}]},
    "at": {"type":"string","format":"date-time","pattern":"^\\d{4}-\\d{2}-\\d{2}T.*(Z|[+-]\\d{2}:\\d{2})$"},
    "date": {"type":"string","format":"date","pattern":"^\\d{4}-\\d{2}-\\d{2}$"},
    "limits": {
      "type": "object",
      "properties": {
        "minRosterSize": {"type":"integer","minimum":1,"maximum":10000},
        "maxRosterSize": {"type":"integer","minimum":1,"maximum":10000},
        "targetTeamSize": {"type":"integer","minimum":1,"maximum":10000}
      },
      "required": ["minRosterSize","maxRosterSize","targetTeamSize"],
      "additionalProperties": false
    },
    "band": {
      "type": "object",
      "properties": {
        "minAge": {"anyOf":[{"type":"integer","minimum":1,"maximum":25},{"type":"null"}]},
        "maxAge": {"anyOf":[{"type":"integer","minimum":1,"maximum":25},{"type":"null"}]},
        "genderPolicy": {"anyOf":[{"enum":["coed","girls","boys"]},{"type":"null"}]},
        "birthdateStart": {"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]},
        "birthdateEnd": {"anyOf":[{"$ref":"#/definitions/date"},{"type":"null"}]}
      },
      "required": ["minAge","maxAge","genderPolicy","birthdateStart","birthdateEnd"],
      "additionalProperties": false
    },
    "rules": {
      "type": "object",
      "properties": {
        "practicesPerWeek": {"type":"integer","minimum":0,"maximum":7},
        "practiceOnly": {"type":"boolean"},
        "practiceMinutes": {"type":"integer","minimum":15,"maximum":240},
        "practicePairs": {"type":"array","items":{"enum":["mon-wed","tue-thu","wed-fri"]},"maxItems":100000,"uniqueItems":true}
      },
      "required": ["practicesPerWeek","practiceOnly"],
      "additionalProperties": false
    },
    "attrs": {
      "type": "object",
      "properties": {
        "first_name": {"$ref":"#/definitions/label"},
        "last_name": {"$ref":"#/definitions/label"},
        "status": {"enum":["active","inactive","pending","waitlist"]},
        "preferred_name": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "external_registration_id": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "division_name": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "gender": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "grade": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "buddy_request": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "mutual_buddy_code": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "natural_age": {"anyOf":[{"type":"integer","minimum":1,"maximum":25},{"type":"null"}]},
        "years_played": {"anyOf":[{"type":"integer","minimum":0,"maximum":30},{"type":"null"}]},
        "skill_tier": {"anyOf":[{"enum":["novice","developing","advanced"]},{"type":"null"}]},
        "willing_to_coach": {"anyOf":[{"type":"boolean"},{"type":"null"}]},
        "play_up_requested": {"anyOf":[{"type":"boolean"},{"type":"null"}]},
        "custom_attributes": {
          "type": "object",
          "properties": {
            "team_name": {"$ref":"#/definitions/label"},
            "team_age": {"$ref":"#/definitions/label"},
            "team_gender": {"$ref":"#/definitions/label"},
            "coaching_answer": {"$ref":"#/definitions/label"}
          },
          "required": [],
          "additionalProperties": false
        }
      },
      "required": ["first_name","last_name","status"],
      "additionalProperties": false
    },
    "coachEmail": {"type":"string","minLength":3,"maxLength":320,"pattern":"^[a-z0-9._%+\\-]+@[a-z0-9.\\-]+\\.[a-z]{2,}$"},
    "count": {"type":["integer","null"],"minimum":0,"maximum":4294967295},
    "counts": {
      "type":"object","additionalProperties":false,
      "properties":{
        "created":{"$ref":"#/definitions/count"},"updated":{"$ref":"#/definitions/count"},"unchanged":{"$ref":"#/definitions/count"},
        "unmatched":{"$ref":"#/definitions/count"},"warnings":{"$ref":"#/definitions/count"},"errors":{"$ref":"#/definitions/count"},
        "deleted":{"$ref":"#/definitions/count"},"restored":{"$ref":"#/definitions/count"},"blocked":{"$ref":"#/definitions/count"}
      },
      "required":["created","updated","unchanged","unmatched","warnings","errors","deleted","restored","blocked"]
    },
    "coachEffect": {
      "type":"object","additionalProperties":false,
      "properties":{"entityId":{"$ref":"#/definitions/id"},"email":{"$ref":"#/definitions/coachEmail"},
        "before":{"anyOf":[{"$ref":"#/definitions/coachFields"},{"type":"null"}]},"after":{"$ref":"#/definitions/coachFields"}},
      "required":["entityId","email","before","after"]
    },
    "importReceipt": {
      "type":"object","additionalProperties":false,"required":["kind","season","receipt"],
      "properties":{"kind":{"const":"operationReceipt"},"season":{"$ref":"#/definitions/id"},"receipt":{
        "type":"object","additionalProperties":false,
        "required":["operationKind","source","status","actor","createdAt","completedAt","sourceLabel","totalRows","processedRows","counts","outcome","effectSet"],
        "properties":{"operationKind":{"enum":["coaches","registrations"]},"source":{"const":"local"},
          "status":{"enum":["completed","completedWithWarnings","needsFix","failed","canceled","rolledBack","partiallyRolledBack"]},
          "actor":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
          "createdAt":{"anyOf":[{"$ref":"#/definitions/at"},{"type":"null"}]},"completedAt":{"anyOf":[{"$ref":"#/definitions/at"},{"type":"null"}]},
          "sourceLabel":{"type":["string","null"],"minLength":1,"maxLength":200},
          "totalRows":{"$ref":"#/definitions/count"},"processedRows":{"$ref":"#/definitions/count"},"counts":{"$ref":"#/definitions/counts"},
          "outcome":{"const":{"kind":"import"}},
          "effectSet":{"oneOf":[
            {"type":"object","additionalProperties":false,"required":["kind","reason"],"properties":{"kind":{"const":"unavailable"},
              "reason":{"enum":["noJobUndo","noChanges","missingJournal","unsupportedEffects","sourceOnly","alreadyRolledBack"]}}},
            {"type":"object","additionalProperties":false,"required":["kind","records"],"properties":{
              "kind":{"const":"coaches"},"records":{"type":"array","minItems":1,"maxItems":50000,"items":{"$ref":"#/definitions/coachEffect"}}}}
          ]}
        }
      }}
    },
    "coachFields": {
      "type": "object",
      "properties": {
        "fullName": {"$ref":"#/definitions/name"},
        "status": {"enum":["active","inactive","pending-confirmation"]},
        "canCoachMultipleTeams": {"type":"boolean"},
        "certifications": {
          "type": "array",
          "items": {"type":"string","minLength":1,"maxLength":120,"pattern":"^[^\\u0000-\\u001F\\u007F]+$","allOf":[{"pattern":"\\S"}]},
          "maxItems": 100000
        },
        "childPlayerIds": {"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":100000,"uniqueItems":true}
      },
      "required": ["fullName","status","canCoachMultipleTeams","certifications","childPlayerIds"],
      "additionalProperties": false
    },
    "coachData": {
      "type":"object","additionalProperties":false,
      "properties": {
        "fullName": {"$ref":"#/definitions/name"},
        "status": {"enum":["active","inactive","pending-confirmation"]},
        "canCoachMultipleTeams": {"type":"boolean"},
        "certifications": {"type":"array","items":{"type":"string","minLength":1,"maxLength":120,"pattern":"^[^\\u0000-\\u001F\\u007F]+$","allOf":[{"pattern":"\\S"}]},"maxItems":100000},
        "childPlayerIds": {"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":100000,"uniqueItems":true},
        "email": {"$ref":"#/definitions/coachEmail"},
        "modifiedBy": {"$ref":"#/definitions/id"},
        "modifiedAt": {"$ref":"#/definitions/at"}
      },
      "required": ["fullName","status","canCoachMultipleTeams","certifications","childPlayerIds","email","modifiedBy","modifiedAt"]
    },
    "coach": {
      "type": "object",
      "properties": {"kind":{"enum":["coach"]},"season":{"$ref":"#/definitions/id"},"data":{"$ref":"#/definitions/coachData"}},
      "required": ["kind","season","data"],
      "additionalProperties": false
    },
    "staff": {
      "type": "object",
      "properties": {
        "leadCoachId": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
        "assistantCoachIds": {"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":100000,"uniqueItems":true}
      },
      "required": ["leadCoachId","assistantCoachIds"],
      "additionalProperties": false
    },
    "rosterTeam": {
      "type": "object",
      "properties": {
        "id": {"$ref":"#/definitions/id"},
        "divisionId": {"$ref":"#/definitions/id"},
        "name": {"$ref":"#/definitions/name"},
        "locked": {"type":"boolean"},
        "playerIds": {"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":100000,"uniqueItems":true},
        "leadCoachId": {"$ref":"#/definitions/id"},
        "assistantCoachIds": {"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":100000,"uniqueItems":true}
      },
      "required": ["id","name","locked","playerIds"],
      "additionalProperties": false
    },
    "reviewTeam": {
      "type": "object",
      "properties": {"name":{"$ref":"#/definitions/name"},"locked":{"type":"boolean"}},
      "required": ["name","locked"],
      "additionalProperties": false
    },
    "playerChange": {
      "type": "object",
      "properties": {"divisionId":{"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},"attributes":{"$ref":"#/definitions/attrs"}},
      "required": ["divisionId","attributes"],
      "additionalProperties": false
    },
    "rating": {
      "type": "object",
      "properties": {
        "yearsPlayed": {"anyOf":[{"type":"integer","minimum":0,"maximum":30},{"type":"null"}]},
        "skillTier": {"anyOf":[{"enum":["novice","developing","advanced"]},{"type":"null"}]},
        "rating": {"anyOf":[{"type":"integer","minimum":1,"maximum":5},{"type":"null"}]}
      },
      "required": [],
      "additionalProperties": false
    },
    "promotion": {
      "type": "object",
      "properties": {
        "playerId": {"$ref":"#/definitions/id"},
        "childId": {"$ref":"#/definitions/id"},
        "coachId": {"$ref":"#/definitions/id"},
        "teamId": {"$ref":"#/definitions/id"},
        "before": {"enum":["waitlist"]},
        "after": {"enum":["active"]}
      },
      "required": ["playerId","childId","coachId","teamId","before","after"],
      "additionalProperties": false
    },
    "diag": {
      "type": "object",
      "properties": {
        "unplaced": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "reason": {"$ref":"#/definitions/label"},
              "players": {
                "type": "array",
                "items": {
                  "type": "object",
                  "properties": {"id":{"$ref":"#/definitions/id"},"name":{"$ref":"#/definitions/label"}},
                  "required": ["id","name"],
                  "additionalProperties": false
                },
                "maxItems": 100000
              }
            },
            "required": ["reason","players"],
            "additionalProperties": false
          },
          "maxItems": 100000
        },
        "playerFacts": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "playerId": {"$ref":"#/definitions/id"},
              "name": {"$ref":"#/definitions/label"},
              "placement": {"enum":["in_band","play_up","play_down","no_division","unknown"]},
              "waitlisted": {"type":"boolean"},
              "naturalAge": {"anyOf":[{"type":"integer","minimum":1,"maximum":25},{"type":"null"}]}
            },
            "required": ["playerId","name","placement","waitlisted","naturalAge"],
            "additionalProperties": false
          },
          "maxItems": 100000
        },
        "waitlistExceptions": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "division": {"$ref":"#/definitions/id"},
              "playerId": {"$ref":"#/definitions/id"},
              "name": {"$ref":"#/definitions/label"},
              "childId": {"$ref":"#/definitions/id"},
              "childName": {"$ref":"#/definitions/label"},
              "coachId": {"$ref":"#/definitions/id"}
            },
            "required": ["division","playerId","name","childId","childName","coachId"],
            "additionalProperties": false
          },
          "maxItems": 100000
        },
        "playUp": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "playerId": {"$ref":"#/definitions/id"},
              "name": {"$ref":"#/definitions/label"},
              "kind": {"enum":["play-up","play-down","no-division","requested-own-division","requested-age-unknown"]},
              "requested": {"type":"boolean"},
              "naturalAge": {"anyOf":[{"type":"integer","minimum":1,"maximum":25},{"type":"null"}]},
              "registeredDivision": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
              "registeredDivisionName": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
              "playedDivision": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
              "playedDivisionName": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
              "heldSeat": {"type":"boolean"},
              "buddyId": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
              "buddyName": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
              "buddyDivision": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
              "buddyDivisionName": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
              "buddyInPlayedDivision": {"anyOf":[{"type":"boolean"},{"type":"null"}]},
              "ruleDivision": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
              "ruleDivisionName": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]}
            },
            "required": ["playerId","name","kind","requested","heldSeat"],
            "additionalProperties": false
          },
          "maxItems": 100000
        }
      },
      "required": ["unplaced","playUp"],
      "additionalProperties": false
    },
    "division": {
      "type": "object",
      "properties": {
        "kind": {"enum":["division"]},
        "season": {"$ref":"#/definitions/id"},
        "name": {"$ref":"#/definitions/name"},
        "rosterLimits": {"anyOf":[{"$ref":"#/definitions/limits"},{"type":"null"}]},
        "eligibility": {"$ref":"#/definitions/band"},
        "scheduleRules": {"$ref":"#/definitions/rules"}
      },
      "required": ["kind","season","name","rosterLimits"],
      "additionalProperties": false
    },
    "player": {
      "type": "object",
      "properties": {
        "kind": {"enum":["player"]},
        "season": {"$ref":"#/definitions/id"},
        "division": {"anyOf":[{"$ref":"#/definitions/id"},{"type":"null"}]},
        "externalId": {"anyOf":[{"$ref":"#/definitions/label"},{"type":"null"}]},
        "attributes": {"$ref":"#/definitions/attrs"},
        "modifiedBy": {"$ref":"#/definitions/id"},
        "modifiedAt": {"$ref":"#/definitions/at"},
        "rating": {"type":"integer","minimum":1,"maximum":5}
      },
      "required": ["kind","season","division","externalId","attributes","modifiedBy","modifiedAt"],
      "additionalProperties": false
    },
    "team": {
      "type": "object",
      "properties": {
        "kind": {"enum":["team"]},
        "division": {"$ref":"#/definitions/id"},
        "name": {"$ref":"#/definitions/name"},
        "locked": {"type":"boolean"},
        "players": {"type":"array","items":{"$ref":"#/definitions/id"},"maxItems":100000,"uniqueItems":true},
        "staff": {"$ref":"#/definitions/staff"},
        "external": {"type":"boolean"}
      },
      "required": ["kind","division","name","locked","players"],
      "additionalProperties": false
    },
    "rosterRun": {
      "type": "object",
      "properties": {
        "kind": {"enum":["rosterRun"]},
        "season": {"$ref":"#/definitions/id"},
        "division": {"$ref":"#/definitions/id"},
        "revision": {"type":"integer","minimum":0,"maximum":9007199254740991},
        "snapshot": {"type":"array","items":{"$ref":"#/definitions/rosterTeam"},"maxItems":100000},
        "diagnostics": {"anyOf":[{"$ref":"#/definitions/diag"},{"type":"null"}]}
      },
      "required": ["kind","season","division","revision","snapshot","diagnostics"],
      "additionalProperties": false
    },
    "createDivision": {
      "type": "object",
      "properties": {
        "action": {"enum":["division.created"]},
        "seasonId": {"$ref":"#/definitions/id"},
        "entityId": {"$ref":"#/definitions/id"},
        "after": {"type":"object","properties":{"name":{"$ref":"#/definitions/name"}},"required":["name"],"additionalProperties":false}
      },
      "required": ["action","seasonId","entityId","after"],
      "additionalProperties": false
    },
    "applyRegistrations": {
      "type": "array",
      "items": {
        "type": "object",
        "properties": {
          "id": {"$ref":"#/definitions/id"},
          "before": {"anyOf":[{"$ref":"#/definitions/playerChange"},{"type":"null"}]},
          "after": {"$ref":"#/definitions/playerChange"}
        },
        "required": ["id","before","after"],
        "additionalProperties": false
      },
      "maxItems": 100000
    },
    "setPlayerStatus": {
      "type": "object",
      "properties": {
        "action": {"enum":["player.status_changed"]},
        "seasonId": {"$ref":"#/definitions/id"},
        "playerId": {"$ref":"#/definitions/id"},
        "before": {"enum":["active","inactive","pending","waitlist"]},
        "after": {"enum":["active","inactive","pending","waitlist"]}
      },
      "required": ["action","seasonId","playerId","before","after"],
      "additionalProperties": false
    },
    "applyPeople": {
      "type": "object",
      "properties": {
        "seasonId": {"$ref":"#/definitions/id"},
        "records": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "id": {"$ref":"#/definitions/id"},
              "email": {"$ref":"#/definitions/coachEmail"},
              "before": {"anyOf":[{"oneOf":[{"$ref":"#/definitions/rating"},{"$ref":"#/definitions/coachFields"}]},{"type":"null"}]},
              "after": {"oneOf":[{"$ref":"#/definitions/rating"},{"$ref":"#/definitions/coachFields"}]}
            },
            "required": ["id","before","after"],
            "additionalProperties": false
          },
          "maxItems": 100000
        }
      },
      "required": ["seasonId","records"],
      "additionalProperties": false
    },
    "setTeamCoaches": {
      "type": "object",
      "properties": {
        "action": {"enum":["team.coaches_changed"]},
        "seasonId": {"$ref":"#/definitions/id"},
        "entityId": {"$ref":"#/definitions/id"},
        "before": {"$ref":"#/definitions/staff"},
        "after": {"$ref":"#/definitions/staff"}
      },
      "required": ["action","seasonId","entityId","before","after"],
      "additionalProperties": false
    },
    "saveRoster": {
      "type": "object",
      "properties": {
        "before": {"type":"array","items":{"$ref":"#/definitions/rosterTeam"},"maxItems":100000},
        "after": {"type":"array","items":{"$ref":"#/definitions/rosterTeam"},"maxItems":100000},
        "waitlistPromotions": {"type":"array","items":{"$ref":"#/definitions/promotion"},"maxItems":100000}
      },
      "required": ["before","after"],
      "additionalProperties": false
    },
    "saveDivisionRosterLimits": {
      "type": "object",
      "properties": {"divisionId":{"$ref":"#/definitions/id"},"before":{"$ref":"#/definitions/limits"},"after":{"$ref":"#/definitions/limits"}},
      "required": ["divisionId","before","after"],
      "additionalProperties": false
    },
    "saveDivisionAgeBand": {
      "type": "object",
      "properties": {
        "seasonId": {"$ref":"#/definitions/id"},
        "divisionId": {"$ref":"#/definitions/id"},
        "before": {"anyOf":[{"$ref":"#/definitions/band"},{"type":"null"}]},
        "after": {"$ref":"#/definitions/band"}
      },
      "required": ["seasonId","divisionId","before","after"],
      "additionalProperties": false
    },
    "changeTeam": {
      "type": "object",
      "properties": {
        "action": {"enum":["team.renamed","team.locked","team.unlocked"]},
        "seasonId": {"$ref":"#/definitions/id"},
        "divisionId": {"$ref":"#/definitions/id"},
        "entityId": {"$ref":"#/definitions/id"},
        "before": {"$ref":"#/definitions/reviewTeam"},
        "after": {"$ref":"#/definitions/reviewTeam"}
      },
      "required": ["action","seasonId","divisionId","entityId","before","after"],
      "additionalProperties": false
    },
    "history": {
      "type": "object",
      "properties": {
        "kind": {"enum":["history"]},
        "league": {"$ref":"#/definitions/id"},
        "actor": {"$ref":"#/definitions/id"},
        "revision": {"type":"integer","minimum":1,"maximum":9007199254740991},
        "occurred": {"$ref":"#/definitions/at"},
        "action": {
          "enum": [
            "createDivision",
            "applyRegistrations",
            "setPlayerStatus",
            "applyPeople",
            "setTeamCoaches",
            "saveRoster",
            "saveDivisionRosterLimits",
            "saveDivisionAgeBand",
            "changeTeam"
          ]
        },
        "changes": {}
      },
      "required": ["kind","league","actor","revision","occurred","action","changes"],
      "additionalProperties": false,
      "allOf": [
        {
          "if": {"properties":{"action":{"const":"createDivision"}}},
          "then": {"properties":{"changes":{"$ref":"#/definitions/createDivision"}}}
        },
        {
          "if": {"properties":{"action":{"const":"applyRegistrations"}}},
          "then": {"properties":{"changes":{"$ref":"#/definitions/applyRegistrations"}}}
        },
        {
          "if": {"properties":{"action":{"const":"setPlayerStatus"}}},
          "then": {"properties":{"changes":{"$ref":"#/definitions/setPlayerStatus"}}}
        },
        {"if":{"properties":{"action":{"const":"applyPeople"}}},"then":{"properties":{"changes":{"$ref":"#/definitions/applyPeople"}}}},
        {
          "if": {"properties":{"action":{"const":"setTeamCoaches"}}},
          "then": {"properties":{"changes":{"$ref":"#/definitions/setTeamCoaches"}}}
        },
        {"if":{"properties":{"action":{"const":"saveRoster"}}},"then":{"properties":{"changes":{"$ref":"#/definitions/saveRoster"}}}},
        {
          "if": {"properties":{"action":{"const":"saveDivisionRosterLimits"}}},
          "then": {"properties":{"changes":{"$ref":"#/definitions/saveDivisionRosterLimits"}}}
        },
        {
          "if": {"properties":{"action":{"const":"saveDivisionAgeBand"}}},
          "then": {"properties":{"changes":{"$ref":"#/definitions/saveDivisionAgeBand"}}}
        },
        {"if":{"properties":{"action":{"const":"changeTeam"}}},"then":{"properties":{"changes":{"$ref":"#/definitions/changeTeam"}}}}
      ]
    }
  }
}
$schema$::json,p)
$fn$;

-- Resolve a reference only through the current reviewed batch. A similarly
-- named or identically keyed row already on another deployment is irrelevant.
CREATE FUNCTION public.desktop_registration_ref(records jsonb,id text,kind text,season text DEFAULT NULL)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path='' AS $fn$
    SELECT coalesce(records->id->>'kind'=kind AND
        (season IS NULL OR records->id->>'season'=season),false)
$fn$;
-- Check references in immutable evidence as rigorously as in current rows.
-- A historical deletion that this protocol cannot identify fails the review.
CREATE FUNCTION public.desktop_registration_team_frame(records jsonb,frame jsonb,season text,division text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path='' AS $fn$
    SELECT public.desktop_registration_ref(records,frame->>'id','team')
        AND records->(frame->>'id')->>'division'=division
        AND (NOT(frame?'divisionId') OR frame->>'divisionId'=division)
        AND NOT EXISTS(SELECT FROM jsonb_array_elements_text(frame->'playerIds') p(id)
            WHERE NOT public.desktop_registration_ref(records,p.id,'player',season))
        AND NOT EXISTS(SELECT FROM jsonb_array_elements_text(coalesce(frame->'assistantCoachIds','[]')||jsonb_build_array(frame->'leadCoachId')) c(id)
            WHERE c.id IS NOT NULL AND NOT public.desktop_registration_ref(records,c.id,'coach',season))
$fn$;

CREATE FUNCTION public.desktop_registration_history_graph(records jsonb,p jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $fn$
DECLARE c jsonb=p->'changes'; action text=p->>'action'; s text=c->>'seasonId'; d text=c->>'divisionId';
        r jsonb; v jsonb; key text;
BEGIN
    IF s IS NOT NULL AND NOT public.desktop_registration_ref(records,s,'season') THEN RETURN false; END IF;
    IF d IS NOT NULL AND NOT public.desktop_registration_ref(records,d,'division',s) THEN RETURN false; END IF;
    CASE action
      WHEN 'applyRegistrations' THEN
        FOR r IN SELECT value FROM jsonb_array_elements(c) LOOP
            s=records->(r->>'id')->>'season';
            IF NOT public.desktop_registration_ref(records,r->>'id','player') THEN RETURN false; END IF;
            FOR v IN SELECT x FROM (VALUES(r->'before'),(r->'after')) a(x) WHERE x<>'null' LOOP
                IF v->>'divisionId' IS NOT NULL AND NOT public.desktop_registration_ref(records,v->>'divisionId','division',s) THEN RETURN false; END IF;
            END LOOP;
        END LOOP;
      WHEN 'applyPeople' THEN
        FOR r IN SELECT value FROM jsonb_array_elements(c->'records') LOOP
            IF r->'after'?'fullName' THEN
                IF NOT public.desktop_registration_ref(records,r->>'id','coach',s) OR
                    (r?'email' AND r->>'email' IS DISTINCT FROM records->(r->>'id')#>>'{data,email}') OR
                    EXISTS(SELECT FROM jsonb_array_elements_text(coalesce(r#>'{before,childPlayerIds}','[]')||(r#>'{after,childPlayerIds}')) child(id)
                           WHERE NOT public.desktop_registration_ref(records,child.id,'player',s)) THEN RETURN false; END IF;
            ELSIF r?'email' OR NOT public.desktop_registration_ref(records,r->>'id','player',s) THEN RETURN false;
            END IF;
        END LOOP;
      WHEN 'setPlayerStatus' THEN RETURN public.desktop_registration_ref(records,c->>'playerId','player',s);
      WHEN 'createDivision' THEN RETURN public.desktop_registration_ref(records,c->>'entityId','division',s);
      WHEN 'changeTeam' THEN RETURN public.desktop_registration_ref(records,c->>'entityId','team') AND records->(c->>'entityId')->>'division'=d;
      WHEN 'setTeamCoaches' THEN
        RETURN public.desktop_registration_ref(records,c->>'entityId','team') AND public.desktop_registration_ref(records,records->(c->>'entityId')->>'division','division',s) AND
           NOT EXISTS(SELECT FROM (VALUES(c->'before'),(c->'after')) val(staff) CROSS JOIN LATERAL
               jsonb_array_elements_text((staff->'assistantCoachIds')||jsonb_build_array(staff->'leadCoachId')) coach(id)
               WHERE coach.id IS NOT NULL AND NOT public.desktop_registration_ref(records,coach.id,'coach',s));
      WHEN 'saveRoster' THEN
        FOR r IN SELECT value FROM jsonb_array_elements((c->'before')||(c->'after')) LOOP
            d=coalesce(d,records->(r->>'id')->>'division'); s=records->d->>'season';
            IF NOT coalesce(public.desktop_registration_team_frame(records,r,s,d),false) THEN RETURN false; END IF;
        END LOOP;
        FOR r IN SELECT value FROM jsonb_array_elements(c->'waitlistPromotions') LOOP
            IF r->>'childId'=r->>'playerId' OR NOT public.desktop_registration_ref(records,r->>'childId','player',s) OR
                NOT public.desktop_registration_ref(records,r->>'playerId','player',s) OR NOT public.desktop_registration_ref(records,r->>'coachId','coach',s) OR
                NOT public.desktop_registration_ref(records,r->>'teamId','team') OR records->(r->>'teamId')->>'division' IS DISTINCT FROM d THEN RETURN false; END IF;
        END LOOP;
      WHEN 'saveDivisionRosterLimits' THEN
        RETURN d IS NOT NULL AND NOT EXISTS(SELECT FROM (VALUES(c->'before'),(c->'after')) x(vv)
              WHERE (vv->>'minRosterSize')::int>(vv->>'targetTeamSize')::int OR (vv->>'targetTeamSize')::int>(vv->>'maxRosterSize')::int);
      WHEN 'saveDivisionAgeBand' THEN
        RETURN NOT EXISTS(SELECT FROM (VALUES(c->'before'),(c->'after')) x(vv) WHERE
           num_nonnulls(vv->>'minAge',vv->>'maxAge')=1 OR (vv->>'minAge')::int>(vv->>'maxAge')::int OR
           num_nonnulls(vv->>'birthdateStart',vv->>'birthdateEnd')=1 OR vv->>'birthdateStart'>vv->>'birthdateEnd');
      ELSE RETURN false;
    END CASE;
    RETURN true;
END;
$fn$;

CREATE FUNCTION public.desktop_registration_diagnostics_graph(records jsonb,run jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $fn$
DECLARE d jsonb=run->'diagnostics'; s text=run->>'season'; val jsonb; key text;
BEGIN
    IF d IS NULL OR d='null' THEN RETURN true; END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(d->'unplaced') u CROSS JOIN LATERAL jsonb_array_elements(u->'players') x
       WHERE NOT public.desktop_registration_ref(records,x->>'id','player',s)) THEN RETURN false; END IF;
    IF d?'playerFacts' AND EXISTS(
       WITH expected AS (SELECT id FROM jsonb_array_elements(run->'snapshot') t CROSS JOIN LATERAL jsonb_array_elements_text(t->'playerIds') p(id)
                UNION SELECT x->>'id' FROM jsonb_array_elements(d->'unplaced') u CROSS JOIN LATERAL jsonb_array_elements(u->'players') x),
            seen AS (SELECT x->>'playerId' id,count(*) n FROM jsonb_array_elements(d->'playerFacts') x GROUP BY x->>'playerId')
       SELECT FROM expected FULL JOIN seen USING(id) WHERE expected.id IS NULL OR seen.id IS NULL OR seen.n<>1) THEN RETURN false; END IF;
    FOR val IN SELECT value FROM jsonb_array_elements(d->'playUp') LOOP
        IF NOT public.desktop_registration_ref(records,val->>'playerId','player',s) OR
            (val->>'buddyId' IS NOT NULL AND NOT public.desktop_registration_ref(records,val->>'buddyId','player',s)) THEN RETURN false; END IF;
        FOREACH key IN ARRAY ARRAY['registeredDivision','playedDivision','buddyDivision','ruleDivision'] LOOP
            IF val->>key IS NOT NULL AND NOT public.desktop_registration_ref(records,val->>key,'division',s) THEN RETURN false; END IF;
        END LOOP;
    END LOOP;
    FOR val IN SELECT value FROM jsonb_array_elements(d->'waitlistExceptions') LOOP
        IF val->>'division' IS DISTINCT FROM run->>'division' OR val->>'playerId'=val->>'childId' OR
            NOT public.desktop_registration_ref(records,val->>'playerId','player',s) OR NOT public.desktop_registration_ref(records,val->>'childId','player',s) OR
            NOT public.desktop_registration_ref(records,val->>'coachId','coach',s) THEN RETURN false; END IF;
    END LOOP;
    RETURN true;
END;
$fn$;
-- Refuse before writing when a parent is absent, a member is placed twice,
-- or the input could bind staff or players to a different season.
CREATE FUNCTION public.desktop_check_registration_graph(p_family uuid, records jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $fn$
DECLARE r record; p jsonb; season text; div_id text; attrs jsonb; rule jsonb; band jsonb; sz jsonb; s jsonb; team jsonb;
BEGIN
    -- Compile and check the closed schema once for a full league, then point
    -- to the first rejected kind only when a review cannot proceed.
    IF NOT public.desktop_registration_valid_batch((SELECT coalesce(jsonb_agg(value),'[]') FROM jsonb_each(records) WHERE public.desktop_registration_kind(value))) THEN
        SELECT value INTO p FROM jsonb_each(records) WHERE public.desktop_registration_kind(value)
            AND NOT public.desktop_registration_valid_batch(jsonb_build_array(value)) LIMIT 1;
        RAISE EXCEPTION 'The % record contains unsupported fields or values. Review its source before transferring.',p->>'kind' USING ERRCODE='22023';
    END IF;
    FOR r IN SELECT key,value FROM jsonb_each(records) WHERE public.desktop_registration_kind(value) LOOP
        p=r.value;
        season=p->>'season'; div_id=p->>'division';
        IF season IS NOT NULL AND (NOT public.desktop_registration_ref(records,season,'season') OR
            records->season->>'league' IS DISTINCT FROM p_family::text) THEN
            RAISE EXCEPTION 'Registration must refer to a season in the reviewed league.' USING ERRCODE='22023';
        END IF;
        IF div_id IS NOT NULL AND NOT public.desktop_registration_ref(records,div_id,'division',season) THEN
            RAISE EXCEPTION 'Roster or registration division belongs to a different season.' USING ERRCODE='22023';
        END IF;
        CASE p->>'kind'
          WHEN 'division' THEN
            rule=p->'scheduleRules'; band=p->'eligibility'; sz=p->'rosterLimits';
            IF ((sz->>'minRosterSize')::int>(sz->>'targetTeamSize')::int OR (sz->>'targetTeamSize')::int>(sz->>'maxRosterSize')::int)
               OR num_nonnulls(band->>'minAge',band->>'maxAge')=1 OR (band->>'minAge')::int>(band->>'maxAge')::int
               OR num_nonnulls(band->>'birthdateStart',band->>'birthdateEnd')=1 OR band->>'birthdateStart'>band->>'birthdateEnd'
               OR (rule->>'practicesPerWeek'<>'2' AND jsonb_array_length(rule->'practicePairs')>0) THEN
                RAISE EXCEPTION 'Review the division eligibility, roster limits or practice days.' USING ERRCODE='22023';
            END IF;
          WHEN 'player' THEN
            IF p->>'externalId' IS DISTINCT FROM p#>>'{attributes,external_registration_id}' THEN
                RAISE EXCEPTION 'Player registration identifiers do not agree.' USING ERRCODE='22023';
            END IF;
          WHEN 'coach' THEN
            IF EXISTS(SELECT FROM jsonb_array_elements_text(p#>'{data,childPlayerIds}') x(id)
                WHERE NOT public.desktop_registration_ref(records,x.id,'player',season)) THEN
                RAISE EXCEPTION 'A linked coach child is missing or belongs to another season.' USING ERRCODE='22023';
            END IF;
          WHEN 'team' THEN
            season=records->div_id->>'season'; s=p->'staff';
            IF coalesce((p->>'external')::boolean,false) AND (jsonb_array_length(p->'players')>0 OR s IS NOT NULL) THEN
                RAISE EXCEPTION 'An outside team cannot contain registered players or coaches.' USING ERRCODE='22023';
            END IF;
            IF EXISTS(SELECT FROM jsonb_array_elements_text(p->'players') x(id) WHERE NOT public.desktop_registration_ref(records,x.id,'player',season))
               OR EXISTS(SELECT FROM jsonb_array_elements_text(coalesce(s->'assistantCoachIds','[]')) x(id) WHERE id=s->>'leadCoachId')
               OR EXISTS(SELECT FROM jsonb_array_elements_text(coalesce(s->'assistantCoachIds','[]')||jsonb_strip_nulls(jsonb_build_array(s->'leadCoachId'))) x(id)
                   WHERE id IS NOT NULL AND (NOT public.desktop_registration_ref(records,x.id,'coach',season) OR records->x.id#>>'{data,status}'='inactive')) THEN
                RAISE EXCEPTION 'A team member or coach is missing, ineligible or in another season.' USING ERRCODE='22023';
            END IF;
          WHEN 'rosterRun' THEN
            IF NOT public.desktop_registration_diagnostics_graph(records,p) THEN
                RAISE EXCEPTION 'Roster placement evidence does not match the reviewed participants.' USING ERRCODE='22023';
            END IF;
            FOR team IN SELECT value FROM jsonb_array_elements(p->'snapshot') LOOP
                IF NOT public.desktop_registration_ref(records,team->>'id','team') OR records->(team->>'id')->>'division'<>div_id
                    OR (team ? 'divisionId' AND team->>'divisionId'<>div_id)
                    OR EXISTS(SELECT FROM jsonb_array_elements_text(team->'playerIds') x(id) WHERE NOT public.desktop_registration_ref(records,x.id,'player',season))
                    OR EXISTS(SELECT FROM jsonb_array_elements_text(coalesce(team->'assistantCoachIds','[]')||jsonb_build_array(team->'leadCoachId')) x(id)
                        WHERE x.id IS NOT NULL AND NOT public.desktop_registration_ref(records,x.id,'coach',season)) THEN
                    RAISE EXCEPTION 'Roster history references an unavailable team, player or coach. No history was discarded.' USING ERRCODE='0A000';
                END IF;
            END LOOP;
          WHEN 'operationReceipt' THEN
            IF NOT public.desktop_registration_ref(records,p->>'season','season') OR
               (p#>>'{receipt,processedRows}')::bigint>(p#>>'{receipt,totalRows}')::bigint OR
               (p#>>'{receipt,createdAt}')::timestamptz>(p#>>'{receipt,completedAt}')::timestamptz OR
               p#>>'{receipt,sourceLabel}'<>btrim(p#>>'{receipt,sourceLabel}') OR p#>>'{receipt,sourceLabel}' IN ('.','..') OR
               p#>>'{receipt,sourceLabel}'~'[[:cntrl:]/:*?"<>|]' OR strpos(p#>>'{receipt,sourceLabel}',chr(92))>0 THEN
                RAISE EXCEPTION 'The import receipt has invalid dates, counts, filename or season.' USING ERRCODE='22023';
            END IF;
            IF p#>>'{receipt,effectSet,kind}'='coaches' AND (p#>>'{receipt,operationKind}'<>'coaches' OR
              EXISTS(SELECT FROM jsonb_array_elements(p#>'{receipt,effectSet,records}') x GROUP BY x->>'entityId' HAVING count(*)>1) OR
              NOT public.desktop_registration_history_graph(records,jsonb_build_object('action','applyPeople','changes',jsonb_build_object(
                'seasonId',p->'season','records',(SELECT jsonb_agg((x-'entityId')||jsonb_build_object('id',x->'entityId'))
                    FROM jsonb_array_elements(p#>'{receipt,effectSet,records}') x))))) THEN
                RAISE EXCEPTION 'The coach import receipt refers to an unavailable coach or player.' USING ERRCODE='22023';
            END IF;
          WHEN 'history' THEN
            IF p->>'league'<>p_family::text OR NOT public.desktop_registration_history_graph(records,p) THEN
                RAISE EXCEPTION 'Registration history refers to an unavailable record, league or season.' USING ERRCODE='22023';
            END IF;
        END CASE;
    END LOOP;
    IF EXISTS(SELECT FROM jsonb_each(records) x CROSS JOIN LATERAL jsonb_array_elements_text(
       CASE WHEN x.value->>'kind'='team' THEN x.value->'players' ELSE '[]' END) y(id) GROUP BY y.id HAVING count(*)>1) THEN
        RAISE EXCEPTION 'A player is seated on more than one team.' USING ERRCODE='22023';
    END IF;
    IF EXISTS(SELECT FROM jsonb_each(records) x CROSS JOIN LATERAL jsonb_array_elements_text(
        CASE WHEN x.value->>'kind'='team' THEN coalesce(x.value#>'{staff,assistantCoachIds}','[]')||jsonb_build_array(x.value#>'{staff,leadCoachId}') ELSE '[]' END) y(id)
        WHERE y.id IS NOT NULL AND NOT (records->y.id#>>'{data,canCoachMultipleTeams}')::boolean GROUP BY y.id HAVING count(*)>1) THEN
        RAISE EXCEPTION 'A single-team coach was assigned to multiple teams.' USING ERRCODE='22023';
    END IF;
    IF EXISTS(SELECT FROM jsonb_each(records) x WHERE x.value->>'kind'='coach' GROUP BY x.value->>'season',x.value#>>'{data,email}' HAVING count(*)>1)
      OR EXISTS(SELECT FROM jsonb_each(records) x WHERE x.value->>'kind'='player' AND x.value->>'externalId' IS NOT NULL GROUP BY x.value->>'season',x.value->>'externalId' HAVING count(*)>1)
      OR EXISTS(SELECT FROM jsonb_each(records) x WHERE x.value->>'kind'='rosterRun' GROUP BY x.value->>'division',x.value->>'revision' HAVING count(*)>1) THEN
        RAISE EXCEPTION 'Duplicate registration, coach or roster revision identity in this season.' USING ERRCODE='22023';
    END IF;
    -- Ordinary hosted teaming restores the latest saved review. Never promise
    -- that it will honor a later lock toggle absent from that reviewed snapshot.
    IF EXISTS(
        WITH latest AS (SELECT DISTINCT ON (past.value->>'division') past.value FROM jsonb_each(records) past WHERE past.value->>'kind'='rosterRun'
            ORDER BY past.value->>'division',(past.value->>'revision')::bigint DESC),
          recorded AS (SELECT lv.value->>'division' division,t->>'id' team,(t->>'locked')::boolean locked
                       FROM latest lv CROSS JOIN LATERAL jsonb_array_elements(lv.value->'snapshot') t)
        SELECT FROM jsonb_each(records) row_data LEFT JOIN recorded rr ON rr.division=row_data.value->>'division' AND rr.team=row_data.key
         WHERE row_data.value->>'kind'='team' AND (row_data.value->>'locked')::boolean IS DISTINCT FROM coalesce(rr.locked,false)
    ) THEN RAISE EXCEPTION 'A team lock changed after its last saved roster review. Save a current reviewed roster before transferring.' USING ERRCODE='0A000'; END IF;
END;
$fn$;

-- Rebuild the payload consumed by ordinary hosted team generation with its
-- destination UUIDs. Preserve historical names and lock choices from that run.
CREATE FUNCTION public.desktop_host_roster(snapshot jsonb,ids jsonb,division uuid)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path='' AS $fn$
  SELECT jsonb_build_object('teams',coalesce(jsonb_agg(
    jsonb_build_object('id',ids->(t->>'id'),'division',division,'division_id',division,'name',t->'name','locked',t->'locked',
      'players',coalesce((SELECT jsonb_agg(jsonb_build_object('id',ids->p.id) ORDER BY p.ord) FROM jsonb_array_elements_text(t->'playerIds') WITH ORDINALITY p(id,ord)),'[]'),
      'coach_id',ids->(t->>'leadCoachId'),'assistant_coach_ids',coalesce((SELECT jsonb_agg(ids->a.id ORDER BY a.ord) FROM jsonb_array_elements_text(t->'assistantCoachIds') WITH ORDINALITY a(id,ord)),'[]'))
    ORDER BY pos),'[]'),'team_players',coalesce((SELECT jsonb_agg(jsonb_build_object('team_id',ids->(v->>'id'),'player_id',ids->p.id,'role','player') ORDER BY i,p.j)
       FROM jsonb_array_elements(snapshot) WITH ORDINALITY s(v,i) CROSS JOIN LATERAL jsonb_array_elements_text(v->'playerIds') WITH ORDINALITY p(id,j)),'[]'))
    FROM jsonb_array_elements(snapshot) WITH ORDINALITY row_data(t,pos)
$fn$;
-- Only reviewed adoption calls this helper. It cannot alter a populated roster.
CREATE FUNCTION public.desktop_registration_run_hash(r public.scheduler_runs) RETURNS bytea
LANGUAGE sql STABLE STRICT SET search_path='' AS $fn$
    SELECT sha256(convert_to(jsonb_build_array(r.organization_id,r.season_settings_id,r.season_id,r.status,r.run_type,
        r.parameters,r.results,r.metrics,r.created_by,extract(epoch FROM r.started_at),extract(epoch FROM r.completed_at))::text,'UTF8'))
$fn$;

CREATE FUNCTION public.desktop_transfer_registrations(p_org uuid,p_family uuid,p_records jsonb,p_write boolean)
RETURNS integer LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $fn$
DECLARE actor uuid=auth.uid(); records jsonb; ids jsonb; entry record; p jsonb; attrs jsonb; sz jsonb; band jsonb;
  rule jsonb; staff jsonb; history jsonb; appointment record; n integer=0; dest uuid; div_id uuid; season_id uuid; run_time timestamptz;
BEGIN
    IF actor IS NULL OR NOT public.is_org_admin(p_org) THEN RAISE EXCEPTION 'Organization administration access required' USING ERRCODE='42501'; END IF;
    IF p_family IS NULL OR p_write IS NULL OR jsonb_typeof(p_records) IS DISTINCT FROM 'array' OR jsonb_array_length(p_records)>100000 THEN
        RAISE EXCEPTION 'Review a complete first-transfer batch.' USING ERRCODE='22023';
    END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(p_records) r WHERE NOT coalesce(pg_input_is_valid(r->>'lineage','uuid'),false)
          OR jsonb_typeof(r->'content') IS DISTINCT FROM 'object') OR
       EXISTS(SELECT FROM jsonb_array_elements(p_records) r GROUP BY (r->>'lineage')::uuid HAVING count(*)>1) THEN
        RAISE EXCEPTION 'A transfer row is missing its identity or repeats another identity.' USING ERRCODE='22023';
    END IF;
    SELECT jsonb_object_agg(r->>'lineage',r->'content') INTO records FROM jsonb_array_elements(p_records) r;
    IF records->p_family::text->>'kind' IS DISTINCT FROM 'league' THEN RAISE EXCEPTION 'This batch has no reviewed league identity.' USING ERRCODE='22023'; END IF;
    PERFORM public.desktop_check_registration_graph(p_family,records);
    SELECT coalesce(jsonb_agg(value),'[]') INTO history FROM jsonb_each(records)
      WHERE value->>'kind'='history' AND value->>'action' IN ('saveRoster','setTeamCoaches');
    IF EXISTS(SELECT FROM jsonb_each(records) t
      CROSS JOIN LATERAL (SELECT t.value#>>'{staff,leadCoachId}' AS coach,'lead' AS role
        UNION ALL SELECT v,'assistant' FROM jsonb_array_elements_text(coalesce(t.value#>'{staff,assistantCoachIds}','[]')) v) a
      CROSS JOIN LATERAL (SELECT public.desktop_roster_coach_date(history,t.key::uuid,a.coach::uuid,a.role) AS since) w
      WHERE t.value->>'kind'='team' AND a.coach IS NOT NULL AND (w.since IS NULL OR w.since>(now() AT TIME ZONE 'UTC')::date)) THEN
      RAISE EXCEPTION 'This roster needs a dated coaching history before it can be transferred.' USING ERRCODE='0A000'; END IF;
    SELECT count(*) INTO n FROM jsonb_each(records) x WHERE public.desktop_registration_kind(x.value);
    IF NOT p_write OR n=0 THEN RETURN n; END IF;
    PERFORM id FROM public.organizations WHERE id=p_org FOR UPDATE;
    IF NOT EXISTS(SELECT FROM public.desktop_league_lineages WHERE organization_id=p_org AND family_id=p_family AND adopted) OR
        EXISTS(SELECT FROM public.divisions WHERE organization_id=p_org) OR EXISTS(SELECT FROM public.players WHERE organization_id=p_org) OR
        EXISTS(SELECT FROM public.coaches WHERE organization_id=p_org) OR EXISTS(SELECT FROM public.teams WHERE organization_id=p_org) THEN
        RAISE EXCEPTION 'This registration transfer requires its confirmed empty destination.' USING ERRCODE='40001';
    END IF;
    IF EXISTS(SELECT FROM jsonb_each(records) x WHERE x.value->>'kind'='season' AND NOT EXISTS(
      SELECT FROM public.desktop_record_lineages m JOIN public.season_settings s ON s.organization_id=m.organization_id AND s.id=m.local_id
       WHERE m.organization_id=p_org AND m.relation_name='season_settings' AND m.lineage=x.key::uuid)) THEN
       RAISE EXCEPTION 'Register all confirmed destination seasons before their players and teams.' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.desktop_record_lineages(organization_id,relation_name,local_id,lineage)
      SELECT p_org,r.rel,gen_random_uuid(),x.key::uuid FROM jsonb_each(records) x
        JOIN (VALUES ('division','divisions'),('player','players'),('coach','coaches'),('team','teams'),('rosterRun','scheduler_runs')) r(kind,rel)
            ON x.value->>'kind'=r.kind;
    SELECT jsonb_object_agg(lineage::text,to_jsonb(local_id)) INTO ids FROM public.desktop_record_lineages WHERE organization_id=p_org;
    FOR entry IN SELECT key,value FROM jsonb_each(records) x WHERE public.desktop_registration_kind(x.value)
        ORDER BY array_position(ARRAY['division','player','coach','team','rosterRun','history'],x.value->>'kind'),(x.value->>'revision')::bigint NULLS FIRST,x.key LOOP
        p=entry.value; dest=(ids->>entry.key)::uuid; season_id=(ids->>(p->>'season'))::uuid; div_id=(ids->>(p->>'division'))::uuid;
        CASE p->>'kind'
          WHEN 'division' THEN
            sz=p->'rosterLimits'; band=p->'eligibility'; rule=p->'scheduleRules';
            INSERT INTO public.divisions(id,organization_id,season_settings_id,name,min_roster_size,target_team_size,max_roster_size,min_age,max_age,gender_policy,birthdate_start,birthdate_end,practices_per_week,practice_minutes,plays_games)
            VALUES(dest,p_org,season_id,p->>'name',(sz->>'minRosterSize')::int,(sz->>'targetTeamSize')::int,(sz->>'maxRosterSize')::int,
                  (band->>'minAge')::int,(band->>'maxAge')::int,(band->>'genderPolicy')::public.gender_policy_enum,(band->>'birthdateStart')::date,(band->>'birthdateEnd')::date,
                  coalesce((rule->>'practicesPerWeek')::int,1),(rule->>'practiceMinutes')::int,NOT coalesce((rule->>'practiceOnly')::boolean,false));
            IF jsonb_array_length(rule->'practicePairs')>0 THEN
                INSERT INTO public.scoped_settings(organization_id,division_id,key,value,updated_by) VALUES (p_org,dest,'practice_pairs',rule->'practicePairs',actor);
            END IF;
            INSERT INTO public.desktop_registration_origins(organization_id,relation_name,local_id,omitted_band,omitted_rules)
                VALUES(p_org,'divisions',dest,NOT (p?'eligibility'),NOT (p?'scheduleRules'));
          WHEN 'player' THEN
            attrs=p->'attributes';
            INSERT INTO public.players(id,organization_id,season_settings_id,division_id,first_name,last_name,preferred_name,external_registration_id,natural_age,
                gender,grade,status,skill_tier,years_played,play_up_requested,willing_to_coach,buddy_request,mutual_buddy_code,custom_attributes,rating)
              VALUES(dest,p_org,season_id,div_id,attrs->>'first_name',attrs->>'last_name',attrs->>'preferred_name',p->>'externalId',(attrs->>'natural_age')::int,
                attrs->>'gender',attrs->>'grade',attrs->>'status',attrs->>'skill_tier',(attrs->>'years_played')::int,
                coalesce((attrs->>'play_up_requested')::boolean,false),(attrs->>'willing_to_coach')::boolean,attrs->>'buddy_request',attrs->>'mutual_buddy_code',
                coalesce(attrs->'custom_attributes','{}'),(p->>'rating')::int);
            INSERT INTO public.desktop_registration_origins(organization_id,relation_name,local_id,original_actor,original_time,requested_division,unknown_play_up,omitted_player_keys)
              VALUES(p_org,'players',dest,(p->>'modifiedBy')::uuid,p->>'modifiedAt',attrs->>'division_name',attrs->>'play_up_requested' IS NULL,
                ARRAY(SELECT key FROM unnest(ARRAY['preferred_name','external_registration_id','division_name','natural_age','gender','grade','skill_tier','years_played','play_up_requested','willing_to_coach','buddy_request','mutual_buddy_code','custom_attributes']) key WHERE NOT(attrs?key)));
          WHEN 'coach' THEN
            attrs=p->'data';
            INSERT INTO public.coaches(id,organization_id,season_settings_id,full_name,email,status,certifications,can_coach_multiple_teams,player_id)
              VALUES(dest,p_org,season_id,attrs->>'fullName',attrs->>'email',attrs->>'status',attrs->'certifications',(attrs->>'canCoachMultipleTeams')::boolean,(ids->>(attrs#>>'{childPlayerIds,0}'))::uuid);
            INSERT INTO public.coach_team_requests(organization_id,coach_id,player_id,slot)
              SELECT p_org,dest,(ids->>id)::uuid,ord FROM jsonb_array_elements_text(attrs->'childPlayerIds') WITH ORDINALITY x(id,ord);
            INSERT INTO public.desktop_registration_origins(organization_id,relation_name,local_id,original_actor,original_time)
              VALUES(p_org,'coaches',dest,(attrs->>'modifiedBy')::uuid,attrs->>'modifiedAt');
          WHEN 'team' THEN
            INSERT INTO public.teams(id,organization_id,division_id,name,is_external) VALUES(dest,p_org,div_id,p->>'name',coalesce((p->>'external')::boolean,false));
            INSERT INTO public.team_players(team_id,player_id,organization_id,role,source,added_at)
              SELECT dest,(ids->>id)::uuid,p_org,'player',NULL,statement_timestamp()+ord*interval '1 microsecond' FROM jsonb_array_elements_text(p->'players') WITH ORDINALITY x(id,ord);
            IF p?'staff' THEN
                staff=p->'staff';
                -- Replay each observed start with the ordinary audited writer. A later
                -- assistant must not move the effective date of an existing lead.
                FOR appointment IN WITH roles AS MATERIALIZED (
                  SELECT (ids->>a.coach)::uuid AS coach,a.role,a.ord,
                    public.desktop_roster_coach_date(history,entry.key::uuid,a.coach::uuid,a.role) AS since
                  FROM (SELECT staff->>'leadCoachId' AS coach,'lead' AS role,0 AS ord
                    UNION ALL SELECT id,'assistant',ord FROM jsonb_array_elements_text(staff->'assistantCoachIds') WITH ORDINALITY x(id,ord)) a
                  WHERE a.coach IS NOT NULL)
                  SELECT d.since,(array_agg(r.coach) FILTER(WHERE r.role='lead'))[1] AS lead,
                    coalesce(array_agg(r.coach ORDER BY r.ord) FILTER(WHERE r.role='assistant'),'{}') AS assistants
                  FROM (SELECT DISTINCT since FROM roles) d JOIN roles r ON r.since<=d.since GROUP BY d.since ORDER BY d.since
                LOOP
                  PERFORM public.set_team_coaches(dest,appointment.lead,appointment.assistants,appointment.since,'desktop_first_transfer');
                END LOOP;
            END IF;
          WHEN 'rosterRun' THEN
            -- A local run's revision identifies the original saveRoster audit.
            -- An older handoff may lack that audit: preserve this explicitly in
            -- the immutable portable record and use acceptance time on the host.
            SELECT (h.value->>'occurred')::timestamptz INTO run_time FROM jsonb_each(records) h
              WHERE h.value->>'action'='saveRoster' AND h.value->>'revision'=p->>'revision';
            INSERT INTO public.scheduler_runs(id,organization_id,season_settings_id,run_type,status,parameters,metrics,results,started_at,completed_at,created_at)
              VALUES(dest,p_org,season_id,'team','completed',jsonb_build_object('source','desktop_first_transfer','selectedProgramId',div_id,'sourceRevision',p->'revision'),
                jsonb_build_object('progress',100),public.desktop_host_roster(p->'snapshot',ids,div_id),run_time,run_time,clock_timestamp());
            INSERT INTO public.desktop_imported_roster_runs(organization_id,run_id,content,host_fingerprint)
              SELECT p_org,dest,p,public.desktop_registration_run_hash(r) FROM public.scheduler_runs r WHERE r.organization_id=p_org AND r.id=dest;
          WHEN 'history' THEN
            INSERT INTO public.desktop_imported_history(organization_id,id,content,accepted_by) VALUES(p_org,entry.key::uuid,p,actor);
          WHEN 'operationReceipt' THEN
            INSERT INTO public.desktop_imported_operations(organization_id,id,content,accepted_by) VALUES(p_org,entry.key::uuid,p,actor);
        END CASE;
    END LOOP;
    RETURN n;
END;
$fn$;
-- The stubs let the snapshot migration operate independently on a rolling deployment.
DO $guard$
BEGIN
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_registration_roster_record(public.scheduler_runs)'))
        IS DISTINCT FROM md5(' SELECT NULL::jsonb ') OR
       (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.desktop_registration_projection(uuid,text,uuid,jsonb)'))
        IS DISTINCT FROM md5(' SELECT p_current ') THEN RAISE EXCEPTION 'Unexpected registration projection hooks'; END IF;
END;
$guard$;

CREATE OR REPLACE FUNCTION public.desktop_registration_roster_record(r public.scheduler_runs) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $fn$
    SELECT v.content FROM public.desktop_imported_roster_runs v WHERE v.organization_id=r.organization_id AND v.run_id=r.id
      AND v.host_fingerprint=public.desktop_registration_run_hash(r)
$fn$;

CREATE OR REPLACE FUNCTION public.desktop_registration_projection(p_org uuid,p_relation text,p_id uuid,p_current jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE origin public.desktop_registration_origins%rowtype; out jsonb=p_current; locked boolean; branch jsonb;
BEGIN
    IF p_relation='teams' THEN
        SELECT (t.row->>'locked')::boolean INTO locked FROM public.scheduler_runs r
          JOIN public.teams team ON team.organization_id=r.organization_id AND team.id=p_id
          CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.results->'teams')='array' THEN r.results->'teams' ELSE '[]' END) t(row)
          WHERE r.organization_id=p_org AND r.run_type='team' AND r.status IN ('completed','completed_with_warnings')
            AND t.row->>'id'=p_id::text AND coalesce(t.row->>'division_id',t.row->>'division')=team.division_id::text
          ORDER BY r.created_at DESC,r.id DESC LIMIT 1;
        RETURN p_current||jsonb_build_object('locked',coalesce(locked,false));
    END IF;
    IF p_relation NOT IN ('players','coaches','divisions') THEN RETURN p_current; END IF;
    SELECT * INTO origin FROM public.desktop_registration_origins
       WHERE organization_id=p_org AND relation_name=p_relation AND local_id=p_id;
    IF NOT FOUND THEN RETURN p_current; END IF;
    CASE p_relation
      WHEN 'divisions' THEN
        IF origin.omitted_band AND jsonb_strip_nulls(out->'eligibility')='{}' THEN out=out-'eligibility'; END IF;
        IF origin.omitted_rules AND out->'scheduleRules'='{"practicesPerWeek":1,"practiceOnly":false}'::jsonb THEN out=out-'scheduleRules'; END IF;
      WHEN 'players' THEN
        IF origin.original_actor IS NOT NULL THEN
            out=out||jsonb_build_object('modifiedBy',origin.original_actor,'modifiedAt',origin.original_time);
        END IF;
        branch=(out->'attributes')||jsonb_build_object('division_name',origin.requested_division);
        IF origin.unknown_play_up AND (branch->>'play_up_requested')::boolean IS FALSE THEN
            branch=branch||'{"play_up_requested":null}'::jsonb;
        END IF;
        out=jsonb_set(out,'{attributes}',branch-origin.omitted_player_keys);
      WHEN 'coaches' THEN
        branch=out->'data';
        IF origin.original_actor IS NOT NULL THEN branch=branch||jsonb_build_object('modifiedBy',origin.original_actor,'modifiedAt',origin.original_time); END IF;
        SELECT branch||jsonb_build_object('childPlayerIds',coalesce(jsonb_agg(public.desktop_record_lineage(p_org,'players',k.id) ORDER BY k.pos,k.id),'[]')) INTO branch
          FROM (SELECT y.id,min(y.pos) pos FROM (
            SELECT c.player_id id,0 pos FROM public.coaches c WHERE c.organization_id=p_org AND c.id=p_id AND c.player_id IS NOT NULL
            UNION ALL SELECT r.player_id,r.slot FROM public.coach_team_requests r WHERE r.organization_id=p_org AND r.coach_id=p_id AND r.player_id IS NOT NULL
          ) y GROUP BY y.id) k;
        out=jsonb_set(out,'{data}',branch);
    END CASE;
    RETURN out;
END;
$fn$;

REVOKE ALL ON FUNCTION public.desktop_registration_edited(),public.desktop_registration_play_up_answered(),public.desktop_registration_kind(jsonb),public.desktop_registration_valid_batch(jsonb),
    public.desktop_registration_child_edited(),public.desktop_registration_origin_removed(),
    public.desktop_registration_ref(jsonb,text,text,text),public.desktop_registration_team_frame(jsonb,jsonb,text,text),
    public.desktop_registration_history_graph(jsonb,jsonb),public.desktop_registration_diagnostics_graph(jsonb,jsonb),
    public.desktop_check_registration_graph(uuid,jsonb),public.desktop_host_roster(jsonb,jsonb,uuid),public.desktop_registration_run_hash(public.scheduler_runs),
    public.desktop_transfer_registrations(uuid,uuid,jsonb,boolean),public.desktop_registration_roster_record(public.scheduler_runs),
    public.desktop_registration_projection(uuid,text,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;
