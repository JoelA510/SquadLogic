-- Preserve the parameters, roster, diagnostics and summary of a completed team review.
CREATE FUNCTION public.desktop_team_report_schema() RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path='' AS $fn$ SELECT $schema${
  "type": "object",
  "properties": {
    "parameters": {"$ref":"#/definitions/parameters"},
    "metrics": {"$ref":"#/definitions/metrics"},
    "results": {"$ref":"#/definitions/results"}
  },
  "additionalProperties": false,
  "required": ["parameters","metrics","results"],
  "definitions": {
    "player": {
      "type": "object",
      "properties": {
        "id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},
        "name": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "firstName": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "lastName": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "division": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "registeredDivision": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "external_registration_id": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "locked": {"type":"boolean"},
        "needsReview": {"type":"boolean"},
        "playUpRequested": {"type":"boolean"},
        "isCoachingLead": {"type":"boolean"},
        "placement": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
        "status": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
        "assignment_source": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
        "reviewReason": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "naturalAge": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]},
        "coachId": {
          "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
        },
        "buddyId": {
          "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},{"type":"null"}]
        },
        "skill": {"anyOf":[{"type":"number","minimum":0,"maximum":1000000000000.0},{"type":"null"}]},
        "skillRating": {"anyOf":[{"type":"number","minimum":0,"maximum":1000000000000.0},{"type":"null"}]},
        "yearsPlayed": {"anyOf":[{"type":"number","minimum":0,"maximum":1000000000000.0},{"type":"null"}]}
      },
      "additionalProperties": false,
      "required": ["id"]
    },
    "team": {
      "type": "object",
      "properties": {
        "id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"teams"},
        "division_id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"divisions"},
        "organization_id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"organizations"},
        "generatorId": {
          "type": "string",
          "minLength": 1,
          "maxLength": 160,
          "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
          "x-squadlogic-relation": "teams",
          "x-squadlogic-generator": true
        },
        "name": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
        "division": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
        "coach_id": {
          "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
        },
        "coachId": {
          "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
        },
        "previousCoachId": {
          "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
        },
        "assistantCoachIds": {
          "type": "array",
          "maxItems": 100000,
          "items": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"}
        },
        "assistant_coach_ids": {
          "type": "array",
          "maxItems": 100000,
          "items": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"}
        },
        "coachNeeded": {"type":"boolean"},
        "locked": {"type":"boolean"},
        "skillTotal": {"type":"number","minimum":0,"maximum":1000000000000.0},
        "players": {"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/player"}}
      },
      "additionalProperties": false,
      "required": ["id"]
    },
    "member": {
      "type": "object",
      "properties": {
        "team_id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"teams"},
        "player_id": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},
        "player_name": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
        "role": {"enum":["player"]},
        "skill": {"anyOf":[{"type":"number","minimum":0,"maximum":1000000000000.0},{"type":"null"}]},
        "source": {"enum":["auto","manual"]}
      },
      "additionalProperties": false,
      "required": ["team_id","player_id","role","source"]
    },
    "config": {
      "type": "object",
      "properties": {
        "id": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
        "name": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
        "maxRosterSize": {"type":"integer","minimum":0,"maximum":2147483647},
        "minRosterSize": {"type":"integer","minimum":0,"maximum":2147483647},
        "teamsCount": {"type":"integer","minimum":0,"maximum":2147483647},
        "slotsPerWeek": {"type":"integer","minimum":0,"maximum":2147483647},
        "targetTeamSize": {"type":"integer","minimum":0,"maximum":2147483647},
        "minTeams": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]},
        "maxTeams": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]},
        "teamCountOverride": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]}
      },
      "additionalProperties": false,
      "required": ["id"]
    },
    "parameters": {
      "type": "object",
      "properties": {
        "source": {"enum":["team_analysis_review","manual_roster_review"]},
        "selectedProgramId": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
        "divisionConfigs": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"$ref":"#/definitions/config"}
        },
        "previousRunId": {
          "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"scheduler_runs"},{"type":"null"}]
        }
      },
      "additionalProperties": false,
      "required": ["source","selectedProgramId","divisionConfigs"]
    },
    "coachCoverage": {
      "type": "object",
      "properties": {
        "additionalCoachesNeeded": {"type":"integer","minimum":0,"maximum":2147483647},
        "teamsWithCoach": {"type":"integer","minimum":0,"maximum":2147483647},
        "teamsWithoutCoach": {"type":"integer","minimum":0,"maximum":2147483647},
        "totalTeams": {"type":"integer","minimum":0,"maximum":2147483647},
        "volunteerCoaches": {"type":"integer","minimum":0,"maximum":2147483647},
        "needsAdditionalCoaches": {"type":"boolean"},
        "coverageRate": {"type":"number","minimum":0,"maximum":1}
      },
      "additionalProperties": false,
      "required": []
    },
    "changes": {
      "type": "object",
      "properties": {
        "mode": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
        "teamCountPolicy": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
        "teamCountChangeBlocked": {"type":"boolean"},
        "droppedPlayersRemoved": {"type":"integer","minimum":0,"maximum":2147483647},
        "existingTeamsPreserved": {"type":"integer","minimum":0,"maximum":2147483647},
        "latePlayersAssigned": {"type":"integer","minimum":0,"maximum":2147483647},
        "latePlayersOverflowed": {"type":"integer","minimum":0,"maximum":2147483647},
        "lockedAssignmentsPreserved": {"type":"integer","minimum":0,"maximum":2147483647},
        "manualAssignmentsPreserved": {"type":"integer","minimum":0,"maximum":2147483647},
        "newTeamsCreated": {"type":"integer","minimum":0,"maximum":2147483647},
        "assistantBackfills": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "assistantCoachIds": {
                "type": "array",
                "maxItems": 100000,
                "items": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"}
              }
            },
            "additionalProperties": false,
            "required": ["teamId","assistantCoachIds"]
          }
        },
        "buddyTargetAssignments": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "playerId": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},
              "buddyId": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              }
            },
            "additionalProperties": false,
            "required": ["playerId","buddyId","teamId"]
          }
        },
        "capacityViolations": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "playerCount": {"type":"integer","minimum":0,"maximum":2147483647},
              "maxRosterSize": {"type":"integer","minimum":0,"maximum":2147483647}
            },
            "additionalProperties": false,
            "required": ["teamId","playerCount","maxRosterSize"]
          }
        },
        "coachDrops": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "coachId": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"}
            },
            "additionalProperties": false,
            "required": ["teamId","coachId"]
          }
        },
        "coachReplacements": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "fromCoachId": {
                "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
              },
              "toCoachId": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"}
            },
            "additionalProperties": false,
            "required": ["teamId","toCoachId"]
          }
        },
        "eligibilityHolds": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "playerId": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "placement": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
              "reviewReason": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
              "waitlisted": {"type":"boolean"}
            },
            "additionalProperties": false,
            "required": ["playerId","teamId"]
          }
        },
        "manualReview": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "code": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "message": {"type":"string","minLength":1,"maxLength":1024,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
              "candidateCoachIds": {
                "type": "array",
                "maxItems": 100000,
                "items": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"}
              }
            },
            "additionalProperties": false,
            "required": ["code","teamId","message"]
          }
        },
        "minRosterWarnings": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "string",
            "minLength": 1,
            "maxLength": 160,
            "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
            "x-squadlogic-relation": "teams",
            "x-squadlogic-generator": true
          }
        },
        "structuralWarnings": {"type":"array","maxItems":100000,"items":{"type":"string","minLength":1,"maxLength":1024,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"}}
      },
      "additionalProperties": false,
      "required": []
    },
    "summaryDivision": {
      "type": "object",
      "properties": {
        "divisionId": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
        "mutualBuddyPairs": {"type":"integer","minimum":0,"maximum":2147483647},
        "overflowPlayers": {"type":"integer","minimum":0,"maximum":2147483647},
        "overflowUnits": {"type":"integer","minimum":0,"maximum":2147483647},
        "playersAssigned": {"type":"integer","minimum":0,"maximum":2147483647},
        "slotsRemaining": {"type":"integer","minimum":0,"maximum":2147483647},
        "totalCapacity": {"type":"integer","minimum":0,"maximum":2147483647},
        "totalTeams": {"type":"integer","minimum":0,"maximum":2147483647},
        "unmatchedBuddyCount": {"type":"integer","minimum":0,"maximum":2147483647},
        "changes": {"$ref":"#/definitions/changes"},
        "coachCoverage": {"$ref":"#/definitions/coachCoverage"},
        "averageFillRate": {"type":"number","minimum":0,"maximum":1000000000000.0},
        "needsAdditionalCoaches": {"type":"boolean"},
        "teamsNeedingPlayers": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "string",
            "minLength": 1,
            "maxLength": 160,
            "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
            "x-squadlogic-relation": "teams",
            "x-squadlogic-generator": true
          }
        },
        "overflowByReason": {
          "type": "object",
          "propertyNames": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
          "maxProperties": 10000,
          "additionalProperties": {"type":"integer","minimum":0,"maximum":2147483647}
        },
        "overflowPlayersByReason": {
          "type": "object",
          "propertyNames": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
          "maxProperties": 10000,
          "additionalProperties": {"type":"integer","minimum":0,"maximum":2147483647}
        },
        "unmatchedBuddyReasons": {
          "type": "object",
          "propertyNames": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
          "maxProperties": 10000,
          "additionalProperties": {"type":"integer","minimum":0,"maximum":2147483647}
        }
      },
      "additionalProperties": false,
      "required": ["divisionId"]
    },
    "metrics": {
      "type": "object",
      "properties": {
        "assignedPlayers": {"type":"integer","minimum":0,"maximum":2147483647},
        "generatedTeams": {"type":"integer","minimum":0,"maximum":2147483647},
        "manualAssignments": {"type":"integer","minimum":0,"maximum":2147483647},
        "overflowPlayers": {"type":"integer","minimum":0,"maximum":2147483647},
        "progress": {"type":"integer","minimum":0,"maximum":2147483647},
        "generationSummary": {
          "type": "object",
          "properties": {
            "divisions": {"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/summaryDivision"}},
            "totals": {
              "type": "object",
              "properties": {
                "divisions": {"type":"integer","minimum":0,"maximum":2147483647},
                "divisionsNeedingCoaches": {"type":"integer","minimum":0,"maximum":2147483647},
                "divisionsWithOpenRosterSlots": {"type":"integer","minimum":0,"maximum":2147483647},
                "droppedPlayersRemoved": {"type":"integer","minimum":0,"maximum":2147483647},
                "latePlayersAssigned": {"type":"integer","minimum":0,"maximum":2147483647},
                "latePlayersOverflowed": {"type":"integer","minimum":0,"maximum":2147483647},
                "manualReviewCount": {"type":"integer","minimum":0,"maximum":2147483647},
                "overflowPlayers": {"type":"integer","minimum":0,"maximum":2147483647},
                "playersAssigned": {"type":"integer","minimum":0,"maximum":2147483647},
                "teams": {"type":"integer","minimum":0,"maximum":2147483647}
              },
              "additionalProperties": false,
              "required": []
            }
          },
          "additionalProperties": false,
          "required": ["divisions","totals"]
        }
      },
      "additionalProperties": false,
      "required": ["assignedPlayers","generatedTeams","progress"]
    },
    "rosterBalance": {
      "type": "object",
      "properties": {
        "teamStats": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "coachId": {
                "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
              },
              "playerCount": {"type":"integer","minimum":0,"maximum":2147483647},
              "fillRate": {"type":"number","minimum":0,"maximum":1000000000000.0},
              "maxRosterSize": {"type":"integer","minimum":0,"maximum":2147483647},
              "minRosterSize": {"type":"integer","minimum":0,"maximum":2147483647},
              "needsPlayersToMin": {"type":"integer","minimum":0,"maximum":2147483647},
              "slotsRemaining": {"type":"integer","minimum":0,"maximum":2147483647}
            },
            "additionalProperties": false,
            "required": ["teamId"]
          }
        },
        "summary": {
          "type": "object",
          "properties": {
            "averageFillRate": {"type":"number","minimum":0,"maximum":1000000000000.0},
            "minRosterSize": {"type":"integer","minimum":0,"maximum":2147483647},
            "totalCapacity": {"type":"integer","minimum":0,"maximum":2147483647},
            "totalPlayers": {"type":"integer","minimum":0,"maximum":2147483647},
            "teamsBelowMinRoster": {
              "type": "array",
              "maxItems": 100000,
              "items": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              }
            },
            "teamsNeedingPlayers": {
              "type": "array",
              "maxItems": 100000,
              "items": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              }
            },
            "teamCountConstraints": {
              "type": "object",
              "properties": {
                "minTeams": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]},
                "maxTeams": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]}
              },
              "additionalProperties": false,
              "required": []
            }
          },
          "additionalProperties": false,
          "required": []
        }
      },
      "additionalProperties": false,
      "required": ["teamStats","summary"]
    },
    "skillBalance": {
      "type": "object",
      "properties": {
        "teamStats": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "teamId": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              },
              "coachId": {
                "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
              },
              "playerCount": {"type":"integer","minimum":0,"maximum":2147483647},
              "averageSkill": {"type":"number","minimum":0,"maximum":1000000000000.0},
              "skillTotal": {"type":"number","minimum":0,"maximum":1000000000000.0}
            },
            "additionalProperties": false,
            "required": ["teamId"]
          }
        },
        "summary": {
          "type": "object",
          "properties": {
            "averageSkillPerPlayer": {"type":"number","minimum":0,"maximum":1000000000000.0},
            "maxAverageSkill": {"type":"number","minimum":0,"maximum":1000000000000.0},
            "minAverageSkill": {"type":"number","minimum":0,"maximum":1000000000000.0},
            "spread": {"type":"number","minimum":0,"maximum":1000000000000.0},
            "totalSkill": {"type":"number","minimum":0,"maximum":1000000000000.0},
            "teamsNeedingPlayers": {
              "type": "array",
              "maxItems": 100000,
              "items": {
                "type": "string",
                "minLength": 1,
                "maxLength": 160,
                "pattern": "^[^@\\u0000-\\u001F\\u007F]+$",
                "x-squadlogic-relation": "teams",
                "x-squadlogic-generator": true
              }
            }
          },
          "additionalProperties": false,
          "required": []
        }
      },
      "additionalProperties": false,
      "required": ["teamStats","summary"]
    },
    "results": {
      "type": "object",
      "properties": {
        "teams": {"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/team"}},
        "team_players": {"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/member"}},
        "teamsByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/team"}}
        },
        "buddyDiagnosticsByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {
            "type": "object",
            "properties": {
              "mutualPairs": {
                "type": "array",
                "maxItems": 100000,
                "items": {
                  "type": "object",
                  "properties": {
                    "playerIds": {
                      "type": "array",
                      "maxItems": 100000,
                      "items": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"}
                    }
                  },
                  "additionalProperties": false,
                  "required": ["playerIds"]
                }
              },
              "unmatchedRequests": {
                "type": "array",
                "maxItems": 100000,
                "items": {
                  "type": "object",
                  "properties": {
                    "playerId": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},
                    "requestedBuddyId": {"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"players"},
                    "reason": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"}
                  },
                  "additionalProperties": false,
                  "required": ["playerId","reason"]
                }
              }
            },
            "additionalProperties": false,
            "required": []
          }
        },
        "buddyRequestsByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {
            "type": "object",
            "properties": {
              "rule": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
              "oneWay": {"type":"array","maxItems":0},
              "paired": {"type":"array","maxItems":0},
              "unresolved": {"type":"array","maxItems":0}
            },
            "additionalProperties": false,
            "required": []
          }
        },
        "changeDiagnosticsByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"$ref":"#/definitions/changes"}
        },
        "coachCoverageByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"$ref":"#/definitions/coachCoverage"}
        },
        "overflowByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {
            "type": "array",
            "maxItems": 100000,
            "items": {
              "type": "object",
              "properties": {
                "players": {"type":"array","maxItems":100000,"items":{"$ref":"#/definitions/player"}},
                "reason": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
                "metadata": {
                  "type": "object",
                  "properties": {
                    "placement": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
                    "reviewReason": {"anyOf":[{"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},{"type":"null"}]},
                    "naturalAge": {"anyOf":[{"type":"integer","minimum":0,"maximum":2147483647},{"type":"null"}]},
                    "coachId": {
                      "anyOf": [{"type":"string","pattern":"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$","x-squadlogic-relation":"coaches"},{"type":"null"}]
                    }
                  },
                  "additionalProperties": false,
                  "required": []
                }
              },
              "additionalProperties": false,
              "required": ["players","reason"]
            }
          }
        },
        "overflowSummaryByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {
            "type": "object",
            "properties": {
              "totalPlayers": {"type":"integer","minimum":0,"maximum":2147483647},
              "totalUnits": {"type":"integer","minimum":0,"maximum":2147483647},
              "byReason": {
                "type": "object",
                "propertyNames": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
                "maxProperties": 10000,
                "additionalProperties": {
                  "type": "object",
                  "properties": {"units":{"type":"integer","minimum":0,"maximum":2147483647},"players":{"type":"integer","minimum":0,"maximum":2147483647}},
                  "additionalProperties": false,
                  "required": ["units","players"]
                }
              }
            },
            "additionalProperties": false,
            "required": []
          }
        },
        "playUpByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"type":"array","maxItems":0}
        },
        "waitlistExceptionsByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"type":"array","maxItems":0}
        },
        "rosterBalanceByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"$ref":"#/definitions/rosterBalance"}
        },
        "skillBalanceByDivision": {
          "type": "object",
          "propertyNames": {"type":"string","minLength":1,"maxLength":160,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
          "maxProperties": 10000,
          "additionalProperties": {"$ref":"#/definitions/skillBalance"}
        },
        "snapshotDiagnostics": {
          "type": "array",
          "maxItems": 100000,
          "items": {
            "type": "object",
            "properties": {
              "code": {"type":"string","pattern":"^[A-Za-z0-9_.-]{1,96}$"},
              "message": {"type":"string","minLength":1,"maxLength":1024,"pattern":"^[^@\\u0000-\\u001F\\u007F]+$"},
              "severity": {"enum":["info","warning","error"]}
            },
            "additionalProperties": false,
            "required": ["code","message","severity"]
          }
        }
      },
      "additionalProperties": false,
      "required": ["teams","team_players","teamsByDivision"]
    }
  }
}$schema$::jsonb $fn$;
REVOKE ALL ON FUNCTION public.desktop_team_report_schema() FROM PUBLIC,anon,authenticated,service_role;

