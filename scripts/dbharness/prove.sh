#!/usr/bin/env bash
# Prove each smoke FAILS when the defect it exists to catch is planted.
#
# A smoke that passes proves nothing on its own -- three review rounds have
# found checks that could not fail. Each entry below plants one defect in a
# migration, re-runs the harness, and requires it to go RED.
set -uo pipefail
case "$OSTYPE" in
  msys*|cygwin*) python_command=${PYTHON:-python} ;;
  *) python_command=${PYTHON:-python3} ;;
esac
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
M1="$REPO/supabase/migrations/20260906000000_field_effective_dating.sql"
M2="$REPO/supabase/migrations/20260906000100_field_blackouts.sql"
M3="$REPO/supabase/migrations/20260907000000_field_delete_booking_guard.sql"
R1="$REPO/docs/sql/20260906000000_revert.sql"
R3="$REPO/docs/sql/20260907000000_revert.sql"
EMERG="$REPO/docs/sql/reverts/20260504060000_admin_facility_mutation_rpcs.sql"
M4="$REPO/supabase/migrations/20260908000000_field_availability_profile_field_resolution.sql"
R4="$REPO/docs/sql/20260908000000_revert.sql"
M5="$REPO/supabase/migrations/20260909000000_rollback_field_import_booking_guard.sql"
R5="$REPO/docs/sql/20260909000000_revert.sql"
# 8.4 gap A.
M6="$REPO/supabase/migrations/20260910000000_admin_update_field_blackout.sql"
R6="$REPO/docs/sql/20260910000000_revert.sql"
# 8.4 gap B: the venue and sub-surface depths, and the scoped producer.
M7="$REPO/supabase/migrations/20260911000000_venue_subunit_effective_dating.sql"
R7="$REPO/docs/sql/20260911000000_revert.sql"
M8="$REPO/supabase/migrations/20260912000000_retire_refuses_on_contained_estate.sql"
R8="$REPO/docs/sql/20260912000000_revert.sql"
S5="$REPO/docs/sql/20260909000000_smoke.sql"
# 8.8 census: the two reverts and the one migration whose printed claims had
# no plant at all. They were plantable all along -- nothing had ever counted
# the claims against the registry, so nobody looked.
R9="$REPO/docs/sql/20260920000000_revert.sql"
R10="$REPO/docs/sql/20260923000000_revert.sql"
# #64: the practice writer that prunes superseded rows.
M11="$REPO/supabase/migrations/20260924000000_practice_writer_prunes_superseded.sql"
R11="$REPO/docs/sql/20260924000000_revert.sql"
# 8.6 PR 3b PR 1: coach practice preferences. Its forward migration's objects were replaced by
# 20261112010000 ($M61): only its revert is planted.
R13="$REPO/docs/sql/20260927000000_revert.sql"
# The production RLS drift reconcile, whose smoke replays production's drift.
# Its function body is replaced by 20261018030000 ($M24): aim plants there.
M14="$REPO/supabase/migrations/20260928000000_reconcile_prod_rls_drift.sql"
# 8.6 PR 3b PR 6: writer v3 (lock-by-default) and its revert.
M15="$REPO/supabase/migrations/20260929000000_practice_writer_v3_lock_by_default.sql"
R15="$REPO/docs/sql/20260929000000_revert.sql"
# 8.9 PR 3: venue coordinates and their revert.
M16="$REPO/supabase/migrations/20260930000000_location_coordinates.sql"
R16="$REPO/docs/sql/20260930000000_revert.sql"
# 8.6 PR 3b PR 8: the dead coaches.preferred_practice_* columns dropped.
M17="$REPO/supabase/migrations/20261001000000_drop_coach_preferred_practice_columns.sql"
R17="$REPO/docs/sql/20261001000000_revert.sql"
# 8.9 PR 6b: daylight TIME TBD exceptions, and the writer copied whole.
M18="$REPO/supabase/migrations/20261002000000_practice_exceptions_daylight.sql"
R18="$REPO/docs/sql/20261002000000_revert.sql"
# 8.9 D14 PR B: portable-lighting overrides and their revert.
M19="$REPO/supabase/migrations/20261003000000_practice_lighting_overrides.sql"
R19="$REPO/docs/sql/20261003000000_revert.sql"
# 8.6 3b PR 11b: the enact wrapper and its revert.
M20="$REPO/supabase/migrations/20261004000000_enact_practice_recommendation.sql"
R20="$REPO/docs/sql/20261004000000_revert.sql"
# 8.6 3b PR 12d: RSVP follows the applied practice calendar, and its revert.
M21="$REPO/supabase/migrations/20261005000000_rsvp_applied_practice_calendar.sql"
R21="$REPO/docs/sql/20261005000000_revert.sql"
# Heat forecast: org heat settings and their revert.
M22="$REPO/supabase/migrations/20261006000000_org_heat_settings.sql"
R22="$REPO/docs/sql/20261006000000_revert.sql"
# 8.6 3b PR 11d-2: the enact wrapper's blackout arm (it replaces the 11b
# wrapper, so the M20 plants are aimed here), and its revert.
M23="$REPO/supabase/migrations/20261007000000_enact_practice_recommendation_blackout.sql"
R23="$REPO/docs/sql/20261007000000_revert.sql"
# The RLS advisor rewrite: it replaces reconcile_prod_rls_drift() whole (the
# spec's scheduler_runs admin write split by command, the legacy import_jobs
# SELECT gone). 20261021020000 and then 20261022030000 ($M39) replace it again,
# so the M14 plants are aimed at the latter.
M24="$REPO/supabase/migrations/20261018030000_rls_advisor_rewrite.sql"
# Wave 2: create_import_job stops auditing the file name, and its revert.
M26="$REPO/supabase/migrations/20261018050000_create_import_job_no_file_name.sql"
R26="$REPO/docs/sql/20261018050000_revert.sql"
# The schema drift reconcile (docs/operations/schema-drift-2026-10.md) and its
# revert; the CS plant is aimed at the catalogue snapshot stage.
M25="$REPO/supabase/migrations/20261018060000_reconcile_trigger_drift.sql"
R25="$REPO/docs/sql/20261018060000_revert.sql"

# Wave 2: team and game saves audit in their own transaction, and the revert.
M27="$REPO/supabase/migrations/20261018070000_audit_in_save_transaction.sql"
R27="$REPO/docs/sql/20261018070000_revert.sql"
# B2 (DS-5): the submit_registration throttle's revert. Its migration's plants
# were retired when 20261022020000 dropped submit_registration.
R28="$REPO/docs/sql/20261019010000_revert.sql"
# The evaluation-run idempotency key, and its revert.
M29="$REPO/supabase/migrations/20261020010000_evaluation_run_idempotency.sql"
R29="$REPO/docs/sql/20261020010000_revert.sql"
# A1: no medical data -- the two players columns dropped, and the revert.
M30="$REPO/supabase/migrations/20261020020000_drop_player_medical_columns.sql"
R30="$REPO/docs/sql/20261020020000_revert.sql"
# A2a: staff are admins, and the revert.
M31="$REPO/supabase/migrations/20261020030000_staff_is_admin.sql"
R31="$REPO/docs/sql/20261020030000_revert.sql"
# A2b: identity guards (link_my_coach_record, profile columns), and the revert.
M32="$REPO/supabase/migrations/20261020040000_identity_guards.sql"
R32="$REPO/docs/sql/20261020040000_revert.sql"
# A3a: server-side reads (roster, staff, directory, guardian link, contact card), and the revert.
M33="$REPO/supabase/migrations/20261021010000_server_side_reads.sql"
R33="$REPO/docs/sql/20261021010000_revert.sql"
# A3b: restricted reads (policies, calendar token table, score rule), and the revert.
M34="$REPO/supabase/migrations/20261021020000_restrict_people_reads.sql"
R34="$REPO/docs/sql/20261021020000_revert.sql"
# admin_delete_team takes its exceptions, RSVPs and players' team ids with it, and the revert.
M35="$REPO/supabase/migrations/20261021030000_admin_delete_team_exceptions.sql"
R35="$REPO/docs/sql/20261021030000_revert.sql"
# The UTC now idiom: functions pinned, defaults now(), and the revert.
M36="$REPO/supabase/migrations/20261021040000_utc_now_idiom.sql"
R36="$REPO/docs/sql/20261021040000_revert.sql"
# R0: the import allowlist, the purge, and the revert.
M37="$REPO/supabase/migrations/20261022010000_import_allowlist_and_purge.sql"
R37="$REPO/docs/sql/20261022010000_revert.sql"
# R1: the in-app registration flow, Compliance and the payment flag removed,
# and the revert.
M38="$REPO/supabase/migrations/20261022020000_remove_registration_and_compliance.sql"
R38="$REPO/docs/sql/20261022020000_revert.sql"
# R2: RSVP and team chat removed (admin_delete_team and the RLS drift reconcile
# replaced without them), and the revert.
M39="$REPO/supabase/migrations/20261022030000_remove_rsvp_and_team_chat.sql"
R39="$REPO/docs/sql/20261022030000_revert.sql"
# The two reporting views production lacked, restored (the standings view with
# a `division` column appended), and the revert.
M40="$REPO/supabase/migrations/20261023010000_restore_reporting_views.sql"
R40="$REPO/docs/sql/20261023010000_revert.sql"
# R3: the guardian view and the parent and player roles removed (the people
# read policies, the roster and staff reads, the calendar token, the role
# checks and the two role RPCs replaced), and the revert.
M41="$REPO/supabase/migrations/20261024010000_remove_guardian_view_and_roles.sql"
R41="$REPO/docs/sql/20261024010000_revert.sql"
# R4: the contact surfaces removed (the staff, roster and member reads, the
# player writers and the purge replaced; the directory, the card, the player
# contact columns and the coach leads dropped), and the revert.
M42="$REPO/supabase/migrations/20261025010000_remove_contact_surfaces.sql"
R42="$REPO/docs/sql/20261025010000_revert.sql"
# R5: birthdates out, a natural age in (the allowlist and the player writers
# replaced; the two birth columns dropped), and the revert.
M43="$REPO/supabase/migrations/20261026010000_natural_age_replaces_birthdates.sql"
R43="$REPO/docs/sql/20261026010000_revert.sql"
# R6: the coach view (score entry an admin's behind the setting, no coach
# lighting requests, the division reads), and the revert.
M45="$REPO/supabase/migrations/20261028010000_coach_view.sql"
R45="$REPO/docs/sql/20261028010000_revert.sql"
# D2: practice-only divisions and reserved practice slots (the field
# finalizer, its rollback and the division settings writer replaced; the
# reservation writer and the clash rule added), and the revert.
M46="$REPO/supabase/migrations/20261029010000_practice_only_divisions.sql"
R46="$REPO/docs/sql/20261029010000_revert.sql"
# The invite redemption audit action, registered (redeem_org_invite wrote it
# for six months without a row in audit_actions, so every redemption rolled
# back on the foreign key), and the revert.
M47="$REPO/supabase/migrations/20261029020000_register_invite_redeemed_audit_action.sql"
R47="$REPO/docs/sql/20261029020000_revert.sql"
# D3: the demo organization (the fences, the expiry in the membership helpers,
# the start and purge RPCs, the cron job), and the revert.
M48="$REPO/supabase/migrations/20261030010000_demo_sessions.sql"
# D4: an anonymous sign-in carries no password, so the password-length trigger's
# function skips an anonymous INSERT (and nothing else), and the revert.
M49="$REPO/supabase/migrations/20261031010000_anonymous_signups_skip_password_check.sql"
# E1: one active season per organization, imports that carry their season (the two finalizers,
# the two division writers and create_import_job replaced), and the revert. The plants that aimed
# at the bodies it replaces are re-aimed here.
M50="$REPO/supabase/migrations/20261101010000_one_active_season.sql"
R50="$REPO/docs/sql/20261101010000_revert.sql"
# E2: programs (the table, the default-program triggers, the four writers, the demo start
# replaced), and the revert.
M51="$REPO/supabase/migrations/20261101020000_programs.sql"
R51="$REPO/docs/sql/20261101020000_revert.sql"
# C1: field and venue permits (the tables and their read policies, the five RPCs, the bucket and its
# policies, admin_delete_field replaced to list the permits it unlinks), and the revert. The plants
# that aimed at the admin_delete_field body it replaces are re-aimed here.
M52="$REPO/supabase/migrations/20261102010000_facility_permits.sql"
R52="$REPO/docs/sql/20261102010000_revert.sql"
# Admin only (S1 to S3, S7): league admins sign in, a coach is imported data, the coach import names a
# coach's children. The plants that aimed at the coach functions it drops are retired; the ones that
# aimed at the bodies and policies it replaces are re-aimed here.
M53="$REPO/supabase/migrations/20261104010000_admin_only.sql"
R53="$REPO/docs/sql/20261104010000_revert.sql"
M54="$REPO/supabase/migrations/20261104020000_drop_coach_user_link.sql"
R54="$REPO/docs/sql/20261104020000_revert.sql"
# Phase D PR B: practices per division (two division columns, the settings writer with a new signature,
# the refusals helper, the practice writer's gate on new auto rows), and the revert.
M55="$REPO/supabase/migrations/20261105010000_practices_per_division.sql"
R55="$REPO/docs/sql/20261105010000_revert.sql"
M56="$REPO/supabase/migrations/20261106010000_play_up_requested.sql"
# Phase D, E: the TIME TBD list. This migration replaces the practice writer whole (it rebuilds the
# practice list from the roster), so the plants that aimed at the writer's body in $M55 are re-aimed
# here: $M55's body is superseded and a plant there would be dead. $M55 keeps the plants on the
# settings writer and on the gate's helper, which it still defines.
M57="$REPO/supabase/migrations/20261108020000_schedule_tbd.sql"
R57="$REPO/docs/sql/20261108020000_revert.sql"
# E3a: players and coaches belong to one season (the two season columns, their keys and triggers, the
# player and coach finalizers, the buddy materializer, the player patch, admin_create_player with a
# season, the demo start, view_org_metrics per season), and the revert. The plants that aimed at the
# bodies it replaces are re-aimed here.
M58="$REPO/supabase/migrations/20261108010000_season_enrollment.sql"
R58="$REPO/docs/sql/20261108010000_revert.sql"
# E3b: the next season from this one, draft editing and activation, the age cutoff and division
# windows, drafts that take imports, completed seasons read-only, and the revert. It replaces the two
# finalizers and create_import_job, so the plants that aimed at those bodies in $M58 are re-aimed here.
M59="$REPO/supabase/migrations/20261111010000_season_rollover.sql"
REGISTRATION_FINALIZER="$REPO/supabase/migrations/20261130010000_named_registration_divisions.sql"
R59="$REPO/docs/sql/20261111010000_revert.sql"

# Phase D, F: the demo league's practices (each division's count and length, the one lit venue, the 304-slot
# grid, the solver-built schedule of U4 and U5 to U8, the demo start replaced to write it), and the revert.
M60="$REPO/supabase/migrations/20261110010000_demo_practices.sql"
R60="$REPO/docs/sql/20261110010000_revert.sql"
# Phase D, C1: practice preferences are rules per team (the table's new shape and CHECKs, the five admin
# RPCs, the preference import and its finalizer, the backfill of the old scalar rows), and the revert. The
# plants that aimed at the bodies it replaces (create_import_job, import_allowed_keys, admin_delete_team) are
# re-aimed here.
M61="$REPO/supabase/migrations/20261112010000_practice_preference_rules.sql"
R61="$REPO/docs/sql/20261112010000_revert.sql"
# E3c: the evaluations import (years played, skill tier and rating by registration id, onto a season's
# players), its finalizer, and the revert. It replaces create_import_job, import_allowed_keys and the two
# deferred-apply lifecycle functions, so the plant that aimed at create_import_job's body in $M59 is
# re-aimed here.
M62="$REPO/supabase/migrations/20261113010000_evaluations_import.sql"
R62="$REPO/docs/sql/20261113010000_revert.sql"
# The demo's season choice (a fall or a spring league at demo entry): the season rule, `start_demo_session(text)`,
# the zero-argument one kept as the default, and the revert. Plan docs/changes/2026-11-01-demo-season-selection.md.
M63="$REPO/supabase/migrations/20261114010000_demo_season_choice.sql"
R63="$REPO/docs/sql/20261114010000_revert.sql"
# The demo's fall window (a fall from the Monday on or after 17 August to 31 October, sunset flags accepted): the
# season rule replaced on its deployed body, and the revert. Plan docs/changes/2026-11-02-demo-fall-window.md. It
# replaces `demo_seed.season_window`, so the two plants that aimed at that body in $M63 are re-aimed here.
M64="$REPO/supabase/migrations/20261115010000_demo_fall_window.sql"
R64="$REPO/docs/sql/20261115010000_revert.sql"
# Editing a pending must leaves it pending (an edit saved at prefer no longer decides a requested must), the
# function replaced on its deployed body, and the revert. Plan docs/changes/2026-11-02-preference-followups.md.
# No existing plant aims at the body of `admin_edit_practice_preference` in $M61, so none is re-aimed.
M65="$REPO/supabase/migrations/20261116010000_edit_keeps_must_pending.sql"
R65="$REPO/docs/sql/20261116010000_revert.sql"
# The GIN index on players.custom_attributes that production had and no migration created, codified with
# CREATE INDEX IF NOT EXISTS behind a check of its shape, its no-op revert and its smoke. Plan
# docs/changes/2026-11-02-data-followups.md, item 1. M65/R65 are the preference follow-ups' (20261116010000).
M66="$REPO/supabase/migrations/20261117010000_players_custom_attributes_gin_index.sql"
R66="$REPO/docs/sql/20261117010000_revert.sql"
S66="$REPO/docs/sql/20261117010000_smoke.sql"
# The dead column players.placement_eligible dropped, behind a refusal for a player holding false, with the demo
# fence's list of editable columns replaced on its deployed body, its revert and its smoke. Plan
# docs/changes/2026-11-03-drop-placement-eligible.md. No existing plant aims at the body of
# `demo_fence_player_write`, so none is re-aimed. The smoke has no plant of its own (the budget is three): its
# checks are shown failing by hand, in the plan's build notes.
M67="$REPO/supabase/migrations/20261118010000_drop_players_placement_eligible.sql"
R67="$REPO/docs/sql/20261118010000_revert.sql"
# The Published switch on games: the flag, the guard trigger, the omission refusal in the game save, the switch and the
# schedule audit log, and the revert. Plan docs/changes/2026-11-03-schedule-expansion.md, PR 1. It replaces
# persist_game_schedule, admin_cancel_game_assignment and admin_delete_team whole, so the nine plants that aimed at the
# bodies it replaces (two on the game save, seven on the team delete) are re-aimed here (lesson 70). Its smoke holds
# the three plants of its own, below; the pgTAP file (supabase/tests/game_published.sql) is CI's.
M68="$REPO/supabase/migrations/20261119010000_game_published.sql"
R68="$REPO/docs/sql/20261119010000_revert.sql"
# A game keeps its id: the save updates a game in place when an assignment names it, the season is stored on the game, and
# "held" is one predicate (game_is_held). Plan docs/changes/2026-11-06-games-table-source-of-truth.md, F11-1. It replaces
# persist_game_schedule, admin_cancel_game_assignment, admin_delete_team and the guard function of $M68 whole, so the
# plants that aimed at those bodies are re-aimed here (lesson 70): nine of PR 1's (two on the game save, seven on the team
# delete) and two of the Published switch's own (the guard's column list, the omission check). Its smoke holds two plants
# of its own (the third, the matcher that ignores the week, is a vitest mutation: tests/gameIdentityCarry.test.js).
M69="$REPO/supabase/migrations/20261120010000_game_identity.sql"
R69="$REPO/docs/sql/20261120010000_revert.sql"
# The games import, database half (PR 5): staging, mapping, preview, apply and rollback of a schedule already made, the
# games type through every pipeline list, `game_assignments.external_ref` and `import_job_id`, `teams.is_external`, and
# the Published guard's rollback exemption. Plan docs/changes/2026-11-03-schedule-expansion.md 4.5 to 4.7 and
# docs/changes/2026-11-06-games-table-source-of-truth.md. It replaces create_import_job, import_allowed_keys, the two
# deferred-apply lifecycle functions, the guard, view_org_metrics and sync_schedule_tbd_practices whole, so the six plants
# that aimed at the bodies it replaces (create_import_job's audit, the allowlist's key list, three on the practice sync and
# the guard's column list) are re-aimed here (lesson 70; prove.sh's pre-flight refuses a plant aimed at a replaced body).
# Its smoke holds the plants of its own, below; the pgTAP file (supabase/tests/game_import_apply_rollback.sql) is CI's.
M70="$REPO/supabase/migrations/20261121010000_game_import.sql"
R70="$REPO/docs/sql/20261121010000_revert.sql"
# Scores, the held rule and standings (F11-2): `game_scores`, "held" is Published OR scored, `view_league_standings` over
# the score table, `current_game_runs`. Plan docs/changes/2026-11-06-games-table-source-of-truth.md, "The score record".
# It replaces game_held_ids, the guard, persist_game_schedule, admin_cancel_game_assignment, admin_delete_team,
# update_game_score, apply_game_import_job, rollback_game_import_job, cancel_ready_import_job and get_schedule_tbd whole,
# so every plant that aimed at one of those bodies in $M69, $M70 or earlier is re-aimed here (lesson 70; the pre-flight
# refuses a plant aimed at a replaced body). Its smoke holds the plants of its own, below; the pgTAP file
# (supabase/tests/game_scores.sql) is CI's.
M71="$REPO/supabase/migrations/20261122010000_game_scores.sql"
R71="$REPO/docs/sql/20261122010000_revert.sql"
# 20261123010000: the practice schedule import (PR 10). It replaces create_import_job, mark_import_job_ready_to_apply,
# cancel_ready_import_job and import_allowed_keys whole (the one change of knowing practice_schedule), so every plant that
# aimed at one of those bodies in $M70 or $M71 is re-aimed here (lesson 70). Its smoke holds the plants of its own,
# below; the pgTAP file (supabase/tests/practice_import_apply_rollback.sql) is CI's.
M80="$REPO/supabase/migrations/20261123010000_practice_import.sql"
# 20261124010000: the settings cascade (F11-4a, docs/changes/2026-11-13-settings-scope.md). It replaces
# standings_counts_outside (from $M71) and admin_create_season_from (from $M59) whole, so the plants that aimed at those
# two bodies are re-aimed here (lesson 70). Its smoke holds the plants of its own, below; the pgTAP file
# (supabase/tests/scoped_settings.sql) is CI's.
M81="$REPO/supabase/migrations/20261124010000_settings_scope.sql"
PAIRING="$REPO/supabase/migrations/20261127010000_paired_practice_days.sql"
SCHEDULE_IMPORT_PREVIEWS="$REPO/supabase/migrations/20261129010000_schedule_import_preview_updates.sql"
CARRIED_GAME_SCORES="$REPO/supabase/migrations/20261201010000_carried_game_scores.sql"
LEGACY_GAMES_RETIRE="$REPO/supabase/migrations/20261126010000_retire_legacy_games.sql"
SEED="$REPO/supabase/migrations/20251208000001_seed_data.sql"
ATTEMPTED=0; PASS=0; FAIL=0; MISS=0
# Plants whose `expect` carried the `FAIL ` prefix `plant()` adds itself; see
# the normalisation in `plant()`. Counted so the anchors-only pass says so.
EXPECT_NORMALISED=0
# **Anchor-resolution mode.** `plant()` already refuses an anchor that does not
# occur exactly once -- but it does so at PLANT time, one full harness run into
# a sweep that takes 5.4 hours, so the signal exists and nothing surfaces it.
# Set this and every `plant` call resolves its anchor and returns without
# mutating anything or starting a database: minutes, not hours. See the stage
# below for why that division stopped being reasonable.
ANCHORS_ONLY="${PLANT_ANCHORS_ONLY:-}"
# **Census-only mode.** The census at the bottom of this file is the right
# census and it costs 5.4 hours to reach, because its universe is the BASELINE
# TRANSCRIPT -- it cannot name a claim until a green harness has printed one.
# That is the correct authority and the wrong schedule: a guard whose only
# runtime is a sweep nobody runs is a guard nobody runs. Set this and the
# static half of the same census runs against `run.sh`'s SOURCE with no
# cluster, no plant and no database, in under a second, so CI can hold it on
# every PR. See `static_claim_census` at the bottom for what the two halves do
# and do not each cover.
CENSUS_ONLY="${PROVE_CLAIM_CENSUS_ONLY:-}"
# What each plant scored, by label, for the census at the bottom of this file.
# The census asserts that every health claim run.sh prints has a plant that
# reached one of its RED branches, and it reads THIS run's results rather than a
# sentence in a comment -- so a prover that stopped catching its defect fails
# the census as loudly as a claim with no prover at all.
declare -A RESULT=()

# **Refuse to start on a stale backup.** `plant()` writes `<file>.orig` before
# it mutates and removes it on the way out; a run killed in between leaves one
# behind. Mutating on top of that would restore the WRONG content when this run
# finishes -- the surviving `.orig` is whatever the dead run had saved, not what
# is on disk now -- and a byte-identical copy of a migration sitting in
# `supabase/migrations/` is also something a directory glob may pick up. So:
# find one, stop, and say what to do about it. `.gitignore` covers `*.orig` as
# the second line of defence, not the first.
#
# **Derived from the DISK, not from a list.** This was a hand-written
# `for f in "$M1" "$M2" "$M3" "$R1" "$R3"`, and when `$EMERG` was added as a
# fifth plantable file it went into neither this loop nor `restore_all` -- so an
# interrupted run would have left the emergency rollback mutated on disk and the
# next run would have adopted that mutation as its baseline. That is the exact
# failure both of these exist to prevent, and it happened to this session once
# already: a container restart froze a plant mid-flight and left a security
# mutant in the tree. A second list to keep in step is a list that falls out of
# step, so the sweep now looks wherever it plants.
PLANT_DIRS=("$REPO/supabase/migrations" "$REPO/docs/sql")

# **`2>/dev/null` on the sweep made both callers silent no-ops.** The first
# version of `stale_backups` discarded `find`'s stderr AND its exit status, so a
# `PLANT_DIRS` entry that did not resolve -- a mis-resolved `$REPO`, a directory
# renamed -- produced an empty result that reads exactly like a clean tree. The
# refusal then printed nothing and exited 0, and `restore_all` left whatever was
# planted sitting on disk. That is the silent-no-op class this file has now been
# bitten by three times, in the one function whose whole job is to stop a
# mutation escaping into the working tree -- and an escaped mutation is not
# hypothetical here: a container restart earlier in this series left
# `security_invoker` stripped from the `field_closures` view.
#
# So an entry that is not a directory stops the run before anything is planted,
# and a `find` that fails at all stops it wherever it is noticed. An empty sweep
# is only allowed to mean "nothing is planted" once the places it looked are
# known to exist.
for d in "${PLANT_DIRS[@]}"; do
  if [ ! -d "$d" ]; then
    echo "REFUSING TO START: plant directory $d does not exist" >&2
    echo "  The stale-backup refusal and restore_all sweep only these paths, so a" >&2
    echo "  wrong one makes both silently do nothing. Fix PLANT_DIRS." >&2
    exit 2
  fi
done

#
# **It RETURNS rather than exits, and every caller checks.** The first version
# of this guard printed the refusal and called `exit 3` from inside the
# function -- but the function is used as `done < <(stale_backups)` and
# `$(stale_backups)`, both of which run it in a SUBSHELL, so the exit killed the
# subshell and the script carried straight on. Measured, not reasoned about: a
# `find` shim that exits 1 produced the refusal message AND then
# `=== baseline: ...`, the run continuing exactly as if nothing had happened.
# The identical mistake as the thing being fixed, one layer in -- a loud message
# that changes nothing is still a silent no-op.
# **Private scratch.** The baseline and plant transcripts, and find's stderr,
# used fixed `/tmp/harness_*` paths, shared by every proof on the machine. One
# directory per run (fixed under /tmp, so the unquoted paths cannot split),
# removed on exit: here until `on_exit` takes over below, then by
# `on_exit`/`on_signal`. This isolates TRANSCRIPTS only. Plants still edit this
# checkout's migrations in place with fixed `.orig` backups, so two proofs, or a
# proof and a harness run, in ONE checkout still interfere: use one worktree each.
PSCRATCH="$(mktemp -d /tmp/harness-prove.XXXXXX)" ||
  { echo "REFUSING TO START: could not create a scratch directory" >&2; exit 3; }
trap 'rm -rf -- "$PSCRATCH"' EXIT
stale_backups() {
  local out status
  out="$(find "${PLANT_DIRS[@]}" -name '*.orig' -type f 2>$PSCRATCH/harness_find_err)"
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "find over the plant directories failed (exit $status)" >&2
    sed 's/^/  /' $PSCRATCH/harness_find_err >&2
    return 3
  fi
  printf '%s\n' "$out"
  return 0
}

# **Census-only mode plants nothing, so the two sweeps that exist to protect a
# MUTATING run must not act on its behalf.** This one refuses to start on a
# stale `.orig`; `restore_all` below would MOVE one. Both are right for a
# sweep and wrong here: `npm run test` runs the census on every PR, a `.orig`
# is gitignored and invisible in `git status`, and the two failure modes are a
# census failing with a planting message about a `git mergetool` leftover, and
# -- far worse -- a test run restoring a file out from under a sweep that is
# mid-plant. Measured: `touch supabase/migrations/zz.sql.orig` made
# census-only exit 2 with `REFUSING TO START: stale backup`.
STALE_AT_START=""
if [ -z "$CENSUS_ONLY" ] && ! STALE_AT_START="$(stale_backups)"; then
  echo "REFUSING TO START: the plant directories could not be swept" >&2
  echo "  A planted file may be on disk with its .orig beside it. Compare against" >&2
  echo "  git before re-running." >&2
  exit 3
fi
while IFS= read -r stale; do
  [ -n "$stale" ] || continue
  echo "REFUSING TO START: stale backup $stale" >&2
  echo "  A previous run died between backing up and restoring. Compare it with" >&2
  echo "  the live file, keep whichever is correct, and delete the .orig." >&2
  exit 2
done <<< "$STALE_AT_START"

# Restore anything still planted if this run is interrupted, so the next one is
# not blocked by a backup THIS run abandoned. Same derivation, for the same
# reason: a file this run planted is a file this run must put back, whether or
# not anyone remembered to add it to a list.
#
# **`mv`'s status was thrown away and the announcement made anyway.** This
# printed "restored X from its backup" whether or not the move happened, which
# is the loud-message-that-changes-nothing shape three times over in this file.
# `plant()` verifies ITS restore byte for byte and refuses to continue on a
# mismatch; this, the higher-consequence twin -- it runs when the script is
# already going down and nobody is left to notice -- verified nothing. Two
# mutations have escaped onto disk in this series, both on interrupt paths.
#
# Every move is now checked, and the directories are swept a SECOND time
# afterwards: a restore that reported success and left the `.orig` behind is the
# same silence, one layer in.
#
# **The failure is a RETURN STATUS, and that is all it is.** This also set a
# `RESTORE_ALL_FAILED` flag, in two places, and the comment above said the
# callers acted on it -- they act on the status, and nothing anywhere read the
# flag. A field that reads as load-bearing and is not is how the board waiver
# was lost; in a restore path whose whole subject is a mutation possibly left on
# disk, a second signal nobody reads is worse than none, because it is the one a
# reader trusts. Both callers turn a non-zero return into exit 6.
restore_all() {
  local orig list failed=0
  # Nothing was planted in census-only mode, so an `.orig` on disk belongs to
  # somebody else's run. See the stale-backup refusal above.
  [ -z "$CENSUS_ONLY" ] || return 0
  # A sweep that FAILED is not a sweep that found nothing: saying so is the
  # whole point, because this runs when the script is already going down and
  # there is nobody left to notice a mutation it quietly declined to restore.
  if ! list="$(stale_backups)"; then
    echo "restore_all: could not sweep the plant directories -- a planted file may" >&2
    echo "  STILL BE ON DISK. Check 'git status' before trusting this tree." >&2
    return 3
  fi
  while IFS= read -r orig; do
    [ -n "$orig" ] || continue
    if mv -f "$orig" "${orig%.orig}"; then
      echo "restored $(basename "${orig%.orig}") from its backup" >&2
    else
      echo "restore_all: FAILED to restore ${orig%.orig} from its backup -- the" >&2
      echo "  PLANTED MUTATION IS STILL ON DISK. Resolve it against 'git show HEAD'," >&2
      echo "  never against the .orig, and do not commit until you have." >&2
      failed=1
    fi
  done <<< "$list"
  if list="$(stale_backups)"; then
    while IFS= read -r orig; do
      [ -n "$orig" ] || continue
      echo "restore_all: $orig SURVIVED the restore sweep" >&2
      failed=1
    done <<< "$list"
  else
    echo "restore_all: could not re-sweep to confirm the restores" >&2
    failed=1
  fi
  if [ "$failed" -ne 0 ]; then return 4; fi
  return 0
}

# **A signal handler that returns does not stop the script.** The first version
# of this was `trap restore_all EXIT INT TERM`, and it made things worse rather
# than better: bash resumes where it left off after a trap handler returns, so
# `timeout 20 prove.sh` restored the file and then carried straight on planting.
# The run outlived its own timeout, and because the LAST plant re-created the
# backup after the handler had cleared it, the abandoned `.orig` this trap
# exists to prevent survived anyway. A signal now restores and EXITS; only the
# EXIT trap is allowed to return.
#
# **The second version's comment was also wrong, and this one was measured.**
# It ran `pkill -TERM -P $$` and claimed to "kill the in-flight harness". Bash
# defers a trap until the running FOREGROUND command finishes, so with
# `out="$(bash run.sh)"` the handler could not run until `run.sh` had already
# exited -- there was never an in-flight harness left to kill. Measured rather
# than reasoned about: TERM sent at t+0, handler observed running at t+27, after
# the 30s foreground command completed. A bare `timeout` hid it, because timeout
# signals the whole process group and the child dies on its own.
#
# `wait` IS interruptible, so `run.sh` is started in the BACKGROUND and waited
# on. Same measurement, same script: handler at t+0, and it genuinely killed the
# child. That is worth more than the comment fix -- an interrupted proof now
# stops in moments rather than after the current two-minute harness run.
HARNESS_PID=""
kill_harness() {
  [ -n "$HARNESS_PID" ] || return 0
  kill -0 "$HARNESS_PID" 2>/dev/null || return 0
  # Descendants first: killing the shell alone orphans the psql it is waiting
  # on, which was visible in the same experiment.
  pkill -TERM -P "$HARNESS_PID" 2>/dev/null
  kill -TERM "$HARNESS_PID" 2>/dev/null
}
on_signal() {
  trap - EXIT INT TERM
  kill_harness
  # After the restore: its sweep writes find's stderr into this directory.
  restore_all || { rm -rf -- "$PSCRATCH"; exit 6; }
  rm -rf -- "$PSCRATCH"
  exit 130
}
# **A trap that returns cannot change the exit status.** `trap restore_all EXIT`
# discarded restore_all's status -- bash ignores what an EXIT handler returns --
# and `on_signal` exited 130 regardless, so both callers could announce that a
# planted file may still be on disk and then exit 0. The status of the run has
# to carry that: `exit` inside an EXIT handler sets the final status and the
# handler is not re-entered, so the original status is preserved on success and
# replaced by 6 when a mutation may have survived.
on_exit() {
  local status=$?
  restore_all || status=6
  rm -rf -- "$PSCRATCH"
  exit "$status"
}
trap on_exit EXIT
trap on_signal INT TERM

# **A PLANT AIMED AT A SUPERSEDED FUNCTION BODY IS A CHECK OF NOTHING.**
#
# Migrations apply in filename order and `CREATE OR REPLACE FUNCTION` is
# last-one-wins, so when a later migration recreates a function the earlier
# file's copy of that body never reaches the database. A mutation planted into
# it applies cleanly, changes the file, and is overwritten before anything
# runs. The plant then scores NOT CAUGHT -- the correct verdict, and one that
# costs a whole sweep to reach. This happened: 20260909000000 recreated
# `field_bookings` and `admin_delete_field`, and eight plants aimed at
# 20260907000000's copies became inert in one commit.
#
# So it is derived and refused here, before the baseline. The superseded set
# comes from the MIGRATION DIRECTORY, not from a list in this file -- a list
# would go stale on exactly the change it exists to catch -- and a plant is
# refused only when its anchor falls INSIDE a superseded body, so a plant
# against a DDL statement or a comment in the same file is untouched.
#
# The meta-assertion is on the other side: if this finds no plants at all it
# says so and stops, because a parse that matched nothing would clear every
# plant in the file by looking at none of them.
# **Pre-flight one: every plant anchor still resolves, exactly once.**
#
# `plant()` has always refused an anchor that does not -- at PLANT time, one
# full harness run into a sweep. That division was reasonable while the sweep
# was something somebody ran. It is not reasonable at well over a hundred
# plants at ~2.7 minutes each: **a loud failure nobody triggers is a quiet one.**
#
# It is not hypothetical, and the evidence is this very PR. 8.4 gap B changed
# `public.field_bookings`' signature and renamed its second parameter, and that
# one change moved two existing plants' anchors into ANCHOR-MISS -- scored
# "meaningless" rather than failing -- and hollowed out an arm parser in
# `docs/sql/20260907000000_smoke.sql` at the same time. Three verification
# artifacts broken by one signature change, none of them noticed by reading.
# A change to a SHARED enumerator ripples into the text other plants match on,
# and that is exactly when the anchors need checking and exactly when nobody
# can afford the sweep that checks them.
#
# This runs the real `plant` calls with `PLANT_ANCHORS_ONLY=1`, so the anchors
# it resolves are the bash-expanded strings `plant()` itself would receive.
# **Deliberately not a parser over this file's source.** The superseded-
# statement check below does parse the source, and its own comment records that
# a moved anchor is invisible to it ("ANCHOR-MISS's business") -- which is the
# coupling this stage closes: a plant whose anchor has moved is silently SKIPPED
# by that check, so an unverified anchor takes a second guard down with it.
# This runs first for that reason.
if [ -z "$ANCHORS_ONLY" ] && [ -z "$CENSUS_ONLY" ]; then
  echo "=== pre-flight: every plant anchor resolves, exactly once ==="
  PLANT_ANCHORS_ONLY=1 bash "${BASH_SOURCE[0]}"
  anchor_status=$?
  if [ "$anchor_status" -ne 0 ]; then
    echo "REFUSING TO PLANT -- fix the anchors or the census above before sweeping." >&2
    echo "  A mis-anchored plant would score ANCHOR-MISS (meaningless) hours from now;" >&2
    echo "  an unregistered claim would fail the census at the end of the same sweep." >&2
    exit 8
  fi
  echo
fi

# **Runs in the anchors-only child, not in the parent.** It used to be the
# other way round, which meant it ran only at the head of a 5.4-hour sweep that
# nobody runs -- and the anchors-only pass that DOES run cleared 140 of 140
# anchors while five plants sat in `field_bookings(uuid, uuid, date)`, the body
# 20260911000000 drops. The parent always runs the child first, so moving it
# here costs the sweep nothing and puts it on the cheap path. Skipped in
# census-only mode for the reason that mode exists: it reads no migration.
if [ -z "$ANCHORS_ONLY" ]; then
  :
else
echo "=== pre-flight: no plant may target a superseded statement ==="
"$python_command" - "$REPO" <<'PREFLIGHT'
import io, os, re, sys

repo = sys.argv[1]
mig_dir = os.path.join(repo, 'supabase', 'migrations')
sh = io.open(os.path.join(repo, 'scripts', 'dbharness', 'prove.sh'), encoding='utf8').read()

# `M1="$REPO/..."` -> absolute path, so a plant's file is resolvable from its
# shell variable without re-implementing the assignments.
files = {}
for name, path in re.findall(r'^(\w+)="(\$REPO/[^"]+)"', sh, re.M):
    files[name] = os.path.normpath(path.replace('$REPO', repo))

# **Three statement shapes, not one.** The first version of this check knew
# only about function bodies, and three plants died of the same disease it was
# written to cure: `M3 the producer is left callable by authenticated` mutated
# a REVOKE that 20260909000000 re-issues, and the two M4 comment plants
# mutated COMMENTs that 20260909000000 rewrites. All three applied cleanly,
# changed nothing the database ended up holding, and scored NOT CAUGHT --
# indistinguishable from a missing assertion. A guard that covers one of the
# three ways a migration supersedes an earlier one is not a guard against the
# class; it just moves where the class hides.
#
# **The function arm is anchor_liveness.judge, keyed on name AND signature.**
# Its first version matched only `CREATE OR REPLACE FUNCTION`, by name, and knew
# nothing of DROP. 20260911000000 retires the 3-argument `field_bookings` with
# `DROP FUNCTION ... (uuid, uuid, date)` and a plain `CREATE FUNCTION` of a new
# signature, so this arm saw no later writer and passed five plants aimed at
# the dropped body. judge() reads plain and OR REPLACE creates, reads DROPs, and
# tells overloads apart by input types, which is how Postgres keys them.
sys.dont_write_bytecode = True  # no __pycache__ left in the tree
sys.path.insert(0, os.path.join(repo, 'scripts', 'dbharness'))
from anchor_liveness import judge  # noqa: E402

def spans(src):
    """(kind, target, start, end) for every COMMENT and GRANT/REVOKE a later migration can supersede."""
    for m in re.finditer(
            r"COMMENT ON ([A-Z]+(?: [A-Z]+)?) ([\w.(), ]+?) IS\s*(?:'(?:[^']|'')*'|NULL)\s*;",
            src, re.S):
        target = m.group(1) + ' ' + re.sub(r'\s+', '', m.group(2))
        yield ('comment', target, m.start(), m.end())
    for m in re.finditer(r"^(?:GRANT|REVOKE)\b[^;]*;", src, re.M | re.S):
        stmt = m.group(0)
        tm = re.search(r'\bON\s+(?:FUNCTION|TABLE|SCHEMA|SEQUENCE|VIEW|ALL [A-Z ]+)?\s*([\w.]+(?:\([^)]*\))?)',
                       stmt)
        target = re.sub(r'\s+', '', tm.group(1)) if tm else stmt[:60]
        yield ('acl', target, m.start(), m.end())

# Which migration writes each (kind, target) LAST.
last_writer = {}
seen_kinds = {}
for name in sorted(os.listdir(mig_dir)):
    if not name.endswith('.sql'):
        continue
    src = io.open(os.path.join(mig_dir, name), encoding='utf8').read()
    for kind, target, _b, _e in spans(src):
        last_writer[(kind, target)] = name
        seen_kinds[kind] = seen_kinds.get(kind, 0) + 1

# **Each arm must have found something to reason about.** An arm that matches
# nothing across 109 migrations is not covering its shape -- it is the same
# vacuous pass, one level up, in the check built to stop vacuous passes.
for kind in ('comment', 'acl'):
    if not seen_kinds.get(kind):
        print('PRE-FLIGHT FAILED: the %s arm matched no statement in %s; it is not covering anything'
              % (kind, mig_dir))
        sys.exit(2)

# Every plant: label, file variable, and the `old` anchor.
plants = re.findall(
    r'^plant "([^"]+)" "\$(\w+)" \\\n\s*"((?:[^"\\]|\\.)*)"', sh, re.M | re.S)
if not plants:
    print('PRE-FLIGHT FAILED: parsed no plants out of prove.sh; this check looked at nothing')
    sys.exit(2)

WHY = {
    'function': 'recreates or drops that exact signature, so the installed body is not this one',
    'comment':  'rewrites that COMMENT, and the stored comment is the later one',
    'acl':      'issues its own GRANT/REVOKE on the same object, which decides the final privileges',
}

bad = []
examined = 0
fn_judged = 0
for label, var, old_anchor in plants:
    path = files.get(var)
    if path is None or os.path.dirname(path) != os.path.normpath(mig_dir):
        continue  # reverts and the emergency rollback are not migrations
    base = os.path.basename(path)
    src = io.open(path, encoding='utf8').read()
    # The four escapes bash honours inside double quotes, so an anchor carrying
    # `$$` or a quote is judged rather than skipped as "not found".
    old_anchor = re.sub(r'\\([$`"\\])', r'\1', old_anchor)
    pos = src.find(old_anchor)
    if pos < 0:
        continue  # a moved anchor is ANCHOR-MISS's business; it runs in this same pass
    examined += 1
    verdict = judge(path, old_anchor)
    if verdict.startswith('SUPERSEDED '):
        fn, _, winner = verdict[len('SUPERSEDED '):].partition(' by ')
        bad.append((label, base, 'function', fn, winner))
        fn_judged += 1
        continue
    if verdict.startswith('LIVE '):
        fn_judged += 1
    elif not verdict.startswith('NA '):
        print('PRE-FLIGHT FAILED: no liveness verdict for plant "%s": %s' % (label, verdict))
        sys.exit(2)
    for kind, target, begin, stop in spans(src):
        if begin <= pos < stop and last_writer.get((kind, target)) != base:
            bad.append((label, base, kind, target, last_writer[(kind, target)]))
            break

if examined == 0:
    print('PRE-FLIGHT FAILED: no plant anchor resolved inside a migration; the walk found nothing to judge')
    sys.exit(2)
if fn_judged == 0:
    print('PRE-FLIGHT FAILED: the function arm judged no anchor inside a function body; it is not covering anything')
    sys.exit(2)

for label, base, kind, target, winner in bad:
    print('PRE-FLIGHT REFUSAL: plant "%s"' % label)
    print('  mutates the %s %s in %s, but %s %s.' % (kind, target, base, winner, WHY[kind]))
    print('  This mutation never reaches the database, so a green run proves nothing about it.')
    print('  Re-aim the plant at %s, or at a part of %s the later migration does not replace.'
          % (winner, base))
if bad:
    sys.exit(1)
print('pre-flight: %d migration-targeted plant anchors examined (%d inside a function body, judged by name and signature) against %d comment and %d acl statements; none inside a superseded one'
      % (examined, fn_judged, seen_kinds['comment'], seen_kinds['acl']))
PREFLIGHT
preflight_status=$?
if [ "$preflight_status" -ne 0 ]; then
  echo "REFUSING TO PLANT -- see the pre-flight refusals above." >&2
  exit 7
fi
echo
fi

# **A green baseline, asserted before anything is planted.**
#
# Without this the whole proof has the defect it exists to find. Any harness
# failure unrelated to a plant -- the cluster refusing to start, a stub
# extension missing, an unrelated migration breaking -- makes EVERY plant report
# CAUGHT, and "11 caught, 0 not caught" exits 0. In that mode the proof cannot
# fail, which is precisely the shape it was written to detect. I found and fixed
# exactly this in the JS mutation harness last round and did not carry it one
# directory across.
#
# So: the unmutated harness must pass first. If it does not, nothing below is
# evidence of anything and the run stops rather than printing eleven CAUGHTs.
if [ -n "$ANCHORS_ONLY" ] || [ -n "$CENSUS_ONLY" ]; then
  # No baseline in anchors-only mode: nothing is planted, so there is nothing
  # for a red baseline to make look caught. Skipping it is what makes this
  # check cost minutes, and census-only seconds.
  :
else
echo "=== baseline: the unmutated harness must pass before any plant ==="
bash "$REPO/scripts/dbharness/run.sh" >$PSCRATCH/harness_baseline_out 2>&1 &
HARNESS_PID=$!
wait "$HARNESS_PID"; baseline_status=$?
HARNESS_PID=""
baseline_out="$(cat $PSCRATCH/harness_baseline_out)"
if [ "$baseline_status" -eq 0 ]; then
  echo "BASELINE GREEN"
else
  echo "BASELINE RED -- refusing to plant. Every plant would report CAUGHT and prove nothing." >&2
  echo "$baseline_out" | tail -25 >&2
  exit 3
fi
fi

# **A plant is CAUGHT only if the check it targets goes red.**
#
# Reading `run.sh`'s aggregate exit status alone was not evidence of anything in
# particular. The three scenario-table plants were all independently caught by
# `docs/sql/20260906000000_smoke.sql`, which runs EARLIER in the same script, so
# the run exited non-zero and every one scored CAUGHT while the scenario table
# was free to pass them. Executed and confirmed: with the scenario runner's
# expected-active assertion neutered and the retire defect planted, the harness
# printed `FAIL smoke ... / PASS scenario table / HARNESS FAILED` and this file
# called it a catch. The scenario table is the whole mechanism for ending the
# mock/SQL divergence, and its evidence was borrowed from the smoke.
#
# A plant now names the check that must fail. `plant <label> <file> <old> <new>
# [expect]` where `expect` is a substring of the FAIL line -- "smoke
# 20260906000000", "scenario table", "revert 20260906000000". Omitted means
# "any failure will do", which is honest for a plant that stops the migration
# applying at all and cannot reach a named check.
plant() { # label file old new [expected-failing-check] [check-that-must-stay-green]
  local label="$1" file="$2" old="$3" new="$4" expect="${5:-}" green="${6:-}"
  ATTEMPTED=$((ATTEMPTED+1))
  if [ -z "$old" ]; then
    echo "REFUSING TO PLANT \"$label\": the anchor is empty" >&2
    exit 5
  fi
  # **The label is the census's key, so two plants may not share one.** A
  # duplicate would overwrite the first one's result and the census would then
  # read a verdict belonging to a different mutation -- a check answering about
  # data other than the data it names, which is the shape this file exists to
  # find. Cheap to make impossible, so it is.
  if [ -n "${RESULT[$label]+x}" ]; then
    echo "REFUSING TO PLANT: two plants share the label \"$label\"" >&2
    echo "  The census keys on the label; a duplicate makes it report on the" >&2
    echo "  wrong mutation. Rename one." >&2
    exit 5
  fi
  # **Every planted file must live under a PLANT_DIRS entry.** Those directories
  # are the only thing the stale-backup refusal and `restore_all` look at, and
  # PLANT_DIRS is still hand-maintained one level up from the list it replaced --
  # so this is what stops it drifting, derived from what is ACTUALLY planted
  # rather than from a second list. `$EMERG` fell into exactly this gap: it was
  # planted for a whole round while appearing in neither sweep, so an
  # interrupted run would have left the emergency rollback mutated and the next
  # run would have adopted that mutation as its baseline.
  local covered=0 pd
  for pd in "${PLANT_DIRS[@]}"; do
    case "$file" in "$pd"/*) covered=1; break;; esac
  done
  if [ "$covered" -ne 1 ]; then
    echo "REFUSING TO PLANT \"$label\": $file is under no PLANT_DIRS entry" >&2
    echo "  restore_all and the stale-backup refusal would never see its .orig," >&2
    echo "  so an interrupted run would leave the mutation on disk. Add its" >&2
    echo "  directory to PLANT_DIRS." >&2
    exit 5
  fi
  # **`expect` names the check, and `plant()` adds the `FAIL ` itself.** Both
  # matchers below search for "FAIL $expect_line", so an entry written as the
  # whole line -- "FAIL smoke 20261006000000", as 66 entries were -- searched
  # for "FAIL FAIL smoke ...", which no run.sh line can print. A plant that
  # really turned its smoke red then scored MISATTRIBUTED, and a sweep could
  # not tell a hollow check from a doubled prefix. One leading `FAIL ` (after
  # the optional `^`) is stripped here, so both spellings mean the same check;
  # what is left may not start with `FAIL ` again, because that is an expect
  # no transcript can satisfy, and it is refused the way a duplicate label is.
  case "$expect" in
    'FAIL '*)  expect="${expect#FAIL }";    EXPECT_NORMALISED=$((EXPECT_NORMALISED+1)) ;;
    '^FAIL '*) expect="^${expect#^FAIL }";  EXPECT_NORMALISED=$((EXPECT_NORMALISED+1)) ;;
  esac
  case "${expect#^}" in
    'FAIL '*)
      echo "REFUSING TO PLANT \"$label\": its expect still starts with \"FAIL \" once normalised" >&2
      echo "  plant() matches \"FAIL <expect>\", so this expect can never be found and" >&2
      echo "  a real catch would score MISATTRIBUTED. Name the check once." >&2
      exit 5
      ;;
  esac
  # **Census-only mode stops here, having still paid for the two checks
  # above.** It resolves no anchor and opens no file: its subject is the
  # REGISTRY at the bottom, and the only thing it needs from the plants is
  # that they were declared. The duplicate-label and PLANT_DIRS refusals are
  # free and are real guards on that registry, so they stay.
  if [ -n "$CENSUS_ONLY" ]; then RESULT["$label"]=CENSUS-ONLY; return; fi
  # **What the file looked like before this run touched it.** See the restore
  # check below for why a checksum rather than trust.
  local before_sum
  # **Anchor resolution, and nothing else.** The count is the SAME count the
  # planting step below makes, from the same `$old` after the same shell
  # expansion -- deliberately, because a second parser reading the anchors out
  # of this file's source text would be a second reading of what a plant
  # targets, and the one that drifted would be the one nobody ran. `$$`, `\"`
  # and friends are expanded by bash before `plant` ever sees them, and only
  # this side of that expansion is the truth.
  if [ -n "$ANCHORS_ONLY" ]; then
    # Preserve the expanded arguments, including embedded newlines. Read the
    # files in one Python process so Windows needn't start one per plant.
    printf '%s\0' "$label" "${file#"$REPO"/}" "$old" >> "$PSCRATCH/anchors" || exit 9
    RESULT["$label"]=DECLARED
    return
  fi

  before_sum="$(sha256sum "$file" | cut -d' ' -f1)"
  # **An empty checksum compares equal to an empty checksum.** `sha256sum`'s
  # status is eaten by the pipe and was never read, so a file this could not
  # read produced "" here and "" again at the verification below -- the restore
  # check passing exactly when it had nothing to check, in the guard that exists
  # to stop a planted mutation escaping onto disk. Same swallowed-status shape
  # as the two seeds in run.sh, found by the sweep those prompted.
  if [ -z "$before_sum" ]; then
    echo "REFUSING TO PLANT \"$label\": could not checksum $file before planting" >&2
    echo "  Without a baseline the restore verification below cannot fail." >&2
    exit 4
  fi
  "$python_command" - "$file" "$old" "$new" "$REPO/scripts/dbharness" <<'PY'
import io,sys
f,old,new,module_dir=sys.argv[1:]
sys.dont_write_bytecode = True
sys.path.insert(0, module_dir)
from anchor_liveness import anchor_count
s=io.open(f,encoding='utf8').read()
count = anchor_count(s, old)
if count != 1:
    print(f'ANCHOR-MISS {count}'); sys.exit(2)
io.open(f+'.orig','w',encoding='utf8').write(s)
io.open(f,'w',encoding='utf8').write(s.replace(old,new,1))
PY
  if [ $? -ne 0 ]; then
    printf '%-52s ANCHOR-MISS (meaningless)\n' "$label"
    RESULT["$label"]=ANCHOR-MISS
    MISS=$((MISS+1)); FAIL=$((FAIL+1)); return
  fi
  # **Detect by EXIT STATUS, not by a string.** The first version grepped for
  # "HARNESS FAILED", which run.sh only prints if it reaches the end -- a
  # migration that fails to APPLY exits early, so the loudest possible catch was
  # recorded as NOT CAUGHT. Six of ten results were wrong for that reason.
  local out status
  bash "$REPO/scripts/dbharness/run.sh" >$PSCRATCH/harness_plant_out 2>&1 &
  HARNESS_PID=$!
  wait "$HARNESS_PID"; status=$?
  HARNESS_PID=""
  out="$(cat $PSCRATCH/harness_plant_out)"
  "$python_command" -c "
import io,os,sys
f=sys.argv[1]
orig=io.open(f+'.orig',encoding='utf8').read()
io.open(f,'w',encoding='utf8').write(orig); os.remove(f+'.orig')" "$file"
  # **Verify the restore, byte for byte.** `prove-mock.mjs` has always done this
  # and exits 4 when the mock client does not match what it read at start; this
  # side restored a MIGRATION and simply trusted that it worked -- the twin with
  # the correction on one arm only, which is the recurring shape of this PR.
  #
  # Not hypothetical. A container died mid-plant in this very series and left
  # `20260906000100_field_blackouts.sql` on disk with `WITH (security_invoker =
  # true)` stripped from the `field_closures` view -- the exact RLS bypass the
  # new pgTAP test exists to catch -- with its `.orig` beside it. Silence from
  # this function is what a successful restore and an abandoned mutation both
  # look like, so it is no longer taken on trust. A mismatch stops the run
  # rather than planting the next defect on top of a file that is already wrong.
  if [ "$(sha256sum "$file" | cut -d' ' -f1)" != "$before_sum" ]; then
    echo "RESTORE FAILED: $(basename "$file") does not match what was read before planting" >&2
    echo "  The planted mutation may still be on disk. Compare it against git," >&2
    echo "  repair the file, and only then re-run." >&2
    exit 4
  fi
  # **A stage name is a PREFIX of every check under it.** The emergency
  # rollback stage prints four different `FAIL emergency rollback 20260504060000`
  # lines -- the precondition, the script itself, and its two claims -- so a
  # substring naming the stage is satisfied by whichever fired, which is the
  # borrowed-evidence mode one level down. Most checks can be named by their own
  # words; one cannot, because the line it prints IS the bare stage line. An
  # `expect` beginning with `^` is matched against the WHOLE line, which is the
  # only way to say "this check and not the three that share its prefix".
  #
  # **The transcript is not only the harness's own words, and a plant writes
  # into it.** Every stage `tail`s the failing psql log and pipes NOTICE and
  # WARNING lines through a `  | ` prefix -- and rewriting a NOTICE is what half
  # the plants in this file DO. Both matches below searched the whole transcript
  # for a substring, so a mutation that raised `FAIL smoke 20260906000100`
  # forged the catch, and one that raised `| (checked) <claim>` forged the very
  # claim that exists to prove the claim was checked. The mechanism this PR
  # added to make isolation expressible was satisfiable by output the plant
  # itself controls, which is the borrowed-evidence mode with the plant as the
  # lender.
  #
  # Both now match only the shape `run.sh`'s own `echo`s produce: a verdict line
  # starts with `PASS `/`FAIL ` in column 0, and a claim line IS
  # `  | (checked) ...` entire. Constructed both ways before being believed; the
  # controls are in the commit messages.
  #
  # **The comment here used to declare a residual UNCLOSABLE, and it was wrong
  # in both halves.** It read: a multi-line RAISE whose continuation line
  # reproduces a checker line byte for byte arrives in a `tail` dump unlabelled
  # and would still match, and closing that "needs run.sh to report its verdicts
  # on a channel psql cannot write to". The first half was true and worse than
  # stated -- it was a live forge, measured: a mutation raising
  # `E'...\nFAIL scenario table\n  | (checked) ...'` scored `CAUGHT (at
  # substring "FAIL scenario table")` with the scenario table PASSING, and its
  # twin scored a claim "stayed green" the run never printed.
  #
  # The second half was false, and the disproof was one function away in the
  # file it was written about: `run.sh`'s NOTICE passthrough has always indented
  # what psql says, and its eleven `tail` dumps had not. They do now, through
  # one `dump` helper, and no plant-authored byte can reach column 0 or shrink
  # `      | ` back to `  | `. Both forgeries above are rejected -- MISATTRIBUTED
  # and BORROWED -- against the same mutation that produced them.
  #
  # An impossibility asserted in a comment that a neighbouring function
  # disproves is worse than no comment: it stops the next reader looking.
  local verdict_lines
  verdict_lines="$(grep -E '^(PASS|FAIL) ' <<<"$out")"
  #
  # **And the transcript has to say WHICH form matched.** Both branches printed
  # `$expect_line`, the expect with its `^` stripped, so a whole-line match and
  # a substring match were indistinguishable in the evidence -- and the
  # difference between them is the entire content of the third finding this PR
  # closed: `^emergency rollback 20260504060000` asserts that the stage printed
  # nothing but its bare line, while the same words unanchored are satisfied by
  # any of the four checks under it. A reader could not tell which claim a
  # CAUGHT line was making.
  local expect_line="${expect#^}" expect_hit=1 expect_desc=""
  if [ -n "$expect" ]; then
    case "$expect" in
      '^'*) expect_desc="whole line \"FAIL $expect_line\""
            grep -qxF "FAIL $expect_line" <<<"$verdict_lines" || expect_hit=0 ;;
      *)    expect_desc="substring \"FAIL $expect_line\""
            grep -qF  "FAIL $expect_line" <<<"$verdict_lines" || expect_hit=0 ;;
    esac
  fi
  if [ "$status" -ne 0 ]; then
    if [ "$expect_hit" -ne 1 ]; then
      # The harness went red, but not where this plant was aimed. Some other
      # check caught it -- which is exactly the borrowed-evidence mode above --
      # so it is NOT a catch for the named check and the difference is printed.
      printf '%-52s MISATTRIBUTED  <-- red, but not at %s\n' "$label" "$expect_desc"
      RESULT["$label"]=MISATTRIBUTED
      FAIL=$((FAIL+1))
      # `  |` lines included: half the harness's health claims print there and
      # nowhere else, so a filter without them cannot show the line the verdict
      # under it turned on. The NOT CAUGHT branch below had this and its two
      # siblings did not -- the one-arm-corrected twin, again.
      grep -E '^(applied|PASS|FAIL|BASELINE|HARNESS|  \|)' <<<"$out" | sed 's/^/    /'
      return
    fi
    # **A plant aimed at one check, that another check was supposed NOT to
    # see.** Naming the failing check stops evidence being borrowed from a
    # check that ran earlier, but it does not show the other check stayed
    # green -- and for a plant whose whole purpose is "nothing else in the
    # harness can see this", that is the claim. `green` asserts it, so an
    # isolation that used to be argued in a comment is now measured on every
    # run and cannot quietly stop being true.
    #
    # **A health CLAIM is a green line too.** `green` could only ever name a
    # STAGE, because it matched `PASS <green>` -- and half of what this harness
    # asserts is not a stage. Seven checks print `  | (checked) ...` beneath a
    # stage that says PASS whether or not the claim under it held, so an
    # isolation FROM one of those could not be written down at all. The plant
    # that most needed it -- the probe isolation, whose whole point is that the
    # verdict beside it must NOT see the mutation -- was left passing no green
    # argument while its comment claimed the isolation had been measured, and
    # `expect` is a substring match that scores CAUGHT either way. A `green`
    # beginning with `(checked)` is matched against the claim line instead,
    # which makes all seven claims usable as a neighbour that must stay quiet.
    #
    # **And a stage's `PASS` is not the stage's verdict.** `run.sh` prints
    # `PASS scenario table` as soon as the generated script exits 0, and only
    # THEN checks that the table reported how many scenarios it executed,
    # printing `FAIL scenario table ran without reporting ...` underneath its
    # own PASS. (It said "at line 165" until round 3, which was the `done` of
    # the smoke loop by then -- the third stale line citation in this file, and
    # the twin the round-2 sweep of the other two missed. Nothing here cites a
    # line number any more; a check's own words do not move.) Three stages are
    # built this way -- the scenario table, each revert, and the emergency
    # rollback -- so `grep "PASS <stage>"` asserts that the stage's first
    # command exited 0, not that the stage concluded green. Six plants carry
    # `green "scenario table"` and would have reported "stayed green" for a
    # stage that went red one line later: the same defect as the one this
    # commit's parent fixed, in the older half of this same function. A stage
    # green now requires its PASS AND the absence of any FAIL naming it.
    local green_ok=1
    if [ -n "$green" ]; then
      case "$green" in
        '(checked)'*)
          grep -qxF "  | $green" <<<"$out" || green_ok=0
          ;;
        *)
          grep -qF "PASS $green" <<<"$verdict_lines" || green_ok=0
          ! grep -qF "FAIL $green" <<<"$verdict_lines" || green_ok=0
          ;;
      esac
    fi
    if [ "$green_ok" -ne 1 ]; then
      printf '%-52s BORROWED  <-- "%s" did not stay green\n' "$label" "$green"
      RESULT["$label"]=BORROWED
      FAIL=$((FAIL+1))
      grep -E '^(applied|PASS|FAIL|BASELINE|HARNESS|  \|)' <<<"$out" | sed 's/^/    /'
      return
    fi
    printf '%-52s CAUGHT%s%s\n' "$label" "${expect:+ (at $expect_desc)}" \
      "${green:+, $green stayed green}"; RESULT["$label"]=CAUGHT; PASS=$((PASS+1))
  else
    # **Print the transcript on a miss.** `out` was captured and never read --
    # a field parsed and left unread, in the tool whose whole output is the
    # evidence. A NOT CAUGHT line on its own says a defect went undetected and
    # nothing about what the harness actually did, so the next step was always
    # to re-run by hand. The failing case is the one worth keeping the
    # transcript of; a catch needs no explanation.
    printf '%-52s NOT CAUGHT  <-- the check is hollow\n' "$label"
    RESULT["$label"]="NOT CAUGHT"; FAIL=$((FAIL+1))
    echo "$out" | grep -E '^(applied|PASS|FAIL|BASELINE|HARNESS|  \|)' | sed 's/^/    /'
  fi
}

plant "M3 retire deactivates a FUTURE retirement" "$M3" \
  "        active = v_before.active AND public.field_is_live_on(p_effective_to)," \
  "        active = false," \
  "smoke 20260906000000"
plant "M1 field_is_live_on declared IMMUTABLE" "$M1" \
  "LANGUAGE sql
STABLE
SET search_path = public" \
  "LANGUAGE sql
IMMUTABLE
SET search_path = public" \
  "smoke 20260906000000"
plant "M1 trigger does not deactivate" "$M1" \
  "    IF NOT public.field_is_live_on(NEW.effective_to) THEN" \
  "    IF false THEN" \
  "smoke 20260906000000"
plant "M1 window read exclusive, not inclusive" "$M1" \
  "  SELECT p_effective_to IS NULL OR p_effective_to >= COALESCE(p_on, current_date);" \
  "  SELECT p_effective_to IS NULL OR p_effective_to > COALESCE(p_on, current_date);" \
  "smoke 20260906000000"
plant "M2 view loses security_invoker" "$M2" \
  "WITH (security_invoker = true) AS" \
  "AS" \
  "smoke 20260906000100"
plant "M2 scope columns collapse to one meaning" "$M2" \
  "    NULL::uuid AS closes_location_id," \
  "    f.location_id AS closes_location_id," \
  "smoke 20260906000100"
plant "M2 reason enum widened to anything" "$M2" \
  "    CHECK (reason IN ('maintenance','weather','event','permit','closed','other'))," \
  "    CHECK (reason IS NOT NULL)," \
  "smoke 20260906000100"
plant "M2 scope CHECK allows both or neither" "$M2" \
  "  CONSTRAINT field_blackouts_scope_check
    CHECK (num_nonnulls(location_id, field_id) = 1)," \
  "  CONSTRAINT field_blackouts_scope_check
    CHECK (num_nonnulls(location_id, field_id) >= 0)," \
  "smoke 20260906000100"
plant "M2 updated_at trigger removed" "$M2" \
  "CREATE TRIGGER field_blackouts_set_timestamp" \
  "CREATE TRIGGER field_blackouts_set_timestamp_disabled" \
  "smoke 20260906000100"
plant "M2 note carries the import reason again" "$M2" \
  "    NULL::text AS note,
    -- The import's own words, under their own name, on their own arm.
    w.reason AS source_reason_text," \
  "    w.reason AS note,
    NULL::text AS source_reason_text," \
  "smoke 20260906000100"

# **The scenario table, planted from the SQL side.** The whole point of the
# table is that a fix landing on one implementation and not the other fails on
# the side that missed it, so both directions must be shown: these plant against
# Postgres, and the mutation sweep in the report plants the same two defects
# against the mock. Both are the round-3 HIGHs, in the arm that had them right.
plant "SCEN retire un-deactivates an inactive field" "$M3" \
  "        active = v_before.active AND public.field_is_live_on(p_effective_to)," \
  "        active = public.field_is_live_on(p_effective_to)," \
  "scenario table"
plant "SCEN unretire reactivates what it never closed" "$M1" \
  "        active = v_before.active,
        updated_at = timezone('utc', now())" \
  "        active = true,
        updated_at = timezone('utc', now())" \
  "scenario table"
plant "SCEN retire stops auditing before" "$M3" \
  "            'operation', 'admin_retire_field',
            'phase', 'before'," \
  "            'operation', 'admin_retire_field',
            'phase', 'after'," \
  "scenario table"
plant "M2 the two blackout tables share a policy name" "$M2" \
  "CREATE POLICY \"Admin field blackouts: members select\"" \
  "CREATE POLICY \"Field Blackouts: members select\"" \
  "smoke 20260906000100"

# **Plants only the scenario table can see.**
#
# This comment used to predict that the three SCEN plants above would come back
# MISATTRIBUTED because "the smoke catches them first". Running it proved that
# wrong, and the correction matters more than the prediction: `run.sh` does NOT
# stop at a failing smoke. Every check still runs and prints its own line, so
# attribution is decided by which line appears, not by which check ran first,
# and all three are scored CAUGHT at the scenario table because the scenario
# table genuinely does go red on them.
#
# They are red at the SMOKE as well, though, so on their own they cannot show
# the table sees anything the smoke does not. These two can, and are the missing
# evidence: the M2 smoke never inserts a TIMED blackout, so nothing else in the
# harness exercises the two time constraints on real rows. Both plants weaken a
# predicate without removing the constraint, so the smoke's "expected 5 CHECK
# constraints" still counts five.
#
# The sixth argument makes that ENFORCED rather than argued. The M2 smoke must
# still PASS, so if either plant ever becomes visible to the smoke this reports
# BORROWED rather than quietly scoring a catch the smoke supplied -- which is
# the exact failure this whole mechanism exists to stop, one level up.
# Measured on the committed tree: `PASS smoke 20260906000000 / PASS smoke
# 20260906000100 / FAIL scenario table / HARNESS FAILED`.
plant "ONLY-SCEN inverted blackout times accepted" "$M2" \
  "          AND end_minutes > start_minutes)" \
  "          AND end_minutes >= 0)" \
  "scenario table" \
  "smoke 20260906000100"
plant "ONLY-SCEN half a blackout window accepted" "$M2" \
  "    CHECK (num_nonnulls(start_minutes, end_minutes) IN (0, 2))," \
  "    CHECK (num_nonnulls(start_minutes, end_minutes) IN (0, 1, 2))," \
  "scenario table" \
  "smoke 20260906000100"

# ---------------------------------------------------------------------------
# LIVE-1: admin_delete_field's booking guard, and the foreign key beside it
# ---------------------------------------------------------------------------
#
# **Both RPCs now enumerate through one producer**, so the plants below aim at
# the shared reading as well as at each caller. A plant that only one of the two
# would have caught is the shape this PR removed. `games` carries no field_id,
# so a census by column name cannot see this arm at all and the cascade closure
# is the only thing that can -- dropping it must go red.
# **EIGHT PLANTS BELOW MOVED FROM $M3 TO $M5, AND THE MOVE IS THE POINT.**
#
# 20260909000000 recreates `public.field_bookings` and
# `public.admin_delete_field`. Migrations apply in filename order, so the body
# that ENDS UP INSTALLED is 20260909000000's -- and a mutation planted into
# 20260907000000's copy is overwritten moments later by the unmutated one. The
# plant applies, the anchor matches, the file really changes, and the database
# never sees it. Every such plant silently became a check of nothing.
#
# It cost a three-hour sweep to discover, because a plant aimed at a superseded
# body scores NOT CAUGHT -- which is the right verdict and the slowest possible
# way to learn it. The pre-flight refusal near the top of this file now derives
# the superseded bodies from the migration directory and stops the run in
# seconds instead, so the next migration to recreate a function cannot quietly
# hollow out the plants aimed at its predecessor.
#
# Each anchor below was confirmed to appear exactly once in 20260909000000 as
# well, because that migration carries both bodies forward verbatim.
#
# **Then 20260911000000 superseded 20260909000000's producer, and the lesson
# above repeated.** It DROPs `field_bookings(uuid, uuid, date)` and creates the
# scoped signature with a plain CREATE, which the pre-flight's first function
# arm could not see, so this plant and four more sat in a dropped body. They are
# aimed at the current producer; the pre-flight judges by name and signature and reads DROPs.
plant "M3 the shared producer loses its saved game assignment arm" "$LEGACY_GAMES_RETIRE" \
    "    SELECT 'game_assignment'::text, ga.id," \
    "    SELECT 'unknown_booking'::text, ga.id," \
  "smoke 20260907000000" \
  "smoke 20260906000000"
plant "M3 retire reads a NULL confirmation as yes" "$M3" \
  "    IF v_affected_count > 0 AND NOT COALESCE(p_confirm, false) THEN
        PERFORM public.record_audit_event(
            p_organization_id,
            'settings.updated',
            'field',
            p_field_id,
            jsonb_build_object(
                'operation', 'admin_retire_field'," \
  "    IF v_affected_count > 0 AND NOT p_confirm THEN
        PERFORM public.record_audit_event(
            p_organization_id,
            'settings.updated',
            'field',
            p_field_id,
            jsonb_build_object(
                'operation', 'admin_retire_field'," \
  "scenario table" \
  "smoke 20260906000000"
plant "M3 delete reads a NULL confirmation as yes" "$M52" \
  "    IF v_affected_count > 0 AND NOT COALESCE(p_confirm, false) THEN
        PERFORM public.record_audit_event(
            p_organization_id,
            'settings.updated',
            'field',
            p_field_id,
            jsonb_build_object(
                'setting', 'facility.field'," \
  "    IF v_affected_count > 0 AND NOT p_confirm THEN
        PERFORM public.record_audit_event(
            p_organization_id,
            'settings.updated',
            'field',
            p_field_id,
            jsonb_build_object(
                'setting', 'facility.field'," \
  "scenario table" \
  "smoke 20260906000000"
# **Re-inlining the union is the defect the producer exists to stop**, and the
# smoke is what notices. Nothing else can: the re-inlined copy below is a
# faithful one, so behaviour is unchanged until it drifts -- which is exactly
# how the two answers came to exist in the first place.
plant "M3 retire keeps a union of its own again" "$M3" \
  "    FROM public.field_bookings(p_organization_id, p_field_id, p_effective_to) b;" \
  "    FROM (SELECT kind, booking_id, on_date, week_index, undated, unbounded
            FROM public.field_bookings(p_organization_id, p_field_id, p_effective_to)
            UNION ALL SELECT NULL, NULL, NULL, NULL, NULL, NULL WHERE false) b;" \
  "smoke 20260907000000" \
  "scenario table"
# The audit digest keeps a refusal from writing an unbounded row. Remove the cap
# and the smoke's bound check goes red.
plant "M3 the refusal embeds the whole list in the audit row" "$M52" \
  "                'affected', public.field_bookings_digest(v_affected),
                'previous', to_jsonb(v_existing)" \
  "                'affected', v_affected,
                'previous', to_jsonb(v_existing)" \
  "smoke 20260907000000" \
  "scenario table"
#
# The sixth argument is load-bearing on all four. Each names a check that must
# stay GREEN, so a catch supplied by a check that ran earlier is reported
# BORROWED rather than scored -- the failure mode round 3 found in this very
# file, where three plants aimed at the scenario table were being caught by a
# smoke that ran before it.
# The guard line is now IDENTICAL in both RPCs -- delete and retire read the
# same shape -- so an anchor that is only that line matches twice and `plant`
# refuses it. Each is disambiguated by the first key of the audit row beneath
# it, the same way the two NULL-confirmation plants above are.
plant "M3 delete loses its booking guard entirely" "$M52" \
  "    IF v_affected_count > 0 AND NOT COALESCE(p_confirm, false) THEN
        PERFORM public.record_audit_event(
            p_organization_id,
            'settings.updated',
            'field',
            p_field_id,
            jsonb_build_object(
                'setting', 'facility.field'," \
  "    IF false THEN
        PERFORM public.record_audit_event(
            p_organization_id,
            'settings.updated',
            'field',
            p_field_id,
            jsonb_build_object(
                'setting', 'facility.field'," \
  "smoke 20260907000000" \
  "smoke 20260906000000"
plant "M3 practice_assignments cascades instead of unassigning" "$M3" \
  "  FOREIGN KEY (field_id) REFERENCES public.fields (id) ON DELETE SET NULL;" \
  "  FOREIGN KEY (field_id) REFERENCES public.fields (id) ON DELETE CASCADE;" \
  "smoke 20260907000000" \
  "scenario table"
# **The unguarded overload survives.** Dropping the two-argument function is
# what stops a caller reaching the old body; without the DROP both exist, and
# the guard is a door beside an open window. Nothing else in the harness looks
# at the signature -- the scenario table calls with three named arguments and
# resolves unambiguously either way -- so this is the smoke's own catch.
plant "M3 the unguarded two-arg overload is left standing" "$M3" \
  "DROP FUNCTION IF EXISTS public.admin_delete_field(uuid, uuid);" \
  "-- overload left in place" \
  "smoke 20260907000000" \
  "scenario table"
# **A plant only the scenario table can see.** The smoke asserts that a refusal
# writes ONE `refused` audit row; it does not assert that a refusal writes
# nothing ELSE. The scenario table names the exact phase set per case, so a
# refusal that also recorded `before` -- an audit trail claiming a deletion was
# begun when it was refused -- fails there and nowhere else.
plant "ONLY-SCEN refusal also audits a phase it never reached" "$M52" \
  "        );
        RETURN jsonb_build_object(
            'deleted', false," \
  "        );
        PERFORM public.record_audit_event(p_organization_id, 'settings.updated', 'field',
            p_field_id, jsonb_build_object('operation', 'admin_delete_field', 'phase', 'before'));
        RETURN jsonb_build_object(
            'deleted', false," \
  "scenario table" \
  "smoke 20260907000000"

# **The family census, and the disposition literals.** Sections 4 and 5 of the
# new smoke derive the seven-table `field_id` family from the schema and check
# each arm's disposition word against `pg_constraint`. Both are checks about
# checks, and a check about a check is exactly the kind that quietly stops
# working, so each gets a plant.
# **The internal helpers, actually internal.** 20260614000000 grants EXECUTE on
# every new public function to `authenticated` by default privilege, and a
# revoke from PUBLIC does not remove it -- so the producer's COMMENT claimed "no
# EXECUTE grant" while the catalogue said otherwise. RLS contained it (the
# producer is SECURITY INVOKER over five tables that all have org-scoped
# policies), but a claim nothing enforces is the shape this phase keeps finding.
# Drop the explicit revoke and section 5c must go red; the scenario table stays
# green, because both callers are SECURITY DEFINER and behaviour is unchanged --
# which is exactly why nothing noticed for two rounds.
#
# **This plant must ADD a grant, not remove a revoke, and the reason is
# measured.** `pg_default_acl` in the harness database grants EXECUTE on new
# public functions to `authenticated` and `service_role`, so the REVOKEs are
# load-bearing -- but they are issued TWICE, once in 20260907000000 where the
# producer is first created and again here. `CREATE OR REPLACE` preserves an
# existing ACL, so by the time this migration runs the grant is already gone,
# and deleting EITHER site alone leaves `field_bookings` reading
# `{postgres=X/postgres}` exactly as before. The deletion form of this plant
# scored NOT CAUGHT twice, once on each site, and both times the check was
# sound and the mutation was the thing that could not matter. A guarantee
# established redundantly is not falsifiable by a single-site deletion.
#
# So the mutation adds the privilege back instead. That is one site, it is
# reachable, and it is the state the smoke's ACL assertion exists to reject.
plant "M5 the producer is left callable by authenticated" "$M5" \
  "REVOKE ALL ON FUNCTION public.field_bookings(uuid, uuid, date) FROM service_role;" \
  "REVOKE ALL ON FUNCTION public.field_bookings(uuid, uuid, date) FROM service_role;
GRANT EXECUTE ON FUNCTION public.field_bookings(uuid, uuid, date) TO authenticated;" \
  "smoke 20260907000000" \
  "scenario table"
plant "M3 an eighth table joins the field_id family unnoticed" "$M3" \
  "ALTER TABLE public.practice_assignments
  DROP CONSTRAINT IF EXISTS practice_assignments_field_id_fkey;" \
  "ALTER TABLE public.audit_log ADD COLUMN IF NOT EXISTS field_id uuid;
ALTER TABLE public.practice_assignments
  DROP CONSTRAINT IF EXISTS practice_assignments_field_id_fkey;" \
  "smoke 20260907000000" \
  "scenario table"
# **The per-row disposition, flattened back to one word per table.** This is
# the defect a review found in the first version of the RPC: `field_id` is SET
# NULL, so every assignment was reported as surviving -- false for every row the
# scheduler writes, because the slot cascade destroys it first. The decision now
# lives in the producer's `cascades` column, so each plant pins that column to a
# constant. Both halves get one, since a flat answer in either direction passes
# the case for the shape it happens to match.
plant "M3 every game assignment claimed to survive" "$LEGACY_GAMES_RETIRE" \
  "           EXISTS (SELECT 1 FROM public.game_slots s
                    WHERE s.id IN (ga.game_slot_id, ga.slot_id)
                      AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, NULL)),
           ga.field_id
    FROM public.game_assignments ga" \
  "           false,
           ga.field_id
    FROM public.game_assignments ga" \
  "smoke 20260907000000" \
  "smoke 20260906000000"
plant "M3 every practice assignment claimed to be destroyed" "$LEGACY_GAMES_RETIRE" \
  "           EXISTS (SELECT 1 FROM public.practice_slots s
                    WHERE s.id IN (pa.practice_slot_id, pa.slot_id)
                      AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, s.field_id, s.field_subunit_id)),
           pa.field_id
    FROM public.practice_assignments pa" \
  "           true,
           pa.field_id
    FROM public.practice_assignments pa" \
  "smoke 20260907000000" \
  "smoke 20260906000000"
# **The boundary, and the one plant the smokes cannot catch.** A daterange
# canonicalises to `[)`, so `upper()` is the day AFTER the last one covered;
# comparing it to `p_after` reported a practice ending exactly ON the retirement
# date as stranded, while a game slot the same day was not. The mock had the
# identical off-by-one, so the two runners AGREED and the table saw one answer
# twice -- which is why this plant names the scenario table and requires the
# smoke to stay green. Agreement is not correctness; only a fixture that states
# the boundary as data can adjudicate it. (The label predates 20260911000000's
# smoke section 7, which now reads this boundary too; the scenario table is
# still the check this plant names, and the label is kept as the census key.)
#
# **Planted in $M7, not $M5.** 20260911000000 drops the 3-argument
# `field_bookings` (its `DROP FUNCTION IF EXISTS ... (uuid, uuid, date)`) and
# recreates it with `p_scope`, so 20260909000000's copy of this line is dead
# code by the time the scenario table runs. Planted there, the harness printed
# HARNESS OK -- this prover could not fail. The live copy is $M7's.
plant "ONLY-SCEN the practice range boundary is read exclusively again" "$LEGACY_GAMES_RETIRE" \
  "                 ELSE upper(pa.effective_date_range) - 1" \
  "                 ELSE upper(pa.effective_date_range)" \
  "scenario table" \
  "smoke 20260907000000"
# **The projection alone, read exclusively.** The plant above moves the filter
# and the date together, so the scenario table sees a refusal flip. This one
# leaves every refusal on the right rows and names each practice's end a day
# late -- which only 20260911000000's section 7 reads, since the table asserts
# the verdict and never the date. It must stay green for the same reason.
plant "M7 a practice assignment's on_date reads the exclusive upper bound" "$LEGACY_GAMES_RETIRE" \
  "    SELECT 'practice_assignment'::text, pa.id,
           b.last_day," \
  "    SELECT 'practice_assignment'::text, pa.id,
           upper(pa.effective_date_range)," \
  "smoke 20260911000000" \
  "scenario table"
# The revert's loss report is code like any other, and the harness plants a
# future-dated retirement so it cannot pass by iterating zero rows. This proves
# THAT check can fail: silence the report and the harness must go red.
# `expect` names the CHECK, not the stage, for the same reason as its R3
# siblings below: `FAIL revert 20260906000000` is also what a revert that failed
# to APPLY prints, and then the loss report never ran at all -- so the bare
# stage name would score this a catch for a run in which the thing it exists to
# exercise was never reached.
plant "R1 revert erases a future retirement silently" "$R1" \
  "    RAISE NOTICE 'LOSING future retirement: field % (%) org % closes % active=%'," \
  "    RAISE NOTICE 'considering a row: % % % % %'," \
  "revert 20260906000000: planted a future-dated retirement and the revert did not name it"

# The same, for the revert that re-opens LIVE-1. It counts the
# practice_assignments about to lose the foreign key protecting their field_id,
# and run.sh plants one so the count cannot pass on an empty table.
plant "R3 revert exposes dangling rows silently" "$R3" \
  "        'EXPOSING % practice_assignment(s) with a field_id: after this revert a field delete leaves them dangling'," \
  "        'considering % row(s)'," \
  "revert 20260907000000: planted a practice_assignment with a field_id and the revert did not count it"

# **A revert that removes the RPC instead of restoring it.** Both of run.sh's
# checks on the restored admin_retire_field used to PASS on this mutation: the
# resolve probe reported nothing whatever happened, and the prosrc probe read a
# zero-row answer as "no longer calls the producer" and printed its green line
# for a database with no retirement RPC at all. This is the positive control
# for the fix -- a check that matches zero records must be a loud failure.
#
# **`expect` names the BRANCH, not the stage.** Three checks in this stage print
# `FAIL revert 20260907000000...` and this mutation makes two of them fire (the
# probe cannot resolve a function that is gone either), so the bare stage name
# scored a catch without ever showing WHICH answer the verdict gave. Measured:
# it reads GONE.
plant "R3 revert drops the retirement RPC instead of restoring it" "$R3" \
  "DROP FUNCTION IF EXISTS public.admin_delete_field(uuid, uuid, boolean);" \
  "DROP FUNCTION IF EXISTS public.admin_retire_field(uuid, uuid, date, boolean);
DROP FUNCTION IF EXISTS public.admin_delete_field(uuid, uuid, boolean);" \
  "revert 20260907000000: admin_retire_field after the revert reads GONE"

# **One plant per health claim the harness prints.** The three `(checked)` lines
# above had two plants between them, and the gap is how a probe that reported
# health without exercising anything survived two rounds: the members of that
# class share no syntax, so no grep finds them, but the class is enumerable --
# every line that prints `(checked)` is a claim, and a claim with no plant is a
# claim nobody has tried to make fail. These two close the remaining gap.
#
# **SIX checks in this one stage print `FAIL revert 20260907000000...`**, so a
# bare stage name as `expect` cannot say which of them a plant reached. Each is
# named by its own line now, counted by command rather than by eye -- and it was
# five until the round-2 fix for the probe's unchecked `cat` added a second
# `FAIL revert <id> probe:` line. That made `probe` ambiguous between the probe
# that RAN and the probe that could not be STAGED, which is the same
# prefix-of-its-neighbour defect one level down, introduced by the commit that
# was fixing a swallowed status. Both plants aimed at the probe carry `^` and
# the whole line now; a substring cannot separate those two.
plant "R3 revert reinstates the weaker guard silently" "$R3" \
  "  RAISE WARNING 'RESTORING admin_retire_field to its pre-20260907000000 body:" \
  "  RAISE NOTICE 'restoring a function, no consequences worth naming:" \
  "revert 20260907000000: restored the old admin_retire_field without naming what that costs"
# **A restored body that calls something ELSE this revert drops.** A botched
# revert that reinstated the new audit line -- `field_bookings_digest`, dropped
# three statements later -- leaves a retirement raising 42883 on the next call,
# and only a probe that RUNS the function can see it.
#
# It did not isolate the probe when it was written, and the report claiming it
# did was wrong: `LIKE '%field_bookings%'` matched `field_bookings_digest`, so
# the verdict fired too and this plant was scored on borrowed evidence -- the
# defect fixed in PR 2 round 5, recurring in the check built to prevent it.
# Measured, not argued: with the plant applied, the harness printed BOTH
# `FAIL ... reads STILL-CALLS-PRODUCER` and `FAIL ... does not resolve`. The
# verdict now strips the digest name before looking for the producer, and the
# `^` anchor on this plant's `expect` is what names the probe alone.
#
# **That last clause used to credit the WORD, and my own staging branch made it
# false.** It read "the probe's failure line carries `probe` so `expect` can
# name it alone", which was true when written and stopped being true in the
# round-2 commit that added `FAIL revert <id> probe: the probe script could not
# be staged`. Two lines share the `probe` prefix now, so the word distinguishes
# nothing and a substring naming it is satisfied by a probe that was never
# staged -- measured, not reasoned about: both plants aimed here scored CAUGHT
# with the probe never run. The whole-line `^` form is what makes the attribution
# exact, and the corresponding note in run.sh says the same thing from the other
# side. A sentence crediting the wrong mechanism is the same defect as the wrong
# impossibility this round removed: it tells the next reader to stop looking.
#
# **And the isolation is now ASSERTED rather than hand-measured.** That
# re-measurement was a number in a report: nothing in the sweep would have
# noticed it stopping being true, because `expect` is a substring match and this
# plant passed no `green`, so it scored CAUGHT whether or not the verdict fired
# beside it. Reproduced before it was fixed -- a variant of this mutation that
# calls the PRODUCER rather than the digest makes both checks red, and the plant
# as it stood still printed CAUGHT.
#
# **What this `green` does and does not defend**, stated exactly, because the
# first version of this sentence claimed both directions and delivers one. It
# catches the strip being REMOVED or NARROWED: the verdict starts seeing the
# digest again, the claim never prints, and this reports BORROWED -- the pass-3
# defect, watched by the run instead of by a report. It does NOT catch the strip
# WIDENING: a strip that also removed `field_bookings_digest` would still leave
# the claim green here and this plant scoring a catch. That direction belongs to
# the plant below, and is measured there.
plant "R3 the restored retire calls a helper the revert also drops" "$R3" \
  "            'affected_count', v_affected_count,
            'affected', v_affected
        );
    END IF;" \
  "            'affected_count', v_affected_count,
            'affected', public.field_bookings_digest(v_affected)
        );
    END IF;" \
  "^revert 20260907000000 probe: the restored admin_retire_field does not resolve" \
  "(checked) exactly one public.admin_retire_field survives the revert, and it no longer calls the dropped producer"

# **The census counted claims, and a claim is not always one assertion.** All
# seven `(checked)` lines had a plant and one of them was still half unprovable,
# because the verdict under it decides between three failing branches and only
# one of them was ever reached. The rule the next census wants: enumerate the
# ways a claim can go RED, not the lines it prints when it does not.
#
# **So: the other half of that verdict's claim, which nothing had ever tried to
# fail.** The verdict decides between three red answers and only one of them was
# reachable by a plant: `GONE`, above. This is the second; the third is below.
# `STILL-CALLS-PRODUCER` is the half the claim says out loud -- "it no longer
# calls the dropped producer" -- and no plant reached it, because the digest
# plant above is the only one that puts a `field_bookings` name back into the
# restored body and the verdict strips that name before it looks. So a strip
# widened to remove the PRODUCER's name too would let a revert that never
# restored the enumerator read RESTORED with this sweep still printing every
# plant caught.
#
# **Re-measured, because this PR's own probe fix invalidated the first
# measurement.** That control read "with the strip widened to
# `field_bookings[a-z_]*`, the harness exits 0 and this plant prints NOT
# CAUGHT", and it was true when it was taken. It is not now: the probe drives a
# confirmed retirement, and what a widened strip goes blind to is a LIVE
# producer call in the path the probe executes. Executed again, against a run.sh
# with the strip widened: `FAIL revert 20260907000000 probe: the restored
# admin_retire_field does not resolve`, every other stage green, and this plant
# printing `MISATTRIBUTED  <-- red, but not at substring "FAIL revert
# 20260907000000: admin_retire_field after the revert reads
# STILL-CALLS-PRODUCER"`.
#
# The control still proves what this plant is for, and proves it more exactly:
# the probe says the restored body is BROKEN, and only the verdict says which
# way. What it no longer proves is a hollow harness, because there no longer is
# one. A measurement recorded in a comment is a measurement the code can move
# under -- the second time in this PR that strengthening one check changed a
# neighbour's recorded control, and the reason the census below reads results
# rather than prose.
#
# There is a fourth answer, `QUERY-FAILED`, and it deliberately has no plant:
# it comes from `psql_cmd` itself failing, which no mutation of a file this
# sweep plants can cause. Saying so is the point -- an unplanted branch that is
# unplantable has to be declared, not left looking like the three that were
# simply never tried.
#
# Reproduced before it was written, by running the harness under each of the
# four plants that mutate $R3 and reading the branch it printed: GONE once and
# the green claim three times, never STILL-CALLS-PRODUCER. No plant on any other
# file can reach it either -- the restored body is whatever $R3's CREATE OR
# REPLACE says, so $R3's text is the verdict's only input.
#
# The mutation is the shape a half-finished revert actually takes: the refusal
# path restored, the CONFIRMED path left on the new producer.
#
# **It carried a `green` naming the probe's claim, and the sweep took it away.**
# When it was written the probe drove only a refusal, so this statement never
# executed and the probe stayed green -- a genuine isolation, measured. Then the
# finding above extended the probe to drive the confirmed path too, and a LIVE
# producer call there is now something the probe executes and dies on: the sweep
# reported BORROWED, correctly, because the claim it named no longer prints.
# Both halves of that are this PR's own work, which is the interaction worth
# recording -- strengthening one check can invalidate a neighbour's isolation,
# and the mechanism said so on the first run rather than a review round later.
#
# So the isolation is not claimed. The probe is RIGHT to fail beside it: after
# the revert the producer is gone, and a call to it anywhere the function
# executes is a real break. `expect` names the branch, which only the verdict
# prints, so attribution stays exact -- the same honest shape as the AMBIGUOUS
# plant below. The verdict's unique value is unchanged and still proved: it
# reads the SOURCE, so it is what names WHICH way the restored body is wrong.
plant "R3 the restored retire still calls the dropped producer" "$R3" \
  "        'affected', v_affected,
        'field', to_jsonb(v_after)" \
  "        'affected', (SELECT jsonb_agg(to_jsonb(b))
                     FROM public.field_bookings(p_organization_id, p_field_id, p_effective_to) b),
        'field', to_jsonb(v_after)" \
  "revert 20260907000000: admin_retire_field after the revert reads STILL-CALLS-PRODUCER"

# **The half of the probe's claim that no plant could reach, and the probe that
# now reaches it.** The probe drove only the REFUSAL path, and the verdict
# strips `field_bookings_digest` by design -- so a revert that restored the
# refusal branch and left the CONFIRMED branch on the digest (before-audit,
# UPDATE, after-audit, success RETURN) passed both checks with the harness
# fully green, while raising 42883 on the first confirmed retirement anyone
# ran. A broken revert scoring clean is the failure this whole stage exists to
# make impossible, so it is closed by making the claim true rather than by
# declaring it out of reach: the probe now runs a confirmed retirement too, and
# this plant is what proves that half can fail. Measured both ways -- against
# the refusal-only probe it scores NOT CAUGHT with the harness green, which is
# the reproduction; against the two-half probe it is red at the probe with the
# verdict's claim still printed.
plant "R3 the restored retire's CONFIRMED path calls a dropped helper" "$R3" \
  "            'affected_count', v_affected_count,
            'after', to_jsonb(v_after)" \
  "            'affected_count', v_affected_count,
            'affected', public.field_bookings_digest(v_affected),
            'after', to_jsonb(v_after)" \
  "^revert 20260907000000 probe: the restored admin_retire_field does not resolve" \
  "(checked) exactly one public.admin_retire_field survives the revert, and it no longer calls the dropped producer"

# **And the third branch, for the same reason.** `AMBIGUOUS` is the other half
# of "exactly one survives", and it was as unreached as STILL-CALLS-PRODUCER
# was: `GONE` is what a revert that removes too much prints, and nothing tried a
# revert that removes too LITTLE. This restores the function under a CHANGED
# signature, so 20260907000000's own version is left standing beside the
# restored one -- the unguarded-overload shape this migration exists to close,
# in the revert rather than the migration.
#
# No `green` here, and the omission is the honest one: the surviving overload IS
# the pre-revert body, which cannot resolve once the producer is dropped, so the
# probe is RIGHT to fail beside it. `expect` names the branch, which only the
# verdict prints, so the attribution is exact even though the isolation is not
# available to be claimed.
plant "R3 revert restores retire under a second signature" "$R3" \
  "    p_confirm boolean DEFAULT false
)
RETURNS jsonb" \
  "    p_confirm text DEFAULT 'false'
)
RETURNS jsonb" \
  "revert 20260907000000: admin_retire_field after the revert reads AMBIGUOUS"

# **The emergency rollback, back in the state 20260907000000 left it in.** It
# dropped a signature that no longer exists, so the DROP was a silent no-op and
# the script committed and reported success with the guarded delete still
# standing -- the file someone runs at 2am, lying to them. Nothing executed it
# until this round, which is why two review passes went by without noticing.
#
# **Both expects name their own check now, and one of them can only be named by
# its whole line.** This stage prints four `FAIL emergency rollback
# 20260504060000` lines and both plants carried the bare prefix, so a second
# `admin_delete_field` overload -- which fires the precondition, `expected
# exactly one admin_delete_field before it runs` -- would have scored BOTH of
# them CAUGHT with neither named check running. That
# is the stage-not-check defect fixed for the reverts in this PR's parent,
# unapplied one stage along: the twin, again, in the round that was about twins.
#
# Measured rather than written by eye, and the measurement corrected a guess:
# removing the three-argument DROP does not leave a survivor for the survivor
# check -- `N admin facility RPC(s) survived a rollback that reported success`
# -- to find, because the rollback script's own by-name guard raises first and
# the stage prints nothing but its bare line. Hence `^`.
#
# **Named by their words rather than by `run.sh:406` and `run.sh:419`.** Those
# two references were correct when written and were stale fifteen lines later,
# by exactly the fifteen lines this PR added above them -- both then pointed at
# unrelated code. A line number in a comment is a reference that rots silently;
# the check's own text does not.
plant "EMERG rollback drops a signature that no longer exists" "$EMERG" \
  "DROP FUNCTION IF EXISTS public.admin_delete_field(uuid, uuid);
DROP FUNCTION IF EXISTS public.admin_delete_field(uuid, uuid, boolean);" \
  "DROP FUNCTION IF EXISTS public.admin_delete_field(uuid, uuid);" \
  "^emergency rollback 20260504060000"
# The other direction: a rollback that over-reaches and takes the producer
# `admin_retire_field` still needs, breaking a function it does not own.
# This one the stage can name in its own words, and its transcript showed an
# isolation available for nothing: the rollback still removes all four RPCs, so
# the claim above it stays green while only the producer check goes red.
plant "EMERG rollback takes the producer another RPC still calls" "$EMERG" \
  "DROP FUNCTION IF EXISTS public.admin_create_location(uuid, text, text, boolean);" \
  "DROP FUNCTION IF EXISTS public.admin_create_location(uuid, text, text, boolean);
DROP FUNCTION IF EXISTS public.field_bookings(uuid, uuid, date) CASCADE;" \
  "emergency rollback 20260504060000: it dropped public.field_bookings, breaking admin_retire_field" \
  "(checked) the rollback removed every overload of all four admin facility RPCs"

# **The one claim in this harness that no plant had ever reached.**
#
# `(checked) the rollback removed every overload of all four admin facility
# RPCs` is claim 6 of 7, and its RED branch -- `N admin facility RPC(s) survived
# a rollback that reported success` -- had nothing aimed at it. Not because it
# is unreachable: it is gated behind the rollback script's OWN by-name guard,
# which raises on any mutation that leaves an RPC standing, so the stage fails
# at its bare line and this branch is never evaluated. Every EMERG plant tried
# so far stopped there. So the census this PR wrote -- "all seven claims have a
# plant" -- was false, and the branch was neither planted nor declared
# unplantable, which is the state the QUERY-FAILED declaration exists to keep
# things out of.
#
# Reaching it means defeating that guard in the SAME edit, and the shape that
# does is the realistic one: the script stops dropping an RPC and its own guard
# stops looking for it, so it commits and reports success with an admin RPC
# still callable. That is the whole reason run.sh names the four independently
# of the script rather than trusting the guard -- and this is what proves the
# independent census is not redundant.
#
# `green` names the claim beside it, which is untouched: the producer survives
# either way, so an isolation is genuinely available here and is asserted.
plant "EMERG the rollback and its own guard drift together" "$EMERG" \
  "DROP FUNCTION IF EXISTS public.admin_create_location(uuid, text, text, boolean);

-- Every overload, by NAME rather than by signature: a rollback that reports
-- success must have removed the thing it names, and only a name survives a
-- signature change.
DO \$rollback_check\$
DECLARE
    v_left text;
BEGIN
    SELECT string_agg(n.nspname || '.' || p.proname || '(' ||
                      pg_get_function_identity_arguments(p.oid) || ')', ', ' ORDER BY p.proname)
      INTO v_left
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('admin_delete_field', 'admin_update_field',
                         'admin_create_field', 'admin_create_location');" \
  "-- admin_create_location is left standing, and the guard below stops naming it

DO \$rollback_check\$
DECLARE
    v_left text;
BEGIN
    SELECT string_agg(n.nspname || '.' || p.proname || '(' ||
                      pg_get_function_identity_arguments(p.oid) || ')', ', ' ORDER BY p.proname)
      INTO v_left
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('admin_delete_field', 'admin_update_field',
                         'admin_create_field');" \
  "emergency rollback 20260504060000: 1 admin facility RPC(s) survived a rollback that reported success" \
  "(checked) it left public.field_bookings standing, which admin_retire_field still calls"

# ---------------------------------------------------------------------------
# LIVE-2: the import's field resolution, and the revert that undoes it
# ---------------------------------------------------------------------------
#
# `docs/sql/20260908000000_smoke.sql` is the first BEHAVIOURAL smoke on this
# function. The one it sits beside -- `docs/sql/20260602000000_smoke.sql`, on
# the very same function -- is three bare SELECTs with no RAISE in them, so it
# exits 0 whatever the body does and has done since the day it was written.
# These plants are what stops the new one going the same way.
#
# Every M4 plant carries `green "smoke 20260907000000"`: LIVE-1's smoke runs in
# the same stage and must NOT see a mutation of the import path, so the
# isolation is measured rather than asserted in a comment.

# **The defect itself, put back.** The guard stops firing, so a row matching no
# field is applied with field_id NULL and its blackout window is hung off it --
# exactly the state the migration exists to make unreachable.
plant "M4 the resolution guard stops firing" "$M4" \
  "      IF v_field_id IS NULL THEN
        v_unresolved_rows := v_unresolved_rows + 1;" \
  "      IF false THEN
        v_unresolved_rows := v_unresolved_rows + 1;" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **The tenant filter.** The mock arm had this filter on the location as well as
# on the field, which made the field-side one unreachable and a control removing
# it changed no test. The SQL puts it on the field only, so this is the plant
# that proves the smoke's cross-org decoy is doing work.
plant "M4 resolution ignores organization_id" "$M4" \
  "WHERE f.organization_id=v_job.organization_id AND lower(l.name)=lower(v_location)" \
  "WHERE lower(l.name)=lower(v_location)" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **A refused row that is marked applied is a DISCARDED row.** Re-running
# finalize would skip it, so the operator's import is gone rather than deferred
# -- the failure mode that would make refusing worse than the defect.
plant "M4 a refused row is marked applied and cannot be replayed" "$M4" \
  "      UPDATE public.staging_import_rows SET validation_errors = v_row_errors WHERE id = v_row.id;" \
  "      UPDATE public.staging_import_rows SET validation_errors = v_row_errors, applied_at = v_now WHERE id = v_row.id;" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **A refusal a caller cannot branch on.** The prose survives -- so section 1's
# `prosrc LIKE '%field_unresolved%'` still passes -- and only the behavioural
# section notices, which is the point of having one.
plant "M4 the refusal carries no branchable reason key" "$M4" \
  "          'reason','field_unresolved','location',v_location,'field_name',v_field_name," \
  "          'note','field_unresolved','location',v_location,'field_name',v_field_name," \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# The corpus this import was built for spells venues as the club's spreadsheet
# spells them, not as the fields table does, so case-insensitive matching is
# the difference between resolving most rows and refusing most rows.
plant "M4 the name match becomes case-sensitive" "$M4" \
  "lower(l.name)=lower(v_location) AND lower(f.name)=lower(v_field_name)" \
  "l.name=v_location AND f.name=v_field_name" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **A replayed row that keeps its refusal** reads as applied AND refused at
# once, so anything asking which rows the import refused names one that
# succeeded.
plant "M4 a replayed row keeps the refusal it no longer deserves" "$M4" \
  "applied_by=auth.uid(), validation_errors='[]'::jsonb WHERE id=v_row.id;" \
  "applied_by=auth.uid() WHERE id=v_row.id;" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **The clause that must stay ABSENT**, planted so the check for its absence is
# itself falsifiable. `finalize_field_import_job` carries it and a refusal there
# is permanent; here it would kill the replay this migration is built on.
plant "M4 adopts the sibling filter and can never replay a refusal" "$M4" \
  "AND applied_at IS NULL AND normalized_payload IS NOT NULL ORDER BY source_row_number" \
  "AND applied_at IS NULL AND normalized_payload IS NOT NULL AND COALESCE(jsonb_array_length(validation_errors), 0) = 0 ORDER BY source_row_number" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **warning_summary assigned rather than merged** destroys the deferred_apply
# key the UI reads to know a job was ever staged. Every sibling finalizer
# merges; this is the control for the one that did not.
plant "M4 the finalize overwrites warning_summary instead of merging" "$M4" \
  "    warning_summary = jsonb_set(
      COALESCE(warning_summary, '{}'::jsonb),
      '{availability_finalize}',
      jsonb_build_object('invalid_rows', v_invalid_rows, 'unresolved_field_rows', v_unresolved_rows),
      true
    )" \
  "    warning_summary = jsonb_build_object('availability_finalize', jsonb_build_object('invalid_rows', v_invalid_rows, 'unresolved_field_rows', v_unresolved_rows))" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# The refusal prose, pinned on both arms after they were found producing
# different sentences. `%L` is the SQL-literal conversion, not a display one.
plant "M4 the refusal prose reverts to SQL-literal quoting" "$M4" \
  'No field named "%s" at location "%s" in this organization' \
  'No field named %L at location %L in this organization' \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **The comment pins, which the migration calls "what stops it drifting back"
# and which had no control at all.** Two objects carry the claim and each gets
# its own plant, because a pin on a pair that only one plant can reach is a pin
# on one of them. Each restores that object's superseded wording -- the exact
# regression the pin exists to catch.
plant "M5 the view comment reverts to the superseded claim" "$M5" \
  "COLLAPSING THE UNION IS STILL BLOCKED, and the reason has CHANGED as of 20260909000000:" \
  "COLLAPSING THE UNION IS STILL BLOCKED, and only half the obstacle is gone: field_availability_profiles is deliberately excluded from admin_delete_field''s booking guard, so deleting a field still orphans every profile pointing at it." \
  "smoke 20260909000000" \
  "smoke 20260907000000"

plant "M5 the frozen table comment reverts to the superseded claim" "$M5" \
  "COLLAPSING THE UNION IS STILL BLOCKED as of 20260909000000, but no longer because anything is still CREATING field-less profiles:" \
  "COLLAPSING THE UNION IS STILL BLOCKED as of 20260908000000, and deleting a field still orphans the profile this window hangs from:" \
  "smoke 20260909000000" \
  "smoke 20260907000000"

# **The obvious wrong fix for this defect**, and the reason section 2 pins the
# nullability: `SET NOT NULL` looks like the tidy repair and breaks the
# ON DELETE SET NULL the fields foreign key relies on.
plant "M4 field_id is made NOT NULL, the tidy wrong fix" "$M4" \
  "COMMIT;" \
  "ALTER TABLE public.field_availability_profiles ALTER COLUMN field_id SET NOT NULL;
COMMIT;" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# Section 1's hardening checks, which also had no plant. SECURITY DEFINER is
# what lets this function write past RLS at all.
plant "M4 the finalize loses SECURITY DEFINER" "$M4" \
  "LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS \$\$" \
  "LANGUAGE plpgsql SET search_path = public AS \$\$" \
  "smoke 20260908000000" \
  "smoke 20260907000000"

# **The apply-time report, which had never run.** A migration that says nothing
# about what a production database already holds is the silent half of this
# fix; the plant makes the branch that says it falsifiable.
plant "M4 the apply-time orphan report never fires" "$M4" \
  "  IF v_profiles > 0 THEN
    RAISE WARNING 'PRE-EXISTING:" \
  "  IF false THEN
    RAISE WARNING 'PRE-EXISTING:" \
  "20260908000000: re-applied onto a seeded database and the PRE-EXISTING warning did not name the orphan it found"

# Its count, on the same seeded row: a report that counts the wrong set says
# zero, which reads exactly like a clean database.
plant "M4 the apply-time report counts the wrong set" "$M4" \
  "  SELECT count(*) INTO v_profiles FROM public.field_availability_profiles WHERE field_id IS NULL;" \
  "  SELECT count(*) INTO v_profiles FROM public.field_availability_profiles WHERE field_id IS NOT NULL;" \
  "20260908000000: re-applied onto a seeded database and the PRE-EXISTING warning did not name the orphan it found"

# **The revert's count, on the row run.sh plants for it.** Without the seed this
# would report zero on a fresh database and prove only that the code parses;
# with the seed, a revert that counts the wrong set prints ORPHANS: 0 and the
# check fires.
plant "R4 revert counts no orphans" "$R4" \
  "  SELECT count(*) INTO v_p FROM public.field_availability_profiles WHERE field_id IS NULL;" \
  "  SELECT count(*) INTO v_p FROM public.field_availability_profiles WHERE field_id IS NOT NULL;" \
  "revert 20260908000000: planted a field-less profile with a blackout window and the revert did not count it"

# A revert that puts the unguarded body back without saying so is the same
# silence this migration removes, one level up.
plant "R4 revert reinstates the unguarded body silently" "$R4" \
  "  RAISE WARNING 'RESTORING finalize_field_availability_import_job to its pre-20260908000000 body:" \
  "  RAISE NOTICE 'reinstating the previous finalize body:" \
  "revert 20260908000000: restored the unguarded finalize without naming what that costs"

# **A revert that names one cost of three.** The migration bundles the guard,
# the warning_summary merge and the validation_errors clearing; restoring the
# body verbatim undoes all three, and an operator reverting during an incident
# reads the warnings and nothing else.
plant "R4 revert does not name the two bundled fixes it also undoes" "$R4" \
  "  RAISE WARNING 'ALSO REVERTING two fixes bundled into 20260908000000:" \
  "  RAISE NOTICE 'restoring the previous body, second note:" \
  "revert 20260908000000: planted a row refused with reason=field_unresolved and the revert did not name the two bundled fixes it undoes, or did not count it"

# The count in that warning, on the row run.sh plants for it: a revert that
# counts the wrong set reports zero and the check fires.
plant "R4 revert counts no stranded refusals" "$R4" \
  "     AND r.applied_at IS NULL
     AND EXISTS (SELECT 1" \
  "     AND r.applied_at IS NOT NULL
     AND EXISTS (SELECT 1" \
  "revert 20260908000000: planted a row refused with reason=field_unresolved and the revert did not name the two bundled fixes it undoes, or did not count it"

# **The verdict's three red branches, one plant each**, because the lesson from
# R3 was that a claim with one reachable branch is a claim two-thirds untested.
#
# STILL-GUARDED: a revert that is a no-op. The comment carries the marker, so
# the restored body reads as still carrying the guard while being the old one.
plant "R4 revert leaves the guard in place" "$R4" \
  "  v_row_errors jsonb;
BEGIN" \
  "  v_row_errors jsonb; -- field_unresolved
BEGIN" \
  "revert 20260908000000: finalize_field_availability_import_job after the revert reads STILL-GUARDED"

# GONE: a revert that removes the function instead of restoring it. The DROP
# goes in front of the trailing COMMENT and the comment is re-aimed at the
# schema, so the revert still applies cleanly and the VERDICT is what fires --
# not the stage, on a script that failed half way.
plant "R4 revert drops the finalizer instead of restoring it" "$R4" \
  "COMMENT ON FUNCTION public.finalize_field_availability_import_job(uuid, jsonb) IS
  'Applies staged field_availability rows. Reverted" \
  "DROP FUNCTION public.finalize_field_availability_import_job(uuid, jsonb);
COMMENT ON SCHEMA public IS
  'Applies staged field_availability rows. Reverted" \
  "revert 20260908000000: finalize_field_availability_import_job after the revert reads GONE"

# AMBIGUOUS: a revert that removes too little. The restored body arrives under a
# CHANGED signature, so 20260908000000's guarded version is left standing beside
# it and every two-argument call becomes 42725 function is not unique.
plant "R4 revert restores the finalizer under a second signature" "$R4" \
  "  p_validation_errors jsonb DEFAULT '[]'::jsonb
) RETURNS jsonb" \
  "  p_validation_errors jsonb DEFAULT '[]'::jsonb,
  p_unused integer DEFAULT 0
) RETURNS jsonb" \
  "revert 20260908000000: finalize_field_availability_import_job after the revert reads AMBIGUOUS:2"

# ---------------------------------------------------------------------------
# LIVE-3: the third deleter, and the profile that outlived its ground
# ---------------------------------------------------------------------------

# **The defect itself.** Put the two-table union back in front of the field
# delete. A field held only by a free-standing assignment or an availability
# profile then rolls back unrefused, which is LIVE-3 exactly.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 the rollback goes back to its two-table guard" "$LEGACY_GAMES_RETIRE" \
  "                SELECT count(*) INTO v_affected_count
                  FROM public.field_bookings(
                         v_job.organization_id, v_record.target_id, NULL);" \
  "                SELECT count(*) INTO v_affected_count
                  FROM public.practice_slots ps
                 WHERE ps.organization_id = v_job.organization_id
                   AND ps.field_id = v_record.target_id;" \
  "smoke 20260909000000"

# **The sixth arm, removed.** `admin_delete_field` then reports nothing for a
# field carrying only a profile and deletes it, which is the half of LIVE-3
# LIVE-2 measured. Section 6 of the new smoke is what must see this.
plant "M5 the producer loses its availability_profile arm" "$LEGACY_GAMES_RETIRE" \
  "      AND public.estate_scope_covers(p_organization_id, p_scope, p_scope_id, fap.field_id, NULL)" \
  "      AND fap.field_id IS NULL" \
  "smoke 20260909000000"

# **The FK left SET NULL.** Nothing about the reporting changes -- the arm
# still names the profile -- but a confirmed delete strands it again, and the
# disposition literal `cascades = true` becomes a lie the catalogue contradicts.
plant "M5 the profile FK stays SET NULL" "$M5" \
  "  FOREIGN KEY (field_id) REFERENCES public.fields (id) ON DELETE CASCADE;" \
  "  FOREIGN KEY (field_id) REFERENCES public.fields (id) ON DELETE SET NULL;" \
  "smoke 20260907000000"

# **The silent arm, restored.** An unhandled `target_table` is stamped as
# rolled back having deleted nothing -- the class 8.3 recorded three instances
# of. Section 5c of the new smoke calls the RPC with exactly such a record.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 an unhandled target_table falls through silently again" "$LEGACY_GAMES_RETIRE" \
  "            ELSE
                -- **The arm that used to be missing.**" \
  "            ELSIF false THEN
                -- **The arm that used to be missing.**" \
  "smoke 20260909000000"

# **The blocked list, reduced to a counter.** The refusal still fires and the
# count is still right; what the operator loses is which record and why.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 a blocked record stops saying which one and why" "$LEGACY_GAMES_RETIRE" \
  "                    v_blocked := v_blocked || jsonb_build_object(
                        'kind', v_record.target_table,
                        'id', v_record.target_id,
                        'reason', 'bookings_exist',
                        'affected_count', v_affected_count);" \
  "                    NULL;" \
  "smoke 20260909000000"

# **The subunit argument, falsified at its root.** Give `game_slots` a
# `field_subunit_id` and the subunit arm's single `practice_slots` check stops
# being a complete cut of the closure. Nothing else in the harness looks at
# this, which is the point: section 2 exists because the argument is about the
# graph rather than about the code.
plant "M5 a second edge joins the subunit closure unnoticed" "$M5" \
  "BEGIN;

-- ---------------------------------------------------------------------------
-- 1. field_availability_profiles.field_id" \
  "BEGIN;

ALTER TABLE public.game_slots
  ADD COLUMN field_subunit_id uuid REFERENCES public.field_subunits(id) ON DELETE CASCADE;

-- ---------------------------------------------------------------------------
-- 1. field_availability_profiles.field_id" \
  "smoke 20260909000000"

# **A fifth dependent on the profile.** It would be destroyed by a confirmed
# delete with nothing in `affected` accounting for it -- the reason the four
# parts are excluded from the booking list rather than ignored.
plant "M5 a fifth table hangs off the profile unnoticed" "$M5" \
  "COMMENT ON COLUMN public.field_availability_profiles.field_id IS" \
  "CREATE TABLE public.field_profile_annotations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id uuid NOT NULL REFERENCES public.field_availability_profiles(id) ON DELETE CASCADE
);
COMMENT ON COLUMN public.field_availability_profiles.field_id IS" \
  "smoke 20260909000000"

# **The derived deleter set, against a fourth deleter.** A new function that
# removes a field without consulting the producer is precisely how LIVE-3
# arrived -- the third deleter was on nobody's list.
plant "M5 a fourth function deletes a field without the producer" "$M5" \
  "GRANT EXECUTE ON FUNCTION public.rollback_field_import_job(uuid) TO authenticated;" \
  "GRANT EXECUTE ON FUNCTION public.rollback_field_import_job(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_purge_field(p_field_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS \$purge\$
BEGIN
  DELETE FROM public.fields WHERE id = p_field_id;
END;
\$purge\$;" \
  "smoke 20260909000000"

# **The comment that goes stale.** Leave the view telling the next reader that
# the profile is excluded from the delete guard, which this migration makes
# false. Section 7 of the new smoke is the only thing that can see it.
plant "M5 the collapse-blocker needle is retired by a typo" "$S5" \
  "  v_needle_view := '%excluded from admin_delete_field%';" \
  "  v_needle_view := '%a phrase that appears in no comment anywhere%';" \
  "smoke 20260909000000" \
  "smoke 20260908000000"

# **The new smoke's own anchors.** A section whose parse silently matches
# nothing passes every NOT LIKE below it -- the meta-assertion failure this
# project has found in its own assertion files twice.
plant "M5-SMOKE section 1's fields-arm parse degenerates to a one-character capture" "$S5" \
  "\$re\$ELSIF v_record\\.target_table = 'fields' THEN(.*?)ELSIF v_record\\.target_table = 'locations' THEN\$re\$))[1];
  IF v_fields_arm IS NULL THEN" \
  "\$re\$ELSIF v_record\\.target_table = 'fields' THEN(.?)\$re\$))[1];
  IF v_fields_arm IS NULL THEN" \
  "smoke 20260909000000"

# **The smoke's stale-comment literals are a COPY of the revert's wording.**
# run.sh reads them out of the smoke and requires each to appear in the
# revert. Drift the copy and that coupling must break -- otherwise the needle
# degrades into a phrase that matches only itself, which is the vacuous NOT
# LIKE this whole section exists to prevent. The replacement keeps the
# substring the smoke's own first assertion looks for, so what fails here is
# the coupling and nothing else.
plant "M5-SMOKE a stale-comment literal drifts from the revert's wording" "$S5" \
  "  v_stale_view := 'field_availability_profiles is deliberately excluded from admin_delete_field''s booking guard, so deleting a field still orphans every profile pointing at it';" \
  "  v_stale_view := 'excluded from admin_delete_field, in a sentence the revert never restores';" \
  "20260909000000: the smoke's stale-comment needles no longer match the wording its revert puts back"

# Section 1b cuts the same arm with its own copy of the regex and its own
# combined `IS NULL OR length < 200` guard. One control per guard: the plant
# above cannot reach this one, and an uncontrolled guard is the thing this
# whole block exists to stop.
plant "M5-SMOKE section 1b's fields-arm parse degenerates to a one-character capture" "$S5" \
  "\$re\$ELSIF v_record\\.target_table = 'fields' THEN(.*?)ELSIF v_record\\.target_table = 'locations' THEN\$re\$))[1];
  IF v_fields_arm IS NULL OR length(v_fields_arm) < 200 THEN" \
  "\$re\$ELSIF v_record\\.target_table = 'fields' THEN(.?)\$re\$))[1];
  IF v_fields_arm IS NULL OR length(v_fields_arm) < 200 THEN" \
  "smoke 20260909000000"

# **The asymmetry inside the fix.** `game_assignments` reaches a game slot
# through `game_slot_id` AND `slot_id`, both CASCADE, and the arm read only the
# first while its practice sibling read both. Put it back and an assignment
# carrying `slot_id` alone is destroyed by the rollback with nothing refusing.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 the game_slots arm forgets slot_id again" "$LEGACY_GAMES_RETIRE" \
  "                      AND (
                        ga.game_slot_id = v_record.target_id
                        OR ga.slot_id = v_record.target_id
                      )" \
  "                      AND ga.game_slot_id = v_record.target_id" \
  "smoke 20260909000000"

# **A third table referencing `locations`.** The arm refuses only while a FIELD
# remains, so a new referent that is not under `fields` would be destroyed by a
# rollback in silence -- which is exactly what happened when 20260906000100
# added `field_blackouts.location_id` and nothing noticed.
plant "M5 a third table references locations unnoticed" "$M5" \
  "-- ---------------------------------------------------------------------------
-- 2. The producer gains a SIXTH kind" \
  "CREATE TABLE public.location_notices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  location_id uuid NOT NULL REFERENCES public.locations(id) ON DELETE CASCADE
);

-- ---------------------------------------------------------------------------
-- 2. The producer gains a SIXTH kind" \
  "smoke 20260909000000"

# **The unbounded audit row.** Write the raw list where the digest goes and a
# rollback refused on a busy season stores an arbitrarily large array in
# `warning_summary` and the audit row on every attempt -- the hazard
# 20260907000000 built `field_bookings_digest` for.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 the audit row gets the raw blocked list" "$LEGACY_GAMES_RETIRE" \
  "        'blocked', public.field_bookings_digest(v_blocked)" \
  "        'blocked', v_blocked" \
  "smoke 20260909000000"

# **The lock, removed.** Structural only -- a race needs a second session and
# the harness runs one -- so the plant proves the ASSERTION can fail, not that
# the race is reproduced. Said out loud rather than implied.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 the fields arm counts bookings without locking the field" "$LEGACY_GAMES_RETIRE" \
  "                PERFORM 1 FROM public.fields f
                 WHERE f.id = v_record.target_id
                   AND f.organization_id = v_job.organization_id
                 FOR UPDATE;" \
  "                -- lock removed" \
  "smoke 20260909000000"

# Two of three is not three: the field is locked and its slots are not, which
# is the half that covers `games` and a slot-only assignment.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 the fields arm locks the field but not its slots" "$LEGACY_GAMES_RETIRE" \
  "                PERFORM 1 FROM public.game_slots gs
                 WHERE gs.organization_id = v_job.organization_id
                   AND gs.field_id = v_record.target_id
                 FOR UPDATE;" \
  "                -- slot lock removed" \
  "smoke 20260909000000"

# **A lock in another arm.** Correct-looking and a deadlock cycle: it acquires
# a slot before the field, which is the opposite order to admin_delete_field.
# Re-aimed at $M46 (D2), which replaces rollback_field_import_job from this body.
plant "M5 a second arm starts taking a row lock" "$LEGACY_GAMES_RETIRE" \
  "            ELSIF v_record.target_table = 'practice_slots' THEN
                IF EXISTS (" \
  "            ELSIF v_record.target_table = 'practice_slots' THEN
                PERFORM 1 FROM public.practice_slots ps
                 WHERE ps.id = v_record.target_id
                 FOR UPDATE;
                IF EXISTS (" \
  "smoke 20260909000000"

# **The prune, removed.** A confirmed delete then leaves a scenario holding
# nothing -- still listed by get_field_availability_scenarios and still
# activatable by admin_select_field_availability_scenario.
plant "M5 a confirmed delete leaves an emptied scenario standing" "$M52" \
  "    v_deleted_scenarios := public.prune_empty_field_availability_scenarios(
                             p_organization_id, v_scenario_ids);" \
  "    v_deleted_scenarios := 0;" \
  "smoke 20260909000000"

# **The capture, moved after the delete**, which is the subtle way to get this
# wrong: the call is there, the helper is there, and by the time it runs the
# membership rows it reads are already gone, so it always returns nothing.
plant "M5 the scenario capture happens after the cascade removed its evidence" "$M52" \
  "    v_scenario_ids := public.field_availability_scenario_ids_on_field(
                        p_organization_id, p_field_id);

    DELETE FROM public.fields" \
  "    DELETE FROM public.fields" \
  "smoke 20260909000000"

# **The prune widened to a sweep.** It would take an empty scenario created by
# some other path -- a decision nobody has made, and the reason the sibling's
# contract is narrow.
plant "M5 the prune sweeps every empty scenario in the organisation" "$M5" \
  "       AND s.id = ANY(p_scenario_ids)
       AND NOT EXISTS (" \
  "       AND NOT EXISTS (" \
  "smoke 20260909000000"

# **A helper left reachable.** 20260614000000 grants EXECUTE to `authenticated`
# by default privilege, so dropping the explicit revoke does not merely fail to
# tighten anything -- it leaves the function callable by every authenticated
# user while its COMMENT says otherwise. The same claim 20260907000000's
# section 5c was written after.
plant "M5 a scenario helper is left callable by authenticated" "$M5" \
  "REVOKE ALL ON FUNCTION public.prune_empty_field_availability_scenarios(uuid, uuid[]) FROM authenticated;" \
  "-- revoke removed" \
  "smoke 20260909000000"

# ---------------------------------------------------------------------------
# LIVE-3's revert: four warnings, two counts, three verdicts
# ---------------------------------------------------------------------------

# It counts the profiles a future delete will strand. Counting the ALREADY
# stranded ones instead reports the wrong set and reads as reassuring.
plant "R5 revert counts the wrong profiles" "$R5" \
  "  SELECT count(*) INTO v_attached
    FROM public.field_availability_profiles WHERE field_id IS NOT NULL;" \
  "  SELECT count(*) INTO v_attached
    FROM public.field_availability_profiles WHERE field_id IS NULL;" \
  "revert 20260909000000: planted an attached profile with a window and an already-orphaned one, and the revert did not count all three"

# It names the sixth booking kind it is removing. A revert that restores a
# narrower producer without saying so is the same silence one level up.
plant "R5 revert removes the sixth kind silently" "$R5" \
  "  RAISE WARNING 'RESTORING public.field_bookings to five kinds:" \
  "  RAISE NOTICE 'restoring the previous producer:" \
  "revert 20260909000000: restored the five-kind producer without naming what that costs"

plant "R5 revert reinstates the two-table rollback guard silently" "$R5" \
  "  RAISE WARNING 'RESTORING rollback_field_import_job to its two-table guard:" \
  "  RAISE NOTICE 'restoring the previous rollback body:" \
  "revert 20260909000000: restored the two-table rollback guard without naming what that costs"

# **A revert that names three costs of four.** The fourth is the pair of silent
# switch arms and the blocked list, and its count is what run.sh's seeded job
# makes non-empty.
plant "R5 revert does not name the silent arms it restores" "$R5" \
  "  RAISE WARNING 'ALSO REVERTING two silent switch arms and the blocked list:" \
  "  RAISE NOTICE 'also reverting some other things:" \
  "revert 20260909000000: planted a job carrying field_rollback.blocked and the revert did not name the silent arms it restores, or did not count it"

plant "R5 revert counts no stranded blocked lists" "$R5" \
  "  SELECT count(*) INTO v_blocked_jobs
    FROM public.import_jobs
   WHERE warning_summary -> 'field_rollback' ? 'blocked';" \
  "  v_blocked_jobs := 0;" \
  "revert 20260909000000: planted a job carrying field_rollback.blocked and the revert did not name the silent arms it restores, or did not count it"

# The producer verdict, on each branch it can go red by. STILL-SIX-KINDS: a
# revert that restores everything else and leaves the sixth arm standing.
plant "R5 revert leaves the sixth arm in the producer" "$R5" \
  "    FROM public.practice_assignments pa
    CROSS JOIN LATERAL (" \
  "    FROM public.practice_assignments pa
    CROSS JOIN LATERAL (
        SELECT NULL::date WHERE 'availability_profile' <> ''
    ) AS unused_marker(marker)
    CROSS JOIN LATERAL (" \
  "revert 20260909000000: field_bookings after the revert reads STILL-SIX-KINDS"

# GONE: a revert that removes the producer instead of restoring it. Both
# callers then raise undefined_function on the next delete.
plant "R5 revert drops the producer instead of restoring it" "$R5" \
  "COMMENT ON FUNCTION public.field_bookings(uuid, uuid, date) IS" \
  "DROP FUNCTION public.field_bookings(uuid, uuid, date) CASCADE;
COMMENT ON SCHEMA public IS" \
  "revert 20260909000000: field_bookings after the revert reads GONE"

# AMBIGUOUS: the restored producer arrives under a changed signature, so the
# six-kind version is left standing beside it and every call is 42725.
plant "R5 revert restores the producer under a second signature" "$R5" \
  "    p_after date DEFAULT NULL
)
RETURNS TABLE (" \
  "    p_after date DEFAULT NULL,
    p_unused integer DEFAULT 0
)
RETURNS TABLE (" \
  "revert 20260909000000: field_bookings after the revert reads AMBIGUOUS:2"

# The rollback verdict. STILL-CALLS-PRODUCER: a revert that restores the two
# smaller things and leaves the rollback on the producer it also narrows.
plant "R5 revert leaves the rollback on the producer" "$R5" \
  "            ELSIF v_record.target_table = 'fields' THEN
                IF EXISTS (
                    SELECT 1 FROM public.practice_slots ps" \
  "            ELSIF v_record.target_table = 'fields' THEN
                -- public.field_bookings
                IF EXISTS (
                    SELECT 1 FROM public.practice_slots ps" \
  "revert 20260909000000: rollback_field_import_job after the revert reads STILL-CALLS-PRODUCER"

plant "R5 revert drops the rollback instead of restoring it" "$R5" \
  "COMMENT ON FUNCTION public.rollback_field_import_job(uuid) IS NULL;" \
  "DROP FUNCTION public.rollback_field_import_job(uuid);" \
  "revert 20260909000000: rollback_field_import_job after the revert reads GONE"

plant "R5 revert restores the rollback under a second signature" "$R5" \
  "CREATE OR REPLACE FUNCTION public.rollback_field_import_job(p_import_job_id uuid)
RETURNS jsonb" \
  "CREATE OR REPLACE FUNCTION public.rollback_field_import_job(p_import_job_id uuid, p_unused integer DEFAULT 0)
RETURNS jsonb" \
  "revert 20260909000000: rollback_field_import_job after the revert reads AMBIGUOUS:2"

# **The constraint the revert exists to put back.** A revert that restores both
# bodies and leaves the FK CASCADE is a half-revert whose warnings are all
# true and whose schema does not match them.
# **The revert drops two helpers, so the body it restores must not call
# them.** A revert that puts the PRUNING body back and drops the helpers
# underneath it makes every subsequent delete raise undefined_function -- the
# R3 shape, one migration along, and the reason that verdict enumerates its red
# branches instead of testing for the one way it can be right.
plant "R5 revert restores a body that still calls the dropped helpers" "$R5" \
  "    DELETE FROM public.fields
     WHERE id = p_field_id
       AND organization_id = p_organization_id;" \
  "    PERFORM public.field_availability_scenario_ids_on_field(
              p_organization_id, p_field_id);
    DELETE FROM public.fields
     WHERE id = p_field_id
       AND organization_id = p_organization_id;" \
  "revert 20260909000000: admin_delete_field after the revert reads STILL-PRUNES"

plant "R5 revert drops admin_delete_field instead of restoring it" "$R5" \
  "REVOKE ALL ON FUNCTION public.admin_delete_field(uuid, uuid, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_delete_field(uuid, uuid, boolean) TO authenticated;" \
  "DROP FUNCTION public.admin_delete_field(uuid, uuid, boolean);" \
  "revert 20260909000000: admin_delete_field after the revert reads GONE"

plant "R5 revert leaves the FK cascading" "$R5" \
  "  FOREIGN KEY (field_id) REFERENCES public.fields (id) ON DELETE SET NULL;" \
  "  FOREIGN KEY (field_id) REFERENCES public.fields (id) ON DELETE CASCADE;" \
  "revert 20260909000000: field_availability_profiles.field_id reads ON DELETE 'c' after the revert, wanted n (SET NULL)"

# **The forward migration's own LEAVING report.** run.sh plants a field-less
# profile and re-applies the migration, because a from-scratch build never
# reaches that branch -- the unreached-warning defect LIVE-2's round 1 found.
plant "M5 the LEAVING report never fires" "$M5" \
  "  IF v_orphans > 0 THEN" \
  "  IF false THEN" \
  "20260909000000: re-applied onto a seeded database and the LEAVING warning did not name the orphan it found"

plant "M5 the LEAVING report counts the wrong set" "$M5" \
  "  SELECT count(*) INTO v_orphans
    FROM public.field_availability_profiles p
   WHERE p.field_id IS NULL;" \
  "  SELECT count(*) INTO v_orphans
    FROM public.field_availability_profiles p
   WHERE p.field_id IS NOT NULL;" \
  "20260909000000: re-applied onto a seeded database and the LEAVING warning did not name the orphan it found"

# ---------------------------------------------------------------------------
# 8.4 gap A -- admin_update_field_blackout
# ---------------------------------------------------------------------------
#
# **The edit path's one lethal defect is a partial update**, so it is planted
# first: `COALESCE(p_x, x)` reads NULL as "leave unchanged", which makes "this
# window is now closed all day" and "the note is gone" inexpressible while the
# operator is told both happened. Every other assertion in the file passes.
plant "M6 the edit reads NULL as leave-unchanged" "$M6" \
  "           start_minutes = p_start_minutes,
           end_minutes = p_end_minutes," \
  "           start_minutes = COALESCE(p_start_minutes, start_minutes),
           end_minutes = COALESCE(p_end_minutes, end_minutes)," \
  "smoke 20260910000000"

# The audit divergence is deliberate and therefore has to be pinned as one: a
# body "restored to consistency" with the create/delete siblings stops writing
# the single entry the whole migration argues for.
plant "M6 the edit audits with the siblings phase pair" "$M6" \
  "'operation', 'admin_update_field_blackout', 'phase', 'update'," \
  "'operation', 'admin_update_field_blackout', 'phase', 'before'," \
  "smoke 20260910000000"

# Frozen and absent collapsed into one answer -- the conflation the 0A000 branch
# exists to remove, and the one `admin_delete_field_blackout` still has.
plant "M6 the import-owned refusal is folded into not-found" "$M6" \
  "                USING ERRCODE = '0A000';" \
  "                USING ERRCODE = 'P0002';" \
  "smoke 20260910000000"

# **A defect the smoke structurally cannot see**, so the scenario table has to.
# The smoke edits a FIELD-scoped window; only the shared table edits a
# location-scoped one, and this refuses exactly those. The green check names the
# smoke, so a run where the smoke caught it instead would score BORROWED rather
# than passing for the wrong reason.
#
# **The green argument is the stage NAME, with no verdict on it.** `plant()`
# prepends `PASS ` itself, so passing "PASS smoke 20260910000000" made it look
# for "PASS PASS smoke 20260910000000" -- a line no run can print. This plant
# therefore scored BORROWED unconditionally, whatever the harness did: a plant
# that cannot report a catch is the "check that cannot pass" twin of the check
# that cannot fail, inside the sweep built to find exactly that. Caught by the
# sweep itself, on the first run anybody gave it.
plant "M6 the edit refuses a location-scoped window" "$M6" \
  "    IF NOT FOUND THEN" \
  "    IF v_before.location_id IS NOT NULL THEN
        RAISE EXCEPTION 'location-scoped windows cannot be edited'
            USING ERRCODE = 'P0002';
    END IF;
    IF NOT FOUND THEN" \
  "scenario table" \
  "smoke 20260910000000"

# The revert names three costs and counts all three. One plant per count, each
# aimed at its own claim, because a warning naming one cost of three is what
# LIVE-2's round 1 found.
plant "R6 revert counts no admin-authored windows" "$R6" \
  "SELECT count(*) INTO v_admin FROM public.field_blackouts;" \
  "SELECT count(*) INTO v_admin FROM public.field_blackouts WHERE false;" \
  "revert 20260910000000: planted 2 admin-authored blackouts"

plant "R6 revert counts the wrong audit operation" "$R6" \
  "   WHERE metadata->>'operation' = 'admin_update_field_blackout';" \
  "   WHERE metadata->>'operation' = 'admin_create_field_blackout';" \
  "revert 20260910000000: planted an admin_update_field_blackout audit row"

plant "R6 revert counts no frozen import windows" "$R6" \
  "SELECT count(*) INTO v_import FROM public.field_blackout_windows;" \
  "SELECT count(*) INTO v_import FROM public.field_blackout_windows WHERE false;" \
  "revert 20260910000000: planted 3 import-owned windows"

# **A DROP whose argument list drifted from the CREATE's is a silent no-op**,
# which is exactly how docs/sql/reverts/20260504060000 came to report success
# over a function it had not removed.
plant "R6 revert drops a signature that does not exist" "$R6" \
  "DROP FUNCTION IF EXISTS public.admin_update_field_blackout(uuid, uuid, date, date, integer, integer, text, text);" \
  "DROP FUNCTION IF EXISTS public.admin_update_field_blackout(uuid, uuid, date, date);" \
  "revert 20260910000000: admin_update_field_blackout after the revert reads SURVIVES"

# ... and the other direction: a revert that takes a sibling with it destroys
# capability the operator never asked to lose, and every other check in this
# stage is about the new function and would not notice.
plant "R6 revert takes a blackout sibling with it" "$R6" \
  "DROP FUNCTION IF EXISTS public.admin_update_field_blackout(uuid, uuid, date, date, integer, integer, text, text);" \
  "DROP FUNCTION IF EXISTS public.admin_update_field_blackout(uuid, uuid, date, date, integer, integer, text, text);
DROP FUNCTION IF EXISTS public.admin_delete_field_blackout(uuid, uuid);" \
  "revert 20260910000000: the create/delete siblings read 1 after the revert"

# ---------------------------------------------------------------------------
# 8.4 gap B: the scope, the containment, and the restore
# ---------------------------------------------------------------------------
#
# **THESE TWO MOVED FROM $M7 TO $M8, AND THE SWEEP HAD BEEN UNSTARTABLE UNTIL
# THEY DID.**
#
# 20260912000000 recreates `public.admin_retire_location`, so the installed
# body is ITS copy and a mutation planted into 20260911000000's is overwritten
# moments later -- the superseded-statement class the pre-flight above was
# written for. The pre-flight did its job and refused, and that refusal is
# `exit 7` BEFORE the baseline: from the commit that added the containment
# migration onwards, `prove.sh` could not reach a single plant, a baseline or
# the census at the bottom of this file. Eight unregistered `(checked)` claims
# accumulated behind that refusal, which is what a guard that cannot start
# costs. Reproduced on the merge commit before this change: two refusals,
# `REFUSING TO PLANT`, nothing else run.
#
# Both anchors appear exactly once in 20260912000000 as well, because it
# carries the body forward with the containment gate added, and both were
# re-measured there: each scores CAUGHT at `smoke 20260911000000`, the check
# they always named.
#
# **The one defect this whole migration exists to prevent**, planted so the
# prevention is proved rather than asserted: the venue arm asking a
# FIELD-scoped question. It is one word, it is what LIVE-1, LIVE-2 and LIVE-3
# each were, and every structural assertion in the file stays green.
plant "M8 the venue guard asks a field-scoped question" "$M8" \
  "FROM public.field_bookings(p_organization_id, p_location_id, p_effective_to, 'location') b;" \
  "FROM public.field_bookings(p_organization_id, p_location_id, p_effective_to, 'field') b;" \
  "smoke 20260911000000"

# **The containment decision, planted from the other side.** Copying the date
# onto the children satisfies every count the refusal reports and every audit
# phase; only the "no child carries a date" assertions can see it, and they
# exist in both the smoke and the shared table.
plant "M8 the venue retirement copies its date onto its children" "$M8" \
  "    WHERE id = p_location_id AND organization_id = p_organization_id
    RETURNING * INTO v_after;

    PERFORM public.record_audit_event(
        p_organization_id, 'settings.updated', 'location', p_location_id,
        jsonb_build_object(
            'setting', 'facility.location',
            'operation', 'admin_retire_location',
            'phase', 'after'," \
  "    WHERE id = p_location_id AND organization_id = p_organization_id
    RETURNING * INTO v_after;

    UPDATE public.fields SET effective_to = p_effective_to
     WHERE location_id = p_location_id AND organization_id = p_organization_id;

    PERFORM public.record_audit_event(
        p_organization_id, 'settings.updated', 'location', p_location_id,
        jsonb_build_object(
            'setting', 'facility.location',
            'operation', 'admin_retire_location',
            'phase', 'after'," \
  "smoke 20260911000000"

# The third scope, widened to its parent pitch: a sub-surface retirement that
# refuses over a game on the full pitch refuses retirements that strand
# nothing, and the operator learns to confirm past it.
plant "M7 the sub-surface scope widens to its parent pitch" "$M7" \
  "    WHEN 'subunit' THEN p_field_subunit_id IS NOT NULL AND p_field_subunit_id = p_scope_id" \
  "    WHEN 'subunit' THEN EXISTS (
      SELECT 1 FROM public.field_subunits su
       WHERE su.id = p_scope_id AND su.field_id = p_field_id
    )" \
  "smoke 20260911000000"

# **An unknown scope answered with an empty set** rather than refused: a guard
# reporting "nothing is booked here" because its scope was misspelled is the
# loudest form of the silent pass, and it is the entire reason the producer is
# plpgsql rather than sql.
plant "M7 an unknown scope returns an empty set instead of refusing" "$LEGACY_GAMES_RETIRE" \
  "    IF p_scope IS NULL OR p_scope NOT IN ('field', 'location', 'subunit') THEN" \
  "    IF false THEN" \
  "smoke 20260911000000"

# The revert names five costs and counts three. One plant per count, each aimed
# at its own claim, because a warning naming one cost of three is what LIVE-2's
# round 1 found.
plant "R7 revert counts no venue retirements" "$R7" \
  "       WHERE l.effective_to IS NOT NULL" \
  "       WHERE false" \
  "revert 20260911000000: planted a retired venue with three fields"

# **The containment count derived from the data a break corrupts.** A venue
# retirement writes nothing to a child, so counting only children that carry a
# date reports zero for every venue -- a total loss printed as no loss. The
# revert counts from `fields` unconditionally, and this proves it.
plant "R7 revert counts containment from child state" "$R7" \
  "       WHERE f.location_id = r.id AND f.organization_id = r.organization_id;" \
  "       WHERE f.location_id = r.id AND f.organization_id = r.organization_id
         AND f.effective_to IS NOT NULL;" \
  "revert 20260911000000: planted a retired venue with three fields"

plant "R7 revert counts no sub-surface retirements" "$R7" \
  "       WHERE su.effective_to IS NOT NULL" \
  "       WHERE false" \
  "revert 20260911000000: planted two retired sub-surfaces"

# **The dangerous half.** Dropping the scoped producer without putting the
# three-argument one back leaves admin_retire_field, admin_delete_field and
# rollback_field_import_job raising 42883 on every call. The revert asserts its
# own restore; this makes that assertion earn its place.
#
# **`FAIL ` is added by the matcher, so an `expect` that carries it can never
# match.** `plant` greps the verdict lines for `FAIL $expect`, and these three
# passed `FAIL revert <id>` -- so the search was for `FAIL FAIL revert <id>`,
# which nothing prints. All three scored MISATTRIBUTED on every sweep: a plant
# that IS caught, recorded as one that is not -- the mirror of the mis-aimed
# plants this file has found before, and just as misleading. One of the three
# is a declared prover in the census below, so the census failed with it.
# Measured, each of the three: with the plant applied the transcript's only
# verdict line is the bare `FAIL revert <id>`, `FAIL FAIL revert <id>` appears
# zero times, and the `^` whole-line form scores CAUGHT.
plant "R7 revert never restores the three-argument producer" "$R7" \
  "CREATE OR REPLACE FUNCTION public.field_bookings(
    p_organization_id uuid,
    p_field_id uuid," \
  "CREATE OR REPLACE FUNCTION public.field_bookings_not_restored(
    p_organization_id uuid,
    p_field_id uuid," \
  "^revert 20260911000000"

# A DROP whose argument list drifted from the CREATE's is a silent no-op, which
# is how docs/sql/reverts/20260504060000 came to report success over a function
# it had not removed. Here it leaves TWO field_bookings standing, and a
# three-argument call then resolves to neither.
#
# **The expected failure is the REVERT's own assertion, not a catalogue
# verdict in run.sh.** This plant was first aimed at such a verdict and scored
# CAUGHT ELSEWHERE, which is how it was discovered that the verdict could not
# fire at all: the revert's scalar subquery over `proargtypes` raises 21000 on
# two rows long before run.sh reads the catalogue. The verdict is gone and this
# now names what really catches it.
plant "R7 revert drops a producer signature that does not exist" "$R7" \
  "DROP FUNCTION IF EXISTS public.field_bookings(uuid, uuid, date, text);" \
  "DROP FUNCTION IF EXISTS public.field_bookings(uuid, uuid, date, boolean);" \
  "^revert 20260911000000"

# A revert that leaves an RPC standing over a producer that can no longer
# answer its question is worse than one that leaves nothing.
plant "R7 revert leaves a lifecycle RPC standing" "$R7" \
  "DROP FUNCTION IF EXISTS public.admin_unretire_location(uuid, uuid);" \
  "-- plant: the unretire arm is left behind" \
  "revert 20260911000000: these objects survived the revert"

plant "R7 revert leaves the venue column behind" "$R7" \
  "ALTER TABLE public.locations DROP COLUMN IF EXISTS effective_to;" \
  "-- plant: the venue column is left behind" \
  "revert 20260911000000: expected none/1"

# ---------------------------------------------------------------------------
# 8.4 gap B part 2: the containment GATE
# ---------------------------------------------------------------------------
#
# **The defect this migration exists to close, planted as it stood on main.**
# `20260911000000` computed, audited and returned the containment and gated on
# the bookings alone, so a venue holding live pitches with nothing booked
# committed on the first call. Every structural assertion in the smoke stays
# green under this; only the behavioural section can see it.
plant "M8 the venue gate ignores the contained estate" "$M8" \
  "IF (v_affected_count > 0 OR v_contained_count > 0) AND NOT COALESCE(p_confirm, false) THEN" \
  "IF v_affected_count > 0 AND NOT COALESCE(p_confirm, false) THEN" \
  "smoke 20260912000000"

# **The empty case, from the other side.** Gating on the LIST rather than the
# COUNT refuses a venue that holds nothing to close -- an operator made to
# confirm a refusal about nothing, and `admin_delete_field`'s contract broken
# in the direction nobody notices because it only ever adds a click.
plant "M8 the gate reads the contained list instead of the count" "$M8" \
  "IF (v_affected_count > 0 OR v_contained_count > 0) AND NOT COALESCE(p_confirm, false) THEN" \
  "IF (v_affected_count > 0 OR jsonb_array_length(v_contained) > 0) AND NOT COALESCE(p_confirm, false) THEN" \
  "smoke 20260912000000"

# **The two refusal reasons collapsed into one.** Every count stays right and
# every audit phase stays right; what is lost is the ability to tell "this
# venue has games on it" from "this venue holds live pitches" in the trail.
plant "M8 both refusals report the bookings reason" "$M8" \
  "            WHEN v_affected_count > 0 THEN 'bookings_after_effective_to'
            ELSE 'contained_estate_after_effective_to'" \
  "            WHEN v_affected_count > 0 THEN 'bookings_after_effective_to'
            ELSE 'bookings_after_effective_to'" \
  "smoke 20260912000000"

# **A SECOND producer of the containment set.**
#
# Section 2 of the smoke asserts `estate_contained_nodes` is the single producer,
# which is the thing part 1 argued hardest for: two producers cannot be kept in
# step, and the two arms would eventually report different children. An overload
# is how a second one actually arrives -- nobody writes `estate_contained_nodes2`,
# they add a two-argument convenience form.
#
# **This replaced a plant that could not be caught, and the reason is worth
# keeping.** The first version added
# `COMMENT ON FUNCTION admin_retire_field_subunit ... 'plant: contained'` to
# simulate the sub-surface arm growing a containment gate. It scored NOT CAUGHT,
# and correctly: the smoke reads `prosrc`, which is the function BODY, while a
# COMMENT lives in `pg_description`. The plant never simulated the defect it
# named. **A mis-aimed plant reads exactly like a hole in the check it fails to
# trip** -- that is the second one of these in this PR, after the zero-venue
# guard, and both were mine.
#
# The claim "the sub-surface arm has no containment gate" therefore STILL HAS NO
# PROVER: making it fail needs the subunit function's body rewritten, which this
# migration does not touch and a plant cannot cheaply supply. It is recorded as
# unproven rather than quietly counted as covered.
plant "M8 a second producer of the containment set" "$M8" \
  "-- ===========================================================================
-- 5. WHAT THIS FILE DOES NOT TOUCH" \
  "CREATE OR REPLACE FUNCTION public.estate_contained_nodes(
    p_organization_id uuid,
    p_location_id uuid
)
RETURNS TABLE (kind text, node_id uuid, node_name text, own_effective_to date, already_retired boolean)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public
AS \$plant\$
    SELECT * FROM public.estate_contained_nodes(p_organization_id, p_location_id, NULL);
\$plant\$;

-- ===========================================================================
-- 5. WHAT THIS FILE DOES NOT TOUCH" \
  "smoke 20260912000000"

# The revert names one cost and counts two figures. One plant per figure.
#
# **The exposure count reading the wrong set.** Counting the venues that are
# ALREADY retired instead of the live ones reports on venues that cannot lose a
# gate they will never reach -- and against a seed where every figure was equal
# it would have printed the right number anyway. That is why the harness seed
# for this revert makes examined, exposed and undated-nodes 2, 1 and 3.
plant "R8 revert counts retired venues instead of exposed ones" "$R8" \
  "     WHERE l.effective_to IS NULL
     ORDER BY l.name" \
  "     WHERE l.effective_to IS NOT NULL
     ORDER BY l.name" \
  "examined/exposed totals do not match the planted estate"

# **The undated-node count derived from the data the loss corrupts.** Counting
# only the children that DO carry a date reports zero undated nodes for every
# venue -- a total loss of the gate printed as no exposure at all. This is the
# same shape as R7's containment-count plant, one migration along.
plant "R8 revert counts dated nodes instead of undated ones" "$R8" \
  "             WHERE c.own_effective_to IS NULL) AS live_nodes" \
  "             WHERE c.own_effective_to IS NOT NULL) AS live_nodes" \
  "revert 20260912000000: planted a live venue with three undated nodes"

# **The zero-guard, planted at its CONDITION rather than at its presence.**
#
# The first version of this plant replaced the guard with `IF false THEN`, and
# it could not be caught -- **a plant that cannot be caught is the same defect
# this file exists to hunt, sitting inside the hunter.** The harness always
# seeds this revert with three venues, so `v_venues` is never 0, so the guard
# never fires, so removing it changes nothing any stage can observe. It would
# have scored NOT CAUGHT and been read as a hole in the revert rather than as a
# mis-aimed plant.
#
# Flipping the COMPARISON is catchable and proves something the other version
# never could: that `v_venues` really is populated by the loop and really does
# reach the guard. A counter that was never incremented -- a live possibility,
# since it is `v_venues := v_venues + 1` inside a FOR -- would leave the flipped
# guard silent too, and THAT would score NOT CAUGHT and be worth knowing.
#
# What this plant does NOT prove is that the guard fires on a genuinely empty
# estate; the harness cannot express that, because its seed is what lets the
# revert run at all. That direction is a manual control, recorded in the
# progress entry: the revert run with its harness seed removed raises
# `This revert examined ZERO venues`.
#
# **The expected check is the BARE verdict line, and that is not a detail.** The
# flipped guard RAISES, so `psql_file` returns non-zero and run.sh takes its
# bare `echo "FAIL revert ${id}"` branch; the totals grep lives in the SUCCESS
# branch and is never reached. Naming the totals message here would have scored
# this MISATTRIBUTED -- a plant that IS caught, recorded as one that is not,
# which is the mirror of the mis-aimed plants above and just as misleading.
plant "R8 the zero-venue guard is wired to a dead counter" "$R8" \
  "  IF v_venues = 0 AND COALESCE(current_setting('revert.allow_empty', true), 'off') <> 'on' THEN" \
  "  IF v_venues > 0 AND COALESCE(current_setting('revert.allow_empty', true), 'off') <> 'on' THEN" \
  "^revert 20260912000000"

# ---------------------------------------------------------------------------
# The seven claims nothing had ever tried to make fail
# ---------------------------------------------------------------------------
#
# **The census below was already both-directional and it still missed eight
# claims, because nothing had ever run it.** Its universe is the baseline
# transcript, so it cannot name a gap until a green harness has printed one --
# and reaching a green baseline costs a 5.4-hour sweep. Eight `(checked)`
# lines had drifted into `run.sh` since the last one: the two sample-seed
# lines, the four 20260912000000 revert lines and the two 20260920000000
# lines. Seven are planted here. The eighth is the flag-unset seed line, and
# it is the one that is not plantable at all: `run.sh` now says so in its own
# words and no longer prints it as `(checked)`, with the measurement in the
# comment there.
#
# The static half added at the bottom of this file is what stops the next
# eight accumulating: it reads `run.sh`'s SOURCE, needs no database, and runs
# in the anchor pre-flight and in `npm run test`.

# **The opt-in's ON half, planted where it does not also unpin the known gap.**
# Any mutation that makes the flag-on build insert NOTHING also makes the
# seeded full build stop aborting, and that build is pinned -- so it would
# come back with two red lines and no isolation to claim. Drifting the LABEL
# instead leaves the 31 INSERTs happening (the pin holds, verified in the
# transcript: `(known gap, pinned) the seeded full build still aborts at
# 20260310000002`) while the season the check counts is not there. That is the
# residual the check exists for: the seed applying is not the seed inserting
# the row anything reads.
plant "SEED the sample season's label drifts from the one anything looks for" "$SEED" \
  "        'Fall Recreation',
        2024," \
  "        'Fall Recreational',
        2024," \
  "with squadlogic.seed_sample_data=on the seed left" \
  "smoke 20260906000000"

# **The 20260912000000 revert's three transcript figures, one plant each.**
# The per-venue magnitude, the two totals, and the sentence that says which
# way the magnitude is loose: three separate claims, printed by three separate
# greps, and a plant aimed at one must leave the other two green or it is
# proving the stage rather than the check. Each names one of its siblings as
# `green` for that reason.

# The per-venue figure, stopped being derived. `r.live_nodes` is the count the
# loop computed from the estate; a constant prints the same sentence with a
# number that owes nothing to the database, which is precisely what the check
# reading `at least 3 node(s)` exists to reject.
plant "R8 the per-venue exposure figure stops being derived" "$R8" \
  "        r.name, r.id, r.live_nodes;" \
  "        r.name, r.id, 1;" \
  "revert 20260912000000: planted a live venue with three undated nodes" \
  "(checked) the revert examined both live venues and counted only the one that loses a gate"

# The examined set, widened to venues the revert does not touch. The harness
# plants three venues and one is already retired, so the loop's
# `effective_to IS NULL` is the difference between "examined 2" and
# "examined 3" -- and a revert reporting on rows it will not change is the
# wrong-subject-set shape, in the file that reports what a revert strands.
plant "R8 the exposure loop examines already-retired venues too" "$R8" \
  "     WHERE l.effective_to IS NULL
     ORDER BY l.name" \
  "     ORDER BY l.name" \
  "revert 20260912000000: the revert's examined/exposed totals do not match the planted estate" \
  "(checked) the revert named the venue that loses its containment gate and counted the nodes exposed whatever date is chosen"

# The bound, dropped. The per-venue figure is a floor and the line after the
# loop is the only thing that says so; without it the same numbers read as
# totals, which is the overclaim the reword removed. The mutation is that
# overclaim coming back.
plant "R8 the floor disclaimer goes back to claiming a total" "$R8" \
  "  RAISE NOTICE '  (the per-venue counts are a FLOOR: a retirement dated before a child''s own end date exposes that child too)';" \
  "  RAISE NOTICE '  (the per-venue counts are exact)';" \
  "revert 20260912000000: the revert printed a per-venue exposure count without naming it a floor" \
  "(checked) the revert examined both live venues and counted only the one that loses a gate"

# **The gate verdict, and why it took a two-statement mutation to reach.**
#
# Every simpler route is gated behind the revert's OWN assertion block, which
# raises on a restored body that kept the gate, on a missing function and on
# an overload -- so the revert fails to apply, the stage prints nothing but
# its bare line, and the verdict is never evaluated. That is the same guard
# the EMERG plant had to defeat in one edit, and the shape that does it here
# is a revert whose last statement undoes what it has just proved: the
# assertion block passes over the correctly restored body, and a second copy
# of the definition -- taken from the wrong source -- lands after it.
#
# That is exactly the argument `run.sh`'s catalogue read exists to make. The
# revert's in-file assertion is not the last word on the revert, so a check
# that reads the catalogue AFTERWARDS is not redundant with it. Nothing had
# ever shown that; this does.
plant "R8 the revert re-installs the gated body after asserting its restore" "$R8" \
  "END \$\$;

COMMIT;" \
  "END \$\$;

-- plant: a second copy of the definition, taken from the WRONG source, after
-- the block that has already asserted the restore.
CREATE OR REPLACE FUNCTION public.admin_retire_location(
    p_organization_id uuid,
    p_location_id uuid,
    p_effective_to date,
    p_confirm boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS \$plant\$
BEGIN
    -- contained_estate_after_effective_to
    RETURN NULL::jsonb;
END;
\$plant\$;

COMMIT;" \
  "revert 20260912000000: admin_retire_location did not come back without the containment gate" \
  "(checked) the revert examined both live venues and counted only the one that loses a gate"

# **The one revert whose cost is unrecoverable, and its two claims.** The
# figure it prints before the DROP is the whole warning, so both halves of it
# -- the rows and the organisations they span -- have to be falsifiable.
# `DISTINCT` is the half nothing had tried: the harness seeds 3 baselines
# across 2 organisations deliberately unequal, so dropping it prints
# `across 3` and nothing else changes.
plant "R9 the baseline warning stops counting organisations distinctly" "$R9" \
  "    SELECT count(*), count(DISTINCT organization_id)" \
  "    SELECT count(*), count(organization_id)" \
  "revert 20260920000000: planted 3 baselines across 2 organisations and the revert did not warn with those figures" \
  "(checked) publication_baselines is gone from the catalogue after the revert"

# The store's own verdict, by the same two-statement shape as the gate above
# and for the same reason: this revert also verifies itself, and its
# `to_regclass` check raises on a table left standing, so a plain missing DROP
# never reaches `run.sh`'s catalogue read. Re-creating the table AFTER the
# verification block is what a revert whose statements have drifted out of
# order actually looks like, and the independent read is the only thing that
# can see it.
plant "R9 the revert re-creates the store after verifying it gone" "$R9" \
  "    RAISE NOTICE 'revert verified: table, writer, validator and both trigger functions all gone; audit history and the registered action left intact.';
END;
\$\$;" \
  "    RAISE NOTICE 'revert verified: table, writer, validator and both trigger functions all gone; audit history and the registered action left intact.';
END;
\$\$;

-- plant: the store is re-created after the block that has already verified it
-- gone, so only an independent catalogue read can see it.
CREATE TABLE public.publication_baselines (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid()
);" \
  "revert 20260920000000: publication_baselines survived its own revert" \
  "(checked) the revert counted the published baselines it was about to destroy, and the organisations they span"

# **8.8 PR 2's revert destroys the coaching history**, so its warning is the
# claim. The harness seeds 3 rows across 2 teams, 1 ended; dropping DISTINCT
# prints `across 3 team(s)` and leaves the other two figures right, which is
# the one-figure drift a check reading only "3" would miss.
plant "R10 the assignment warning stops counting teams distinctly" "$R10" \
  "    SELECT count(*), count(*) FILTER (WHERE effective_to IS NOT NULL), count(DISTINCT team_id)" \
  "    SELECT count(*), count(*) FILTER (WHERE effective_to IS NOT NULL), count(team_id)" \
  "revert 20260923000000: planted 3 assignment rows across 2 teams, 1 ended, and the revert did not warn with those figures"

# **#64's writer**: the smoke replays the five-team re-run. Without the prune
# the moved team keeps both practices, which is the defect families saw.
# (Re-aimed at 20260929000000 by 8.6 PR 3b PR 6: v3 drops and re-creates the
# writer, so 20260924000000's body is superseded and a plant there is dead.
# The prune survives in v3 for unlocked rows, and this smoke unlocks them.
# Re-aimed again, at 20261002000000, by 8.9 PR 6b, which copies the writer
# whole: 20260929000000's body is now superseded in turn.)
plant "M11 the writer stops pruning superseded rows" "$M57" \
  "         WHERE pa.id = ANY (v_prune_ids)" \
  "         WHERE false AND pa.id = ANY (v_prune_ids)" \
  "FAIL smoke 20260924000000"

# The per-team list must come from the season ROSTER. Filtered to the payload
# instead -- with the roster count left intact, so the count meta-assertion
# cannot be what catches it -- the dropped team and the never-scheduled one
# both vanish: the exact silence the operator's condition on #64 forbids.
plant "M12 teams without practice are listed from the payload, not the roster" "$M57" \
  "                   WHERE NOT EXISTS (
                       SELECT 1 FROM public.practice_assignments pa WHERE pa.team_id = t.id
                   )
                   -- A division that gives no practice (0 a week) leaves its teams with none on
                   -- purpose: that is not a team the save left without one.
                   AND d.practices_per_week > 0
               )," \
  "                   WHERE NOT EXISTS (
                       SELECT 1 FROM public.practice_assignments pa WHERE pa.team_id = t.id
                   )
                   AND d.practices_per_week > 0
                   AND t.id = ANY (v_payload_teams)
               )," \
  "FAIL smoke 20260924000000"

# Its revert leaves deleted rows deleted, so the warning is the claim. The seed
# plants 3 rows on 2 runs plus an EMPTY run; counting every run prints 3 runs.
plant "R11 the superseded-row warning counts runs holding none" "$R11" \
  "           count(*) FILTER (WHERE jsonb_array_length(results->'superseded_rows') > 0)" \
  "           count(*)" \
  "revert 20260924000000: planted 3 superseded rows on 2 runs (and 1 empty run) and the revert did not warn with those figures"

# The revert's own verification raises on a surviving overload, so a plain
# missing DROP never reaches run.sh's catalogue read. An overload re-created
# AFTER the verification is what drifted statements look like.
plant "R11 the revert re-creates the pruning overload after verifying it gone" "$R11" \
  "    RAISE NOTICE 'revert verified: one persist_practice_schedule(jsonb, jsonb) returning uuid, with no prune; audit actions left registered.';
END;
\$\$;" \
  "    RAISE NOTICE 'revert verified: one persist_practice_schedule(jsonb, jsonb) returning uuid, with no prune; audit actions left registered.';
END;
\$\$;

-- plant: a second overload re-created after the verification block.
CREATE FUNCTION public.persist_practice_schedule(run_data jsonb, assignments jsonb, allow_empty boolean)
RETURNS jsonb LANGUAGE sql AS 'SELECT NULL::jsonb';" \
  "revert 20260924000000: the pruning writer, or a second overload, survived its own revert" \
  "(checked) the revert counted the superseded practice rows it leaves deleted, and the runs recording them"

# **8.6 PR 3b PR 1: coach practice preferences.** The four plants that stood here (the decide RPC's admin
# check, the read policy, the decide audit, the one-approved index) proved claims about objects
# 20261112010000 replaced; the rules' own plants are below ("M61 ..."). R13 stays: the revert of the
# original migration is still checked on a database built to it.
# Its revert destroys every preference, so the warning is the claim. The seed
# plants 3 rows across 2 coaches; counting non-distinct coaches prints 3.
plant "R13 the preference warning stops counting coaches distinctly" "$R13" \
  "    SELECT count(*), count(DISTINCT coach_id), count(*) FILTER (WHERE status = 'approved')" \
  "    SELECT count(*), count(coach_id), count(*) FILTER (WHERE status = 'approved')" \
  "revert 20260927000000: planted 3 preference rows across 2 coaches, 1 approved, and the revert did not warn with those figures"
# **The production RLS drift reconcile.** On the repo chain both halves of it
# have nothing to do -- the broad policy never existed there and every read
# policy already does -- so neither plant can be seen by the migration build.
# Only the smoke's replay of production's drift reaches them, and that is the
# point: a reconcile that skipped either step would pass everywhere but
# production. The function's live body is 20261022030000's copy ($M39), which
# replaces 20261021020000's, 20261018030000's and 20260928000000's; the plants
# are aimed there.
plant "M14 the reconcile skips dropping the broad policy" "$M53" \
  "        EXECUTE format('DROP POLICY %I ON %I.%I', v_pol.policyname, v_pol.schemaname, v_pol.tablename);" \
  "        NULL; -- plant: the broad policy is left standing" \
  "FAIL smoke 20260928000000"

plant "M14 the reconcile skips creating the missing read policies" "$M53" \
  "            EXECUTE format('CREATE POLICY %I ', v_spec.pol) || v_ddl;" \
  "            IF v_spec.tbl = 'scheduler_runs' THEN EXECUTE format('CREATE POLICY %I ', v_spec.pol) || v_ddl; END IF; -- plant: only the repo chain's own creates survive, so the no-op check passes and the drift replay's restore check is what must fail" \
  "FAIL smoke 20260928000000"

# The end-state check was a hand-picked table list once; this puts it back.
# The smoke's probe table -- member-writable, on no list -- must then pass
# the reconcile, and the smoke says so.
plant "M14 the end-state check goes back to a hand-picked table list" "$M53" \
  "         WHERE p.schemaname = 'public' AND p.cmd <> 'SELECT'" \
  "         WHERE p.schemaname = 'public' AND p.cmd <> 'SELECT' AND p.tablename = ANY (ARRAY['coaches', 'teams'])" \
  "FAIL smoke 20260928000000"

# `member OR admin` carries an admin token in every clause, so the
# migration's TEXT-level check passes it. Since 20261018030000 the head
# build's scheduler_runs admin policies come from that migration's own split,
# not from this spec, so the smoke's no-op check is what sees it: the spec no
# longer matches the policy of the same name, and the reconcile refuses.
plant "M14 the scheduler_runs admin write also admits members" "$M53" \
  "scheduler_runs_insert_admin', 'INSERT', 'authenticated',
             NULL, 'public.is_org_admin(organization_id)'" \
  "scheduler_runs_insert_admin', 'INSERT', 'authenticated',
             NULL, 'public.is_org_member(organization_id) OR public.is_org_admin(organization_id)'" \
  "FAIL smoke 20260928000000"

# Closing scheduler_runs to members without the admin write leaves the
# SECURITY INVOKER persist_practice_schedule unable to write it for admins.
# Since 20261018030000 the head build's admin policies come from that
# migration's own split, so a spec without them is seen by the smoke's no-op
# check (it verifies 17 policies, not 19), not by the writer.
plant "M14 scheduler_runs gets no admin write policy" "$M53" \
  "('scheduler_runs', 'scheduler_runs_insert_admin', 'INSERT', 'authenticated',
             NULL, 'public.is_org_admin(organization_id)'),
            ('scheduler_runs', 'scheduler_runs_update_admin', 'UPDATE', 'authenticated',
             'public.is_org_admin(organization_id)', 'public.is_org_admin(organization_id)'),
            ('scheduler_runs', 'scheduler_runs_delete_admin', 'DELETE', 'authenticated',
             'public.is_org_admin(organization_id)', NULL)" \
  "('scheduler_runs', 'scheduler_runs_select_member', 'SELECT', 'authenticated',
             'public.is_org_member(organization_id)', NULL)" \
  "FAIL smoke 20260928000000"

# **8.6 PR 3b PR 6: writer v3, lock-by-default.** One plant per plan §6
# witness for PR 6, each aimed at the only definition of its function
# (anchor_liveness: LIVE) or at the table DDL (NA), each turning the claim
# its smoke evidence prints red. The writer's plants are aimed at $M18: 8.9
# PR 6b (20261002000000) copies persist_practice_schedule whole, so the body
# in $M15 is superseded and a plant there would be dead. The FK plant is
# table DDL, which 20261002000000 does not touch, and stays on $M15.
plant "M15 the writer's lock check is removed" "$M57" \
  "    IF v_locked_id IS NOT NULL THEN" \
  "    IF false THEN" \
  "FAIL smoke 20260929000000"

plant "M15 unlock is by team, not by row" "$M57" \
  "     WHERE NOT (t.id = ANY (v_unlock_ids))" \
  "     WHERE NOT (t.id IN (SELECT u.id FROM public.practice_assignments u WHERE u.team_id IN (SELECT w.team_id FROM public.practice_assignments w WHERE w.id = ANY (v_unlock_ids))))" \
  "FAIL smoke 20260929000000"

# Since 20261104010000 every member is an admin, so the gate's is_org_admin half can no longer
# refuse anyone the membership check above it has not (a mutant removing only that half survives,
# and is not planted); the half that refuses is the missing uid -- the service role.
plant "M15 the unlock gate no longer refuses a caller with no uid" "$M57" \
  "       AND (auth.uid() IS NULL OR NOT public.is_org_admin(v_org_id)) THEN" \
  "       AND (false) THEN" \
  "FAIL smoke 20260929000000"

plant "M15 the unlock audit call is dropped" "$M57" \
  "        PERFORM public.record_audit_event(
            v_org_id,
            'practice.unlock_accepted'," \
  "        PERFORM jsonb_build_array(
            v_org_id,
            'practice.unlock_accepted'," \
  "FAIL smoke 20260929000000"

# The representation plan §1 rejects: the temporary move written as a second
# assignment row (on the relocated slot, or the series' own for TIME TBD).
plant "M15 exceptions are stored as assignment rows" "$M57" \
  "        INSERT INTO public.practice_exceptions (
            organization_id, season_settings_id, team_id, assignment_id, \"window\",
            kind, practice_slot_id, tbd_reason, cause_kind, cause_id, run_id, created_by
        )
        SELECT v_org_id, v_season_id, pa.team_id, pa.id,
               NULLIF(e.value->>'window', '')::daterange,
               e.value->>'kind',
               NULLIF(e.value->>'practice_slot_id', '')::uuid,
               NULLIF(e.value->>'tbd_reason', ''),
               NULLIF(e.value->>'cause_kind', ''),
               NULLIF(e.value->>'cause_id', '')::uuid,
               v_run_id,
               v_created_by
          FROM" \
  "        INSERT INTO public.practice_assignments (
            organization_id, run_id, team_id, slot_id, practice_slot_id,
            effective_date_range, source, assigned_via
        )
        SELECT v_org_id, v_run_id, pa.team_id,
               COALESCE(NULLIF(e.value->>'practice_slot_id', '')::uuid, pa.practice_slot_id),
               COALESCE(NULLIF(e.value->>'practice_slot_id', '')::uuid, pa.practice_slot_id),
               NULLIF(e.value->>'window', '')::daterange,
               'manual', 'override'
          FROM" \
  "FAIL smoke 20260929000000"

plant "M15 practice_exceptions' assignment FK cascades" "$M15" \
  "        REFERENCES public.practice_assignments(id) ON DELETE RESTRICT," \
  "        REFERENCES public.practice_assignments(id) ON DELETE CASCADE," \
  "FAIL smoke 20260929000000"

# The double-booking rule is a TIME clash (coordinator ruling on #461). Three
# plants, one per case: range-only turns (a) red, never-clash turns (b) red,
# weekday-only turns (c) red.
plant "M15 the double-booking rule reverts to range-only" "$M57" \
  "     WHERE ps.day_of_week = ks.day_of_week
       AND ps.start_time < ks.end_time
       AND ks.start_time < ps.end_time
" \
  "     WHERE true
" \
  "FAIL smoke 20260929000000"

plant "M15 the double-booking time predicate is dropped entirely" "$M57" \
  "     WHERE ps.day_of_week = ks.day_of_week
" \
  "     WHERE false AND ps.day_of_week = ks.day_of_week
" \
  "FAIL smoke 20260929000000"

plant "M15 the double-booking rule ignores minutes" "$M57" \
  "       AND ps.start_time < ks.end_time
       AND ks.start_time < ps.end_time
" \
  "" \
  "FAIL smoke 20260929000000"

# Case (d): back-to-back slots touch at a boundary and share no minute.
plant "M15 the double-booking minute test counts a touching boundary as a clash" "$M57" \
  "       AND ps.start_time < ks.end_time
       AND ks.start_time < ps.end_time
" \
  "       AND ps.start_time <= ks.end_time
       AND ks.start_time <= ps.end_time
" \
  "FAIL smoke 20260929000000"

plant "M15 the base_fingerprint check is skipped" "$M57" \
  "    IF base_fingerprint IS NOT NULL AND base_fingerprint IS DISTINCT FROM v_fingerprint THEN" \
  "    IF false AND base_fingerprint IS NOT NULL THEN" \
  "FAIL smoke 20260929000000"

# Its revert would destroy the exceptions a reader needs, so the refusal is
# the claim: without it the first (archive-off) application succeeds.
plant "R15 the revert drops unresolved exceptions without archiving" "$R15" \
  "    IF v_unresolved > 0 AND v_mode IS DISTINCT FROM 'archive' THEN" \
  "    IF false THEN" \
  "revert 20260929000000: it dropped practice_exceptions while 2 unresolved exceptions existed and archive mode was off"

# **8.9 PR 3: venue coordinates (plan §4 W14).** One plant per claim the
# smoke's evidence prints. The four RPC anchors sit in the only definition of
# admin_set_location_coordinates (anchor_liveness: LIVE); the two CHECKs are
# table DDL (NA). The RPC guards and the CHECKs are planted separately
# because each is the only thing standing between its own write path -- the
# RPC, or a write that bypasses it -- and a bad pair.
plant "M16 the coordinates RPC stops checking the caller is an admin of the venue's org" "$M16" \
  "    IF NOT public.is_org_admin(v_before.organization_id) THEN" \
  "    IF false THEN" \
  "FAIL smoke 20260930000000"

plant "M16 the range CHECK is dropped" "$M16" \
  "    CHECK (latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180);" \
  "    CHECK (true);" \
  "FAIL smoke 20260930000000"

plant "M16 the both-or-neither CHECK is dropped" "$M16" \
  "    CHECK ((latitude IS NULL) = (longitude IS NULL));" \
  "    CHECK (true);" \
  "FAIL smoke 20260930000000"

plant "M16 the coordinates RPC stops auditing" "$M16" \
  "    PERFORM public.record_audit_event(
        v_before.organization_id,
        'location.coordinates_set'," \
  "    PERFORM jsonb_build_array(
        v_before.organization_id,
        'location.coordinates_set'," \
  "FAIL smoke 20260930000000"

plant "M16 the coordinates RPC stops rounding" "$M16" \
  "    v_latitude numeric := round(p_latitude, 2);" \
  "    v_latitude numeric := p_latitude;" \
  "FAIL smoke 20260930000000"

plant "M16 the coordinates RPC stops refusing a half pair" "$M16" \
  "    IF (p_latitude IS NULL) <> (p_longitude IS NULL) THEN" \
  "    IF false THEN" \
  "FAIL smoke 20260930000000"

plant "M16 the coordinates RPC stops refusing an out-of-range pair" "$M16" \
  "       AND NOT (p_latitude BETWEEN -90 AND 90 AND p_longitude BETWEEN -180 AND 180) THEN" \
  "       AND false THEN" \
  "FAIL smoke 20260930000000"

# The range is judged on the value AS GIVEN; judging the rounded value lets
# 90.004 through as 90.00. The smoke's 90.004 case is what must go red.
plant "M16 the coordinates RPC judges the range after rounding" "$M16" \
  "       AND NOT (p_latitude BETWEEN -90 AND 90 AND p_longitude BETWEEN -180 AND 180) THEN" \
  "       AND NOT (v_latitude BETWEEN -90 AND 90 AND v_longitude BETWEEN -180 AND 180) THEN" \
  "FAIL smoke 20260930000000"

# Its revert destroys every venue's coordinates, so the warning is the claim.
# The seed plants 3 venues across 2 organisations; non-distinct prints 3.
plant "R16 the coordinates warning stops counting organisations distinctly" "$R16" \
  "    SELECT count(*), count(DISTINCT organization_id)" \
  "    SELECT count(*), count(organization_id)" \
  "revert 20260930000000: planted 3 venues with coordinates across 2 organisations (and 1 without) and the revert did not warn with those figures"

# **8.6 PR 3b PR 8: the dead preferred_practice columns (plan §4 "Retire dead
# fields", §5 decision 8).** The drop and its guard are table DDL and a DO
# block (NA); the smoke's two halves -- the columns gone, and no catalogue
# object naming them -- are planted separately, because each is the only thing
# that would catch its own break.
plant "M17 the drop leaves preferred_practice_window in place" "$M17" \
  "    DROP COLUMN preferred_practice_days,
    DROP COLUMN preferred_practice_window;" \
  "    DROP COLUMN preferred_practice_days;" \
  "FAIL smoke 20261001000000"

# A reader written after the drop: plpgsql does not resolve the column until
# it runs, so only the catalogue search can see it.
plant "M17 a function still reads a dropped column" "$M17" \
  "COMMIT;" \
  "CREATE FUNCTION public.harness_plant_preferred_reader() RETURNS bigint
    LANGUAGE plpgsql SET search_path = '' AS \$plant\$
BEGIN
    RETURN (SELECT count(preferred_practice_window) FROM public.coaches);
END;
\$plant\$;

COMMIT;" \
  "FAIL smoke 20261001000000"

plant "M17 the drop's guard is removed" "$M17" \
  "    IF v_held > 0 THEN" \
  "    IF false THEN" \
  "FAIL revert 20261001000000: re-applying the drop while a coach holds a preferred_practice value SUCCEEDED"

plant "R17 the revert re-adds the window with the wrong type" "$R17" \
  "    ADD COLUMN IF NOT EXISTS preferred_practice_window tsrange;" \
  "    ADD COLUMN IF NOT EXISTS preferred_practice_window text;" \
  "FAIL revert 20261001000000: the revert did not re-add both preferred_practice columns"

# **8.9 PR 6b: persisting daylight TIME TBD (plan D13).** The two CHECKs are
# table DDL (NA); the resolution anchors sit in the only live definition of
# the writer (anchor_liveness: LIVE). Two resolution plants, because the smoke
# has two guards on it: linking the team's OTHER row on the slot passes the
# writer's own count check and is caught only by the smoke's link assertion;
# resolving nothing is caught by the count check.
plant "M18 the tbd_reason CHECK drops sunset-unknown" "$M18" \
  "            'past-sunset', 'sunset-unknown'" \
  "            'past-sunset'" \
  "FAIL smoke 20261002000000"

plant "M18 the cause_kind CHECK drops daylight" "$M18" \
  "IN ('blackout', 'retirement', 'daylight')" \
  "IN ('blackout', 'retirement')" \
  "FAIL smoke 20261002000000"

plant "M18 the new-row resolution links the team's other row on the slot" "$M57" \
  "                       AND r.effective_date_range = (e.value#>>'{new_assignment,effective_date_range}')::daterange))" \
  "                       AND r.effective_date_range <> (e.value#>>'{new_assignment,effective_date_range}')::daterange))" \
  "FAIL smoke 20261002000000"

plant "M18 the new-row resolution resolves nothing" "$M57" \
  "                     WHERE r.organization_id = v_org_id" \
  "                     WHERE false AND r.organization_id = v_org_id" \
  "FAIL smoke 20261002000000"

# Review follow-ups: the daylight shape, the mid-range refusal (D13 c,
# enforced rather than only noted) and the sibling path's season scope.
plant "M18 the daylight shape CHECK admits any reason" "$M18" \
  "            AND tbd_reason IN ('past-sunset', 'sunset-unknown'))" \
  "            AND tbd_reason IS NOT NULL)" \
  "FAIL smoke 20261002000000"

plant "M18 the mid-range daylight window check is removed" "$M57" \
  "    IF v_bad_id IS NOT NULL THEN
        RAISE EXCEPTION 'a daylight TIME TBD window on assignment % ends before its series does" \
  "    IF false THEN
        RAISE EXCEPTION 'a daylight TIME TBD window on assignment % ends before its series does" \
  "FAIL smoke 20261002000000"

plant "M18 new_assignment skips the season scope" "$M57" \
  "               AND d.season_settings_id = v_season_id)
     LIMIT 1;
    IF v_bad_ref IS NOT NULL THEN
        RAISE EXCEPTION 'exceptions names new_assignment %, whose team" \
  "               AND d.season_settings_id IS NOT NULL)
     LIMIT 1;
    IF v_bad_ref IS NOT NULL THEN
        RAISE EXCEPTION 'exceptions names new_assignment %, whose team" \
  "FAIL smoke 20261002000000"

# The refusal is the claim: without it the archive-off application narrows
# the CHECKs having archived the rows unasked.
plant "R18 the revert archives daylight exceptions without being told to" "$R18" \
  "    IF v_total > 0 AND v_mode IS DISTINCT FROM 'archive' THEN" \
  "    IF false THEN" \
  "FAIL revert 20261002000000: it narrowed the CHECKs while 2 daylight exceptions existed and archive mode was off"

# The revert's writer restore goes to another name: the 6b writer survives.
plant "R18 the revert does not restore the writer" "$R18" \
  "CREATE OR REPLACE FUNCTION public.persist_practice_schedule(" \
  "CREATE OR REPLACE FUNCTION public.harness_plant_unrestored_writer(" \
  "FAIL revert 20261002000000"

# **8.9 D14 PR B: portable-lighting overrides (plan W30, W24).** One plant per
# claim the smoke's evidence prints. The function-body anchors sit in the only
# definition of their function (anchor_liveness: LIVE); the constraint and the
# policy are not function bodies (NA). Since 20261028010000 (R6) no coach
# requests lighting: the request RPC is dropped, so its plant retired with it,
# and withdraw is replaced, so the withdraw plant is aimed at $M45, the live
# body.

plant "M19 the decide RPC stops checking the caller is an org admin" "$M19" \
  "    IF NOT FOUND OR NOT public.is_org_admin(v_row.organization_id) THEN
        RAISE EXCEPTION 'Access denied: only an organization admin decides a lighting override'" \
  "    IF NOT FOUND THEN
        RAISE EXCEPTION 'Access denied: only an organization admin decides a lighting override'" \
  "FAIL smoke 20261003000000"

plant "M19 the requester may approve their own request" "$M19" \
  "    IF v_uid IS NULL OR v_uid = v_row.requested_by THEN" \
  "    IF v_uid IS NULL THEN" \
  "FAIL smoke 20261003000000"

plant "M19 the exclusion constraint compares windows for equality, not overlap" "$M19" \
  "        EXCLUDE USING gist (practice_slot_id WITH =, \"window\" WITH &&)" \
  "        EXCLUDE USING gist (practice_slot_id WITH =, \"window\" WITH =)" \
  "FAIL smoke 20261003000000"

# W24: a withdraw that writes nothing leaves an approved row approved, and the
# reader of approved overrides then returns a window nobody has in force.
plant "M19 withdraw leaves the row as it was" "$M45" \
  "       SET status = 'withdrawn', withdrawn_by = v_uid, withdrawn_at = clock_timestamp()" \
  "       SET status = status" \
  "FAIL smoke 20261003000000"

plant "M19 the decide RPC stops auditing" "$M19" \
  "    PERFORM public.record_audit_event(
        v_row.organization_id,
        'practice_lighting_override.' || v_status," \
  "    PERFORM jsonb_build_array(
        v_row.organization_id,
        'practice_lighting_override.' || v_status," \
  "FAIL smoke 20261003000000"

plant "M19 the read policy lets every signed-in user read every override" "$M53" \
  "ALTER POLICY \"Practice lighting overrides: admins read\" ON public.practice_lighting_overrides
    USING (public.is_org_admin(organization_id));" \
  "ALTER POLICY \"Practice lighting overrides: admins read\" ON public.practice_lighting_overrides
    USING (true);" \
  "FAIL smoke 20261003000000"

plant "M19 a slot delete cascades to its lighting overrides" "$M19" \
  "    practice_slot_id uuid NOT NULL REFERENCES public.practice_slots(id)," \
  "    practice_slot_id uuid NOT NULL REFERENCES public.practice_slots(id) ON DELETE CASCADE," \
  "FAIL smoke 20261003000000"

# Its revert destroys every override, so the warning is the claim. The seed
# plants 3 rows across 2 slots; counting non-distinct slots prints 3.
plant "R19 the lighting override warning stops counting slots distinctly" "$R19" \
  "    SELECT count(*), count(DISTINCT practice_slot_id), count(*) FILTER (WHERE status = 'approved')" \
  "    SELECT count(*), count(practice_slot_id), count(*) FILTER (WHERE status = 'approved')" \
  "revert 20261003000000: planted 3 lighting override rows across 2 slots, 1 approved, and the revert did not warn with those figures"

# **8.6 3b PR 11b: enacting one recommendation (plan §6, the 11b
# witnesses).** One plant per claim the smoke's evidence prints. (Re-aimed at
# $M23 by 3b PR 11d-2, which replaces enact_practice_recommendation whole:
# 20261004000000's body is superseded and a plant there is dead. Every anchor
# sits in the only live definition, anchor_liveness: LIVE. The retirement
# arm is that body unchanged but for the Q10 lock, so each 11b plant still
# reaches the claim it was written for.)
plant "M20 the enact wrapper stops checking the caller is an org admin" "$M23" \
  "    IF auth.uid() IS NULL OR v_org_id IS NULL OR NOT public.is_org_admin(v_org_id) THEN" \
  "    IF auth.uid() IS NULL OR v_org_id IS NULL THEN" \
  "smoke 20261004000000"

# Plant A (witness 24): drop step 2a, so the wrapper believes the record's
# claimed date instead of reading fields.effective_to.
plant "M20 Plant A: the enact wrapper drops the commit gate (step 2a)" "$M23" \
  "        SELECT f.effective_to INTO v_stored
          FROM public.fields f
         WHERE f.id = v_field
           AND f.organization_id = v_org_id;
        IF v_stored IS NULL THEN
            RAISE EXCEPTION 'retirement of field % is not committed: no effective_to is stored; save the retirement first', v_field
                USING ERRCODE = '22023';
        END IF;
        IF v_stored <> v_loss_from - 1 THEN
            RAISE EXCEPTION 'retirement of field % is committed with a different date: % stored, % expected (the day before %)', v_field, v_stored, v_loss_from - 1, v_loss_from
                USING ERRCODE = '22023';
        END IF;" \
  "        v_stored := (enact->'cause'->>'stored_effective_to')::date;" \
  "smoke 20261004000000"

plant "M20 the enact wrapper accepts a NULL base_fingerprint" "$M23" \
  "    IF base_fingerprint IS NULL THEN
        RAISE EXCEPTION 'an enact is never blind" \
  "    IF false THEN
        RAISE EXCEPTION 'an enact is never blind" \
  "smoke 20261004000000"

plant "M20 the enact wrapper drops the only-S check" "$M23" \
  "     WHERE t.id IS DISTINCT FROM v_series::text;" \
  "     WHERE false;" \
  "smoke 20261004000000"

plant "M20 the enact wrapper stops checking the other rows are unchanged" "$M23" \
  "              AND pa.source::text IS NOT DISTINCT FROM b.value->>'source'" \
  "              AND true" \
  "smoke 20261004000000"

# The review's cross-season case: a new-row check scoped to the season misses
# a row the org-scoped writer inserts for another season's team.
plant "M20 the enact new-row check looks at the season only" "$M23" \
  "     WHERE pa.organization_id = v_org_id
       AND NOT (pa.id = ANY (v_before));" \
  "     WHERE pa.organization_id = v_org_id
       AND pa.team_id IN (SELECT t.id FROM public.teams t JOIN public.divisions d ON d.id = t.division_id
                           WHERE d.season_settings_id = v_season_id)
       AND NOT (pa.id = ANY (v_before));" \
  "smoke 20261004000000"

plant "M20 the enact wrapper accepts new rows its record does not declare" "$M23" \
  "    IF v_new_undeclared > 0 THEN" \
  "    IF false THEN" \
  "smoke 20261004000000"

plant "M20 the enact wrapper accepts a new row not marked recommendation" "$M23" \
  "count(*) FILTER (WHERE pa.team_id <> v_team OR pa.assigned_via <> 'recommendation')" \
  "count(*) FILTER (WHERE pa.team_id <> v_team)" \
  "smoke 20261004000000"

# Witness 5's SQL arm: the wrapper hands the writer no base, so a stale one
# is never compared (the "retry without base_fingerprint" defect).
plant "M20 the enact wrapper passes the writer no base_fingerprint" "$M23" \
  "v_run_data, assignments, false, unlock, closes, exceptions, '[]'::jsonb, base_fingerprint);" \
  "v_run_data, assignments, false, unlock, closes, exceptions, '[]'::jsonb, NULL);" \
  "smoke 20261004000000"

# Witness 14: an audit that can fail without failing the enact is not atomic
# with it (the "audit after the RPC" defect, inside the database).
plant "M20 the enact audit failure is swallowed" "$M23" \
  "    PERFORM public.record_audit_event(
        v_org_id,
        'practice.recommendation_enacted',
        'practice_assignment',
        v_series,
        v_meta
    );" \
  "    BEGIN
    PERFORM public.record_audit_event(
        v_org_id,
        'practice.recommendation_enacted',
        'practice_assignment',
        v_series,
        v_meta
    );
    EXCEPTION WHEN OTHERS THEN NULL;
    END;" \
  "smoke 20261004000000"

plant "M20 the enact audit leaves result_fingerprint unfilled" "$M23" \
  "    v_meta := v_meta || jsonb_build_object('result_fingerprint', v_result->'fingerprint');" \
  "    v_meta := v_meta || jsonb_build_object('result_fingerprint', NULL);" \
  "smoke 20261004000000"

plant "M20 the enact wrapper drops the idempotency lookup" "$M23" \
  "                  AND al.metadata->>'enact_key' = v_key::text) THEN" \
  "                  AND al.metadata->>'enact_key' = v_key::text AND false) THEN" \
  "smoke 20261004000000"

plant "R20 the revert does not drop the enact wrapper" "$R20" \
  "DROP FUNCTION IF EXISTS public.enact_practice_recommendation(jsonb, jsonb, jsonb, jsonb, jsonb, text, jsonb);" \
  "DROP FUNCTION IF EXISTS public.enact_practice_recommendation(jsonb);" \
  "FAIL revert 20261004000000"

# **8.6 3b PR 12d: RSVP follows the applied practice calendar (plan W14, W15,
# Q4).** The four M21 plants of the RSVP rule went with the function: since
# 20261022030000 (R2) dropped upsert_team_event_rsvp and event_rsvps, the head
# build the smokes run on has no RSVP to plant in, and the smoke checks that
# neither came back. W15's plant and the revert claim still hold.
# W15's plan plant: the select policy tightened to admins, so a non-admin member reads
# no exception (and the portal would show the series as if nothing changed).
plant "M15 the practice_exceptions select policy admits every signed-in user" "$M15" \
  "    ON public.practice_exceptions FOR SELECT TO authenticated
    USING (public.is_org_member(organization_id));" \
  "    ON public.practice_exceptions FOR SELECT TO authenticated
    USING (true);" \
  "FAIL smoke 20261005000000"

plant "R21 the revert leaves the 12d body in place" "$R21" \
  "CREATE OR REPLACE FUNCTION public.upsert_team_event_rsvp(" \
  "CREATE OR REPLACE FUNCTION public.upsert_team_event_rsvp_unused(" \
  "FAIL revert 20261005000000"

# **Heat forecast: org heat settings.** One plant per claim the smoke's
# evidence prints. The RPC anchors sit in the only definition of
# admin_set_org_heat_settings; the CHECKs and the policy are table DDL. The
# RPC guards and the CHECKs are planted separately because each is the only
# thing standing between its own write path -- the RPC, or a write that
# bypasses it -- and a bad value.
plant "M22 the heat settings RPC stops checking the caller is an org admin" "$M22" \
  "    IF NOT public.is_org_admin(p_organization_id) THEN" \
  "    IF false THEN" \
  "FAIL smoke 20261006000000"

plant "M22 the heat settings RPC stops refusing an out-of-range category" "$M22" \
  "    IF p_threshold_category IS NULL OR p_threshold_category NOT BETWEEN 1 AND 3 THEN" \
  "    IF p_threshold_category IS NULL THEN" \
  "FAIL smoke 20261006000000"

plant "M22 the heat settings RPC accepts an http link" "$M22" \
  "        IF char_length(v_url) > 500 OR v_url !~ '^https://" \
  "        IF char_length(v_url) > 500 OR v_url !~ '^https?://" \
  "FAIL smoke 20261006000000"

plant "M22 the heat settings RPC accepts more than 10 links" "$M22" \
  "    IF jsonb_array_length(p_guidance_links) > 10 THEN" \
  "    IF jsonb_array_length(p_guidance_links) > 1000 THEN" \
  "FAIL smoke 20261006000000"

plant "M22 the category CHECK is dropped" "$M22" \
  "        CHECK (threshold_category BETWEEN 1 AND 3)," \
  "        CHECK (true)," \
  "FAIL smoke 20261006000000"

plant "M22 the heat settings RPC stops auditing" "$M22" \
  "    PERFORM public.record_audit_event(
        p_organization_id,
        'settings.heat_updated'," \
  "    PERFORM jsonb_build_array(
        p_organization_id,
        'settings.heat_updated'," \
  "FAIL smoke 20261006000000"

plant "M22 the read policy lets every member read every organisation's settings" "$M22" \
  "    USING (public.is_org_member(organization_id));" \
  "    USING (auth.uid() IS NOT NULL);" \
  "FAIL smoke 20261006000000"

# Its revert destroys every organisation's settings, so the warning is the
# claim. The seed plants 3 rows, 2 with links, 3 links in all.
plant "R22 the heat settings warning counts every row as having links" "$R22" \
  "           count(*) FILTER (WHERE jsonb_array_length(guidance_links) > 0)," \
  "           count(*)," \
  "revert 20261006000000: planted 3 organisations' heat settings (2 with links, 3 links) and the revert did not warn with those figures"

# **8.6 3b PR 11d-2: the enact wrapper's blackout arm (plan §5, B8-B11, and
# the Q10 retirement lock).** One plant per claim the 20261007000000 smoke's
# evidence prints, and one for the revert. Every M23 anchor sits in the only
# live definition of its function (anchor_liveness: LIVE).
# B8 Plant A: drop the blackout gate, so the record's claim is believed.
plant "M23 Plant A: the blackout enact drops its commit gate (step 2a)" "$M23" \
  "        IF v_bo_stored IS DISTINCT FROM enact->'cause'->'stored'
           OR v_bo_loss IS DISTINCT FROM (enact->'cause'->'loss') - 'surface_ids' THEN" \
  "        IF false THEN" \
  "smoke 20261007000000"

# The lock helper's answer is the only "not saved" producer for a blackout.
plant "M23 the wrapper ignores the lock helper's answer" "$M23" \
  "    IF NOT public.enact_lock_cause_row(v_org_id, v_kind, v_field) THEN" \
  "    IF NOT public.enact_lock_cause_row(v_org_id, v_kind, v_field) AND false THEN" \
  "smoke 20261007000000"

# The review's window case: the record consistent with itself, outside the blackout.
plant "M23 the blackout enact accepts a window outside the blackout" "$M23" \
  "            OR NOT (v_window <@ (v_bo_range * v_s_range))) THEN" \
  "            OR false) THEN" \
  "smoke 20261007000000"

plant "M23 the blackout enact accepts a series off the blackout's ground" "$M23" \
  "            OR NOT (v_s_field::text = ANY (v_bo_surfaces))" \
  "            OR false" \
  "smoke 20261007000000"

# B8 Plant B, the SQL arm: the stored row compared to the record's own claim.
plant "M23 the blackout gate compares the record's stored row to itself" "$M23" \
  "        IF v_bo_stored IS DISTINCT FROM enact->'cause'->'stored'" \
  "        IF enact->'cause'->'stored' IS DISTINCT FROM enact->'cause'->'stored'" \
  "smoke 20261007000000"

# B9's plan plant: accept more than one recorded exception.
plant "M23 the blackout enact accepts exceptions_recorded >= 1" "$M23" \
  "       OR (v_kind = 'blackout'
           AND (v_new_count <> 0 OR jsonb_array_length(v_result->'exceptions_recorded') <> 1)) THEN" \
  "       OR (v_kind = 'blackout'
           AND (v_new_count <> 0 OR jsonb_array_length(v_result->'exceptions_recorded') < 1)) THEN" \
  "smoke 20261007000000"

plant "M23 the blackout enact stops checking S itself is unchanged" "$M23" \
  "     WHERE ((b.value->>'id')::uuid <> v_series OR v_kind = 'blackout')" \
  "     WHERE ((b.value->>'id')::uuid <> v_series)" \
  "smoke 20261007000000"

plant "M23 the blackout enact accepts an unlock of S" "$M23" \
  "            OR jsonb_array_length(COALESCE(v_result->'unlocked', '[]'::jsonb)) <> 0" \
  "            OR false" \
  "smoke 20261007000000"

plant "M23 the blackout enact accepts an exception of another window" "$M23" \
  "           OR (v_exc->>'window')::daterange IS DISTINCT FROM v_window" \
  "           OR false" \
  "smoke 20261007000000"

# B10: the audit failure swallowed (the 11b plant above also turns this red;
# this one is aimed at the blackout arm's own audit path only).
plant "M23 the blackout enact audit is skipped" "$M23" \
  "        v_meta := jsonb_set(enact, '{cause,stored}', v_bo_stored);" \
  "        v_meta := jsonb_set(enact, '{cause,stored}', v_bo_stored);
        RETURN v_result || jsonb_build_object('enact_audited', true, 'idempotent', false);" \
  "smoke 20261007000000"

plant "M23 the blackout enact audits the record's stored claim, not the row read" "$M23" \
  "        v_meta := jsonb_set(enact, '{cause,stored}', v_bo_stored);" \
  "        v_meta := jsonb_set(enact, '{cause,stored}', jsonb_build_object('claimed', true));" \
  "smoke 20261007000000"

# B11's plan plant: drop FOR SHARE, so an edit commits mid-enact.
plant "M23 the blackout row is not locked FOR SHARE" "$M23" \
  "           AND fb.organization_id = p_organization_id
           FOR SHARE;" \
  "           AND fb.organization_id = p_organization_id;" \
  "smoke 20261007000000"

# Q10's declared departure from 11b, the retirement arm.
plant "M23 the retired field is not locked FOR SHARE" "$M23" \
  "           AND f.organization_id = p_organization_id
           FOR SHARE;" \
  "           AND f.organization_id = p_organization_id;" \
  "smoke 20261007000000"

plant "R23 the revert leaves the lock helper in place" "$R23" \
  "DROP FUNCTION IF EXISTS public.enact_lock_cause_row(uuid, text, uuid);" \
  "DROP FUNCTION IF EXISTS public.enact_lock_cause_row(uuid);" \
  "revert 20261007000000"

# Wave 2: the import.started audit keeps no file name. The smoke RAISEs on a
# row that still stores one; the revert's md5 claim on a body that drifted.
plant "M26 create_import_job still audits the file name" "$M80" \
  "jsonb_build_object('import_type',v_import_type,'job_type',v_job_type,'status','importing')" \
  "jsonb_build_object('import_type',v_import_type,'job_type',v_job_type,'file_name',v_file_name,'status','importing')" \
  "smoke 20261018050000"

plant "R26 the revert restores a drifted create_import_job body" "$R26" \
  "    RETURN v_job;
END;" \
  "    RETURN v_job; -- drifted
END;" \
  "revert 20261018050000"

# 20261018060000: the drift reconcile. The witness first: production's delete,
# put back into the RPC that replaced its trigger.
plant "M25 admin_update_field deletes the sub-surfaces when halves go off" "$M25" \
  "    -- Halves on: sub-surfaces A and B exist (a retired one stays retired)." \
  "    IF NOT v_field.supports_halves THEN
        DELETE FROM public.field_subunits WHERE field_id = v_field.id;
    END IF;
    -- Halves on: sub-surfaces A and B exist (a retired one stays retired)." \
  "smoke 20261018060000"

plant "M25 admin_create_field stops creating sub-surfaces" "$M25" \
  "    -- Halves on: sub-surfaces A and B exist. Insert-only; never deletes.
    IF v_field.supports_halves THEN" \
  "    -- Halves on: sub-surfaces A and B exist. Insert-only; never deletes.
    IF false THEN" \
  "smoke 20261018060000"

plant "M25 the orphan set_updated_at is kept" "$M25" \
  "DROP FUNCTION IF EXISTS public.set_updated_at();" \
  "SELECT 1;" \
  "smoke 20261018060000"

plant "M25 the migration creates a second persist_evaluation_run overload" "$M25" \
  "DROP FUNCTION IF EXISTS public.persist_evaluation_run(jsonb, jsonb[], jsonb[]);" \
  "CREATE FUNCTION public.persist_evaluation_run(p_run_data jsonb, p_findings jsonb[], p_metrics jsonb[] DEFAULT '{}')
RETURNS uuid LANGUAGE sql SET search_path = public AS 'SELECT NULL::uuid';" \
  "smoke 20261018060000"

plant "CS a migration adds a function the snapshot does not list" "$M25" \
  "COMMIT;" \
  "CREATE FUNCTION public.catalog_snapshot_plant() RETURNS integer LANGUAGE sql SET search_path = public AS 'SELECT 1';
COMMIT;" \
  "catalog snapshot"

# The views section: a migration that adds a view the snapshot does not list.
# The drift it exists for ran the other way (production lacked two views a
# fresh build had), which diff() names the same way; tests/dbharnessCatalogSnapshot.test.js
# pins both directions without a database.
plant "CS a migration adds a view the snapshot does not list" "$M40" \
  "COMMIT;" \
  "CREATE VIEW public.catalog_snapshot_view_plant WITH (security_invoker = true) AS SELECT 1 AS x;
COMMIT;" \
  "catalog snapshot"

plant "R25 the revert leaves trigger_manage_field_subunits out" "$R25" \
  "CREATE TRIGGER trigger_manage_field_subunits AFTER INSERT OR UPDATE OF supports_halves ON public.fields
    FOR EACH ROW EXECUTE FUNCTION public.handle_field_subunits();" \
  "" \
  "revert 20261018060000"

plant "R25 the revert lets anon run the restored overload" "$R25" \
  "REVOKE ALL ON FUNCTION public.persist_evaluation_run(jsonb, jsonb[], jsonb[]) FROM PUBLIC, anon;" \
  "GRANT EXECUTE ON FUNCTION public.persist_evaluation_run(jsonb, jsonb[], jsonb[]) TO anon;" \
  "revert 20261018060000"

# Wave 2: the save audit in the save's transaction (plan section 5, P1-P3, P6).
# The smoke RAISEs on each; the revert claim on a body that drifted.
plant "M27 P1 the team save writes no audit row" "$M27" \
  "        PERFORM public.record_audit_event(
            v_org_id, 'team.saved'," \
  "        PERFORM jsonb_build_array(
            v_org_id, 'team.saved'," \
  "smoke 20261018070000"

plant "M27 P2 the game save swallows a failed audit write" "$M71" \
  "                    ELSE jsonb_build_object('unscheduled_count', v_tbd_games) END);
    EXCEPTION WHEN OTHERS THEN
        RAISE EXCEPTION 'audit write failed, nothing was saved: %', SQLERRM
            USING ERRCODE = 'SLA01', DETAIL = SQLSTATE;" \
  "                    ELSE jsonb_build_object('unscheduled_count', v_tbd_games) END);
    EXCEPTION WHEN OTHERS THEN
        NULL;" \
  "smoke 20261018070000"

plant "M27 P3 the team save drops the no-actor guard" "$M27" \
  "        RAISE EXCEPTION 'persist_team_schedule needs a signed-in caller to audit the save'
            USING ERRCODE = '42501';" \
  "        NULL;" \
  "smoke 20261018070000"

plant "M27 P6 the game save admits any signed-in user" "$M71" \
  "        RAISE EXCEPTION 'organization_id or season_settings_id is required'
            USING ERRCODE = '23502';
    END IF;

    IF NOT public.is_org_admin(v_org_id) THEN" \
  "        RAISE EXCEPTION 'organization_id or season_settings_id is required'
            USING ERRCODE = '23502';
    END IF;

    IF false THEN" \
  "smoke 20261018070000"

plant "R27 the revert restores a drifted persist_game_schedule body" "$R27" \
  "        updated_at = timezone('utc', now());

    RETURN v_persisted_run_id;
END;
\$\$;

DO" \
  "        updated_at = timezone('utc', now());

    RETURN v_persisted_run_id; -- drifted
END;
\$\$;

DO" \
  "revert 20261018070000"

# B2 (DS-5): the registration throttle. Its smoke plants went with the
# function: since 20261022020000 (R1) dropped submit_registration and the
# registrations table, the head build the smokes run on has no throttle to
# plant in, and the smoke checks that nothing of it came back. The revert
# claims still hold: each revert is checked on a build up to its own migration.
plant "R28 the revert leaves a split registrations policy behind" "$R28" \
  "DROP POLICY IF EXISTS \"registrations_admin_update\" ON public.registrations;
" \
  "" \
  "revert 20261019010000"

plant "R28 the revert restores a drifted submit_registration body" "$R28" \
  "          USING ERRCODE = '23505';
END;" \
  "          USING ERRCODE = '23505'; -- drifted
END;" \
  "revert 20261019010000"

# The evaluation-run idempotency key. The smoke RAISEs on each; the revert
# claim on a body that drifted and on a key left behind.
plant "M29 a replay writes its findings and metrics again" "$M29" \
  "    IF v_run_id IS NULL THEN
      RAISE EXCEPTION 'evaluation run for idempotency key % conflicted but cannot be read', v_key;
    END IF;
    RETURN v_run_id;
  END IF;" \
  "    IF v_run_id IS NULL THEN
      RAISE EXCEPTION 'evaluation run for idempotency key % conflicted but cannot be read', v_key;
    END IF;
  END IF;" \
  "smoke 20261020010000"

plant "M29 the key is read but never stored" "$M29" \
  "    NOW(),
    v_key
  )" \
  "    NOW(),
    NULL
  )" \
  "smoke 20261020010000"

plant "R29 the revert leaves the idempotency column behind" "$R29" \
  "ALTER TABLE public.evaluation_runs DROP COLUMN IF EXISTS idempotency_key;
" \
  "" \
  "revert 20261020010000"

plant "R29 the revert restores a drifted persist_evaluation_run body" "$R29" \
  "  RETURN v_run_id;
END;
\$function\$;" \
  "  RETURN v_run_id; -- drifted
END;
\$function\$;" \
  "revert 20261020010000"

# No medical data. The smoke RAISEs on each; the revert claim on a column left
# out and on a body that drifted.
# Re-aimed at 20261022010000, whose finalize_import_job replaces this file's,
# again at 20261022020000, which replaces that one, again at 20261025010000,
# and again at 20261026010000 ($M43), the live body: the staged payload stored
# whole as custom_attributes again.
plant "M30 finalize stores a staged medical key in custom_attributes" "$REGISTRATION_FINALIZER" \
  "            public.import_declared_attributes(v_declared, sp.normalized_payload)
                AS custom_attributes" \
  "            sp.normalized_payload AS custom_attributes" \
  "smoke 20261020020000"

plant "M30 emergency_contacts is left behind" "$M30" \
  "    DROP COLUMN medical_info,
    DROP COLUMN emergency_contacts;" \
  "    DROP COLUMN medical_info;" \
  "smoke 20261020020000"

plant "R30 the revert leaves emergency_contacts out" "$R30" \
  "    ADD COLUMN IF NOT EXISTS medical_info jsonb DEFAULT '{}'::jsonb,
    ADD COLUMN IF NOT EXISTS emergency_contacts jsonb DEFAULT '[]'::jsonb;" \
  "    ADD COLUMN IF NOT EXISTS medical_info jsonb DEFAULT '{}'::jsonb;" \
  "revert 20261020020000"

plant "R30 the revert restores a drifted finalize_import_job body" "$R30" \
  "    RETURN v_result;
END;
\$\$;" \
  "    RETURN v_result; -- drifted
END;
\$\$;" \
  "revert 20261020020000"

# Staff are admins. The smoke RAISEs on each; the revert claim on a policy left
# naming staff and on a body that drifted.
# Aimed at $M48 (D3), which replaces is_org_admin with the expiry join.
plant "M31 is_org_admin still refuses staff" "$M48" \
  "          AND role IN ('admin', 'tenant_admin', 'staff')
          AND (o.demo_expires_at IS NULL OR o.demo_expires_at > now())" \
  "          AND role IN ('admin', 'tenant_admin')
          AND (o.demo_expires_at IS NULL OR o.demo_expires_at > now())" \
  "smoke 20261020030000"

# Aimed at $M41: 20261024010000 replaces admin_change_member_role (R3: no
# parent or player), so its guard is the live one.

plant "M31 a policy still names admin without staff" "$M31" \
  "              AND om.organization_id = audit_log.organization_id
              AND om.role IN ('admin', 'staff')" \
  "              AND om.organization_id = audit_log.organization_id
              AND om.role = 'admin'" \
  "smoke 20261020030000"

plant "R31 the revert leaves the audit_log policy naming staff" "$R31" \
  "              AND om.organization_id = audit_log.organization_id
              AND om.role = 'admin'" \
  "              AND om.organization_id = audit_log.organization_id
              AND om.role IN ('admin', 'staff')" \
  "revert 20261020030000"

plant "R31 the revert restores a drifted is_org_admin body" "$R31" \
  "          AND role IN ('admin', 'tenant_admin')
    );" \
  "          AND role IN ('admin', 'tenant_admin') -- drifted
    );" \
  "revert 20261020030000"

# Identity guards. The smoke RAISEs on each; the revert claim on the function
# left behind and on the grant not restored.

plant "M32 profiles role stays self-editable" "$M32" \
  "REVOKE UPDATE ON public.profiles FROM anon, authenticated;" \
  "REVOKE UPDATE ON public.profiles FROM anon;" \
  "smoke 20261020040000"

plant "R32 the revert leaves link_my_coach_record" "$R32" \
  "DROP FUNCTION IF EXISTS public.link_my_coach_record();" \
  "" \
  "revert 20261020040000"

plant "R32 the revert does not restore the profiles grant" "$R32" \
  "GRANT UPDATE ON public.profiles TO anon, authenticated;" \
  "GRANT UPDATE ON public.profiles TO anon;" \
  "revert 20261020040000"

# Server-side reads. The smoke RAISEs on each; the revert claim on a function
# or column left behind. Since 20261024010000 (R3) there is no guardian: the
# six guardian plants (teammate contacts, the sharing setting, the unshared
# card on a guardian contact, the unverified link, the card helper's grant and
# the sign-in email change) went with get_team_roster's guardian arm,
# guardian_contacts_view and link_my_guardian_records, and the roster plant is
# aimed at the live get_team_roster, $M42 since 20261025010000 (R4). R4 also
# dropped get_coach_directory and the coach_directory setting, so the
# directory plant ("the directory ignores its setting") retired with them.

plant "M33 anyone signed in reads the roster" "$M53" \
  "    IF v_org IS NULL OR NOT public.is_org_admin(v_org) THEN
        RAISE EXCEPTION 'not permitted to read this team''s roster' USING ERRCODE = '42501';" \
  "    IF v_org IS NULL THEN
        RAISE EXCEPTION 'not permitted to read this team''s roster' USING ERRCODE = '42501';" \
  "smoke 20261021010000"

plant "R33 the revert leaves get_team_roster" "$R33" \
  "DROP FUNCTION IF EXISTS public.get_team_roster(uuid);" \
  "" \
  "revert 20261021010000"

plant "R33 the revert leaves the contact card columns" "$R33" \
  "    DROP COLUMN IF EXISTS contact_phone," \
  "" \
  "revert 20261021010000"

# Restricted reads. The smoke RAISEs on each; the revert claim on a policy,
# column or body left different. Since 20261024010000 (R3) replaced the
# players and team_players read policies and dropped profile_players, the
# three guardian plants (a teammate read, a removed guardian's child and own
# links) went with them, and the calendar token plant is aimed at $M41's
# ALTER POLICY, the live expression.

plant "M34 a leftover read policy passes the end-state check" "$M34" \
  "DO \$\$
DECLARE
    v_extra text;" \
  "CREATE POLICY planted_leftover_read ON public.players FOR SELECT TO authenticated USING (true);
DO \$\$
DECLARE
    v_extra text;" \
  "applying 20261021020000_restrict_people_reads.sql"

plant "M34 the reconcile leaves a re-added member-wide coaches read" "$M53" \
  "           AND policyname = 'Coaches: members access'
    LOOP" \
  "           AND policyname = 'Coaches: members access' AND false
    LOOP" \
  "smoke 20261021020000"

plant "M34 the reconcile accepts a second coaches read" "$M53" \
  "           AND permissive = 'PERMISSIVE' AND cmd IN ('SELECT', 'ALL')
           AND policyname <> 'coaches_select_admin'" \
  "           AND permissive = 'PERMISSIVE' AND cmd IN ('SELECT', 'ALL')
           AND false" \
  "smoke 20261021020000"

plant "M34 a new team gets no calendar token" "$M34" \
  "    INSERT INTO public.team_calendar_tokens (team_id) VALUES (NEW.id)
    ON CONFLICT (team_id) DO NOTHING;" \
  "    PERFORM NEW.id;" \
  "smoke 20261021020000"

plant "M34 anyone signed in rotates a token" "$M53" \
  "    IF v_org_id IS NULL OR NOT public.is_org_admin(v_org_id) THEN
        RETURN json_build_object('status', 'error', 'message', 'Access denied');" \
  "    IF v_org_id IS NULL THEN
        RETURN json_build_object('status', 'error', 'message', 'Access denied');" \
  "smoke 20261021020000"

# "M34 any coach scores any game" retired with the coach arm it mutated:
# 20261028010000 (R6, $M45) makes score entry an admin's; its plants are below.

plant "M34 the reconcile spec keeps the member-wide coaches read" "$M53" \
  "            ('coaches', 'coaches_select_admin', 'SELECT', 'authenticated',
             'public.is_org_admin(organization_id)', NULL)," \
  "            ('coaches', 'Coaches: members access', 'SELECT', 'authenticated',
             'is_org_member(organization_id)', NULL)," \
  "smoke 20261021020000"

plant "R34 the revert leaves players restricted" "$R34" \
  "CREATE POLICY players_select_member ON public.players
    FOR SELECT TO authenticated USING (public.is_org_member(organization_id));" \
  "" \
  "revert 20261021020000"

plant "R34 the revert leaves the token table" "$R34" \
  "DROP TABLE IF EXISTS public.team_calendar_tokens;" \
  "" \
  "revert 20261021020000"

plant "R34 the revert restores a drifted rotate body" "$R34" \
  "  v_new_token := gen_random_uuid();

  update teams" \
  "  v_new_token := gen_random_uuid(); -- drifted

  update teams" \
  "revert 20261021020000"

# **admin_delete_team takes its exceptions, RSVPs and players' team ids with it
# (20261021030000).** One plant per claim the smoke prints. 20261022030000
# (R2) replaces admin_delete_team without RSVPs, so the plants on the delete are
# aimed at that copy ($M39), the live definition until 20261108020000 (Phase D, E) replaced it
# again to count the TIME TBD rows its cascade takes, then 20261112010000 ($M61) to count the practice preference rules,
# and 20261119010000 ($M68) to refuse a Published game, then 20261120010000 ($M69) to ask the held predicate, since when they
# are aimed at $M69; the three RSVP plants (the
# opponent's game RSVP, a practice RSVP sharing a game id, the RSVP writer's
# game lock) went with the RSVP function and table.
plant "M35 the delete withdraws nothing" "$LEGACY_GAMES_RETIRE" \
  "                                         WHERE pa.team_id = p_team_id))
           AND pe.withdrawn_at IS NULL
        RETURNING pe.*" \
  "                                         WHERE pa.team_id = p_team_id))
           AND false
        RETURNING pe.*" \
  "smoke 20261021030000"

plant "M35 the delete archives nothing onto the run" "$LEGACY_GAMES_RETIRE" \
  "     WHERE sr.id IN (SELECT (e.value->>'run_id')::uuid FROM jsonb_array_elements(v_archived) e" \
  "     WHERE false AND sr.id IN (SELECT (e.value->>'run_id')::uuid FROM jsonb_array_elements(v_archived) e" \
  "smoke 20261021030000"

plant "M35 the delete audits no series" "$LEGACY_GAMES_RETIRE" \
  "            'practice.cancelled',
            'practice_assignments',
            v_pa.id," \
  "            'practice.cancelled_unaudited',
            'practice_assignments',
            v_pa.id," \
  "smoke 20261021030000"

plant "M35 the delete leaves players.team_id" "$LEGACY_GAMES_RETIRE" \
  "    UPDATE public.players SET team_id = NULL WHERE id = ANY (v_player_ids);" \
  "    PERFORM 1;" \
  "smoke 20261021030000"

plant "M35 team.deleted records no counts" "$LEGACY_GAMES_RETIRE" \
  "            || v_counts
" \
  "            || '{}'::jsonb
" \
  "smoke 20261021030000"

plant "M35 the delete lets a coach through" "$LEGACY_GAMES_RETIRE" \
  "    IF NOT public.is_org_admin(v_team.organization_id) THEN
        -- Production's own text" \
  "    IF false THEN
        -- Production's own text" \
  "smoke 20261021030000"

plant "R35 the revert leaves the new admin_delete_team" "$R35" \
  "CREATE OR REPLACE FUNCTION public.admin_delete_team(p_team_id uuid)" \
  "CREATE OR REPLACE FUNCTION public.admin_delete_team_unused(p_team_id uuid)" \
  "FAIL revert 20261021030000"

plant "R35 the revert leaves the locking RSVP writer" "$R35" \
  "CREATE OR REPLACE FUNCTION public.upsert_team_event_rsvp(" \
  "CREATE OR REPLACE FUNCTION public.upsert_team_event_rsvp_unused(" \
  "FAIL revert 20261021030000"
# **The UTC now idiom (20261021040000).** One plant per claim the smoke prints,
# two for the revert.
plant "M36 a function using the idiom is left unpinned" "$M36" \
  "ALTER FUNCTION public.trigger_set_timestamp() SET timezone = 'UTC';" \
  "-- trigger_set_timestamp left unpinned" \
  "smoke 20261021040000"

plant "M36 a column default keeps the idiom" "$M36" \
  "ALTER TABLE public.organizations ALTER COLUMN created_at SET DEFAULT now();" \
  "-- organizations.created_at left on the idiom" \
  "smoke 20261021040000"

plant "M36 the stale-job argument default keeps the idiom" "$M36" \
  "p_stale_before timestamp with time zone DEFAULT (now() - '00:05:00'::interval))" \
  "p_stale_before timestamp with time zone DEFAULT (timezone('utc'::text, now()) - '00:05:00'::interval))" \
  "smoke 20261021040000"

plant "M36 fail_stale_import_jobs is left unpinned" "$M36" \
  "ALTER FUNCTION public.fail_stale_import_jobs(uuid,timestamp with time zone) SET timezone = 'UTC';" \
  "-- fail_stale_import_jobs left unpinned" \
  "smoke 20261021040000"

plant "R36 the revert leaves the functions pinned" "$R36" \
  "ALTER FUNCTION public.trigger_set_timestamp() RESET timezone;" \
  "-- trigger_set_timestamp left pinned" \
  "FAIL revert 20261021040000"

plant "R36 the revert leaves the column defaults on now()" "$R36" \
  "ALTER TABLE public.organizations ALTER COLUMN created_at SET DEFAULT timezone('utc'::text, now());" \
  "-- organizations.created_at left on now()" \
  "FAIL revert 20261021040000"

# R0: the import allowlist. The smoke RAISEs on each; the revert claim on a
# body that drifted and on a new function left behind. The purge plants are
# aimed at $M42, whose minimise_import_people_data (R4: no player contact
# columns) replaces this file's.
plant "M37 the coach finalizer stores the payload minus a denylist again" "$M59" \
  "        v_custom_attributes := public.import_declared_attributes(v_declared, v_row.normalized_payload);" \
  "        v_custom_attributes := v_row.normalized_payload - 'full_name' - 'email';" \
  "smoke 20261022010000"

plant "M37 the coach finalizer keeps a phone in contact_info" "$M59" \
  "                contact_info = (COALESCE(v_existing.contact_info, '{}'::jsonb) - 'phone') || v_contact_info," \
  "                contact_info = COALESCE(v_existing.contact_info, '{}'::jsonb) || v_contact_info," \
  "smoke 20261022010000"

plant "M37 the purge keeps a completed job's staged rows" "$M42" \
  "    DELETE FROM public.staging_import_rows sr
    USING public.import_jobs j
    WHERE j.id = sr.import_job_id
      AND sr.import_type = 'coaches'
      AND j.status = ANY (v_finished);" \
  "    DELETE FROM public.staging_import_rows sr
    USING public.import_jobs j
    WHERE j.id = sr.import_job_id
      AND sr.import_type = 'coaches'
      AND j.status = 'failed';" \
  "smoke 20261022010000"

plant "M37 the purge stops redacting a player patch" "$M42" \
  "                        WHEN (a.resource_type = 'players' OR a.action LIKE 'player.%')" \
  "                        WHEN (a.resource_type = 'nobody')" \
  "smoke 20261022010000"

plant "M37 the purge deletes a finished job's field rows too" "$M42" \
  "      AND sr.import_type = 'coaches'
      AND j.status = ANY (v_finished);" \
  "      AND j.status = ANY (v_finished);" \
  "smoke 20261022010000"

plant "M37 the coach retention ignores the job's state" "$M37" \
  "WHERE j.id = s.import_job_id AND s.import_type = 'coaches' AND j.status IN ('completed', 'completed_with_warnings', 'failed') AND s.created_at" \
  "WHERE j.id = s.import_job_id AND s.import_type = 'coaches' AND s.created_at" \
  "smoke 20261022010000"

plant "M37 the purge leaves an unfinished job's guardian columns" "$M42" \
  "        raw_payload = public.import_allowed_payload('coaches', d.coach, sr.raw_payload)," \
  "        raw_payload = sr.raw_payload," \
  "smoke 20261022010000"

plant "M37 the date check still reads the JSON text" "$M37" \
  "                        AND (v_val #>> '{}') ~ '^\\d{4}-\\d{2}-\\d{2}\$';" \
  "                        AND v_val::text ~ '^\\d{4}-\\d{2}-\\d{2}\$';" \
  "smoke 20261022010000"

plant "M37 the date check accepts a date not on the calendar" "$M37" \
  "                            v_date_ok := to_char((v_val #>> '{}')::date, 'YYYY-MM-DD') = (v_val #>> '{}');" \
  "                            v_date_ok := true;" \
  "smoke 20261022010000"

plant "M37 the audit purge redacts only the listed email keys" "$M42" \
  "                        WHEN ((strpos(lower(e.key), v_email_key) > 0" \
  "                        WHEN ((e.key IN ('matched_email', 'coach_email')" \
  "smoke 20261022010000"

plant "R37 the revert leaves import_declared_attributes" "$R37" \
  "DROP FUNCTION IF EXISTS public.import_declared_attributes(jsonb, jsonb);" \
  "-- import_declared_attributes left in place" \
  "FAIL revert 20261022010000"

plant "R37 the revert leaves the coach finalizer unpinned" "$R37" \
  "ALTER FUNCTION public.finalize_coach_import_job(uuid, jsonb) SET timezone = 'UTC';" \
  "-- finalize_coach_import_job left unpinned" \
  "FAIL revert 20261022010000"

plant "R37 the revert leaves the fixed date check" "$R37" \
  "                    IF jsonb_typeof(v_val) != 'string' OR NOT (v_val::text ~ '^\\d{4}-\\d{2}-\\d{2}') THEN" \
  "                    IF jsonb_typeof(v_val) != 'string' OR NOT ((v_val #>> '{}') ~ '^\\d{4}-\\d{2}-\\d{2}') THEN" \
  "FAIL revert 20261022010000"

plant "R37 the revert leaves the staging_players job filtered" "$R37" \
  "    \$\$ DELETE FROM public.staging_players WHERE created_at < now() - interval '30 days' \$\$" \
  "    \$\$ DELETE FROM public.staging_players WHERE created_at < now() - interval '31 days' \$\$" \
  "FAIL revert 20261022010000"

plant "R37 the revert restores a drifted finalize_coach_import_job body" "$R37" \
  "        'total_applied_rows', v_total_applied_count
    );" \
  "        'total_applied_rows', v_total_applied_count -- drifted
    );" \
  "FAIL revert 20261022010000"

# R1: no registration, compliance or payment flag. The smoke RAISEs on each;
# the revert claim on a grant left out, a policy left out and a body that
# drifted. The patch helper plants are aimed at $M43, whose
# sanitize_player_patch and apply_player_patch (R5: no birth date) replace
# this file's (and R4's).
plant "M38 the patch sanitizer still takes paid" "$M56" \
  "            WHEN 'willing_to_coach', 'play_up_requested' THEN" \
  "            WHEN 'paid', 'willing_to_coach', 'play_up_requested' THEN" \
  "smoke 20261022020000"

plant "M38 coach_update_player_compliance is left behind" "$M38" \
  "DROP FUNCTION public.coach_update_player_compliance(uuid, jsonb);
" \
  "" \
  "smoke 20261022020000"

plant "M38 apply_player_patch loses its UTC pin" "$M58" \
  "LANGUAGE plpgsql
SET search_path = public
SET timezone = 'UTC'
AS \$\$
DECLARE
    v_season uuid;
BEGIN" \
  "LANGUAGE plpgsql
SET search_path = public
AS \$\$
DECLARE
    v_season uuid;
BEGIN" \
  "smoke 20261022020000"

plant "R38 the revert leaves submit_registration closed to anon" "$R38" \
  "GRANT ALL ON FUNCTION public.submit_registration(p_organization_id uuid, p_form_id uuid, p_profile_id uuid, p_responses jsonb, p_player_id uuid, p_first_name text, p_last_name text) TO anon;
" \
  "" \
  "revert 20261022020000"

plant "R38 the revert leaves a registrations policy out" "$R38" \
  "CREATE POLICY registrations_admin_delete ON public.registrations FOR DELETE TO authenticated USING (public.is_org_admin(organization_id));
" \
  "" \
  "revert 20261022020000"

plant "R38 the revert restores a drifted apply_player_patch body" "$R38" \
  "    -- team_players is the relational source of truth for rosters (portals," \
  "    -- drifted
    -- team_players is the relational source of truth for rosters (portals," \
  "revert 20261022020000"

# R2: no RSVP, no team chat. The smoke RAISEs on each; the revert claim on a
# policy left out, a trigger left out and a body that drifted.
plant "M39 create_team_message is left behind" "$M39" \
  "DROP FUNCTION public.create_team_message(uuid, text);
" \
  "" \
  "smoke 20261022030000"

plant "M39 admin_delete_team still counts the RSVP table" "$LEGACY_GAMES_RETIRE" \
  "        'team_players_deleted',
            (SELECT count(*) FROM public.team_players WHERE team_id = p_team_id)," \
  "        'team_players_deleted',
            (SELECT count(*) FROM public.team_players WHERE team_id = p_team_id),
        'event_rsvps_deleted',
            (SELECT count(*) FROM public.event_rsvps WHERE team_id = p_team_id)," \
  "smoke 20261022030000"

plant "M39 the reconcile spec keeps the chat read policy" "$M53" \
  "            -- REMOVED (20261022030000): the team chat table and its read
            -- policy are dropped (R2); creating it here would fail." \
  "            ('team_messages', 'Team Messages: members access', 'SELECT', 'authenticated',
             'public.is_org_member(organization_id)', NULL)," \
  "smoke 20261022030000"

plant "R39 the revert leaves the chat read policy out" "$R39" \
  "CREATE POLICY \"Team Messages: members access\" ON public.team_messages FOR SELECT TO authenticated USING (public.is_org_member(organization_id));
" \
  "" \
  "revert 20261022030000"

# Not the function grants: since 20260614000000 the default privileges grant
# authenticated EXECUTE on any new function, so a GRANT left out of the revert
# changes nothing the fingerprint can see (measured 2026-10-23).
plant "R39 the revert leaves the RSVP trigger out" "$R39" \
  "CREATE TRIGGER event_rsvps_set_timestamp BEFORE UPDATE ON public.event_rsvps FOR EACH ROW EXECUTE FUNCTION public.trigger_set_timestamp();
" \
  "" \
  "revert 20261022030000"

plant "R39 the revert restores a drifted admin_delete_team body" "$R39" \
  "    -- 3. The team's games, held until commit, and every game RSVP to them." \
  "    -- drifted
    -- 3. The team's games, held until commit, and every game RSVP to them." \
  "revert 20261022030000"
# The reporting views restored. The smoke RAISEs on a view that is gone or
# reads past RLS; the revert claim on a revert that drops a view (production's
# literal earlier state) or restates one without security_invoker.
plant "M40 view_org_metrics is dropped again" "$M40" \
  "
COMMIT;" \
  "
DROP VIEW public.view_org_metrics;

COMMIT;" \
  "smoke 20261023010000"

plant "M40 view_league_standings loses security_invoker" "$M40" \
  "CREATE OR REPLACE VIEW public.view_league_standings
WITH (security_invoker = true)
AS" \
  "CREATE OR REPLACE VIEW public.view_league_standings
AS" \
  "smoke 20261023010000"

plant "M40 the standings view loses its division column" "$M40" \
  "COALESCE(SUM(gr.draw), 0) AS points,
    d.name AS division,
" \
  "COALESCE(SUM(gr.draw), 0) AS points,
" \
  "smoke 20261023010000"

plant "M40 the standings view loses its season column" "$M40" \
  "    d.name AS division,
    d.season_settings_id
" \
  "    d.name AS division
" \
  "smoke 20261023010000"

plant "R40 the revert drops both views" "$R40" \
  "
COMMIT;" \
  "
DROP VIEW public.view_org_metrics, public.view_league_standings;

COMMIT;" \
  "revert 20261023010000"

plant "R40 the revert restates view_org_metrics without security_invoker" "$R40" \
  "CREATE OR REPLACE VIEW public.view_org_metrics
WITH (security_invoker = true)
AS" \
  "CREATE OR REPLACE VIEW public.view_org_metrics
AS" \
  "revert 20261023010000"

# R3: no guardian view, no parent or player role. The smoke RAISEs on each;
# the migration's own refusals on a guardian read left standing; the revert
# claim on a policy left out, a grant left in and a body that drifted.
# The migration's own end-state check refuses an admin read widened in place.
plant "M41 the admin read on players admits any member" "$M41" \
  "CREATE POLICY players_select_admin ON public.players
    FOR SELECT TO authenticated
    USING (public.is_org_admin(organization_id));" \
  "CREATE POLICY players_select_admin ON public.players
    FOR SELECT TO authenticated
    USING (public.is_org_member(organization_id));" \
  "applying 20261024010000_remove_guardian_view_and_roles.sql"

# A member read added past that check (after it, before COMMIT): the smoke's
# direct-read and read-policy checks are what refuse it.
plant "M41 a coach reads players directly" "$M41" \
  "
COMMIT;" \
  "
CREATE POLICY planted_member_read ON public.players
    FOR SELECT TO authenticated
    USING (public.is_org_member(organization_id));

COMMIT;" \
  "smoke 20261024010000"

plant "M41 the admin-or-guardian read is left on team_players" "$M41" \
  "DROP POLICY team_players_select_admin_or_guardian ON public.team_players;
" \
  "" \
  "applying 20261024010000_remove_guardian_view_and_roles.sql"

# The roster and staff reads are R4's since 20261025010000 ($M42): the
# rating and staff plants are aimed there. The roster's guardian contacts and
# the contact card are gone (R4), so the two plants that mutated them retired.

plant "M41 anyone signed in reads the staff" "$M53" \
  "    IF v_org IS NULL OR NOT public.is_org_admin(v_org) THEN
        RAISE EXCEPTION 'not permitted to read this team''s staff' USING ERRCODE = '42501';" \
  "    IF v_org IS NULL THEN
        RAISE EXCEPTION 'not permitted to read this team''s staff' USING ERRCODE = '42501';" \
  "smoke 20261024010000"

plant "M41 profile_players is left behind" "$M41" \
  "DROP TABLE public.profile_players;
" \
  "" \
  "smoke 20261024010000"

plant "M53 create_org_invite accepts the coach role" "$M53" \
  "  IF p_role NOT IN ('admin', 'staff') THEN
    RAISE EXCEPTION 'Invalid role: %'" \
  "  IF p_role NOT IN ('admin', 'coach', 'staff') THEN
    RAISE EXCEPTION 'Invalid role: %'" \
  "smoke 20261104010000"

plant "R41 the revert leaves the guardian link policy out" "$R41" \
  "CREATE POLICY profile_players_select_own_or_admin ON public.profile_players FOR SELECT TO authenticated USING (((public.is_org_member(organization_id) AND (profile_id = ( SELECT auth.uid() AS uid))) OR public.is_org_admin(organization_id)));
" \
  "" \
  "revert 20261024010000"

# A grant the default privileges would not give back: guardian_contacts_view
# is internal, and the fingerprint sees authenticated EXECUTE on it.
plant "R41 the revert leaves the contact helper callable" "$R41" \
  "REVOKE ALL ON FUNCTION public.guardian_contacts_view(p_player_id uuid, p_contacts jsonb, p_primary_only boolean) FROM anon, authenticated;
" \
  "" \
  "revert 20261024010000"

plant "R41 the revert restores a drifted get_team_roster body" "$R41" \
  "    v_share := public.org_flag(v_org, 'guardian_contact_sharing', true);" \
  "    v_share := public.org_flag(v_org, 'guardian_contact_sharing', false);" \
  "revert 20261024010000"

# R4: no contact surfaces. The migration's own end-state check refuses a
# contact column handed back to a coach and a writer still naming a dropped
# column; the smoke RAISEs on a refusal undone, a column or table left
# behind, a key the sanitizer takes again and a contact read added past the
# migration's check; the revert claim on a policy left out, a grant left in
# and a body that drifted.

plant "M42 the purge still writes guardian_contacts" "$M42" \
  "        custom_attributes = public.import_kept_player_attributes(d.player, p.custom_attributes)
    FROM pg_temp.minimise_declared d" \
  "        custom_attributes = public.import_kept_player_attributes(d.player, p.custom_attributes),
        guardian_contacts = '[]'::jsonb
    FROM pg_temp.minimise_declared d" \
  "applying 20261025010000_remove_contact_surfaces.sql"

# A coach-callable read returning an email, added after that check (before
# COMMIT): the smoke's catalogue is what refuses it.
plant "M42 a coach read returning an email is added" "$M42" \
  "
COMMIT;" \
  "
CREATE FUNCTION public.planted_coach_emails(p_organization_id uuid)
RETURNS TABLE (full_name text, email text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS 'SELECT c.full_name, c.email FROM public.coaches c WHERE c.organization_id = p_organization_id';
GRANT EXECUTE ON FUNCTION public.planted_coach_emails(uuid) TO authenticated;

COMMIT;" \
  "smoke 20261025010000"

plant "M42 the member list admits any signed-in user" "$M42" \
  "    IF NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Access denied: admin required for organization %', p_organization_id" \
  "    IF false THEN
        RAISE EXCEPTION 'Access denied: admin required for organization %', p_organization_id" \
  "smoke 20261025010000"

# The sanitizer is R5's since 20261026010000 ($M43), which has no birth date
# arm: the key is taken with the text fields.
plant "M42 the sanitizer takes guardian_contacts again" "$M56" \
  "                 'buddy_request' THEN" \
  "                 'buddy_request', 'guardian_contacts' THEN" \
  "smoke 20261025010000"

# Refused by the migration itself: with the column left, admin_create_player
# and admin_update_player return players rows carrying a contact column.
plant "M42 players.contact_info is left behind" "$M42" \
  "ALTER TABLE public.players
    DROP COLUMN contact_info,
    DROP COLUMN guardian_contacts;" \
  "ALTER TABLE public.players
    DROP COLUMN guardian_contacts;" \
  "applying 20261025010000_remove_contact_surfaces.sql"

# No function a coach may call returns profiles rows, so a card column left
# behind passes the migration's check: the smoke's column check refuses it.
plant "M42 profiles.share_contact is left behind" "$M42" \
  "    DROP COLUMN contact_email,
    DROP COLUMN share_contact;" \
  "    DROP COLUMN contact_email;" \
  "smoke 20261025010000"

plant "M42 coach_interested_programs is left behind" "$M42" \
  "DROP TABLE public.coach_interested_programs;
" \
  "" \
  "smoke 20261025010000"

plant "R42 the revert leaves the coach interest policy out" "$R42" \
  "CREATE POLICY \"Coach Interested Programs: members access\" ON public.coach_interested_programs FOR SELECT TO authenticated USING (public.is_org_member(organization_id));
" \
  "" \
  "revert 20261025010000"

# A grant the default privileges give: without the revoke, PUBLIC keeps
# EXECUTE on the card writer, which the fingerprint's sorted grants see.
plant "R42 the revert leaves the card writer callable by PUBLIC" "$R42" \
  "REVOKE ALL ON FUNCTION public.set_my_contact_card(p_phone text, p_email text, p_share boolean) FROM PUBLIC, anon, authenticated, service_role;
" \
  "" \
  "revert 20261025010000"

plant "R42 the revert restores a drifted get_team_staff body" "$R42" \
  "        RAISE EXCEPTION 'not permitted to read this team''s staff' USING ERRCODE = '42501';" \
  "        RAISE EXCEPTION 'not permitted to read this team''s staff (drifted)' USING ERRCODE = '42501';" \
  "revert 20261025010000"

# R5: no birthdates, a natural age. The migration's own end-state check
# refuses a birth column left behind and a writer still naming one; the smoke
# RAISEs on a promotion that needs an age, the wrong precedence, a re-import
# that keeps an old age, a sanitizer that takes the birth date again, the
# allowlist keeping a birth key and the age check gone; the revert claim on a
# column left out, a natural age left behind and a body that drifted.
plant "M43 players.birth_year is left behind" "$M43" \
  "    DROP COLUMN date_of_birth,
    DROP COLUMN birth_year;" \
  "    DROP COLUMN date_of_birth;" \
  "applying 20261026010000_natural_age_replaces_birthdates.sql"

plant "M43 apply_player_patch still writes the birth date" "$M58" \
  "        team_id         = CASE WHEN p_sanitized ? 'team_id' THEN (p_sanitized->>'team_id')::uuid ELSE p.team_id END,
        updated_at      = now()" \
  "        team_id         = CASE WHEN p_sanitized ? 'team_id' THEN (p_sanitized->>'team_id')::uuid ELSE p.team_id END,
        date_of_birth   = CASE WHEN p_sanitized ? 'date_of_birth' THEN (p_sanitized->>'date_of_birth')::date ELSE p.date_of_birth END,
        updated_at      = now()" \
  "applying 20261026010000_natural_age_replaces_birthdates.sql"

plant "M43 the finalizer promotes only a row with a natural age" "$REGISTRATION_FINALIZER" \
  "        WHERE p.first_name IS NOT NULL
          AND p.last_name IS NOT NULL
    )," \
  "        WHERE p.first_name IS NOT NULL
          AND p.last_name IS NOT NULL
          AND COALESCE(p.natural_age_text, p.age_group_text) IS NOT NULL
    )," \
  "smoke 20261026010000"

plant "M43 the finalizer prefers the age group to the staged natural age" "$REGISTRATION_FINALIZER" \
  "                WHEN p.natural_age_text ~ '^[0-9]{1,2}\$' AND p.natural_age_text::int BETWEEN 1 AND 25
                    THEN p.natural_age_text::smallint
                WHEN p.age_group_text ~ '^[0-9]{1,2}\$' AND p.age_group_text::int BETWEEN 1 AND 25
                    THEN p.age_group_text::smallint" \
  "                WHEN p.age_group_text ~ '^[0-9]{1,2}\$' AND p.age_group_text::int BETWEEN 1 AND 25
                    THEN p.age_group_text::smallint
                WHEN p.natural_age_text ~ '^[0-9]{1,2}\$' AND p.natural_age_text::int BETWEEN 1 AND 25
                    THEN p.natural_age_text::smallint" \
  "smoke 20261026010000"

plant "M43 a re-import keeps the old natural age" "$REGISTRATION_FINALIZER" \
  "            natural_age = de.natural_age," \
  "            natural_age = COALESCE(de.natural_age, p.natural_age)," \
  "smoke 20261026010000"

plant "M43 the sanitizer takes date_of_birth again" "$M56" \
  "                 'buddy_request' THEN" \
  "                 'buddy_request', 'date_of_birth' THEN" \
  "smoke 20261026010000"

plant "M43 the allowlist keeps dob" "$M80" \
  "            'gotsport_id', 'registration_id', 'player_id', 'natural_age'," \
  "            'gotsport_id', 'registration_id', 'player_id', 'natural_age', 'dob'," \
  "smoke 20261026010000"

plant "M43 the natural age has no check" "$M43" \
  "    ADD COLUMN natural_age smallint,
    ADD CONSTRAINT players_natural_age_check
        CHECK (natural_age IS NULL OR natural_age BETWEEN 1 AND 25);" \
  "    ADD COLUMN natural_age smallint;" \
  "smoke 20261026010000"

plant "R43 the revert leaves birth_year out" "$R43" \
  "    ADD COLUMN date_of_birth date,
    ADD COLUMN birth_year integer;" \
  "    ADD COLUMN date_of_birth date;" \
  "revert 20261026010000"

plant "R43 the revert leaves the natural age behind" "$R43" \
  "ALTER TABLE public.players
    DROP COLUMN natural_age;
" \
  "" \
  "revert 20261026010000"

plant "R43 the revert restores a drifted finalize_import_job body" "$R43" \
  "        RAISE EXCEPTION 'Failed import job % cannot be finalized', p_import_job_id" \
  "        RAISE EXCEPTION 'Failed import job % cannot be finalized (drifted)', p_import_job_id" \
  "revert 20261026010000"

# R6: the coach view. The migration's own end-state check refuses a coach arm
# put back in the score writer, the request RPC left in place and a contact
# column on a division read; the smoke RAISEs on score entry ignoring or
# defaulting the setting, the division read crossing divisions or naming a
# lapsed coach, and the preview read admitting a non-admin; the lighting
# smoke on a withdraw that admits the requester; the revert claim on a read
# left behind, the request RPC left out and a body that drifted.
plant "M45 a coach scores their own team's game again" "$CARRIED_GAME_SCORES" \
  "    IF v_effective_role <> 'service_role'
       AND NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Access denied: only an organization admin enters scores'" \
  "    IF v_effective_role <> 'service_role'
       AND NOT public.is_org_admin(p_organization_id)
       AND NOT public.is_current_team_coach(v_game.home_team_id) THEN
        RAISE EXCEPTION 'Access denied: only an organization admin enters scores'" \
  "applying 20261201010000_carried_game_scores.sql"

plant "M45 the request RPC is left in place" "$M45" \
  "DROP FUNCTION public.request_practice_lighting_override(uuid, date, date);
" \
  "" \
  "applying 20261028010000_coach_view.sql"

plant "M45 score entry ignores the setting" "$CARRIED_GAME_SCORES" \
  "       AND NOT public.org_flag(p_organization_id, 'score_entry', false) THEN" \
  "       AND false THEN" \
  "smoke 20261028010000"

plant "M45 score entry is on unless set" "$CARRIED_GAME_SCORES" \
  "       AND NOT public.org_flag(p_organization_id, 'score_entry', false) THEN" \
  "       AND NOT public.org_flag(p_organization_id, 'score_entry', true) THEN" \
  "smoke 20261028010000"

# The end-state check reads a coach arm in any of its spellings, not only the
# helper: here a test of the member's role.
plant "M45 a coach-role member scores again" "$CARRIED_GAME_SCORES" \
  "    IF v_effective_role <> 'service_role'
       AND NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Access denied: only an organization admin enters scores'" \
  "    IF v_effective_role <> 'service_role'
       AND NOT public.is_org_admin(p_organization_id)
       AND v_member_role <> 'coach' THEN
        RAISE EXCEPTION 'Access denied: only an organization admin enters scores'" \
  "applying 20261201010000_carried_game_scores.sql"

plant "M45 withdraw admits the requester again" "$M45" \
  "    IF NOT FOUND OR v_uid IS NULL OR NOT public.is_org_admin(v_row.organization_id) THEN" \
  "    IF NOT FOUND OR v_uid IS NULL OR NOT (public.is_org_admin(v_row.organization_id) OR v_uid = v_row.requested_by) THEN" \
  "FAIL smoke 20261003000000"

plant "R45 the revert leaves the division read behind" "$R45" \
  "DROP FUNCTION public.get_my_division_teams(uuid);
" \
  "" \
  "revert 20261028010000"

plant "R45 the revert leaves the request RPC out" "$R45" \
  "CREATE FUNCTION public.request_practice_lighting_override(" \
  "CREATE FUNCTION public.harness_plant_unrestored_request(" \
  "revert 20261028010000"

plant "R45 the revert restores a drifted update_game_score body" "$R45" \
  "        RAISE EXCEPTION 'Access denied: only a current coach of either team can score this game'" \
  "        RAISE EXCEPTION 'Access denied: only a current coach of either team can score this game (drifted)'" \
  "revert 20261028010000"

# D2: practice-only divisions and reserved practice slots. The migration's own
# end-state check refuses a practice division named organization-wide, the
# clash rule left callable by a client and plays_games defaulting to false;
# the smoke RAISEs on back-to-back slots clashing, two halves of one field clashing,
# windows that share no weekday clashing, an unknown practice division left
# open, a re-import clearing a reservation, a rollback keeping the import's,
# the reservation writer admitting a non-admin or another organization's
# division, and a settings save that resets or ignores plays_games; the
# revert claims on the reservation writer left behind, a drifted finalizer
# body and a destruction count over every slot.
plant "M46 a practice division is named organization-wide" "$M50" \
  "              AND d.season_settings_id = v_import_season_id
" \
  "" \
  "applying 20261101010000_one_active_season.sql"

plant "M46 back-to-back slots clash" "$M46" \
  "       AND extract(epoch FROM ps.start_time) < probe.e + probe.turnover" \
  "       AND extract(epoch FROM ps.start_time) <= probe.e + probe.turnover" \
  "smoke 20261029010000"

plant "M46 two halves of one field clash" "$M46" \
  "       AND (p_field_subunit_id IS NULL" \
  "       AND (true OR p_field_subunit_id IS NULL" \
  "smoke 20261029010000"

plant "M46 windows that share no weekday clash" "$M46" \
  "            OR w.lo + ((probe.dow - extract(isodow FROM w.lo)::int + 7) % 7) <= w.hi)" \
  "            OR true)" \
  "smoke 20261029010000"

plant "M46 an unknown practice division leaves the slot open" "$M50" \
  "            IF v_division_id IS NULL THEN" \
  "            IF false THEN" \
  "smoke 20261029010000"

plant "M46 a re-import without a Division clears the reservation" "$M50" \
  "                    division_id = COALESCE(v_division_id, division_id)," \
  "                    division_id = v_division_id," \
  "smoke 20261029010000"

plant "M46 a rollback keeps the import's reservation" "$LEGACY_GAMES_RETIRE" \
  "                        WHEN NOT (v_previous ? 'division_id') THEN division_id" \
  "                        WHEN true THEN division_id" \
  "smoke 20261029010000"

plant "M46 the reservation writer admits a non-admin" "$M46" \
  "    IF v_uid IS NULL OR NOT FOUND OR NOT public.is_org_admin(v_slot.organization_id) THEN" \
  "    IF v_uid IS NULL OR NOT FOUND THEN" \
  "smoke 20261029010000"

plant "M46 the reservation writer takes another organization's division" "$M46" \
  "           AND d.organization_id = v_slot.organization_id;" \
  "           AND true;" \
  "smoke 20261029010000"

plant "M46 a settings save by id without plays_games resets it" "$M55" \
  "                   plays_games = COALESCE(p_plays_games, plays_games)," \
  "                   plays_games = COALESCE(p_plays_games, true)," \
  "smoke 20261029010000"

plant "M46 a settings save by name ignores a changed plays_games" "$M55" \
  "                   OR (p_plays_games IS NOT NULL
                       AND public.divisions.plays_games IS DISTINCT FROM p_plays_games)
" \
  "" \
  "smoke 20261029010000"

plant "M46 the clash rule is left callable by a client" "$M46" \
  "REVOKE ALL ON FUNCTION public.practice_slot_conflicts(uuid, uuid, uuid, public.day_of_week, time, time, date, date, uuid, integer)
    FROM PUBLIC, anon, authenticated;
" \
  "GRANT EXECUTE ON FUNCTION public.practice_slot_conflicts(uuid, uuid, uuid, public.day_of_week, time, time, date, date, uuid, integer)
    TO authenticated;
" \
  "applying 20261029010000_practice_only_divisions.sql"

plant "M46 plays_games defaults to false" "$M46" \
  "    ADD COLUMN plays_games boolean NOT NULL DEFAULT true;" \
  "    ADD COLUMN plays_games boolean NOT NULL DEFAULT false;" \
  "applying 20261029010000_practice_only_divisions.sql"

plant "R46 the revert leaves the reservation writer behind" "$R46" \
  "DROP FUNCTION public.admin_set_practice_slot_division(uuid, uuid);
" \
  "" \
  "revert 20261029010000"

plant "R46 the revert restores a drifted finalizer body" "$R46" \
  "'Field row is missing required location/field/slot data or has an invalid slot window'" \
  "'Field row is missing required location/field/slot data or has an invalid slot window (drifted)'" \
  "revert 20261029010000"

plant "R46 the revert counts every slot as reserved" "$R46" \
  "    SELECT count(*) INTO v_reserved FROM public.practice_slots WHERE division_id IS NOT NULL;" \
  "    SELECT count(*) INTO v_reserved FROM public.practice_slots;" \
  "revert 20261029010000"

# The invite redemption audit action. The migration without its registration
# and the end-state check that reads it back is the database as it was in
# production: the smoke redeems an invite and must find the redemption failing
# on the audit_log.action foreign key. (A plant that only broke the INSERT would
# be caught by the migration's own end-state check first, which proves that
# check and not the smoke.)
plant "M47 the invite audit action is not registered" "$M47" \
  "INSERT INTO public.audit_actions (action) VALUES ('members.invited_joined')
    ON CONFLICT (action) DO NOTHING;

DO \$check\$
DECLARE
    v_body text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.audit_actions WHERE action = 'members.invited_joined') THEN
        RAISE EXCEPTION 'members.invited_joined is not registered in audit_actions';
    END IF;
" \
  "DO \$check\$
DECLARE
    v_body text;
BEGIN
" \
  "smoke 20261029020000"

# D3's three security fences, one plant each (the smoke 20261030010000 is what
# must go red; each was also applied by hand in a scratch cluster and caught by
# the smoke and by supabase/tests/demo_sessions.sql): an anonymous session
# joining a real organization, a member of an expired demo still being a member,
# and the purge deleting an organization that is not a demo.
plant "M48 an anonymous session joins a real organization" "$M48" \
  "    IF public.caller_is_anonymous()
       AND (NEW.profile_id IS DISTINCT FROM auth.uid()" \
  "    IF false AND public.caller_is_anonymous()
       AND (NEW.profile_id IS DISTINCT FROM auth.uid()" \
  "smoke 20261030010000"

plant "M48 a member of an expired demo is still a member" "$M48" \
  "        WHERE organization_id = org_id
          AND profile_id = auth.uid()
          AND (o.demo_expires_at IS NULL OR o.demo_expires_at > now())" \
  "        WHERE organization_id = org_id
          AND profile_id = auth.uid()
          AND true" \
  "smoke 20261030010000"

plant "M48 the purge deletes an organization that is not a demo" "$M48" \
  "         WHERE demo_expires_at IS NOT NULL AND demo_expires_at <= now()
        RETURNING demo_owner" \
  "         WHERE demo_expires_at IS NULL OR demo_expires_at <= now()
        RETURNING demo_owner" \
  "smoke 20261030010000"

# D4's password-length exemption, two plants. The retirement migration checks the old body first. The
# anonymous skip never firing (so no visitor can sign in), and the password-change test back to `<>`
# (an anonymous user's NULL password then never differs, so their first password goes unchecked; the
# smoke makes the column nullable, as Supabase's is, to see it).
plant "M49 an anonymous sign-up is refused for want of a password_length" "$M49" \
  "    IF TG_OP = 'INSERT' AND NEW.is_anonymous IS TRUE THEN
        RETURN NEW;" \
  "    IF TG_OP = 'INSERT' AND NEW.is_anonymous IS TRUE AND false THEN
        RETURN NEW;" \
  "applying 20261207230000_delegate_password_validation_to_auth.sql"

plant "M49 an anonymous user's first password goes unchecked" "$M49" \
  "NEW.encrypted_password IS DISTINCT FROM OLD.encrypted_password) OR" \
  "NEW.encrypted_password <> OLD.encrypted_password) OR" \
  "applying 20261031010000_anonymous_signups_skip_password_check.sql"

# Phase E1 and E2: three plants (the smokes 20261101010000 and 20261101020000 must go red for each,
# each also applied by hand in a scratch cluster and caught by the smoke and by the pgTAP files
# supabase/tests/one_active_season.sql and programs.sql). The guarantee that matters most in each:
# an import goes into the season its job names (the old "active first, then the latest start" order
# put a draft's import in the active season); a program is judged by its own season, not the one the
# caller names (a completed season's program edited through the active season's id); and a season
# made after the migration still gets its default program (the trigger, which no migration-time
# check can see, since the harness's migration build has no season to give one to).
plant "M50 the finalizer ignores the job's season" "$REGISTRATION_FINALIZER" \
  "                ELSE s.id = v_job.season_settings_id END);

    -- A player belongs to one season" \
  "                ELSE s.status = 'active' END);

    -- A player belongs to one season" \
  "smoke 20261101010000"

plant "M51 admin_upsert_program judges only the season it is given" "$M51" \
  "        IF NOT FOUND OR v_prog.season_settings_id <> p_season_id THEN" \
  "        IF NOT FOUND THEN" \
  "smoke 20261101020000"

plant "M51 a new season gets no default program" "$M51" \
  "    AFTER INSERT ON public.season_settings
    FOR EACH ROW EXECUTE FUNCTION public.season_settings_default_program();" \
  "    AFTER INSERT ON public.season_settings
    FOR EACH ROW WHEN (false) EXECUTE FUNCTION public.season_settings_default_program();" \
  "smoke 20261101020000"

# Phase C1: three plants (the smoke 20261102010000 must go red for each, each also applied by hand
# in a scratch cluster and caught by the pgTAP files supabase/tests/facility_permits.sql and
# storage_facility_permits_bucket.sql). The guarantees that matter most: a coach reads a permit only
# for a field their team is scheduled on (not every permit: admin-focus R6's narrowing, which a
# coach-of-any-team policy would silently widen); a coach is shown the LIVE file and never a
# replaced or orphaned one; and only an administrator writes a permit.

plant "M52 anyone can create a permit" "$M53" \
  "    IF NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Access denied: caller is not an admin of organization %', p_organization_id
            USING ERRCODE = '42501';
    END IF;
    IF p_valid_from IS NULL OR p_valid_to IS NULL THEN
        RAISE EXCEPTION 'a permit needs the dates it is valid from and to' USING ERRCODE = '23502';
    END IF;

    PERFORM public.facility_permit_check(" \
  "    IF false AND NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Access denied: caller is not an admin of organization %', p_organization_id
            USING ERRCODE = '42501';
    END IF;
    IF p_valid_from IS NULL OR p_valid_to IS NULL THEN
        RAISE EXCEPTION 'a permit needs the dates it is valid from and to' USING ERRCODE = '23502';
    END IF;

    PERFORM public.facility_permit_check(" \
  "smoke 20261102010000"

# Phase D PR B: two plants (the smoke 20261105010000 must go red for each, each also applied by hand in a
# scratch cluster and caught by the pgTAP file supabase/tests/practice_writer_v3.sql). The guarantees that
# matter most in the writer's gate: a division's practice length is held for a new auto row (a 60-minute
# division is not given a 45-minute slot by a client that bypassed the solver), and a team's practices fall
# on different weekdays (two new auto rows of one team on one weekday are refused whatever their times).
plant "M55 the writer does not check the division's practice length" "$PAIRING" \
  "     WHERE j.practice_minutes IS NOT NULL
       AND (j.end_time - j.start_time) <> make_interval(mins => j.practice_minutes)" \
  "     WHERE j.practice_minutes IS NOT NULL
       AND false" \
  "smoke 20261105010000"

plant "M55 the writer lets a team practise twice on one weekday" "$PAIRING" \
  "        ON o.team_id = j.team_id AND o.id <> j.id AND o.day_of_week = j.day_of_week" \
  "        ON false AND o.team_id = j.team_id AND o.id <> j.id AND o.day_of_week = j.day_of_week" \
  "smoke 20261105010000"


# Phase D, E: the TIME TBD list. The smoke 20261108020000 must go red for each. The first and the
# tenancy one were run by hand in a scratch cluster (smoke red at "A2 (an ended series only) is not
# listed", and at "the tenancy trigger let in another organization's team"); the others had their
# anchors resolved and were not run.
#   - a practice series that has ended counts as a held practice, so a team whose only series ended
#     in 2020 is no longer listed as short, and a missing practice vanishes from the export;
#   - the tenancy trigger lets a row name another organization's team;
#   - the admin read lets any signed-in user read the list.
# Re-aimed after the held count became concurrent coverage (Codex, P2): dropping the live filter alone
# changed nothing, because the start dates were clamped to today and an ended range never contains it.
# The plant drops the filter AND the clamp, so an ended series' own (past) start date is a candidate day
# on which it is in force: a team whose only series ended in 2020 then holds one practice. Run by hand:
# the smoke goes red at "A2 (an ended series only) is not listed ..." and the pgTAP at its ended-series
# tests.
plant "M57 an ended series counts as a held practice" "$M70" \
  "                   AND (pa.effective_date_range IS NULL
                        OR (NOT isempty(pa.effective_date_range)
                            AND (upper_inf(pa.effective_date_range)
                                 OR upper(pa.effective_date_range) > CURRENT_DATE)))
            ), starts AS (
                SELECT DISTINCT GREATEST(COALESCE(lower(l.r), CURRENT_DATE), CURRENT_DATE) AS d FROM live l" \
  "                   AND true
            ), starts AS (
                SELECT DISTINCT COALESCE(lower(l.r), CURRENT_DATE) AS d FROM live l" \
  "smoke 20261108020000"

# A series the repair adapter split (the old closed, its successor from the retirement date) is one
# practice: the held count is the most fragments in force on one day, not every unexpired row. The plant
# makes every live fragment count, which lists no missing practice for a team with one split practice of
# two a week; the smoke must go red at "a split series".
plant "M57 a split series counts as two practices" "$M70" \
  "FROM live l WHERE l.r IS NULL OR l.r @> s.d" \
  "FROM live l WHERE l.r IS NULL OR true" \
  "smoke 20261108020000"

plant "M57 the tenancy trigger lets another organization's team in" "$M57" \
  " SET search_path TO 'public'
AS \$function\$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.season_settings ss
                    WHERE ss.id = NEW.season_settings_id AND ss.organization_id = NEW.organization_id) THEN" \
  " SET search_path TO 'public'
AS \$function\$
BEGIN
    RETURN NEW;
    IF NOT EXISTS (SELECT 1 FROM public.season_settings ss
                    WHERE ss.id = NEW.season_settings_id AND ss.organization_id = NEW.organization_id) THEN" \
  "smoke 20261108020000"

plant "M57 get_schedule_tbd admits any signed-in user" "$M71" \
  "    IF v_org IS NULL OR NOT public.is_org_admin(v_org) THEN
        RAISE EXCEPTION 'Access denied: the TIME TBD list is read by an administrator of the season''s organization'" \
  "    IF v_org IS NULL OR false THEN
        RAISE EXCEPTION 'Access denied: the TIME TBD list is read by an administrator of the season''s organization'" \
  "smoke 20261108020000"

# The labels-taking practice sync is not a client entry point: it refuses a call whose stack does not
# show the practice save or the refresh (a direct call with no labels would reset the saved labels and
# write no audit row). The plant makes the stack check pass for any caller; the smoke must go red at
# "a direct call to the practice sync ... was accepted".
plant "M57 the practice sync accepts a direct client call" "$M70" \
  "    IF v_ctx !~ 'PL/pgSQL function (persist_practice_schedule|refresh_schedule_tbd_practices)\\(' THEN" \
  "    IF v_ctx !~ 'PL/pgSQL function' THEN" \
  "smoke 20261108020000"

# Admin only (20261104010000; plan docs/changes/2026-10-27-admin-only.md, S5). Three plants were run
# against the real harness when it was written; each failed the named check. The re-aimed plants
# above (the reconcile, the roster and staff reads, the token rotation, the finalizer, the allowlist,
# the permit writer, the preference and lighting read policies) had their anchors resolved here and
# were NOT run in that change.
plant "M53 get_facility_permits admits any signed-in user" "$M53" \
  "    IF NOT public.is_org_admin(p_organization_id) THEN
        RAISE EXCEPTION 'Access denied: permits are read by an administrator' USING ERRCODE = '42501';" \
  "    IF false THEN
        RAISE EXCEPTION 'Access denied: permits are read by an administrator' USING ERRCODE = '42501';" \
  "FAIL smoke 20261104010000"

plant "M53 the member role check keeps coach" "$M53" \
  "ALTER TABLE public.organization_members ADD CONSTRAINT organization_members_role_check
    CHECK (role = ANY (ARRAY['admin'::text, 'staff'::text, 'tenant_admin'::text]));" \
  "ALTER TABLE public.organization_members ADD CONSTRAINT organization_members_role_check
    CHECK (role = ANY (ARRAY['admin'::text, 'coach'::text, 'staff'::text, 'tenant_admin'::text]));" \
  "applying 20261104010000_admin_only.sql"

plant "M53 the coach finalizer looks a coach up in every organization" "$M59" \
  "        WHERE c.organization_id = v_job.organization_id
          AND c.season_settings_id = v_season_settings_id
          AND c.email = v_email;
        v_existing_found := FOUND;" \
  "        WHERE c.season_settings_id = v_season_settings_id
          AND c.email = v_email;
        v_existing_found := FOUND;" \
  "FAIL smoke 20261104010000"

# The drop-link migration has no smoke claim a plant can reach except its own end-state check.
plant "M54 the column drop leaves coaches.profile_id" "$M54" \
  "ALTER TABLE public.coaches DROP COLUMN IF EXISTS profile_id;" \
  "SELECT 1; -- plant: profile_id is left" \
  "applying 20261104020000_drop_coach_user_link.sql"

# The play-up request (20261106010000; plan docs/changes/2026-10-27-play-up-by-request.md). A
# blank play-up cell is a present column that withdraws a request; `import_payload_text` returns
# NULL for it just as for a missing key, so the finalizer reads presence from the key. Read from
# the text, a blank cell leaves the stored request in place and the smoke's re-import row sees it.
plant "M56 a blank play-up cell is read as an absent column" "$REGISTRATION_FINALIZER" \
  "                WHEN NOT p.play_up_present THEN NULL" \
  "                WHEN p.play_up_text IS NULL THEN NULL" \
  "smoke 20261106010000"

# Per-season enrollment (20261108010000; plan docs/changes/2026-10-27-season-enrollment.md, E3a). The
# import matches an existing player in the destination season only. With the season test gone a
# registration id the previous season holds is matched, and the next season's import rewrites that
# season's player (the case Codex found on #666); the smoke's season-2 import sees the update, and the
# division trigger refuses the move into the new season's division first. Executed by hand against the
# smoke and supabase/tests/season_enrollment.sql: both red.
plant "M58 the finalizer matches a player of any season" "$REGISTRATION_FINALIZER" \
  "              AND players.season_settings_id = v_season_settings_id
              AND players.external_registration_id = de.external_registration_id" \
  "              AND players.external_registration_id = de.external_registration_id" \
  "smoke 20261108010000"

# Seasons rolled over (20261111010000; plan docs/changes/2026-10-27-season-enrollment.md, E3b). Eight
# plants, each executed by hand against the smoke and supabase/tests/season_rollover.sql (both red;
# the fourth against the smoke and supabase/tests/season_schedule_readonly.sql, the fifth to eighth against the smoke
# and the stamp block of season_rollover.sql):
# a draft season refused an import again; the rollover without the organization's season lock and
# row locks (the smoke's second session then writes at once instead of timing out); and a completed
# season writable again for a signed-in caller (the smoke's player patch is accepted); and a
# completed season's schedule writable again (the smoke's team write is accepted); and the finalizer
# applying a file whose age-rule stamp is stale (the smoke's finalize is accepted); and a cutoff change
# that leaves the age-rule revision where it was (the same, and the A, B, A the smoke does); and a
# cutoff write taking no season lock (the smoke's pg_locks check); and a division guard that ignores a
# delete (the smoke's delete of a window-bearing division in a season with players).
plant "M59 the finalizer refuses a draft season again" "$REGISTRATION_FINALIZER" \
  "    -- a new row here. So the active season and a draft season both take an import (20261111010000:" \
  "    IF v_season_status IS NOT NULL AND v_season_status <> 'active' THEN
        RAISE EXCEPTION 'Season % is % and takes no import yet', v_season_settings_id, v_season_status
            USING ERRCODE = '22023', DETAIL = 'season_not_active';
    END IF;
    -- a new row here. So the active season and a draft season both take an import (20261111010000:" \
  "smoke 20261111010000"

# Re-aimed at $M81 (20261124010000 replaces admin_create_season_from whole; the lock is copied unchanged).
plant "M59 the rollover takes no season lock" "$M81" \
  "    PERFORM pg_advisory_xact_lock(hashtextextended('season:' || v_org::text, 0));
    PERFORM 1 FROM public.season_settings s WHERE s.organization_id = v_org ORDER BY s.id FOR UPDATE;

    SELECT * INTO v_source FROM public.season_settings s WHERE s.id = p_source_season_id;" \
  "    SELECT * INTO v_source FROM public.season_settings s WHERE s.id = p_source_season_id;" \
  "smoke 20261111010000"

plant "M59 a completed season is writable for a signed-in caller" "$M59" \
  "    IF v_status = 'completed' THEN
        -- The cascade of a deleted organization: the season may not have been removed yet." \
  "    IF v_status = 'completed' AND false THEN
        -- The cascade of a deleted organization: the season may not have been removed yet." \
  "smoke 20261111010000"

plant "M59 a completed season's schedule is writable for a signed-in caller" "$M59" \
  "            IF v_status = 'completed' THEN
                -- The cascade of a deleted organization: the season may not have been removed yet (a" \
  "            IF v_status = 'completed' AND false THEN
                -- The cascade of a deleted organization: the season may not have been removed yet (a" \
  "smoke 20261111010000"

plant "M59 the finalizer applies a file whose age-rule stamp is stale" "$REGISTRATION_FINALIZER" \
  "    IF v_job.age_rule_revision IS NOT NULL
       AND (v_job.age_rule_season_id IS DISTINCT FROM" \
  "    IF v_job.age_rule_revision IS NOT NULL AND false
       AND (v_job.age_rule_season_id IS DISTINCT FROM" \
  "smoke 20261111010000"

# The age rule changed and changed back (A, B, A) between the read and the apply: the values look the
# same, so only a revision that goes up on the change catches it. Without the bump in the cutoff guard,
# the smoke's finalize is accepted and the pgTAP stamp block fails.
plant "M59 the age-rule revision does not move with the cutoff" "$M59" \
  "    NEW.age_rule_revision := OLD.age_rule_revision + 1;
    RETURN NEW;" \
  "    RETURN NEW;" \
  "smoke 20261111010000"

# The writers of the age rule take the finalizer's season lock, so an uncommitted rule change cannot
# race a finalization that read the revision: without the lock in the season guard, the smoke's
# pg_locks check (an organization nothing else touched) finds it not held after a cutoff write. (The
# division guard's lock is backed by the revision trigger's, so removing one of them alone is not
# visible; pgTAP shows each path.)
plant "M59 the season guard takes no season lock" "$M59" \
  "    -- The season lock the finalizer and the rollover RPCs take, before anything is checked or bumped:
    -- a writer that reaches here by another path (a direct write) waits for a finalization in
    -- progress, and then sees its players and its revision.
    PERFORM pg_advisory_xact_lock(hashtextextended('season:' || OLD.organization_id::text, 0));
" \
  "    -- The season lock the finalizer and the rollover RPCs take, before anything is checked or bumped:
    -- a writer that reaches here by another path (a direct write) waits for a finalization in
    -- progress, and then sees its players and its revision.
" \
  "smoke 20261111010000"

# Removing a division that bears a window moves the ages it would have taken: the guard covers DELETE.
# Without it the smoke's delete of a window-bearing division in a season with players is accepted.
plant "M59 the division guard ignores a delete" "$M59" \
  "    BEFORE INSERT OR UPDATE OF birthdate_start, birthdate_end, min_age, max_age, name OR DELETE ON public.divisions" \
  "    BEFORE INSERT OR UPDATE OF birthdate_start, birthdate_end, min_age, max_age, name ON public.divisions" \
  "smoke 20261111010000"

# The demo's practices (20261110010000; plan docs/changes/2026-10-27-phase-d-scheduling.md, F). Three plants,
# re-aimed at $M63 (20261114010000 replaced the demo start they mutate; lesson 70) with the anchors unchanged,
# each run by hand against a scratch cluster built with the planted migration (the smoke 20261110010000 red in
# each, at the check named); anchors resolved by PLANT_ANCHORS_ONLY=1. (The first plant keeps the column named,
# so the migration's own end-state check, which only looks for the name, lets it apply and the smoke must catch it.)
#   - every venue is copied lit, as the demo start did before: the owner's "only one lit field may run past
#     sunset" is gone and every unlit ground's late practice is exempt from the daylight flag;
#   - a seeded practice row that finds no slot no longer refuses the start: a team is silently without a
#     practice and nothing says so;
#   - the division's practice length is not copied: the demo's divisions take "any slot length" and the
#     auto-scheduler may give a 90-minute team a 60-minute slot.
plant "M60 the demo copies every venue lit" "$M63" \
  "    SELECT v_org, l.name, l.lighting_available, l.latitude, l.longitude FROM demo_seed.locations l;" \
  "    SELECT v_org, l.name, l.lighting_available OR true, l.latitude, l.longitude FROM demo_seed.locations l;" \
  "smoke 20261110010000"

plant "M60 a seeded practice row with no slot no longer refuses the start" "$M63" \
  "    IF v_rows IS DISTINCT FROM v_expected THEN" \
  "    IF false THEN" \
  "smoke 20261110010000"

plant "M60 the division's practice length is not copied" "$M63" \
  "           d.practices_per_week, d.practice_minutes
      FROM demo_seed.divisions d;" \
  "           d.practices_per_week, NULL
      FROM demo_seed.divisions d;" \
  "smoke 20261110010000"

# Practice preference rules (20261112010000; plan docs/changes/2026-10-26-coach-preference-rules.md, "Revised
# 2026-10-27"; Phase D, C1). One plant per claim run.sh prints, and two on the revert. Three were run by hand
# against a scratch cluster built with the planted migration (the add RPC's admin check, Accept all's count
# compare, the backfill's dont_care filter); the others are resolved by PLANT_ANCHORS_ONLY=1 and were not run.
#   - the add RPC drops its admin check: a signed-in non-member writes a rule (the smoke's 12 of 12 is 11);
#   - Accept all stops comparing the confirmed count: it accepts a file the admin was not shown;
#   - the table stops refusing a must nobody accepted (the "a must is a rule an admin accepted" CHECK);
#   - the set helper stops refusing a duplicate value, so the table keeps {TUE, TUE};
#   - the add RPC stops auditing;
#   - a blank team expands to one team only (a coach of two teams gets one rule);
#   - a re-import replaces admin rules too (the `source = 'import'` filter is gone);
#   - a completed season takes a preference file;
#   - the backfill copies a dont_care row (the migration's own count check refuses, so the stage's migration
#     fails to apply onto the planted rows).
plant "M61 the add RPC stops checking the caller is an org admin" "$M61" \
  "    IF NOT FOUND OR auth.uid() IS NULL OR NOT public.is_org_admin(v_team.organization_id) THEN
        RAISE EXCEPTION 'Access denied: only an organization admin adds a practice preference' USING ERRCODE = '42501';" \
  "    IF NOT FOUND OR auth.uid() IS NULL OR false THEN
        RAISE EXCEPTION 'Access denied: only an organization admin adds a practice preference' USING ERRCODE = '42501';" \
  "smoke 20261112010000"

plant "M61 Accept all stops comparing the confirmed count" "$M61" \
  "    IF cardinality(v_ids) <> p_expected_count THEN" \
  "    IF false THEN" \
  "smoke 20261112010000"

plant "M61 the table accepts a must nobody accepted" "$M61" \
  "        CHECK ((level = 'must') = COALESCE(must_decision = 'accepted', false))," \
  "        CHECK (true)," \
  "smoke 20261112010000"

plant "M61 the table stops refusing a duplicate value in a set" "$M61" \
  "        AND cardinality(p_values) = (SELECT count(DISTINCT v) FROM unnest(p_values) v)" \
  "        AND true" \
  "smoke 20261112010000"

plant "M61 the add RPC stops auditing" "$M61" \
  "    PERFORM public.record_audit_event(
        v_row.organization_id, 'practice_preference.added', 'coach_practice_preference', v_row.id," \
  "    PERFORM jsonb_build_array(
        v_row.organization_id, 'practice_preference.added', 'coach_practice_preference', v_row.id," \
  "smoke 20261112010000"

plant "M61 a blank team expands to one team only" "$M61" \
  "                SELECT array_agg(DISTINCT a.team_id ORDER BY a.team_id) INTO v_team_ids" \
  "                SELECT (array_agg(DISTINCT a.team_id ORDER BY a.team_id))[1:1] INTO v_team_ids" \
  "smoke 20261112010000"

plant "M61 a re-import replaces admin rules too" "$M61" \
  "           AND source = 'import'
           AND status = 'in_force'
           AND team_id = ANY (v_teams_named)" \
  "           AND status = 'in_force'
           AND team_id = ANY (v_teams_named)" \
  "smoke 20261112010000"

plant "M61 a completed season takes a preference file" "$M61" \
  "    IF v_season_status = 'completed' THEN
        RAISE EXCEPTION 'Season % is completed and takes no import', v_season_settings_id" \
  "    IF false THEN
        RAISE EXCEPTION 'Season % is completed and takes no import', v_season_settings_id" \
  "smoke 20261112010000"

plant "M61 the backfill copies a dont_care row" "$M61" \
  "    SELECT * FROM public.coach_practice_preferences WHERE level <> 'dont_care'" \
  "    SELECT * FROM public.coach_practice_preferences WHERE true" \
  "backfill 20261112010000"

# Its revert drops what the rules cannot be written back as, so it says what it keeps (the warning is checked) and
# refuses what it would have to guess (the seed plants a multi-value rule and a disagreement).
plant "R61 the rules warning stops counting teams distinctly" "$R61" \
  "count(DISTINCT team_id) FILTER (WHERE status = 'in_force')," \
  "count(team_id) FILTER (WHERE status = 'in_force')," \
  "revert 20261112010000: planted 8 rules in force"

plant "R61 the revert stops refusing a rule with two values" "$R61" \
  "    IF v_multi > 0 THEN" \
  "    IF false THEN" \
  "revert 20261112010000: it wrote a rule holding two weekdays back as a scalar row"

# The evaluations import (20261113010000; plan docs/changes/2026-10-27-season-enrollment.md, E3c). Three
# plants, each executed by hand against the smoke and supabase/tests/evaluations_import.sql (both red), and
# against the mock twin with tests/mockEvaluationsImport.test.js (and, for the second, the E2E feature):
# a registration id matched in every season (a draft's player with the same id is rewritten); a blank cell
# that clears the stored value (EV-2 loses its tier); and a completed season that is not refused up front
# (the dry run proceeds).
plant "M62 the finalizer matches a player of any season" "$M62" \
  "              AND pl.season_settings_id = v_season_settings_id
              AND pl.external_registration_id = r.registration_id" \
  "              AND pl.external_registration_id = r.registration_id" \
  "smoke 20261113010000"

plant "M62 a blank cell clears the stored value" "$M62" \
  "            skill_tier = COALESCE(u.tier_value, pl.skill_tier)," \
  "            skill_tier = u.tier_value," \
  "smoke 20261113010000"

plant "M62 a completed season is not refused up front" "$M62" \
  "    IF v_season_status = 'completed' THEN
        RAISE EXCEPTION 'Season % is completed and takes no import', v_season_settings_id
            USING ERRCODE = '22023', DETAIL = 'season_completed';
    END IF;

    -- One statement for the plan" \
  "    IF v_season_status = 'completed' AND false THEN
        RAISE EXCEPTION 'Season % is completed and takes no import', v_season_settings_id
            USING ERRCODE = '22023', DETAIL = 'season_completed';
    END IF;

    -- One statement for the plan" \
  "smoke 20261113010000"

# The demo's season choice (20261114010000; plan docs/changes/2026-11-01-demo-season-selection.md). The first was
# run by hand against a scratch cluster built with the planted migration (marked "run": the smoke, and the 5 of 52
# assertions of supabase/tests/demo_practice_schedule.sql that read the season, went red); the others are
# resolved by PLANT_ANCHORS_ONLY=1 and were not run. The smoke 20261114010000 is the check, or the migration's own
# end-state check, which holds the rule on eight dates and the shape of both functions.
#   - run: the choice never reaches the rule: every demo is dated in the default window and a visitor who
#     chose the fall is in the spring (the smoke's fall demo returns the wrong season);
#   - the visitor's own live demo reports the season they asked for now instead of the one it was started in;
#   - the `demo.started` row stops naming the season;
#   - (re-aimed at $M64, which replaces the season rule these two mutated; see the M64 plants below)
#   - the zero-argument function stops delegating to the default (the end-state check);
#   - run (review of #689, Codex P2): the visitor's own demo is read back without an order, so once its admin has
#     started a next season the repeat call returns the later one (the smoke and 2 of the 55 assertions of
#     supabase/tests/demo_practice_schedule.sql went red).
plant "M63 the choice never reaches the rule" "$M63" \
  "      FROM demo_seed.season_window(p_season, (now() AT TIME ZONE v_tz)::date) w;" \
  "      FROM demo_seed.season_window(NULL, (now() AT TIME ZONE v_tz)::date) w;" \
  "smoke 20261114010000"

plant "M63 an existing demo reports the season asked for now" "$M63" \
  "                       'season', CASE WHEN s.season_label IN ('Fall', 'Spring') THEN lower(s.season_label) END," \
  "                       'season', p_season," \
  "smoke 20261114010000"

plant "M63 demo.started stops naming the season" "$M63" \
  "        jsonb_build_object('expires_at', v_expires, 'minutes', c_minutes, 'season', v_choice)" \
  "        jsonb_build_object('expires_at', v_expires, 'minutes', c_minutes)" \
  "smoke 20261114010000"

plant "M63 an existing demo's season is read without an order" "$M63" \
  "              FROM public.season_settings s WHERE s.organization_id = v_org
             ORDER BY s.created_at, s.id LIMIT 1;" \
  "              FROM public.season_settings s WHERE s.organization_id = v_org;" \
  "smoke 20261114010000"

plant "M63 the zero-argument function stops delegating to the default" "$M63" \
  "    RETURN public.start_demo_session(NULL::text);" \
  "    RETURN public.start_demo_session('spring');" \
  "applying 20261114010000_demo_season_choice.sql"

# Its revert warns how many live demos keep their chosen season (the seed plants 5 organizations, 2 of them live
# in a chosen season) and refuses to leave a signature or the rule behind.
plant "R63 the revert counts every Fall or Spring season, not the live demos" "$R63" \
  "            AND EXISTS (SELECT 1 FROM public.season_settings s" \
  "            OR EXISTS (SELECT 1 FROM public.season_settings s" \
  "revert 20261114010000: planted 2 live demos in a chosen season"

plant "R63 the revert leaves the choosing function" "$R63" \
  "DROP FUNCTION public.start_demo_session(text);" \
  "-- DROP FUNCTION public.start_demo_session(text);" \
  "revert 20261114010000"

# The demo's fall window (20261115010000; plan docs/changes/2026-11-02-demo-fall-window.md). The migration's own
# end-state check holds the rule on ten dates (a date in each window, between them, the fall's last day and the day
# after, a Monday anchor, a Sunday end and a Tuesday end) and the shape of the function; the smoke 20261115010000
# walks every day of 2026 to 2062. The first two plants are the M63 plants that aimed at the rule's body in
# $M63 (lesson 70), re-aimed here with the anchors that moved. Which were run, and which only resolved by
# PLANT_ANCHORS_ONLY=1, is in the plan's build notes.
#   - the fall runs twelve weeks from its anchor again, not to 31 October (the end-state vectors);
#   - the default takes the window that ends last, not first (the end-state vectors);
#   - the fall ends on 30 October, a day short of the owner's date (the end-state vectors);
#   - the fall is anchored on the Monday on or after 1 August, not 17 August (the end-state vectors);
#   - the rule is left callable by a signed-in client (the end-state check);
#   - the replaced rule loses its pinned search path (the end-state check).
plant "M64 the fall runs twelve weeks" "$M64" \
  "            v_month := 8; v_day := 17; v_weeks := NULL; v_end_month := 10; v_end_day := 31;" \
  "            v_month := 8; v_day := 17; v_weeks := 12; v_end_month := NULL; v_end_day := NULL;" \
  "applying 20261115010000_demo_fall_window.sql"

plant "M64 the default is the window that ends last" "$M64" \
  "        IF season IS NULL OR v_end < season_end THEN" \
  "        IF season IS NULL OR v_end > season_end THEN" \
  "applying 20261115010000_demo_fall_window.sql"

plant "M64 the fall ends on 30 October" "$M64" \
  "v_end_month := 10; v_end_day := 31;" \
  "v_end_month := 10; v_end_day := 30;" \
  "applying 20261115010000_demo_fall_window.sql"

plant "M64 the fall is anchored on 1 August" "$M64" \
  "v_month := 8; v_day := 17;" \
  "v_month := 8; v_day := 1;" \
  "applying 20261115010000_demo_fall_window.sql"

plant "M64 the season rule is left callable by a signed-in client" "$M64" \
  "COMMENT ON FUNCTION demo_seed.season_window(text, date) IS" \
  "GRANT EXECUTE ON FUNCTION demo_seed.season_window(text, date) TO authenticated;

COMMENT ON FUNCTION demo_seed.season_window(text, date) IS" \
  "applying 20261115010000_demo_fall_window.sql"

plant "M64 the replaced rule loses its pinned search path" "$M64" \
  " STABLE
 SET search_path TO ''
AS \$function\$" \
  " STABLE
AS \$function\$" \
  "applying 20261115010000_demo_fall_window.sql"

# Its revert warns how many live demos keep a fall to 31 October (the seed plants 5 organizations, 2 of them live
# in such a fall) and restores the deployed body behind its md5.
plant "R64 the revert counts every live Fall, not only those that run to 31 October" "$R64" \
  "                         WHERE s.organization_id = o.id AND s.season_label = 'Fall'
                           AND extract(month FROM s.season_end) = 10 AND extract(day FROM s.season_end) = 31));" \
  "                         WHERE s.organization_id = o.id AND s.season_label = 'Fall'));" \
  "revert 20261115010000: planted 2 live demos in a fall to 31 October"

plant "R64 the revert restores a six-week fall that is not the deployed body" "$R64" \
  "            v_month := 8; v_day := 2; v_weeks := 6;" \
  "            v_month := 8; v_day := 2; v_weeks := 5;" \
  "revert 20261115010000"

# Editing a pending must leaves it pending (20261116010000; plan docs/changes/2026-11-02-preference-followups.md).
# The smoke 20261116010000 runs the real RPC as a real admin over a rule in each state (a pending must twice, an
# accepted must, a must kept as prefer, a rule nobody asked a must of); the migration's own end-state check holds the
# shape (one signature, a pinned definer, the grants, the new comment, that the pending branch is in the body at all).
# Every plant below that is aimed at the smoke keeps the end-state check's text in the body and breaks what the
# body does, so the check that catches it is the smoke and not the text.
#   - the pending branch sits after the kept-as-prefer branch, so it never fires: a pending must saved at prefer is
#     decided again (the old behaviour);
#   - the pending branch sits before the accepted branch: a save at must leaves the rule pending and the CHECK
#     refuses a must nobody accepted;
#   - a save of a pending rule stamps `decided_by`, or `decided_at`, as if it had decided it;
#   - an accepted must saved at prefer is no longer kept as prefer (the CHECK refuses a requested must with no
#     decision);
#   - the end-state check: the pending branch deleted; the pinned search path lost; the rule granted to anon; and the
#     md5 guard expecting a different body (so it refuses the deployed one).
plant "M65 the pending branch sits after the kept-as-prefer branch" "$M65" \
  "           must_decision = CASE WHEN v_level = 'must' THEN 'accepted'
                                WHEN must_decision = 'pending' THEN 'pending'
                                WHEN requested_level = 'must' THEN 'kept_prefer'" \
  "           must_decision = CASE WHEN v_level = 'must' THEN 'accepted'
                                WHEN requested_level = 'must' THEN 'kept_prefer'
                                WHEN must_decision = 'pending' THEN 'pending'" \
  "smoke 20261116010000"

plant "M65 the pending branch sits before the accepted branch" "$M65" \
  "           must_decision = CASE WHEN v_level = 'must' THEN 'accepted'
                                WHEN must_decision = 'pending' THEN 'pending'" \
  "           must_decision = CASE WHEN must_decision = 'pending' THEN 'pending'
                                WHEN v_level = 'must' THEN 'accepted'" \
  "smoke 20261116010000"

plant "M65 a pending edit stamps decided_by" "$M65" \
  "           decided_by = CASE WHEN v_level = 'must'
                                  OR (requested_level = 'must' AND must_decision IS DISTINCT FROM 'pending')" \
  "           decided_by = CASE WHEN v_level = 'must' OR requested_level = 'must'" \
  "smoke 20261116010000"

plant "M65 a pending edit stamps decided_at" "$M65" \
  "           decided_at = CASE WHEN v_level = 'must'
                                  OR (requested_level = 'must' AND must_decision IS DISTINCT FROM 'pending')" \
  "           decided_at = CASE WHEN v_level = 'must' OR requested_level = 'must'" \
  "smoke 20261116010000"

plant "M65 an accepted must saved at prefer is no longer kept as prefer" "$M65" \
  "                                WHEN requested_level = 'must' THEN 'kept_prefer'
" \
  "" \
  "smoke 20261116010000"

plant "M65 the pending branch is deleted" "$M65" \
  "                                WHEN must_decision = 'pending' THEN 'pending'
" \
  "" \
  "applying 20261116010000_edit_keeps_must_pending.sql"

plant "M65 the replaced body loses its pinned search path" "$M65" \
  "SET search_path TO 'public'
SET \"TimeZone\" TO 'UTC'
AS \$function\$" \
  "SET \"TimeZone\" TO 'UTC'
AS \$function\$" \
  "applying 20261116010000_edit_keeps_must_pending.sql"

plant "M65 the replaced edit RPC is granted to anon" "$M65" \
  "COMMENT ON FUNCTION public.admin_edit_practice_preference(uuid, text, text[], integer[], uuid[], boolean, boolean, boolean, text, date, date) IS" \
  "GRANT EXECUTE ON FUNCTION public.admin_edit_practice_preference(uuid, text, text[], integer[], uuid[], boolean, boolean, boolean, text, date, date) TO anon;

COMMENT ON FUNCTION public.admin_edit_practice_preference(uuid, text, text[], integer[], uuid[], boolean, boolean, boolean, text, date, date) IS" \
  "applying 20261116010000_edit_keeps_must_pending.sql"

plant "M65 the md5 guard expects a different body" "$M65" \
  "    IF v_md5 IS DISTINCT FROM '4d909e3ea286460367c2ca7c8671f89d' THEN" \
  "    IF v_md5 IS DISTINCT FROM '4d909e3ea286460367c2ca7c8671f89e' THEN" \
  "applying 20261116010000_edit_keeps_must_pending.sql"

# Its revert restores the deployed body behind its md5 and the old comment, and the harness then runs the old
# meaning as the planted admin (an edit of a pending must at prefer decides it).
plant "R65 the revert restores a body that is not the deployed one" "$R65" \
  "    SELECT * INTO v_before FROM public.coach_practice_preferences WHERE id = p_preference_id FOR UPDATE;" \
  "    SELECT * INTO v_before FROM public.coach_practice_preferences WHERE id = p_preference_id;" \
  "revert 20261116010000"

plant "R65 the revert leaves the new comment" "$R65" \
  "  'Admin-only: replace an in-force rule''s conditions, level, priority and window (the coach and team stay). Audited as practice_preference.edited with before and after. 20261112010000.';" \
  "  'Admin-only: replace an in-force rule''s conditions, level, priority and window (the coach and team stay). A requested must that is still pending stays pending when it is saved at prefer. 20261116010000.';" \
  "revert 20261116010000"

# The GIN index on players.custom_attributes (docs/changes/2026-11-02-data-followups.md, item 1). The migration
# must do nothing where the index exists (production), refuse a same-named index of another shape, and its revert
# must leave the index alone. run.sh builds the database up to the migration, applies it again, swaps the index for
# a btree of the same name and applies it again, then runs the revert; the smoke reads the end state at head. Four
# plants, each aimed at one of those:
#   - the migration drops and rebuilds the index on every apply (run.sh: the relfilenode changes);
#   - its check reports instead of refusing (run.sh: the btree index is accepted);
#   - the revert drops the index (run.sh: the verdict after the revert);
#   - the smoke looks for another index in the plan (the smoke itself goes red).
plant "M66 the index is dropped and rebuilt on every apply" "$M66" \
  "CREATE INDEX IF NOT EXISTS players_custom_attributes_gin_idx
    ON public.players USING gin (custom_attributes);" \
  "DROP INDEX IF EXISTS public.players_custom_attributes_gin_idx;
CREATE INDEX players_custom_attributes_gin_idx
    ON public.players USING gin (custom_attributes);" \
  "20261117010000: re-applied onto a database that already holds the index, the migration rebuilt it"

plant "M66 the check reports instead of refusing" "$M66" \
  "        RAISE EXCEPTION 'players_custom_attributes_gin_idx is not the GIN index on public.players (custom_attributes) that production holds: %; drop or rename it and apply this migration again', v_why;" \
  "        RAISE NOTICE 'players_custom_attributes_gin_idx is not the GIN index on public.players (custom_attributes) that production holds: %; drop or rename it and apply this migration again', v_why;" \
  "20261117010000: re-applied onto a database whose players_custom_attributes_gin_idx is a btree index, the migration accepted it"

plant "R66 the revert drops the index" "$R66" \
  "COMMIT;" \
  "DROP INDEX public.players_custom_attributes_gin_idx;

COMMIT;" \
  "revert 20261117010000: the revert did not leave players_custom_attributes_gin_idx as it was"

plant "S66 the smoke looks for another index in the plan" "$S66" \
  "IF position('players_custom_attributes_gin_idx' IN v_plan) = 0 THEN" \
  "IF position('players_pkey' IN v_plan) = 0 THEN" \
  "smoke 20261117010000"

# The dead column players.placement_eligible (docs/changes/2026-11-03-drop-placement-eligible.md). run.sh builds the
# database to the migration before it, plants three players (two true, one false), applies the migration to be
# refused, sets the row to true and applies it again; the migration's own end-state check refuses a function that
# still names the column; the revert is applied onto two planted players and read back from the catalogue. Three
# plants, each aimed at one of those:
#   - the value guard counts the players that hold true, so it names 2 where the planted false row is 1 (run.sh:
#     the drop stage);
#   - the replaced fence keeps the dropped column in its list, so the migration's end-state check refuses to
#     commit (the build stops at the migration);
#   - the revert re-adds the column with another default, so its own end-state check refuses (the revert stage).
plant "M67 the guard counts the players that hold true" "$M67" \
  "        EXECUTE 'SELECT count(*) FROM public.players WHERE NOT placement_eligible' INTO v_false;" \
  "        EXECUTE 'SELECT count(*) FROM public.players WHERE placement_eligible' INTO v_false;" \
  "drop 20261118010000: refused, but without naming the 1 player that holds false"

plant "M67 the fence keeps the dropped column in its allowlist" "$M67" \
  "        'willing_to_coach', 'updated_at'
    ];" \
  "        'willing_to_coach', 'placement_eligible', 'updated_at'
    ];" \
  "applying 20261118010000_drop_players_placement_eligible.sql"

plant "R67 the revert re-adds the column without its default" "$R67" \
  "    ADD COLUMN IF NOT EXISTS placement_eligible boolean NOT NULL DEFAULT true;" \
  "    ADD COLUMN IF NOT EXISTS placement_eligible boolean NOT NULL DEFAULT false;" \
  "revert 20261118010000"

# The Published switch (docs/changes/2026-11-03-schedule-expansion.md, PR 1). The smoke docs/sql/20261119010000_smoke.sql
# runs the guard, the game save, cancel, delete team and the switch for real, as a signed-in admin, and must go red for
# each plant (the pgTAP file, supabase/tests/game_published.sql, is CI's and holds the full table; the same three
# plants were also run against it on a database built from the migrations, with a local stand-in for pgTAP). The first
# two now aim at 20261120010000 ($M69), which replaced the guard and the game save whole:
#   - the guard's column list omits home_team_id, so a team swap on a Published game goes through;
#   - the omission check is removed, so a save that leaves a Published game out is accepted;
#   - the switch stops requiring a reason when it turns Published off.
plant "M69 the guard's column list omits home_team_id" "$M71" \
  "NEW.field_id, NEW.home_team_id, NEW.away_team_id, NEW.week_index, NEW.start, NEW.\"end\")
       IS NOT DISTINCT FROM
       (OLD.game_slot_id, OLD.slot_id, OLD.field_id, OLD.home_team_id, OLD.away_team_id," \
  "NEW.field_id, NEW.away_team_id, NEW.week_index, NEW.start, NEW.\"end\")
       IS NOT DISTINCT FROM
       (OLD.game_slot_id, OLD.slot_id, OLD.field_id, OLD.away_team_id," \
  "smoke 20261119010000"

plant "M69 the game save no longer refuses an omitted Published game" "$M71" \
  "    IF v_omitted_count > 0 THEN" \
  "    IF false THEN" \
  "smoke 20261119010000"

plant "M68 the switch no longer needs a reason to allow changes" "$M68" \
  "        IF v_reason IS NULL THEN
            RAISE EXCEPTION 'allowing changes to a Published game needs a reason'" \
  "        IF false THEN
            RAISE EXCEPTION 'allowing changes to a Published game needs a reason'" \
  "smoke 20261119010000"

# A game keeps its id (docs/changes/2026-11-06-games-table-source-of-truth.md, F11-1). The smoke
# docs/sql/20261120010000_smoke.sql runs the in-place save and its refusals for real, as a signed-in admin, and must go
# red for each plant (the pgTAP file, supabase/tests/game_identity.sql, is CI's and holds the full table):
#   - the save reads no ids (the payload's id is NULL), so a moved game is a new row again, as before this migration;
#   - the clash check is removed, so a game moved onto an older hidden row meets the unique index (23505) instead of
#     being refused by name with both ids;
#   - the season check is removed, so a game stored in another season of the organization, named by its id, is rewritten
#     into the save's season instead of being refused (22023 game_identity_season).
plant "M69 the game save reads no ids, so a moved game is a new row again" "$M71" \
  "                    assignment_items.ordinality AS assignment_ordinal,
                    NULLIF(value->>'id', '')::uuid AS id," \
  "                    assignment_items.ordinality AS assignment_ordinal,
                    NULL::uuid AS id," \
  "smoke 20261120010000"

plant "M69 the clash check is removed" "$M71" \
  "    IF v_clash_first IS NOT NULL THEN" \
  "    IF false THEN" \
  "smoke 20261120010000"

plant "M69 the season of a named game is not checked" "$M71" \
  "        IF v_season_first IS NOT NULL THEN" \
  "        IF false THEN" \
  "smoke 20261120010000"

# The games import (docs/changes/2026-11-03-schedule-expansion.md 4.5 to 4.7, PR 5). The smoke
# docs/sql/20261121010000_smoke.sql runs the preview, the apply, the re-import and the rollback for real, as a signed-in
# admin, and must go red for each plant (the pgTAP file, supabase/tests/game_import_apply_rollback.sql, is CI's and holds
# the full table; the same plants were also run against a database built from the migrations with the local pgTAP
# stand-in, which is NOT pgTAP and has missed real CI failures):
#   - a dry run writes (the preview and the apply stop being one plan with the writes off);
#   - a row with a Game ID is matched by its tuple, not by (season, Game ID): a moved game is a second row;
#   - the held predicate is not asked, so a Published game whose row changed is updated instead of skipped-published;
#   - the rollback no longer refuses after a game it wrote has changed;
#   - the rollback no longer refuses after a TIME TBD game it wrote has changed (Codex on 305137b);
#   - a re-import is never "nothing to apply", so it makes a run again;
#   - the guard's rollback exemption is gone, so the rollback cannot take a Published game back;
#   - the metrics view counts an outside club as one of the organization's teams (the condition is kept in the text, so the
#     migration's own end-state check, which wants the view to name the column, does not catch it first).
plant "M70 a dry run writes" "$CARRIED_GAME_SCORES" \
  "    IF v_dry THEN
        RETURN v_result;
    END IF;" \
  "    IF false THEN
        RETURN v_result;
    END IF;" \
  "smoke 20261121010000"

plant "M70 a Game ID is matched by its tuple, not by (season, Game ID)" "$CARRIED_GAME_SCORES" \
  "                                AND CASE WHEN w.game_id IS NOT NULL
                                         THEN ga.season_settings_id = v_season AND ga.external_ref = w.game_id" \
  "                                AND CASE WHEN false
                                         THEN ga.season_settings_id = v_season AND ga.external_ref = w.game_id" \
  "smoke 20261121010000"

plant "M70 a held game is updated, not skipped" "$CARRIED_GAME_SCORES" \
  "            WHEN g.match_id = ANY (v_held) THEN 'skip-held'" \
  "            WHEN false THEN 'skip-held'" \
  "smoke 20261121010000"

plant "M70 the rollback no longer refuses after a change" "$CARRIED_GAME_SCORES" \
  "    IF cardinality(v_changed) + cardinality(v_changed_tbd) > 0 THEN" \
  "    IF false THEN" \
  "smoke 20261121010000"

plant "M70 the rollback does not judge a TIME TBD game against what the apply left" "$CARRIED_GAME_SCORES" \
  "                        ELSE s.id IS NULL OR NOT public.game_import_row_unchanged(to_jsonb(s), r.applied_payload) END) x;" \
  "                        ELSE false END) x;" \
  "smoke 20261121010000"

plant "M70 a re-import is never nothing to apply" "$CARRIED_GAME_SCORES" \
  "    v_nothing := (v_work = 0);" \
  "    v_nothing := false;" \
  "smoke 20261121010000"

plant "M70 the guard has no rollback exemption" "$M71" \
  "    IF v_job IS NOT NULL AND OLD.import_job_id IS NOT NULL AND OLD.import_job_id::text = v_job THEN" \
  "    IF false THEN" \
  "smoke 20261121010000"

plant "M70 the metrics count an outside club as a team" "$M70" \
  "        AND NOT t.is_external) AS total_teams," \
  "        AND NOT (t.is_external AND false)) AS total_teams," \
  "smoke 20261121010000"

# Fix round 1 of the games import (the reviews of its first push): the smoke also holds
#   - the stored mapping is audited, one `import.mapped` row for the job (the plant cites another resource, so the job has none);
#   - two labels that create one name are ONE creation (the plant gives each label its own id, so the preview counts one and
#     the apply writes a team the games do not name, or two).
plant "M70 the stored mapping's audit row cites no job" "$M70" \
  "        PERFORM public.record_audit_event(v_job.organization_id, 'import.mapped', 'import_job', p_import_job_id," \
  "        PERFORM public.record_audit_event(v_job.organization_id, 'import.mapped', 'import_job', gen_random_uuid()," \
  "smoke 20261121010000"

plant "M70 two labels that create one team are two creations" "$CARRIED_GAME_SCORES" \
  "               first_value(k3.own_id) OVER (PARTITION BY k3.kind, k3.division_ref, public.normalise_external_label(k3.cname) ORDER BY k3.tkey) AS new_id," \
  "               k3.own_id AS new_id," \
  "smoke 20261121010000"

# Fix round 2 of the games import (Codex's four findings and the owner's two answers of 2026-11-09). The smoke also holds
#   - the shells are ONE team run in the shape the pages read (teamsByDivision beside teams and team_players);
#   - a TIME TBD game is found by its Game ID (not its week), keeps its date, and a Published game's row is skipped, not converted;
#   - two games that swap places are both written (the step-out), a place a game the file moves holds is not a clash, and the
#     rollback steps the pair out of the unique place too and stands a converted game up again;
#   - a name that differs from one that exists only by a run of spaces is the existing name (core's comparison).
# The pgTAP files (supabase/tests/game_import_round2.sql and game_import_apply_rollback.sql) hold the full table; the plants
# the smoke does not catch (a venue, a division, an outside club named with a run of spaces; another Game ID on a held TIME
# TBD tuple; the conversion warning) were run against the pgTAP stand-in only and are in the pull request.
plant "M70 the shells' team run carries no teamsByDivision" "$CARRIED_GAME_SCORES" \
  "                      FROM _gi_team t
                     WHERE t.kind = 'shell' AND t.creator AND t.division_ref = v_div.division_ref AND t.new_id = ANY (v_shell_arr)), '[]'::jsonb));
            END LOOP;
            v_results := v_base || jsonb_build_object(
                'teamsByDivision', v_grouped," \
  "                      FROM _gi_team t
                     WHERE t.kind = 'shell' AND t.creator AND t.division_ref = v_div.division_ref AND t.new_id = ANY (v_shell_arr)), '[]'::jsonb));
            END LOOP;
            v_results := v_base || jsonb_build_object(
                'teamsByDivisionMissing', v_grouped," \
  "smoke 20261121010000"

plant "M70 a TIME TBD game is not found by its Game ID" "$CARRIED_GAME_SCORES" \
  "                            AND ((w.game_id IS NOT NULL AND s.external_ref = w.game_id)" \
  "                            AND ((false AND s.external_ref = w.game_id)" \
  "smoke 20261121010000"

plant "M70 a TIME TBD game's date is not stored" "$CARRIED_GAME_SCORES" \
  "v_run_id, t.game_id, t.gdate
          FROM _gi_t t WHERE t.verdict = 'insert';" \
  "v_run_id, t.game_id, NULL
          FROM _gi_t t WHERE t.verdict = 'insert';" \
  "smoke 20261121010000"

plant "M70 a held game's TIME TBD row converts it" "$CARRIED_GAME_SCORES" \
  "            WHEN t.ga_id IS NOT NULL AND t.ga_id = ANY (v_held) THEN 'skip-held'" \
  "            WHEN false THEN 'skip-held'" \
  "smoke 20261121010000"

plant "M70 a swap has no step-out" "$CARRIED_GAME_SCORES" \
  "         WHERE ga.id IN (SELECT g.match_id FROM _gi_g g WHERE g.verdict = 'update' AND g.leaves)
           AND EXISTS (SELECT 1 FROM _gi_g h" \
  "         WHERE false AND ga.id IN (SELECT g.match_id FROM _gi_g g WHERE g.verdict = 'update' AND g.leaves)
           AND EXISTS (SELECT 1 FROM _gi_g h" \
  "smoke 20261121010000"

plant "M70 a swap is a clash (the games the file moves still hold their places)" "$CARRIED_GAME_SCORES" \
  "                          AND g2.id NOT IN (SELECT x.match_id FROM _gi_g x WHERE x.verdict = 'update' AND x.leaves)
                          AND g2.id NOT IN (SELECT t.ga_id FROM _gi_t t WHERE t.conv));" \
  "                          AND g2.id NOT IN (SELECT x.match_id FROM _gi_g x WHERE false)
                          AND g2.id NOT IN (SELECT t.ga_id FROM _gi_t t WHERE t.conv));" \
  "smoke 20261121010000"

plant "M70 the rollback does not step a swapped pair out of the unique place" "$CARRIED_GAME_SCORES" \
  "       AND r.target_table = 'game_assignments' AND r.operation = 'updated' AND r.rolled_back_at IS NULL
       AND (ga.home_team_id, ga.away_team_id, ga.game_slot_id, ga.week_index)
           IS DISTINCT FROM ((r.previous_payload" \
  "       AND r.target_table = 'game_assignments' AND r.operation = 'updated' AND r.rolled_back_at IS NULL
       AND false AND (ga.home_team_id, ga.away_team_id, ga.game_slot_id, ga.week_index)
           IS DISTINCT FROM ((r.previous_payload" \
  "smoke 20261121010000"

plant "M70 a team name with a run of spaces is not the name that exists" "$CARRIED_GAME_SCORES" \
  "                    WHERE t.division_id = j.division_existing AND public.normalise_external_label(t.name) = public.normalise_external_label(j.cname))) AS name_taken," \
  "                    WHERE t.division_id = j.division_existing AND lower(btrim(t.name)) = lower(btrim(j.cname)))) AS name_taken," \
  "smoke 20261121010000"

plant "M70 the rollback does not stand a converted game up again" "$CARRIED_GAME_SCORES" \
  "       AND r.operation = 'deleted' AND r.rolled_back_at IS NULL;
    GET DIAGNOSTICS n_games_reinserted = ROW_COUNT;" \
  "       AND r.operation = 'deleted' AND r.rolled_back_at IS NULL AND false;
    GET DIAGNOSTICS n_games_reinserted = ROW_COUNT;" \
  "smoke 20261121010000"

plant "M70 a placed game made TIME TBD is not warned" "$CARRIED_GAME_SCORES" \
  "              FROM _gi_t t WHERE t.conv) w;" \
  "              FROM _gi_t t WHERE false) w;" \
  "smoke 20261121010000"

# The revert (docs/sql/20261121010000_revert.sql) refuses while an import is applied, and leaves no column of the
# migration behind. The harness plants an applied import (an unrolled record, an outside club, a TIME TBD game from a
# file), requires the first run to refuse in its words and change nothing, rolls the import back by hand, and runs it again.
plant "R70 the revert does not refuse while an import is applied" "$R70" \
  "    IF v_live > 0 OR v_clubs > 0 OR v_tbd > 0 THEN" \
  "    IF false THEN" \
  "revert 20261121010000"

plant "R70 the revert leaves the TIME TBD date column" "$R70" \
  "ALTER TABLE public.schedule_tbd DROP COLUMN IF EXISTS game_date;" \
  "SELECT 1;" \
  "revert 20261121010000"

plant "R70 the revert leaves the outside-club column" "$R70" \
  "ALTER TABLE public.teams DROP COLUMN IF EXISTS is_external;" \
  "SELECT 1;" \
  "revert 20261121010000"

# Scores, the held rule and standings (docs/changes/2026-11-06-games-table-source-of-truth.md, F11-2). The smoke
# docs/sql/20261122010000_smoke.sql enters a score on a saved game as a signed-in admin and must go red for each plant (the
# pgTAP file, supabase/tests/game_scores.sql, is CI's and holds the full table; the same plants were also run against a
# database built from the migrations with the local pgTAP stand-in, which is NOT pgTAP):
#   - the held predicate ignores scores (the condition stays in the text, so the migration's own end-state check, which
#     wants the predicate to name the score table, does not catch it first): a scored game is moved, left out, cancelled;
#   - the standings view counts an outside opponent whatever the organization's setting says.
# The plan's third plant (the carry removed from the save: a regeneration that does not pin a scored game) is a vitest
# mutation of the page's pin set, in the pull request.
plant "M71 the held predicate ignores scores" "$M71" \
  "            OR EXISTS (SELECT 1 FROM public.game_scores gs WHERE gs.game_id = ga.id))" \
  "            OR (false AND EXISTS (SELECT 1 FROM public.game_scores gs WHERE gs.game_id = ga.id)))" \
  "smoke 20261122010000"

plant "M71 the standings count an outside opponent" "$M71" \
  "           (NOT opp.is_external OR public.standings_counts_outside(own.division_id)) AS counted" \
  "           (NOT (opp.is_external AND false) OR public.standings_counts_outside(own.division_id)) AS counted" \
  "smoke 20261122010000"

# The review of #725 (R1): the helper the standings view calls ran as its caller, and its caller (a signed-in reader) may
# not execute org_flag, so every member's read of the standings failed once a result against an outside club existed.
# The migration's own end-state check refuses to commit when the helper is an invoker again (so the plant stops at the
# apply); without that check the smoke, which reads the view as the role `authenticated`, fails with 42501 (run by hand).
# Re-aimed at $M81 (20261124010000 replaces standings_counts_outside whole; it stays a definer for the same reason, and
# that migration's end-state check refuses to commit when it is not).
plant "M71 the standings helper runs as its caller" "$M81" \
  "STABLE
SECURITY DEFINER
SET search_path = public
AS \$\$
    SELECT COALESCE((SELECT public.scoped_setting_value(d.id, 'standings_count_outside_results') = 'true'::jsonb" \
  "STABLE
SET search_path = public
AS \$\$
    SELECT COALESCE((SELECT public.scoped_setting_value(d.id, 'standings_count_outside_results') = 'true'::jsonb" \
  "applying 20261124010000_settings_scope.sql"

# The revert (docs/sql/20261122010000_revert.sql) refuses while a score is recorded. The harness plants one, requires the
# first run to refuse in its words and change nothing, removes the score, and runs it again.
plant "R71 the revert does not refuse while a score is recorded" "$R71" \
  "    IF v_scores > 0 THEN" \
  "    IF false THEN" \
  "revert 20261122010000"

# 20261123010000: the practice schedule import. The plan's three plants (PR 10) and three of this file's own:
#   - the dry run's sentinel is removed, so a preview writes (and completes the job);
#   - ON CONFLICT ... DO NOTHING is removed, so a re-import meets the unique key and fails;
#   - the flag step hands the gate only the file's auto rows, so the manual rows go unflagged;
#   - the rollback no longer refuses after a practice it wrote has changed;
#   - an arriving row of a probable move is added without its tick;
#   - the rollback reads no reference, so a field an admin gave a blackout since is deleted with the blackout;
#   and two the review round asked for: the job's status not judged after the locks (a completed job applied again), and a
#   slot found by its key not compared with the row (a practice could outlive its slot).
plant "M80 the dry run's sentinel is removed (a preview writes)" "$SCHEDULE_IMPORT_PREVIEWS" \
  "        IF v_dry THEN
            RAISE EXCEPTION 'practice import dry run: every write is undone' USING ERRCODE = 'SLD01';
        END IF;" \
  "        IF false THEN
            RAISE EXCEPTION 'practice import dry run: every write is undone' USING ERRCODE = 'SLD01';
        END IF;" \
  "smoke 20261123010000"

plant "M80 ON CONFLICT DO NOTHING is removed (a re-import fails)" "$SCHEDULE_IMPORT_PREVIEWS" \
  "            ON CONFLICT (team_id, practice_slot_id, effective_date_range)
                WHERE practice_slot_id IS NOT NULL AND effective_date_range IS NOT NULL
            DO NOTHING
            RETURNING id, team_id, practice_slot_id, effective_date_range" \
  "            RETURNING id, team_id, practice_slot_id, effective_date_range" \
  "smoke 20261123010000"

plant "M80 the flag step hands the gate auto rows only" "$SCHEDULE_IMPORT_PREVIEWS" \
  "          FROM _pi_asg a WHERE COALESCE(a.existing_id, a.new_id) IS NOT NULL;" \
  "          FROM _pi_asg a JOIN public.practice_assignments pz ON pz.id = COALESCE(a.existing_id, a.new_id) WHERE pz.source = 'auto';" \
  "smoke 20261123010000"

plant "M80 the rollback no longer refuses after a change" "$M80" \
  "    IF cardinality(v_changed) > 0 THEN" \
  "    IF false THEN" \
  "smoke 20261123010000"

plant "M80 a probable move is added without its tick" "$SCHEDULE_IMPORT_PREVIEWS" \
  "SET probable_move = true, held_back = NOT (a.row_key = ANY (v_add))" \
  "SET probable_move = true, held_back = false" \
  "smoke 20261123010000"

plant "M80 the job's status is not judged after the locks (review round)" "$SCHEDULE_IMPORT_PREVIEWS" \
  "    -- A finished job answers with the result it stored (a retry after a lost response writes nothing).
    IF v_job.status IN ('completed', 'completed_with_warnings') THEN
        IF v_job.warning_summary ? 'practice_import' THEN
            RETURN (v_job.warning_summary -> 'practice_import') || jsonb_build_object('replayed', true);
        END IF;
        RAISE EXCEPTION 'Import job % is already %', p_import_job_id, v_job.status USING ERRCODE = '22023';
    END IF;
    IF v_job.status IN ('failed', 'needs_fix') THEN
        RAISE EXCEPTION '% import job % cannot be applied: a new file is a new job', initcap(v_job.status), p_import_job_id
            USING ERRCODE = '22023', DETAIL = 'import_not_ready_to_apply';
    END IF;
    -- Only a job whose staging finished (mark_import_job_ready_to_apply) is applied: one still importing may be missing rows.
    IF v_job.status <> 'ready_to_apply' THEN
        RAISE EXCEPTION 'Import job % is %, not ready_to_apply: stage the whole file first', p_import_job_id, v_job.status
            USING ERRCODE = '22023', DETAIL = 'import_not_ready_to_apply';
    END IF;" \
  "" \
  "smoke 20261123010000"

plant "M80 a found slot is not compared with the row (review round)" "$SCHEDULE_IMPORT_PREVIEWS" \
  "         WHERE ps.id = g.slot_id AND NOT g.created" \
  "         WHERE ps.id = g.slot_id AND false" \
  "smoke 20261123010000"

plant "M80 the rollback reads no reference" "$M80" \
  "                   AND NOT (x.id = ANY (v_refd))" \
  "                   AND true" \
  "smoke 20261123010000"

# 20261124010000: the settings cascade. The plan's three plants (F11-4a) and two of the review round, each executed against the smoke and against the
# pgTAP file on the local stand-in (which is NOT pgTAP):
#   - the resolver treats an explicit false as unset, so an inherited true wins (the smoke's precedence check);
#   - the rollover's division block is removed, so a division's value does not reach its copy (the smoke's rollover,
#     which the function's own count check refuses first);
#   - the standings seam still reads org_flag (the migration's own end-state check refuses to commit; without it the
#     smoke's seam check fails).
plant "M81 the resolver treats an explicit false as unset" "$M81" \
  "     WHERE s.division_id = p_division_id AND s.key = p_key;" \
  "     WHERE s.division_id = p_division_id AND s.key = p_key AND s.value <> 'false'::jsonb;" \
  "smoke 20261124010000"

plant "M81 the rollover does not copy division values" "$M81" \
  "      JOIN public.divisions nd ON nd.season_settings_id = v_new_id AND nd.name = sd.name
     WHERE NOT s.frozen_from_organization;" \
  "      JOIN public.divisions nd ON nd.season_settings_id = v_new_id AND nd.name = sd.name AND false
     WHERE NOT s.frozen_from_organization;" \
  "smoke 20261124010000"

# The review round of #733 (two more): an organization change that does not hold a completed season's inheriting
# divisions at their value (the smoke's freeze check: the completed division follows the organization), and the tenancy
# trigger left out (the smoke's insert naming another organization's division goes through).
plant "M81 an organization change rewrites a completed season (no freeze)" "$PAIRING" \
  "        IF v_old_effective IS DISTINCT FROM COALESCE(v_value, v_key.default_value) THEN" \
  "        IF false THEN" \
  "smoke 20261124010000"

plant "C7 a configured practice pair passes on the wrong day" "$PAIRING" \
  "OR NOT (j.pairs ? (j.day_of_week::text" \
  "OR false AND NOT (j.pairs ? (j.day_of_week::text" \
  "smoke 20261127010000"

plant "M81 no tenancy trigger on scoped_settings" "$M81" \
  "CREATE TRIGGER scoped_settings_enforce_tenancy
    BEFORE INSERT OR UPDATE ON public.scoped_settings
    FOR EACH ROW EXECUTE FUNCTION public.scoped_settings_enforce_tenancy();" \
  "SELECT 1;" \
  "smoke 20261124010000"

plant "M81 the standings seam still reads org_flag" "$M81" \
  "    SELECT COALESCE((SELECT public.scoped_setting_value(d.id, 'standings_count_outside_results') = 'true'::jsonb" \
  "    SELECT COALESCE((SELECT public.org_flag(d.organization_id, 'standings_count_outside_results', false)" \
  "applying 20261124010000_settings_scope.sql"

# ---------------------------------------------------------------------------
# The census, executed rather than counted by eye
# ---------------------------------------------------------------------------
#
# **"All seven claims have a plant" was a sentence in a comment, and it was
# false.** Claim 6 had none, and nothing in the run said so -- the sweep printed
# every plant caught and exited 0 with a health claim nobody had ever tried to
# make fail. That is the same falsely perfect result this whole file exists to
# stop, one level up: a census that cannot fail is not a census.
#
# So it runs. The UNIVERSE comes from the BASELINE transcript -- a claim is a
# claim because the green harness PRINTED it -- and not from this file, because
# a set derived from the thing being checked compares a set against itself. Add
# a claim to run.sh and this fails on its first run rather than on the round
# someone re-counts. The COVERAGE comes from the table below, and it is checked
# against THIS RUN's results: a prover that has stopped catching its defect
# fails the census exactly as loudly as a claim with no prover at all.
#
# The only branch deliberately without a prover is still QUERY-FAILED, argued
# where it lives: it comes from `psql_cmd` itself failing, which no mutation of
# a file this sweep plants can cause. Claim 4's other three branches are named
# here, all three, because the rule that finding taught is to enumerate the ways
# a claim can go RED rather than the lines it prints when it does not.
declare -A CLAIM_PROVER=(
  ["(checked) an ordinary practice save that omits, moves, re-ranges or overlaps an existing row is refused as locked, 4 of 4, and changes nothing"]="M15 the writer's lock check is removed"
  ["(checked) a practice unlock is per row: unlocking one of a team's two rows leaves the other locked"]="M15 unlock is by team, not by row"
  ["(checked) only an org admin with a uid may unlock a practice row: a service-role caller is refused by the unlock gate itself and a signed-in non-member by the membership check"]="M15 the unlock gate no longer refuses a caller with no uid"
  ["(checked) every accepted practice unlock leaves one practice.unlock_accepted audit row carrying the row's before-image"]="M15 the unlock audit call is dropped"
  ["(checked) a practice exception is stored in practice_exceptions, not as an assignment row, and survives a later ordinary save"]="M15 exceptions are stored as assignment rows"
  ["(checked) deleting a practice series that holds a live exception is refused (23503); cancelling it withdraws the exception in the same transaction, audited"]="M15 practice_exceptions' assignment FK cascades"
  ["(checked) a practice save carrying a stale base_fingerprint is refused (40001) and writes nothing"]="M15 the base_fingerprint check is skipped"
  ["(checked) a practice save adding a same-weekday slot that only touches an existing one at its boundary is accepted: the minute test is strict"]="M15 the double-booking minute test counts a touching boundary as a clash"
  ["(checked) a practice save adding a second weekday over the same range to a team is accepted: a double-booking is a time clash, not a range overlap"]="M15 the double-booking rule reverts to range-only"
  ["(checked) a practice save adding a same-weekday slot at overlapping minutes to a team is refused as locked, naming the row it clashes with"]="M15 the double-booking time predicate is dropped entirely"
  ["(checked) a practice save adding a same-weekday slot at non-overlapping minutes to a team is accepted"]="M15 the double-booking rule ignores minutes"
  ["(checked) the writer-v3 revert refused while 2 unresolved practice exceptions existed, then archived all 3 onto their run before dropping the table"]="R15 the revert drops unresolved exceptions without archiving"
  ["(checked) the practice_exceptions tbd_reason CHECK admits past-sunset and sunset-unknown, and refuses a misspelling"]="M18 the tbd_reason CHECK drops sunset-unknown"
  ["(checked) the practice_exceptions cause_kind CHECK admits daylight, and refuses an unknown cause and a daylight exception of any other shape"]="M18 the cause_kind CHECK drops daylight|M18 the daylight shape CHECK admits any reason"
  ["(checked) the practice writer refuses a mid-range daylight TIME TBD window, and a new_assignment on another season's team"]="M18 the mid-range daylight window check is removed|M18 new_assignment skips the season scope"
  ["(checked) a daylight exception naming a same-save new row by its key is recorded on exactly that row, not the team's other row on the slot"]="M18 the new-row resolution links the team's other row on the slot|M18 the new-row resolution resolves nothing"
  ["(checked) the daylight-exceptions revert refused while 2 daylight exceptions existed, then archived both onto their run and kept the older exception"]="R18 the revert archives daylight exceptions without being told to"
  ["(checked) the daylight-exceptions revert leaves exactly one persist_practice_schedule, the 20260929000000 writer without new_assignment, and the old tbd_reason and cause_kind CHECKs"]="R18 the revert does not restore the writer"
  ["(checked) the revert named the retirement it was about to erase"]="R1 revert erases a future retirement silently"
  ["(checked) the revert counted the practice assignment it was about to expose"]="R3 revert exposes dangling rows silently"
  ["(checked) the revert named the retirement guard it was putting back"]="R3 revert reinstates the weaker guard silently"
  ["(checked) exactly one public.admin_retire_field survives the revert, and it no longer calls the dropped producer"]="R3 revert drops the retirement RPC instead of restoring it|R3 the restored retire still calls the dropped producer|R3 revert restores retire under a second signature"
  ["(checked) the restored admin_retire_field resolves and runs both its refusal and its confirmed path"]="R3 the restored retire calls a helper the revert also drops|R3 the restored retire's CONFIRMED path calls a dropped helper"
  ["(checked) the revert counted the field-less profile already in the database"]="R4 revert counts no orphans"
  ["(checked) the revert named the import guard it was putting back"]="R4 revert reinstates the unguarded body silently"
  ["(checked) both stale-comment literals in the smoke are wording the revert actually restores"]="M5-SMOKE a stale-comment literal drifts from the revert's wording"
  ["(checked) applying the migration onto a database that already holds a field-less profile warns and counts it"]="M4 the apply-time orphan report never fires|M4 the apply-time report counts the wrong set"
  ["(checked) the revert named the two bundled fixes it also undoes, and counted the rows one of them strands"]="R4 revert does not name the two bundled fixes it also undoes|R4 revert counts no stranded refusals"
  ["(checked) exactly one public.finalize_field_availability_import_job survives the revert, and its body no longer carries the resolution guard"]="R4 revert drops the finalizer instead of restoring it|R4 revert leaves the guard in place|R4 revert restores the finalizer under a second signature"
  ["(checked) applying the migration onto a database that already holds a field-less profile counts what it leaves behind"]="M5 the LEAVING report never fires|M5 the LEAVING report counts the wrong set"
  ["(checked) the revert counted the attached profile and its window it was about to expose, and the orphan already there"]="R5 revert counts the wrong profiles"
  ["(checked) the revert named the sixth booking kind it was removing"]="R5 revert removes the sixth kind silently"
  ["(checked) the revert named the rollback guard it was putting back"]="R5 revert reinstates the two-table rollback guard silently"
  ["(checked) the revert named the two silent arms it restores, and counted the jobs whose blocked list is stranded"]="R5 revert does not name the silent arms it restores|R5 revert counts no stranded blocked lists"
  ["(checked) exactly one public.field_bookings survives the revert, and it no longer enumerates the profile"]="R5 revert drops the producer instead of restoring it|R5 revert leaves the sixth arm in the producer|R5 revert restores the producer under a second signature"
  ["(checked) exactly one public.rollback_field_import_job survives the revert, and it no longer calls the producer"]="R5 revert drops the rollback instead of restoring it|R5 revert leaves the rollback on the producer|R5 revert restores the rollback under a second signature"
  ["(checked) field_availability_profiles.field_id is back to ON DELETE SET NULL"]="R5 revert leaves the FK cascading"
  ["(checked) exactly one public.admin_delete_field survives the revert, and it no longer calls the dropped scenario helpers"]="R5 revert drops admin_delete_field instead of restoring it|R5 revert restores a body that still calls the dropped helpers"
  ["(checked) the revert named the venue retirement it was about to erase and the fields its containment was closing"]="R7 revert counts no venue retirements|R7 revert counts containment from child state"
  ["(checked) the revert named both sub-surface retirements and totalled the two kinds separately"]="R7 revert counts no sub-surface retirements"
  ["(checked) the revert proved its own restore of the three-argument producer"]="R7 revert never restores the three-argument producer"
  ["(checked) all six lifecycle objects this migration added are gone"]="R7 revert leaves a lifecycle RPC standing"
  ["(checked) both effective_to columns are gone, and fields.effective_to is untouched"]="R7 revert leaves the venue column behind"
  ["(checked) the revert counted the admin-authored windows that go back to losing their id on an edit"]="R6 revert counts no admin-authored windows"
  ["(checked) the revert counted the edit audit rows whose operation stops having a writer"]="R6 revert counts the wrong audit operation"
  ["(checked) the revert counted the frozen import windows that lose their server-side refusal"]="R6 revert counts no frozen import windows"
  ["(checked) no overload of public.admin_update_field_blackout survives the revert"]="R6 revert drops a signature that does not exist"
  ["(checked) both blackout siblings survive the revert untouched"]="R6 revert takes a blackout sibling with it"
  ["(checked) the rollback removed every overload of all four admin facility RPCs"]="EMERG the rollback and its own guard drift together"
  ["(checked) it left public.field_bookings standing, which admin_retire_field still calls"]="EMERG rollback takes the producer another RPC still calls"
  ["(checked) with the flag on the seed migration applies and inserts its sample season"]="SEED the sample season's label drifts from the one anything looks for"
  ["(checked) the revert named the venue that loses its containment gate and counted the nodes exposed whatever date is chosen"]="R8 the per-venue exposure figure stops being derived"
  ["(checked) the revert examined both live venues and counted only the one that loses a gate"]="R8 the exposure loop examines already-retired venues too"
  ["(checked) the revert says its per-venue exposure figure is a floor and which way it moves"]="R8 the floor disclaimer goes back to claiming a total"
  ["(checked) the containment gate is gone from admin_retire_location after the revert"]="R8 the revert re-installs the gated body after asserting its restore"
  ["(checked) the revert counted the published baselines it was about to destroy, and the organisations they span"]="R9 the baseline warning stops counting organisations distinctly"
  ["(checked) publication_baselines is gone from the catalogue after the revert"]="R9 the revert re-creates the store after verifying it gone"
  ["(checked) the revert counted the coach assignment rows it was about to destroy, the teams they span, and the ended ones"]="R10 the assignment warning stops counting teams distinctly"
  ["(checked) the revert counted the superseded practice rows it leaves deleted, and the runs recording them"]="R11 the superseded-row warning counts runs holding none"
  ["(checked) the practice writer names every season team left without a practice, from the roster, including one never scheduled"]="M12 teams without practice are listed from the payload, not the roster"
  ["(checked) exactly one public.persist_practice_schedule survives the revert, returning uuid, and it no longer prunes"]="R11 the revert re-creates the pruning overload after verifying it gone"
  ["(checked) only an org admin withdraws a lighting override; its requester and another signed-in user are refused"]="M45 withdraw admits the requester again"
  ["(checked) only an org admin decides a lighting override; a signed-in non-member approving is refused, their own request or another's"]="M19 the decide RPC stops checking the caller is an org admin"
  ["(checked) the admin who requested a lighting override may not approve it; another admin may"]="M19 the requester may approve their own request"
  ["(checked) the database refuses two overlapping approved lighting windows on one slot, a shared last day included"]="M19 the exclusion constraint compares windows for equality, not overlap"
  ["(checked) a reader selecting approved lighting overrides gets exactly the approved rows; requested, rejected and withdrawn rows are left out"]="M19 withdraw leaves the row as it was"
  ["(checked) every lighting override write leaves its audit row, 7 of 7, each naming the row it wrote"]="M19 the decide RPC stops auditing"
  ["(checked) only an admin of the organisation reads its lighting overrides: signed-in users with no membership and another organisation's admin read none"]="M19 the read policy lets every signed-in user read every override"
  ["(checked) the revert counted the lighting overrides it was about to destroy, the slots they span, and the approved ones"]="R19 the lighting override warning stops counting slots distinctly"
  ["(checked) a practice slot holding lighting overrides cannot be deleted out from under them (23503); none is destroyed unreported"]="M19 a slot delete cascades to its lighting overrides"
  ["(checked) only an org admin with a uid enacts a practice recommendation: two signed-in non-members and a no-uid caller are refused by the wrapper itself"]="M20 the enact wrapper stops checking the caller is an org admin"
  ["(checked) an enact is refused while the retirement is uncommitted, or committed with a different date, reading the stored fields.effective_to, and writes nothing"]="M20 Plant A: the enact wrapper drops the commit gate (step 2a)"
  ["(checked) an enact with no base_fingerprint is refused (22023): it is never blind"]="M20 the enact wrapper accepts a NULL base_fingerprint"
  ["(checked) an enact that touches any series but its own, by a list the writer returns or by its upsert, is refused (22023) and rolled back"]="M20 the enact wrapper drops the only-S check"
  ["(checked) an enact's new rows, organisation-wide, must be its team's, assigned_via = recommendation, and exactly the rows its record declares, or the enact is refused"]="M20 the enact wrapper accepts a new row not marked recommendation"
  ["(checked) an enact on a stale base_fingerprint is refused (40001) and writes nothing"]="M20 the enact wrapper passes the writer no base_fingerprint"
  ["(checked) the enact audit row is written in the enact's own transaction: an audit failure fails the enact"]="M20 the enact audit failure is swallowed"
  ["(checked) an enact changes only its own series: every other pre-enact row unchanged, the series closed the day before D, and exactly one new recommendation row"]="M20 the enact wrapper stops checking the other rows are unchanged"
  ["(checked) an enact leaves one practice.recommendation_enacted row on its series with the plan section 5 keys, the stored retirement date and the writer's result fingerprint"]="M20 the enact audit leaves result_fingerprint unfilled"
  ["(checked) a repeated enact key is idempotent: the second call returns idempotent: true and writes nothing"]="M20 the enact wrapper drops the idempotency lookup"
  ["(checked) the enact revert drops enact_practice_recommendation and leaves the 20261002000000 writer in place"]="R20 the revert does not drop the enact wrapper"
  ["(checked) a staff member reads the same practice_exceptions rows as an admin, and a signed-in non-member reads none"]="M15 the practice_exceptions select policy admits every signed-in user"
  ["(checked) the RSVP revert restores the 20260504070000 upsert_team_event_rsvp body byte for byte, SECURITY DEFINER with search_path=public"]="R21 the revert leaves the 12d body in place"
  ["(checked) only an admin of the organisation sets its heat settings: a signed-in non-member and another organisation's admin are refused"]="M22 the heat settings RPC stops checking the caller is an org admin"
  ["(checked) the heat settings RPC refuses a threshold category outside 1-3 (22023)"]="M22 the heat settings RPC stops refusing an out-of-range category"
  ["(checked) the heat settings RPC refuses a malformed, non-https or oversized guidance link list (22023)"]="M22 the heat settings RPC accepts an http link|M22 the heat settings RPC accepts more than 10 links"
  ["(checked) the category and links CHECKs refuse a heat settings write that bypasses the RPC"]="M22 the category CHECK is dropped"
  ["(checked) every accepted heat settings write, a clear included, leaves a settings.heat_updated audit row with its before and after"]="M22 the heat settings RPC stops auditing"
  ["(checked) an admin reads only their own organisation's heat settings"]="M22 the read policy lets every member read every organisation's settings"
  ["(checked) the revert counted the heat settings it was about to destroy, the organisations with links, and the links"]="R22 the heat settings warning counts every row as having links"
  ["(checked) only a saved blackout, exactly as saved, is enacted, on its own ground and dates: an unsaved blackout, any stored column changed, another stored claim, other surface_ids, a window outside it or a series off its ground is refused, and writes nothing"]="M23 Plant A: the blackout enact drops its commit gate (step 2a)|M23 the blackout gate compares the record's stored row to itself|M23 the wrapper ignores the lock helper's answer|M23 the blackout enact accepts a window outside the blackout|M23 the blackout enact accepts a series off the blackout's ground"
  ["(checked) a blackout enact that unlocks S, changes any row, creates a row, or records anything but the one declared exception on S is refused (22023) and rolled back"]="M23 the blackout enact accepts exceptions_recorded >= 1|M23 the blackout enact accepts an unlock of S|M23 the blackout enact accepts an exception of another window"
  ["(checked) the blackout enact audit row is written in the enact's own transaction: an audit failure fails the enact and its exception"]="M20 the enact audit failure is swallowed"
  ["(checked) a blackout enact writes exactly one exception, on its series, over its window, and changes no row, its own included"]="M23 the blackout enact stops checking S itself is unchanged"
  ["(checked) a blackout enact leaves one practice.recommendation_enacted row on its series, with cause.stored as the gate read it, and no unlock audit"]="M23 the blackout enact audits the record's stored claim, not the row read|M23 the blackout enact audit is skipped"
  ["(checked) a blackout edit from a second session waits for an open blackout enact: the enact holds its blackout row FOR SHARE until it commits"]="M23 the blackout row is not locked FOR SHARE"
  ["(checked) a write of the retired field from a second session waits for an open retirement enact: the enact holds its field row FOR SHARE until it commits"]="M23 the retired field is not locked FOR SHARE"
  ["(checked) the blackout enact revert restores the 20261004000000 enact_practice_recommendation body byte for byte, SECURITY INVOKER, and drops enact_lock_cause_row"]="R23 the revert leaves the lock helper in place"
  ["(checked) the submit_registration revert restores the 20260602010000 body byte for byte, SECURITY DEFINER with search_path=public, drops the throttle index, and restores the one FOR ALL registrations policy"]="R28 the revert restores a drifted submit_registration body"
  ["(checked) the persist_evaluation_run revert restores production's pre-change body byte for byte, SECURITY DEFINER with search_path=public, and drops the idempotency index and column"]="R29 the revert restores a drifted persist_evaluation_run body|R29 the revert leaves the idempotency column behind"
  ["(checked) the finalize_import_job revert restores production's pre-change body byte for byte, SECURITY DEFINER with search_path=public, and both medical columns"]="R30 the revert restores a drifted finalize_import_job body|R30 the revert leaves emergency_contacts out"
  ["(checked) the staff-is-admin revert restores the three functions' pre-change bodies byte for byte, SECURITY DEFINER with search_path=public, and leaves no policy naming staff"]="R31 the revert restores a drifted is_org_admin body|R31 the revert leaves the audit_log policy naming staff"
  ["(checked) the identity revert drops link_my_coach_record and restores the table-level UPDATE grant on profiles to anon and authenticated"]="R32 the revert leaves link_my_coach_record|R32 the revert does not restore the profiles grant"
  ["(checked) the server-side reads revert drops every read, helper and contact card column"]="R33 the revert leaves get_team_roster|R33 the revert leaves the contact card columns"
  ["(checked) the restriction revert restores the seven member-wide read policies, the calendar token columns on teams, and the three function bodies byte for byte"]="R34 the revert leaves players restricted|R34 the revert leaves the token table|R34 the revert restores a drifted rotate body"
  ["(checked) the team-delete revert restores admin_delete_team and upsert_team_event_rsvp byte for byte"]="R35 the revert leaves the new admin_delete_team|R35 the revert leaves the locking RSVP writer"
  ["(checked) the UTC revert unpins every function, restores the 79 column defaults, and restores fail_stale_import_jobs byte for byte"]="R36 the revert leaves the functions pinned|R36 the revert leaves the column defaults on now()"
  ["(checked) the RSVP and chat revert restores both tables with their keys, index, trigger, policies and grants, the two dropped functions, and the two replaced functions' previous bodies, each with its grants, comment and posture as before"]="R39 the revert leaves the chat read policy out|R39 the revert leaves the RSVP trigger out|R39 the revert restores a drifted admin_delete_team body"
  ["(checked) the registration revert restores the seven functions, both tables, the view and the three players columns, and the three replaced functions' previous bodies, each with its grants, policies, triggers and posture as before"]="R38 the revert leaves submit_registration closed to anon|R38 the revert leaves a registrations policy out|R38 the revert restores a drifted apply_player_patch body"
  ["(checked) the reporting views revert leaves view_org_metrics and view_league_standings as a build at 20261022020000 has them: definition, columns, security_invoker and grants"]="R40 the revert drops both views|R40 the revert restates view_org_metrics without security_invoker"
  ["(checked) the guardian revert restores profile_players with its keys, policy and grants, the three guardian functions, the roster and staff reads' guardian arms, the people and calendar token read policies and the parent and player roles, each with its grants, comment and posture as at 20261023010000"]="R41 the revert leaves the guardian link policy out|R41 the revert leaves the contact helper callable|R41 the revert restores a drifted get_team_roster body"
  ["(checked) the contact surfaces revert restores the players and contact card columns, the coach interest table with its keys, policy, trigger and grants, the directory, card and lead functions, the staff and roster reads' contact columns, the member list open to members and the player writers' previous bodies, each with its grants, comment and posture as at 20261024010000"]="R42 the revert leaves the coach interest policy out|R42 the revert leaves the card writer callable by PUBLIC|R42 the revert restores a drifted get_team_staff body"
  ["(checked) the coach view revert restores the coach arm of update_game_score, the coach lighting request and the requester's withdraw, and the lighting table's comment, and drops the three division reads, each with its grants, comment and posture as at 20261026010000"]="R45 the revert leaves the division read behind|R45 the revert leaves the request RPC out|R45 the revert restores a drifted update_game_score body"
  ["(checked) the practice-only revert counted the slot reservations and practice-only divisions it was about to destroy"]="R46 the revert counts every slot as reserved"
  ["(checked) the practice-only revert restores the division settings, field finalize and rollback writers as at 20261028010000 and drops the slot reservation RPC, the clash helper, practice_slots.division_id with its reference and index, and divisions.plays_games with its key, each function with its grants, comment and posture"]="R46 the revert leaves the reservation writer behind|R46 the revert restores a drifted finalizer body"
  ["(checked) the birthdates revert restores the players birth columns empty, drops the natural age with its check, and restores the allowlist and the player writers' previous bodies, each with its grants, comment and posture as at 20261025010000"]="R43 the revert leaves birth_year out|R43 the revert leaves the natural age behind|R43 the revert restores a drifted finalize_import_job body"
  ["(checked) the allowlist revert restores both finalizers' previous bodies byte for byte and the custom-attributes trigger's bar trailing spaces, drops the six new functions and the new retention job, and restores the staging_players job"]="R37 the revert leaves import_declared_attributes|R37 the revert leaves the coach finalizer unpinned|R37 the revert restores a drifted finalize_coach_import_job body|R37 the revert leaves the fixed date check|R37 the revert leaves the staging_players job filtered"
  ["(checked) the create_import_job revert restores the 20260522130000 body byte for byte, SECURITY DEFINER with search_path=public"]="R26 the revert restores a drifted create_import_job body"
  ["(checked) the save-audit revert restores the 20260923000000 persist_team_schedule and 20260503030000 persist_game_schedule bodies byte for byte, SECURITY DEFINER with search_path=public"]="R27 the revert restores a drifted persist_game_schedule body"
  ["(checked) the revert counted the coach practice preferences it was about to destroy, the coaches they span, and the approved ones"]="R13 the preference warning stops counting coaches distinctly"
  ["(checked) replaying the production drift, the reconcile left no broad ALL policy and an admin who could write teams and fields under the drift could write neither afterwards, nor could an outsider"]="M14 the reconcile skips dropping the broad policy"
  ["(checked) replaying the production drift, the reconcile restored the missing read policies and an admin read teams and practice_slots in their own org only, an outsider none"]="M14 the reconcile skips creating the missing read policies"
  ["(checked) the reconcile's own end-state check refuses a member-writable policy on a table nobody listed"]="M14 the end-state check goes back to a hand-picked table list"
  ["(checked) every write policy in public, evaluated as a signed-in outsider on an org A row, is unsatisfiable -- direct-column gates only, a gate through a parent row is not reached"]="M14 the scheduler_runs admin write also admits members"
  ["(checked) scheduler_runs is closed to an outsider's writes and reads, and an admin session still writes it"]="M14 scheduler_runs gets no admin write policy"
  ["(checked) only an admin of the venue's own organisation sets its coordinates: a signed-in non-member and another organisation's admin are refused"]="M16 the coordinates RPC stops checking the caller is an admin of the venue's org"
  ["(checked) the coordinates RPC refuses a half pair (22023)"]="M16 the coordinates RPC stops refusing a half pair"
  ["(checked) the both-or-neither CHECK refuses a half-pair coordinates write that bypasses the RPC"]="M16 the both-or-neither CHECK is dropped"
  ["(checked) the coordinates RPC refuses an out-of-range pair (22023), judged before rounding"]="M16 the coordinates RPC stops refusing an out-of-range pair|M16 the coordinates RPC judges the range after rounding"
  ["(checked) the range CHECK refuses an out-of-range coordinates write that bypasses the RPC"]="M16 the range CHECK is dropped"
  ["(checked) the coordinates RPC stores the pair rounded to 2 decimals"]="M16 the coordinates RPC stops rounding"
  ["(checked) every accepted coordinates write, a clear included, leaves a location.coordinates_set audit row with its before and after"]="M16 the coordinates RPC stops auditing"
  ["(checked) the revert counted the venue coordinates it was about to destroy, and the organisations they span"]="R16 the coordinates warning stops counting organisations distinctly"
  ["(checked) coaches.preferred_practice_days and _window are gone, and no function, view, policy, constraint, default or index in public names them"]="M17 the drop leaves preferred_practice_window in place|M17 a function still reads a dropped column"
  ["(checked) the revert re-adds coaches.preferred_practice_days and _window, nullable, with their original types"]="R17 the revert re-adds the window with the wrong type"
  ["(checked) the drop refuses while any coach holds a preferred_practice value, and both columns survive"]="M17 the drop's guard is removed"
  ["(checked) only an admin reads the coach data, the permits and the roster: a signed-in non-member and another organization's admin read none and are refused each RPC (42501)"]="M53 get_facility_permits admits any signed-in user"
  ["(checked) no role admits a coach: the member and invite role checks lose it, create_org_invite and admin_change_member_role refuse it (22023), and the coach-only functions are gone"]="M53 the member role check keeps coach|M53 create_org_invite accepts the coach role"
  ["(checked) the coach import scopes a coach to its organization, links only this organization's players named by registration id, in file order, and reports the ids that match none"]="M53 the coach finalizer looks a coach up in every organization"
  ["(checked) only an admin writes a practice preference rule or applies a preference file: a signed-in non-member and another organization's admin are refused each of the six RPCs"]="M61 the add RPC stops checking the caller is an org admin"
  ["(checked) a must is a rule an admin accepted: the table refuses a must nobody accepted, and Accept all refuses a count that is not the confirmation's"]="M61 Accept all stops comparing the confirmed count|M61 the table accepts a must nobody accepted"
  ["(checked) the database refuses a rule with an empty or duplicate set, a weekday or minute out of range, another organization's venue, no condition, values with keep-current, or a coach who does not coach the team"]="M61 the table stops refusing a duplicate value in a set"
  ["(checked) every rule write leaves its audit row, 8 of 8, each naming the rule it wrote"]="M61 the add RPC stops auditing"
  ["(checked) a preference file makes one rule per row and team (a blank team for a coach of two teams makes two), lists an unknown coach or team and creates neither, and keeps a coach's email off the job"]="M61 a blank team expands to one team only"
  ["(checked) a re-import replaces the imported rules of the teams the file names and leaves admin rules and other teams alone"]="M61 a re-import replaces admin rules too"
  ["(checked) a preference file is refused for a completed season"]="M61 a completed season takes a preference file"
  ["(checked) a requested must that is still pending stays pending when it is saved at prefer: it is not decided, nobody is stamped as deciding it, and the audit says pending before and after"]="M65 the pending branch sits after the kept-as-prefer branch|M65 a pending edit stamps decided_by|M65 a pending edit stamps decided_at"
  ["(checked) an edit still decides where the admin changed the level: a pending must saved at must is accepted, an accepted must saved at prefer is kept as prefer, and a rule kept as prefer or never asked as a must is given no new decision"]="M65 the pending branch sits before the accepted branch|M65 an accepted must saved at prefer is no longer kept as prefer"
  ["(checked) the backfill gives each old preference row one rule per team its coach coaches today, keeps the old id on the first copy, drops a dont_care row, and keeps a pending, superseded, rejected or teamless row as history"]="M61 the backfill copies a dont_care row"
)

# **`(unplantable)` is the one prefix that retires a HEALTH CLAIM, so it is
# registered by its full text rather than admitted on its prefix.** The other
# three declared prefixes are about this harness's bookkeeping and carry
# interpolated counts; nothing is lost by admitting them on the word alone.
# This one is different in kind: it says "this WOULD be a claim and no plant
# can reach it", which is exactly the sentence a hollow guarantee wants to be
# able to write about itself. Left on prefix alone it is a two-edit escape
# hatch out of the census -- reword a `(checked)` line to `(unplantable)`,
# delete its `CLAIM_PROVER` row, and the census prints a smaller number and
# exits 0. Demonstrated in review, on this very commit, before it was closed.
#
# So a demotion costs an entry here, the reason is printed on every run rather
# than parsed and left unread, and an entry whose line stops being printed is
# a failure exactly as a stale `CLAIM_PROVER` key is.
declare -A UNPLANTABLE_CLAIM=(
  ["(unplantable) with the flag unset the seed migration inserts nothing -- enforced by the migration build, which aborts if it ever stops being true"]="every mutation that lets the seed insert aborts 20260310000002 in the first stage, three before this check runs; measured, and argued where it prints"
)

# ---------------------------------------------------------------------------
# The same census, against the SOURCE, with no database
# ---------------------------------------------------------------------------
#
# **The census above is the right census and it costs 5.4 hours to reach.**
# Its universe is the baseline transcript, which is the correct authority --
# a claim is a claim because a green harness PRINTED it, and a set derived
# from the thing being checked compares a set against itself. But a green
# baseline needs a cluster, the whole migration set and every smoke, and the
# sweep it gates takes an afternoon. Eight claims drifted in unregistered
# between two runs of it. **A guard whose only runtime is a sweep nobody runs
# is a guard nobody runs**, which is the defect it exists to catch, one level
# up.
#
# So the same diff is taken statically, off `run.sh`'s SOURCE, in under a
# second and with nothing installed. It runs in the anchor pre-flight -- so a
# full sweep now refuses to plant in seconds rather than discovering the gap
# five hours later -- and `tests/dbharnessClaimCensus.test.js` runs it on
# every PR, which is the half that makes drift impossible rather than
# unlikely.
#
# **What each half covers, stated, because neither is the other.** The static
# half reads source, so it sees a claim `run.sh` would print on a branch the
# baseline never takes, and it cannot see whether the plant still CATCHES
# anything -- that is the runtime half's whole subject and it keeps it. The
# runtime half reads the transcript, so it sees anything printed by a route
# this parse cannot follow, and it is still the authority. Neither replaces
# the other and both now run.
#
# **The universe is established before the diff means anything.** The channel
# the runtime census reads is `  | ` at column 0, so this walks every source
# line that writes it: a `(checked) ` line is a claim, a line under one of the
# declared non-claim prefixes is counted out with its reason, the three psql
# NOTICE passthroughs are psql's words rather than a claim, and ANYTHING ELSE
# on that channel stops the run. A new prefix, a `printf`, an interpolated
# claim text -- each is a refusal naming the line, because each is a way for
# a claim to be printed that this filter would otherwise silently not see.
# That is the difference between a filter and a universe, and it is checked a
# second way too: the count of `(checked)` tokens outside comments must equal
# the number of claims the channel walk found, so the two readings have to
# agree rather than being assumed to.
static_claim_census() {
  local ok=1 claim prover reg unp
  # **An undeclared associative array expands to NOTHING**, and every diff
  # below would then pass over an empty set -- the vacuous pass this census
  # exists to stop, in the census. It happened once already in review: the
  # registry was declared after the call that reads it and the demotion check
  # compared against nothing. Both are checked for existence, not contents,
  # because an empty registry is a legitimate state and an absent one is not.
  if ! declare -p CLAIM_PROVER UNPLANTABLE_CLAIM >/dev/null 2>&1; then
    echo "CENSUS FAIL: a claim registry is not declared where this census reads it" >&2
    return 2
  fi
  if ! reg="$(mktemp)" || ! unp="$(mktemp)"; then
    echo "CENSUS FAIL: could not create the temporary files this census reads from" >&2
    rm -f "${reg:-}" "${unp:-}"
    return 2
  fi
  printf '%s\n' "${!CLAIM_PROVER[@]}" >"$reg" || { rm -f "$reg" "$unp"; return 2; }
  for claim in "${!UNPLANTABLE_CLAIM[@]}"; do
    printf '%s\t%s\n' "$claim" "${UNPLANTABLE_CLAIM[$claim]}" >>"$unp" || {
      rm -f "$reg" "$unp"; return 2; }
  done
  "$python_command" - "$REPO/scripts/dbharness/run.sh" "$reg" "$unp" <<'CENSUS' || ok=0
import io, re, sys

run_sh, registry_path, unplantable_path = sys.argv[1], sys.argv[2], sys.argv[3]
lines = io.open(run_sh, encoding='utf8').read().splitlines()

# Every prefix on the `  | ` channel that is deliberately NOT a health claim,
# with the reason it is out. `run.sh` argues each of these where it prints
# them; an entry here is a claim that the argument was made, not a licence.
# `(unplantable)` is admitted on its prefix but NOT on that alone -- see
# UNPLANTABLE_CLAIM in prove.sh for why it is registered line by line.
NON_CLAIM = {
    '(coverage)':          "this harness's own bookkeeping -- which files exist and which ran",
    '(refused)':           "a smoke that is REQUIRED to raise, reporting the refusal it raised",
    '(known gap, pinned)': "a pre-existing defect pinned so it cannot drift, not a passing check",
    '(unplantable)':       "a health claim no plant can reach, registered one by one with its reason",
}
ECHO = re.compile(r'^\s*echo "  \| (.*)"$')
INTERPOLATED = '$`\\'

printed, unplantable_seen, by_prefix, bad = [], [], {}, []
for n, raw in enumerate(lines, 1):
    if '  | ' not in raw:
        continue
    line = raw.strip()
    if line.startswith('#'):
        continue
    if 's/^/  | /' in raw:
        continue  # the psql NOTICE passthrough: psql's words, not this script's
    m = ECHO.match(raw)
    if not m:
        bad.append((n, 'writes the `  | ` claim channel in a shape this census cannot read', line))
        continue
    body = m.group(1)
    if body.startswith('(checked) '):
        if any(c in body for c in INTERPOLATED):
            bad.append((n, 'is a (checked) claim whose text is interpolated, so what it prints is not what this reads', line))
            continue
        printed.append(body)
        continue
    prefix = next((k for k in NON_CLAIM if body.startswith(k + ' ')), None)
    if prefix is None:
        bad.append((n, 'prints on the claim channel under a prefix nothing declares. Make it a (checked) claim with a plant, or declare the prefix in NON_CLAIM with its reason. Declared today: '
                    + ', '.join(sorted(NON_CLAIM)), line))
        continue
    by_prefix[prefix] = by_prefix.get(prefix, 0) + 1
    if prefix == '(unplantable)':
        if any(c in body for c in INTERPOLATED):
            bad.append((n, 'is an (unplantable) claim whose text is interpolated, so it cannot be registered by what it prints', line))
            continue
        unplantable_seen.append(body)

# The second reading of the same source, which has to agree with the first.
tokens = [n for n, raw in enumerate(lines, 1)
          if '(checked)' in raw and not raw.strip().startswith('#')]
if len(tokens) != len(printed):
    bad.append((0, 'the two readings disagree: %d non-comment line(s) carry a (checked) token but the channel walk found %d claim(s)'
                % (len(tokens), len(printed)), 'lines %s' % tokens))

for n, why, line in bad:
    print('CENSUS FAIL: %s:%s %s' % (run_sh.split('/')[-1], n or '?', why))
    print('    %s' % line)
if bad:
    sys.exit(1)

# The meta-assertion every diff below passes vacuously without.
if not printed:
    print('CENSUS FAIL: found no (checked) claim in run.sh at all; this census looked at nothing')
    sys.exit(1)
registry = set(l for l in io.open(registry_path, encoding='utf8').read().splitlines() if l)
if not registry:
    print('CENSUS FAIL: the plant registry is empty; this census compared against nothing')
    sys.exit(1)
unplantable = dict(l.split('\t', 1)
                   for l in io.open(unplantable_path, encoding='utf8').read().splitlines() if l)

failed = False
for claim in sorted(set(printed) - registry):
    print('CENSUS FAIL: run.sh prints a health claim no plant is declared for:')
    print('    %s' % claim)
    failed = True
for claim in sorted(registry - set(printed)):
    print('CENSUS FAIL: a plant is declared for a claim run.sh does not print:')
    print('    %s' % claim)
    failed = True
# And the same both ways for the demotions, because retiring a claim from the
# census has to cost as much as registering one.
for claim in sorted(set(unplantable_seen) - set(unplantable)):
    print('CENSUS FAIL: run.sh retires a claim from the census that nothing registers:')
    print('    %s' % claim)
    print('  Add it to UNPLANTABLE_CLAIM in prove.sh with the reason no plant can reach it,')
    print('  or give it a plant and print it as a (checked) claim.')
    failed = True
for claim in sorted(set(unplantable) - set(unplantable_seen)):
    print('CENSUS FAIL: a claim is registered unplantable that run.sh does not print:')
    print('    %s' % claim)
    failed = True
if failed:
    sys.exit(1)

print('claim census (static): %d (checked) claim(s) in run.sh, each with a plant declared here; '
      '%d line(s) on the same channel declared out of the universe (%s)'
      % (len(set(printed)), sum(by_prefix.values()),
         ', '.join('%s x%d' % (k, v) for k, v in sorted(by_prefix.items()))))
for claim in sorted(unplantable_seen):
    print('  not covered, by declaration: %s' % claim)
    print('    because %s' % unplantable[claim])
CENSUS
  rm -f "$reg" "$unp"
  # **And the label a registry entry names has to BE a plant.** The runtime
  # census reports a prover it cannot find as "scored NOT AT ALL", which is
  # correct and arrives five hours in. `RESULT` is keyed by every label
  # `plant` was called with -- in this mode too, which is the whole reason the
  # census-only walk still runs the plant table -- so a renamed or deleted
  # plant is a dead prover here, in a second.
  for claim in "${!CLAIM_PROVER[@]}"; do
    IFS='|' read -r -a provers <<<"${CLAIM_PROVER[$claim]}"
    for prover in "${provers[@]}"; do
      if [ -z "${RESULT[$prover]+x}" ]; then
        echo "CENSUS FAIL: the claim"
        echo "    $claim"
        echo "  names a prover no plant call declares: \"$prover\""
        ok=0
      fi
    done
  done
  [ "$ok" -eq 1 ]
}

# The meta-assertion the plant walk needs before either check above means
# anything: a run that called `plant` zero times has an empty `RESULT`, and
# every dead-prover lookup would then report nothing rather than everything.
STATIC_CENSUS_OK=1
if [ -n "$ANCHORS_ONLY" ] || [ -n "$CENSUS_ONLY" ]; then
  if [ "$ATTEMPTED" -eq 0 ]; then
    echo "CENSUS FAIL: the plant table was never walked; the prover lookup examined nothing" >&2
    STATIC_CENSUS_OK=0
  elif ! static_claim_census; then
    STATIC_CENSUS_OK=0
  fi
fi

if [ -n "$CENSUS_ONLY" ]; then
  [ "$STATIC_CENSUS_OK" -eq 1 ] || exit 1
  exit 0
fi

# **The anchor pre-flight's own verdict, with the meta-assertion the others
# have.** A run that examined ZERO plants would clear every one of them by
# looking at none of them -- the vacuous pass this whole file exists to stop, in the check
# added to stop a vacuous pass one level down.
if [ -n "$ANCHORS_ONLY" ]; then
  echo
  if [ "$ATTEMPTED" -eq 0 ]; then
    echo "ANCHOR PRE-FLIGHT FAILED: examined no plants at all; this check looked at nothing" >&2
    exit 9
  fi
  "$python_command" - "$REPO" "$PSCRATCH/anchors" "$ATTEMPTED" <<'PY' || exit 9
from pathlib import Path
import sys

root, manifest, attempted = sys.argv[1:]
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(root) / 'scripts/dbharness'))
from anchor_liveness import anchor_count
records = Path(manifest).read_bytes().decode('utf8').split('\0')
if records.pop() != '' or len(records) != 3 * int(attempted):
    sys.exit('ANCHOR PRE-FLIGHT FAILED: incomplete plant manifest')
misses = 0
for index in range(0, len(records), 3):
    label, file, old = records[index:index + 3]
    count = anchor_count((Path(root) / file).read_text(encoding='utf8'), old)
    if count != 1:
        print(f'{label:52} ANCHOR RESOLVES {count} TIMES (expected exactly 1)\n  in {file}')
        misses += 1
if misses:
    sys.exit(f'ANCHOR PRE-FLIGHT FAILED: {misses} of {attempted} plant anchors do not resolve exactly once')
print(f'anchor pre-flight: {attempted} of {attempted} plant anchors resolve exactly once in their target file')
PY
  if [ "$STATIC_CENSUS_OK" -ne 1 ]; then
    echo "ANCHOR PRE-FLIGHT FAILED: the static claim census above did not pass" >&2
    exit 9
  fi
  echo "expect normalisation: $EXPECT_NORMALISED of $ATTEMPTED plant expects carried the FAIL prefix plant() adds"
  exit 0
fi

echo
census_ok=1
declare -A CLAIM_SEEN=()
# Whole-line, for the reason the `green` matcher is: `  | NOTICE:  ...` carries
# the same prefix, and a NOTICE is something a plant writes.
while IFS= read -r claim; do
  [ -n "$claim" ] || continue
  CLAIM_SEEN["$claim"]=1
  if [ -z "${CLAIM_PROVER[$claim]+x}" ]; then
    echo "CENSUS FAIL: run.sh prints a health claim no plant is declared for:"
    echo "    $claim"
    census_ok=0
    continue
  fi
  IFS='|' read -r -a provers <<<"${CLAIM_PROVER[$claim]}"
  for prover in "${provers[@]}"; do
    if [ "${RESULT[$prover]:-}" != "CAUGHT" ]; then
      echo "CENSUS FAIL: the claim"
      echo "    $claim"
      echo "  is declared proved by the plant \"$prover\", which this run scored ${RESULT[$prover]:-NOT AT ALL}"
      census_ok=0
    fi
  done
done < <(sed -n 's/^  | \((checked) .*\)$/\1/p' $PSCRATCH/harness_baseline_out)

# The other direction: a claim that was renamed or removed leaves its entry here
# naming nothing, and an entry nobody checks is the unread field this project
# keeps finding. A stale key is a failure, not a tidy-up.
for claim in "${!CLAIM_PROVER[@]}"; do
  if [ -z "${CLAIM_SEEN[$claim]+x}" ]; then
    echo "CENSUS FAIL: a plant is declared for a claim the green harness never printed:"
    echo "    $claim"
    census_ok=0
  fi
done

# And the meta-assertion, because every assertion above passes vacuously over an
# empty universe: a baseline transcript with no claim lines in it would report a
# clean census having examined nothing.
if [ "${#CLAIM_SEEN[@]}" -eq 0 ]; then
  echo "CENSUS FAIL: the baseline transcript carries no (checked) claim line at all"
  census_ok=0
fi

if [ "$census_ok" -eq 1 ]; then
  echo "census: ${#CLAIM_SEEN[@]} health claims, each with a plant that reached one of its red branches in this run"
fi

# **Three numbers, not one.** A single "N caught" cannot tell a genuine catch
# from a plant that never applied: last round seven mutations reported RED and
# every one was trivially red against an already-red suite. So the count of
# attempts, the count that failed to anchor (and are therefore MEANINGLESS, not
# passes), and the count genuinely caught are reported separately, and a single
# anchor miss fails the run.
echo
echo "attempted $ATTEMPTED, anchor-miss $MISS (meaningless), caught $PASS, not caught $((FAIL-MISS))"
[ "$FAIL" -eq 0 ] || exit 1
# Kept out of $FAIL so the three numbers stay a count of PLANTS, and a separate
# exit so a census failure cannot be read as a plant that went uncaught.
[ "$census_ok" -eq 1 ] || exit 1