-- Walk the bundled contract alongside a validated report. Division keys and external
-- registration numbers are labels. Only the marked identifier positions are translated.
CREATE FUNCTION public.desktop_team_report_value(org uuid,doc jsonb,shape jsonb,defs jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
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
END $fn$;
REVOKE ALL ON FUNCTION public.desktop_team_report_value(uuid,jsonb,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

DO $guard$ DECLARE target regprocedure='public.desktop_run_receipt(public.scheduler_runs)'::regprocedure; BEGIN
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=target) IS DISTINCT FROM 'fc833e87dbc236ce8ddad9762660b77e' THEN RAISE EXCEPTION 'Unexpected scheduler function before team review'; END IF;
  EXECUTE replace(pg_get_functiondef(target),'FUNCTION public.desktop_run_receipt(','FUNCTION public.desktop_run_before_team_report(');
END $guard$;
REVOKE ALL ON FUNCTION public.desktop_run_before_team_report(public.scheduler_runs) FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.desktop_run_receipt(r public.scheduler_runs) RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT SET search_path='' AS $fn$
DECLARE source public.scheduler_runs=r; report jsonb; base jsonb; shape jsonb;
BEGIN
  IF r.run_type<>'team' OR coalesce(r.parameters->>'source','') NOT IN ('team_analysis_review','manual_roster_review')
    THEN RETURN public.desktop_run_before_team_report(r); END IF;
  shape=public.desktop_team_report_schema();
  report=jsonb_build_object('parameters',r.parameters,'metrics',r.metrics,'results',r.results);
  IF NOT extensions.jsonb_matches_schema(shape::json,report) THEN RETURN NULL; END IF;
  source.parameters=jsonb_build_object('source',r.parameters->'source');
  IF r.parameters ? 'previousRunId' THEN source.parameters=source.parameters||jsonb_build_object('previous_run_id',r.parameters->'previousRunId'); END IF;
  source.results='{}';
  source.metrics=r.metrics-ARRAY['generationSummary','manualAssignments'];
  base=public.desktop_basic_run_receipt(source);
  IF base IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_set(base,'{receipt,outcome,teamReview}',public.desktop_team_report_value(r.organization_id,report,shape,shape->'definitions'));
END $fn$;
