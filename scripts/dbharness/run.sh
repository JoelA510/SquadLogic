#!/usr/bin/env bash
#
# Local migration harness: apply the whole migration set to a throwaway
# PostgreSQL cluster, run the smokes, and check each revert.
#
# **Why this exists.** Two review rounds found six HIGH defects in SQL by eye,
# and the fixes to two of them introduced two more. Nothing in CI executed a
# migration then, so none of it was catchable. This closed exactly that gap.
# Since then pgTAP's `supabase start` applies every migration on each pull
# request (but runs no smoke and no revert), and CI runs this harness itself
# on pull requests touching `supabase/`, `docs/sql/` or this directory
# (`.github/workflows/dbharness.yml`, plan item M3.4).
#
# **What it verifies**
#   1. the full migration set applies cleanly from scratch, in order;
#   2. the smoke scripts run and their assertions hold;
#   3. each revert applies after its forward migration.
#
# **What it does NOT verify**: RLS behaviour under a real authenticated
# session (that is the pgTAP suite), the corpus, or anything in the app.
#
# No network, no spend: PostgreSQL is already in the image and the cluster
# listens on a unix socket only.
#
# **Concurrent runs do not interfere.** Every run owns a private cluster in
# `mktemp -d ~/harness.XXXXXX` under the harness user's home (pgdata, the
# socket directory, pg.log and the staged SQL), and a private root-side
# `mktemp -d` for its transcripts. Nothing is shared by path, so two runs --
# under one user or two -- cannot overwrite each other's SQL or verdicts. With
# `listen_addresses` empty there is no TCP port; the only rendezvous is the
# socket directory, which is private too. A run stops ONLY the cluster it
# started, by its own data directory and the postmaster PID it recorded, from
# an EXIT/INT/TERM trap. It never kills by user: this used to `pkill -u` the
# harness user and `rm -rf ~/pgdata`, so a second run started 25s after a
# first killed the first mid-smoke and executed the first run's staged SQL as
# its own migration -- measured, both reported HARNESS FAILED.
#
# A run killed with SIGKILL cannot run its trap and leaves its cluster behind.
# That cluster cannot break a later run (it is in its own directory), and a
# later run REPORTS it rather than reaping it: a live `owner.pid` means another
# run is using it, and even a dead one's cluster is not this run's to kill.
# Its root-side transcript directory (`/tmp/harness.*`) leaks too. That is
# fixed under /tmp, not $TMPDIR, so the unquoted `$SCRATCH/...` paths below
# can never contain whitespace.
#
# **Requirements.** Run as root (`runuser`, and the stub extensions below are
# installed into the server's share directory), with PostgreSQL 16 at
# /usr/lib/postgresql/16/bin and `python3`. `HARNESS_PGUSER` selects the OS
# user that owns the cluster, default `pgrunner`, which must exist: create it
# (`useradd --create-home pgrunner`, as CI does) or point the variable at one
# that does (`HARNESS_PGUSER=postgres`). Runbook: docs/operations/ci-cd.md
# ("Running the database harness").
set -uo pipefail

PGUSER_LOCAL="${HARNESS_PGUSER:-pgrunner}"
PGBIN=/usr/lib/postgresql/16/bin
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DB=squadlogic_harness

as_pg() { runuser -u "$PGUSER_LOCAL" -- bash -lc "export PATH=$PGBIN:\$PATH; $1"; }

RUN_DIR="" PM_PID=""
SCRATCH="$(mktemp -d /tmp/harness.XXXXXX)" ||
  { echo "FAIL: could not create a scratch directory"; exit 1; }

# Stops this run's cluster and nothing else. The data directory is this run's
# own, so `pg_ctl -D` cannot reach another cluster; the recorded PID is the
# fallback, and is killed only while its command line still names that
# directory, so a recycled PID is left alone. A postmaster that survives both
# keeps its directory, and the run says so rather than deleting files under it.
pm_gone() { # seconds -- true once the recorded postmaster has exited
  local i
  [ -n "$PM_PID" ] || return 0
  for ((i = 0; i < $1 * 10; i++)); do
    pm_alive || return 0
    sleep 0.1
  done
  ! pm_alive
}
# A zombie is gone: a container whose PID 1 does not reap would otherwise make
# every clean stop look like a survivor.
pm_alive() {
  kill -0 "$PM_PID" 2>/dev/null &&
    [ "$(cut -d' ' -f3 "/proc/$PM_PID/stat" 2>/dev/null)" != Z ]
}
cleanup() {
  if [ -n "$RUN_DIR" ]; then
    # A start that failed or timed out never recorded the PID; its postmaster
    # may still be up, and its directory must not be deleted under it.
    [ -n "$PM_PID" ] || PM_PID="$(head -n 1 "$RUN_DIR/pgdata/postmaster.pid" 2>/dev/null)"
    as_pg "pg_ctl -D $RUN_DIR/pgdata -m immediate -w stop" >/dev/null 2>&1
    # `pg_ctl -w` returns when postmaster.pid is gone, a moment before the
    # process is: measured, an immediate check reported every clean stop as a
    # survivor. So the exit is waited for before anything is concluded.
    if ! pm_gone 5 &&
       tr '\0' ' ' <"/proc/$PM_PID/cmdline" 2>/dev/null | grep -qF -- "$RUN_DIR/pgdata"; then
      kill -KILL "$PM_PID" 2>/dev/null
    fi
    if ! pm_gone 5; then
      echo "note: this run's postmaster $PM_PID survived shutdown; left $RUN_DIR in place" >&2
    else
      rm -rf -- "$RUN_DIR"
    fi
  fi
  rm -rf -- "$SCRATCH"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Clusters that other runs left in this user's home, reported and never
# touched. The line starts `note:` so no verdict or claim reader matches it.
report_stale() {
  local d owner
  # Beside this run's own directory, so a home outside /home is covered too.
  for d in "${RUN_DIR%/*}"/harness.*; do
    [ -d "$d" ] && [ "$d" != "$RUN_DIR" ] || continue
    # No owner.pid yet is a run between its mktemp and its first write, not an
    # abandoned one: reporting it would hand out a command that kills a live run.
    owner="$(cat "$d/owner.pid" 2>/dev/null)"
    [ -n "$owner" ] || continue
    kill -0 "$owner" 2>/dev/null && continue
    echo "note: stale harness cluster $d (owner run $owner is gone); left in place."
    echo "note:   to remove it: runuser -u $PGUSER_LOCAL -- $PGBIN/pg_ctl -D $d/pgdata -m immediate stop; rm -rf $d"
  done
}

start_cluster() {
  RUN_DIR="$(as_pg 'mktemp -d ~/harness.XXXXXX' 2>/dev/null | tail -n 1)"
  if [ -z "$RUN_DIR" ] || [ ! -d "$RUN_DIR" ]; then RUN_DIR=""; return 1; fi
  echo "$$" >"$RUN_DIR/owner.pid" || return 1
  report_stale
  as_pg "mkdir $RUN_DIR/sock" >/dev/null 2>&1 || return 1
  # UTF-8, as the production database is (a no-break space is one character there and a byte pair in SQL_ASCII, and the games
  # import's label comparison, `normalise_external_label`, is held to core's over such characters). C.UTF-8 so the collation
  # stays the byte order the harness has always had.
  as_pg "initdb -D $RUN_DIR/pgdata -U postgres --auth=trust -E UTF8 --locale=C.UTF-8" >/dev/null 2>&1 || return 1
  as_pg "pg_ctl -D $RUN_DIR/pgdata -o '-k $RUN_DIR/sock -c listen_addresses=' -l $RUN_DIR/pg.log -w start" \
    >/dev/null 2>&1 || return 1
  PM_PID="$(head -n 1 "$RUN_DIR/pgdata/postmaster.pid" 2>/dev/null)"
}

# psql that FAILS THE RUN on any error. Without ON_ERROR_STOP a migration can
# half-apply and the harness reports success -- which would make it exactly the
# kind of check this whole phase exists to stop.
psql_file() {
  local f="$1"
  local staged="$RUN_DIR/harness.sql"
  # **The staging copy's status was thrown away, and the staging path is
  # reused.** Every file is copied over the same staged path, so a `cp`
  # that failed left the PREVIOUS file in place and psql cheerfully re-ran it
  # and exited 0 -- a smoke could print PASS having executed the migration
  # before it. Identical in shape to the `fresh_db` prelude bug fixed last
  # round, on every call site rather than one. The source must exist, the copy
  # must succeed, and the staged file is removed first so a failed copy leaves
  # nothing to run rather than something stale.
  if [ ! -r "$f" ]; then echo "psql_file: cannot read $f" >&2; return 1; fi
  rm -f "$staged"
  if ! cp "$f" "$staged"; then echo "psql_file: failed to stage $f" >&2; return 1; fi
  if ! chmod 644 "$staged"; then echo "psql_file: failed to chmod $staged" >&2; return 1; fi
  as_pg "psql -v ON_ERROR_STOP=1 -h $RUN_DIR/sock -U postgres -d $DB -q -f $staged"
}
psql_cmd() { as_pg "psql -v ON_ERROR_STOP=1 -h $RUN_DIR/sock -U postgres -d $DB -tAc \"$1\""; }

# **Every dump of psql's own output is INDENTED, and that is load-bearing.**
#
# `prove.sh` decides which check a plant reached by reading this transcript, and
# it matches only the shapes THIS script's `echo`s produce: a verdict line
# beginning `PASS `/`FAIL ` in column 0, and a health claim that is
# `  | (checked) ...` entire. Raw psql output printed at column 0 defeats both,
# because the message is something a plant WRITES: a multi-line `RAISE` emits
# its continuation lines verbatim and unprefixed, so a mutation raising
# `E'...\nFAIL scenario table\n  | (checked) ...'` put both shapes into the
# transcript itself. Measured before it was closed -- one such plant scored
# `CAUGHT (at substring "FAIL scenario table")` with the scenario table PASSING,
# and its twin scored a claim "stayed green" that the run never printed.
#
# Indenting removes the whole class rather than one instance: no amount of
# plant-authored text can reach column 0, or reduce `      | ` to `  | `, once
# every byte of it is pushed four columns right.
#
# The NOTICE passthrough solved this at the start by prefixing `  | `. Eleven
# `tail` dumps had not adopted it -- the correction on one arm of a pair, in the
# round after the one about pairs. One function now, so a twelfth cannot forget,
# and the argument lives in one place instead of eleven.
dump() { # lines file
  tail -n "$1" "$2" | sed 's/^/    /'
}

fresh_db() {
  if ! as_pg "psql -h $RUN_DIR/sock -U postgres -q -c 'DROP DATABASE IF EXISTS $DB' -c 'CREATE DATABASE $DB'" >$SCRATCH/harness_freshdb 2>&1; then
    echo "FAIL creating a fresh database"; dump 10 $SCRATCH/harness_freshdb; return 1
  fi
  # **The prelude's exit status was thrown away.** `psql_file ... >/dev/null`
  # discarded both the output and, because nothing tested `$?`, the failure --
  # so a prelude that died part-way left a half-built stand-in and the run
  # carried on against it. Found by trying to prove the baseline gate could
  # fail: a deliberately broken prelude produced BASELINE GREEN and fifteen
  # meaningless CAUGHTs. The gate was right; what it stood on was not.
  if ! psql_file "$REPO/scripts/dbharness/prelude.sql" >$SCRATCH/harness_prelude 2>&1; then
    echo "FAIL applying the prelude"; dump 20 $SCRATCH/harness_prelude; return 1
  fi
}

# `apply_all [stop-after-id]` -- the whole migration set, or the set truncated
# after the migration whose basename begins with that id.
#
# **It was three copies of this loop and only ONE of them counted.** The revert
# stage and the emergency-rollback stage each built a database with their own
# open-coded copy, neither of which carried the meta-assertion below -- so a
# glob that matched nothing, or a migration directory that had moved, built an
# EMPTY database and every revert and rollback check below then passed against
# it. The correction applied to one arm of a pair and not its twin is the defect
# this whole series keeps finding, so there is now one arm: a caller that wants
# a truncated build passes the id it wants to stop at, and gets the same count
# gate the full build has always had.
apply_all() {
  local stop="${1:-}" applied=0 reached=0
  for m in "$REPO"/supabase/migrations/*.sql; do
    if ! psql_file "$m" >$SCRATCH/harness_err 2>&1; then
      echo "FAIL applying $(basename "$m")"
      dump 20 $SCRATCH/harness_err
      return 1
    fi
    applied=$((applied + 1))
    if [ -n "$stop" ] && [[ "$(basename "$m")" == ${stop}* ]]; then reached=1; break; fi
  done
  echo "applied $applied migrations${stop:+ up to $stop}"
  # Meta-assertion: a loop that applied nothing would print "applied 0" and
  # every check below would pass against an empty database.
  if [ "$applied" -lt 100 ]; then echo "FAIL: only $applied migrations applied"; return 1; fi
  # Its twin, for the truncated form: a loop that ran off the end without ever
  # meeting its stop id built the database to HEAD, and the revert then checked
  # against it is a revert checked against a state nobody asked for. A renamed
  # or removed migration is exactly how that happens, and it would have been
  # invisible -- the build succeeds, every check runs, and the stage says PASS.
  if [ -n "$stop" ] && [ "$reached" -ne 1 ]; then
    echo "FAIL: the migration set contains no ${stop}*, so the build never stopped at it"
    return 1
  fi
}

# pg_cron is not in this image and one migration requires it. A STUB extension
# is installed so CREATE EXTENSION succeeds and the scheduling statements
# apply. It schedules nothing -- the harness proves the migration APPLIES, not
# that a job fires. Installed here rather than by hand so the run reproduces.
#
# The extension directory is the ONE path every run shares, so a file is
# replaced only when it differs, and then atomically (temp file plus `mv`): a
# plain `cp` truncates in place, and a concurrent run's CREATE EXTENSION could
# read the half-written file.
install_stub_ext() {
  local dir f dst
  dir="$($PGBIN/pg_config --sharedir)/extension"
  for f in pg_cron.control pg_cron--1.0.sql pgtap.control pgtap--1.0.sql; do
    dst="$dir/$f"
    cmp -s "$REPO/scripts/dbharness/stubext/$f" "$dst" && continue
    # chmod: a new file takes root's umask, and postgres must be able to read it.
    cp "$REPO/scripts/dbharness/stubext/$f" "$dst.tmp.$$" 2>/dev/null &&
      chmod 644 "$dst.tmp.$$" 2>/dev/null &&
      mv -f "$dst.tmp.$$" "$dst" 2>/dev/null || { rm -f "$dst.tmp.$$"; return 1; }
  done
}

echo "=== installing stub extensions ==="
install_stub_ext || { echo "FAIL: could not install pg_cron stub"; exit 1; }
echo "=== starting cluster ==="
start_cluster || { echo "FAIL: could not start cluster"; exit 1; }
echo "=== applying migration set ==="
fresh_db || { echo "HARNESS FAILED"; exit 1; }
apply_all || { echo "HARNESS FAILED"; exit 1; }
STATUS=0

# ---------------------------------------------------------------------------
# The catalogue snapshot: the fresh build against supabase/catalog-snapshot.json
# ---------------------------------------------------------------------------
#
# **Why.** Production's schema was never built by replaying these migrations,
# and nothing compared the two: 17 triggers and a function overload lived only
# in production and three orphan functions only here, one of those triggers
# deleting data (docs/operations/schema-drift-2026-10.md). The snapshot is this
# build's catalogue -- every `public` function signature, trigger, policy
# digest and view shape, read by scripts/dbharness/catalog_snapshot.sql -- so a
# migration that changes the catalogue fails here until it updates the snapshot
# in the same pull request, and the operator query in docs/operations/ci-cd.md
# ("Catalogue drift check") compares production with the same file.
#
# It runs on the database built to head and BEFORE the smokes: a smoke may
# commit a seed (`smoke_plant`), and the snapshot is of what the migrations
# build, nothing else. `HARNESS_WRITE_CATALOG_SNAPSHOT=1` rewrites the file
# from this build (and still fails the run) -- for the author of such a
# migration, never for CI. `catalog_snapshot.py` refuses (exit 2) a catalogue with a
# section under its floor, so an empty read cannot match anything.
echo "=== catalogue snapshot (supabase/catalog-snapshot.json) ==="
v_cat_sql="$RUN_DIR/catalog_snapshot.sql"
rm -f "$v_cat_sql" $SCRATCH/catalog.json
if ! cp "$REPO/scripts/dbharness/catalog_snapshot.sql" "$v_cat_sql" || ! chmod 644 "$v_cat_sql"; then
  echo "FAIL catalog snapshot: could not stage scripts/dbharness/catalog_snapshot.sql"; STATUS=1
elif ! as_pg "psql -v ON_ERROR_STOP=1 -h $RUN_DIR/sock -U postgres -d $DB -tA -f $v_cat_sql" \
       >$SCRATCH/catalog.json 2>$SCRATCH/catalog_err; then
  echo "FAIL catalog snapshot: the catalogue query failed"; dump 10 $SCRATCH/catalog_err; STATUS=1
else
  python3 "$REPO/scripts/dbharness/catalog_snapshot.py" diff \
    "$REPO/supabase/catalog-snapshot.json" $SCRATCH/catalog.json >$SCRATCH/catalog_diff 2>&1
  v_cat_rc=$?
  if [ "$v_cat_rc" -eq 0 ]; then
    echo "PASS catalog snapshot"
    dump 1 $SCRATCH/catalog_diff
  elif [ "${HARNESS_WRITE_CATALOG_SNAPSHOT:-}" = "1" ]; then
    # Written from the build whatever the old file held (a merge conflict in
    # it refuses the diff, exit 2), and the run still FAILS: a rewrite is not a
    # pass, so this switch can never turn a drifted build green.
    if python3 "$REPO/scripts/dbharness/catalog_snapshot.py" write \
         $SCRATCH/catalog.json "$REPO/supabase/catalog-snapshot.json" >$SCRATCH/catalog_write 2>&1; then
      echo "FAIL catalog snapshot: HARNESS_WRITE_CATALOG_SNAPSHOT=1 rewrote supabase/catalog-snapshot.json from this build; review it, commit it, and run again. What differed:"
      dump 60 $SCRATCH/catalog_diff
      STATUS=1
    else
      echo "FAIL catalog snapshot: could not rewrite supabase/catalog-snapshot.json"; dump 5 $SCRATCH/catalog_write; STATUS=1
    fi
  elif [ "$v_cat_rc" -eq 1 ]; then
    echo "FAIL catalog snapshot: the fresh build's catalogue differs from supabase/catalog-snapshot.json"
    dump 60 $SCRATCH/catalog_diff
    echo "    A migration that changes a public function signature, trigger, policy or view updates the snapshot"
    echo "    in the same pull request: HARNESS_WRITE_CATALOG_SNAPSHOT=1 sudo bash scripts/dbharness/run.sh"
    STATUS=1
  else
    echo "FAIL catalog snapshot: the comparison refused its input"; dump 10 $SCRATCH/catalog_diff; STATUS=1
  fi
fi

echo "=== smokes, enumerated from docs/sql/ ==="
#
# **The set used to be a hand-maintained list of "the migrations this PR
# adds", and a list you have to remember to add to is a hollow-check
# generator.** A migration left off it was still APPLIED, its smoke was
# SILENTLY SKIPPED, and the stage printed nothing about either -- so the
# harness reported OK over a smoke nobody had ever run. That is not
# hypothetical: `20260913000000`'s smoke sat unregistered for the whole of
# #396, and the first time it was put on the list it went red on an `anon`
# EXECUTE grant on a SECURITY DEFINER function that writes organisation state.
# Every future migration inherited the same trap.
#
# So the default is inverted. The subject set is every `*_smoke.sql` under
# `docs/sql/` -- the registry a break leaves intact -- and each one is either
# EXECUTED or named here with the reason it cannot be, in a table that is
# itself checked. Nothing can be skipped by omission any more; a smoke is
# skipped only by being written down, and writing one down that does not need
# to be there fails the stage too.
#
# **What the previous comment claimed, measured rather than assumed.** It said
# several pre-existing smokes are behavioural and "fail here for want of
# fixtures and a real JWT". Twenty-nine of the thirty-three run clean against
# the plain head build; the claim was true of four, two of which are fixed or
# seeded below. Ten smokes ran before this change and thirty-three run after it.
#
# **These stage lines are deliberately NOT `  | (checked) ` claims.**
# `prove.sh`'s census takes every `(checked)` line in the baseline transcript
# as a health claim and fails unless a registered plant makes it go red. The
# lines below are about this harness's own bookkeeping -- which files exist,
# which ran -- rather than about migration behaviour, and registering a plant
# for each would mean adding six entries to a prover this change cannot
# execute (`test:db:local:prove` is a 5.4-hour run). An unverified
# registration fails the census exactly as loudly as no registration, so they
# use `(coverage)`/`(refused)` and stay out of the universe rather than
# joining it unproven. Each one's red branch WAS exercised, by hand, against
# a copy of this file truncated after the smoke stage:
#
#   A  a migration with no smoke              -> the coverage FAIL names it
#   B  a SMOKE_DEBT id that now has a smoke   -> the stale-debt FAIL
#   C  an in-era smoke file removed           -> the coverage FAIL names it
#   D  a refusal smoke made to succeed        -> "the guard did not fire"
#   D2 a refusal smoke failing differently    -> "not with its documented refusal"
#   E  a passing smoke made to raise          -> FAIL smoke, and the total
#   F  a smoke whose migration does not exist -> the orphan FAIL
#
# Registering them properly in `prove.sh` is follow-up work for a change that
# can afford to run it.
#
# **Staying out of the universe is now a DECLARATION rather than a spelling.**
# `prove.sh`'s `static_claim_census` walks every `echo "  | ..."` in this file
# and refuses any prefix its `NON_CLAIM` table does not name, with the reason
# it is out -- so a new prefix has to be argued there before it can appear
# here, and a `(checked)` claim cannot be quietly renamed out of the census by
# inventing a word for it. The four declared today are `(coverage)`,
# `(refused)`, `(known gap, pinned)` and `(unplantable)`.
# (STATUS is initialised before the catalogue snapshot stage, above.)

SMOKE_DIR="$REPO/docs/sql"
MIGRATION_DIR="$REPO/supabase/migrations"

# **Stated, not derived from the smoke files.** Migrations before this one
# predate the convention and have no smoke; from it onwards a migration
# without one is a defect. A baseline read off the smokes themselves would
# move the moment the earliest smoke was deleted -- deriving the subject set
# from the data a break corrupts is the shape this file keeps finding.
SMOKE_ERA_BASELINE=20260530000000

# Migrations inside the smoke era that never got one. Debt, not dispensation:
# each entry is checked to still name a real migration that still has no
# smoke, so an entry cannot outlive the gap it records, and a new migration
# cannot join this list by accident -- only by being typed in.
SMOKE_DEBT=(
  20260602010000 # field_availability_scenarios backfill
  20260603190000 # registration form waiver text
  20260612000000 # min_uuid aggregate
  20260612000001 # min_uuid aggregate hardening
)

# Smokes whose PASS is a REFUSAL. Their last statement calls an admin RPC with
# no authenticated session and the file documents the expected error; under
# ON_ERROR_STOP a non-zero exit is the correct outcome, so scoring them by
# exit status alone would mark a working guard as broken. They are run, and
# the refusal has to carry the documented text -- which makes them checks on
# the guard rather than skips.
smoke_refusal_needle() {
  case "$1" in
    20260530000100) printf '%s' 'Access denied: admin required' ;;
    20260603000000) printf '%s' 'Access denied' ;;
    *) printf '' ;;
  esac
}

# **The message alone is not enough to say WHICH guard fired**, and
# 20260603000000's is the word "Access denied" entire -- a prefix of its
# sibling's, and a phrase an RLS denial or a permission error on one of the
# three catalogue SELECTs above it would also produce. psql prints a CONTEXT
# line naming the PL/pgSQL function that raised, so the refusal is pinned to
# the function whose guard the smoke is about and both needles must match.
smoke_refusal_context() {
  case "$1" in
    20260530000100) printf '%s' 'PL/pgSQL function upsert_division_for_import(' ;;
    20260603000000) printf '%s' 'PL/pgSQL function admin_select_field_availability_scenario(' ;;
    *) printf '' ;;
  esac
}

# Smokes that read a row the harness's empty schema does not have. The plant
# is committed (psql_cmd is its own connection) because the smoke runs inside
# BEGIN/ROLLBACK, and removed afterwards so no later stage inherits it.
smoke_needs_seed() {
  case "$1" in
    20260611000400) return 0 ;;
    *) return 1 ;;
  esac
}

# **The default arm is `return 1`, not `return 0`.** These three case
# registries are keyed on the same id and nothing joins them: an id added to
# `smoke_needs_seed` whose plant arm is forgotten would, with a silent `return
# 0` default, report a successful plant having planted nothing and run the
# smoke against an unseeded database -- a plant that cannot fail, guarding a
# smoke that then fails for the wrong reason. Both halves refuse an id they do
# not know.
smoke_plant() { # id -- leaves the estate 20260611000400 reads with SELECT ... LIMIT 1
  case "$1" in
    20260611000400)
      psql_cmd "INSERT INTO public.organizations (id, name, slug)
                VALUES ('5e5e5e5e-0000-0000-0000-00000000000a','Smoke Seed Org','smoke-seed-org');
                INSERT INTO public.season_settings (id, organization_id, name)
                VALUES ('5e5e5e5e-0000-0000-0000-00000000000b','5e5e5e5e-0000-0000-0000-00000000000a','Smoke Seed Season');
                INSERT INTO public.divisions (id, organization_id, season_settings_id, name)
                VALUES ('5e5e5e5e-0000-0000-0000-00000000000c','5e5e5e5e-0000-0000-0000-00000000000a','5e5e5e5e-0000-0000-0000-00000000000b','Smoke Seed Division');"
      ;;
    *) echo "smoke_plant: no estate is declared for ${1}" >&2; return 1 ;;
  esac
}

smoke_unplant() { # id
  case "$1" in
    20260611000400)
      psql_cmd "DELETE FROM public.organizations WHERE id = '5e5e5e5e-0000-0000-0000-00000000000a';"
      ;;
    *) echo "smoke_unplant: no estate is declared for ${1}" >&2; return 1 ;;
  esac
}

in_list() { # needle list...
  local needle="$1"; shift
  local item
  for item in "$@"; do [ "$item" = "$needle" ] && return 0; done
  return 1
}

# --- coverage: a migration in the smoke era without a smoke fails the run ----
#
# This is the half the old list could not express at all. `apply_all` applies
# every migration; until now nothing asked whether each one had brought a
# smoke with it.
v_era=0 v_missing=()
for m in "$MIGRATION_DIR"/*.sql; do
  b="$(basename "$m")"; id="${b%%_*}"
  [ "$id" \< "$SMOKE_ERA_BASELINE" ] && continue
  v_era=$((v_era + 1))
  [ -r "$SMOKE_DIR/${id}_smoke.sql" ] && continue
  in_list "$id" "${SMOKE_DEBT[@]}" && continue
  v_missing+=("$b")
done
# Meta-assertion: a baseline naming no migration, or a glob that matched
# nothing, would leave `v_missing` empty for the wrong reason and this check
# would pass over every migration in the repository.
if [ "$v_era" -lt 30 ]; then
  echo "FAIL: only ${v_era} migration(s) at or after ${SMOKE_ERA_BASELINE}; the baseline or the migration glob is wrong"
  STATUS=1
fi
# A separate `if`, not an `elif`: "the glob is wrong" and "these migrations
# have no smoke" are two facts, and chaining them suppressed the list exactly
# when the run most needs it.
if [ "${#v_missing[@]}" -ne 0 ]; then
  echo "FAIL: ${#v_missing[@]} migration(s) at or after ${SMOKE_ERA_BASELINE} have no docs/sql/<id>_smoke.sql:"
  printf '    %s\n' "${v_missing[@]}"
  echo "    Write one, or add the id to SMOKE_DEBT in this file with the reason."
  STATUS=1
fi
if [ "$v_era" -ge 30 ] && [ "${#v_missing[@]}" -eq 0 ]; then
  echo "  | (coverage) all ${v_era} migration(s) at or after ${SMOKE_ERA_BASELINE} carry a smoke, bar ${#SMOKE_DEBT[@]} recorded as debt"
fi

# --- the debt list cannot outlive the gaps it records -----------------------
for id in "${SMOKE_DEBT[@]}"; do
  if ! ls "$MIGRATION_DIR/${id}"_*.sql >/dev/null 2>&1; then
    echo "FAIL: SMOKE_DEBT names ${id}, which is not a migration in this repository"
    STATUS=1
  elif [ -r "$SMOKE_DIR/${id}_smoke.sql" ]; then
    echo "FAIL: SMOKE_DEBT names ${id}, which now HAS a smoke -- remove it from the list so the smoke runs"
    STATUS=1
  fi
done

# --- the exclusion cannot quietly widen ------------------------------------
#
# `docs/sql/tests/` holds eighteen more smokes, for migrations from before the
# baseline, and the loop below does not read that directory. Saying so is not
# enough: a smoke for a NEW migration dropped in there would satisfy nothing
# and be run by nothing, which is the defect this rewrite exists to remove,
# one directory along. So the rule is asserted rather than described -- every
# smoke under `docs/sql/tests/` must be for a pre-baseline migration.
v_hidden=() v_tests=0
for smoke in "$SMOKE_DIR"/tests/*_smoke.sql; do
  [ -e "$smoke" ] || continue
  v_tests=$((v_tests + 1))
  b="$(basename "$smoke")"; id="${b%%_*}"
  [ "$id" \< "$SMOKE_ERA_BASELINE" ] || v_hidden+=("$b")
done
# Its siblings' meta-assertion: renaming the directory, or the files, leaves
# `v_hidden` empty for the wrong reason and this prints health having examined
# nothing -- while an in-era smoke dropped in there is run by nothing.
if [ "$v_tests" -lt 15 ]; then
  echo "FAIL: found only ${v_tests} smoke(s) under docs/sql/tests/; the directory or its naming has moved"
  STATUS=1
fi
if [ "${#v_hidden[@]}" -ne 0 ]; then
  echo "FAIL: ${#v_hidden[@]} smoke(s) in docs/sql/tests/ are for migrations at or after ${SMOKE_ERA_BASELINE}, where nothing runs them:"
  printf '    %s\n' "${v_hidden[@]}"
  echo "    Move them to docs/sql/ so the loop below picks them up."
  STATUS=1
elif [ "$v_tests" -ge 15 ]; then
  echo "  | (coverage) all ${v_tests} smoke(s) in docs/sql/tests/ are for migrations before ${SMOKE_ERA_BASELINE}"
fi

# --- execution: every smoke under docs/sql/ runs ----------------------------
v_smokes=0 v_ran=0
for smoke in "$SMOKE_DIR"/*_smoke.sql; do
  b="$(basename "$smoke")"; id="${b%%_smoke.sql}"
  v_smokes=$((v_smokes + 1))

  # An orphan smoke is a rename nobody finished, and it would otherwise run
  # against a migration that is no longer applied.
  if ! ls "$MIGRATION_DIR/${id}"_*.sql >/dev/null 2>&1; then
    echo "FAIL smoke ${id}: no migration of that id exists, so this smoke tests nothing that was applied"
    STATUS=1
    continue
  fi

  needle="$(smoke_refusal_needle "$id")"
  ctx="$(smoke_refusal_context "$id")"
  if [ -n "$needle" ] && [ -z "$ctx" ]; then
    # `continue`, not a bare STATUS=1: `grep -qF ""` matches any non-empty
    # output, so falling through with an empty context needle would score the
    # smoke PASS -- and print a claim that a guard fired -- for a failure that
    # might have come from anywhere in the file.
    echo "FAIL smoke ${id}: it is recorded as ending in a refusal but no CONTEXT needle pins it to a function"
    STATUS=1
    continue
  fi
  seeded=0
  if smoke_needs_seed "$id"; then
    if ! smoke_plant "$id" >$SCRATCH/harness_smoke_seed 2>&1; then
      echo "FAIL smoke ${id}: the estate it reads could not be planted"
      dump 10 $SCRATCH/harness_smoke_seed; STATUS=1; continue
    fi
    seeded=1
  fi

  if psql_file "$smoke" >$SCRATCH/harness_smoke 2>&1; then
    if [ -n "$needle" ]; then
      # A refusal smoke that SUCCEEDS is the alarming direction: the admin
      # guard its last statement calls did not fire.
      echo "FAIL smoke ${id}: it is recorded as ending in a refusal (\"${needle}\") and it succeeded -- the guard did not fire"
      STATUS=1
    else
      echo "PASS smoke ${id}"
      v_ran=$((v_ran + 1))
    fi
    # **Print what it exercised, not just that it exited 0.** Each smoke has two
    # halves: assertions that RAISE, and reporting SELECTs that are evidence
    # rather than gates. Swallowing the output on PASS threw the evidence half
    # away and left "PASS" meaning only "raised nothing" -- which is exactly
    # what a hollow smoke also prints. The NOTICEs say how many rows each
    # invariant was exercised on, and a run that exercised zero is visible here
    # instead of being indistinguishable from a run that exercised hundreds.
    grep -E '^(psql:[^ ]+ )?(NOTICE|WARNING):' $SCRATCH/harness_smoke |
      sed -E 's/^psql:[^ ]+ //; s/^/  | /' || true
    # **#64's per-team warning list is the operator's condition for accepting
    # that an unplaced team loses its old practice**, so it is a claim of its
    # own rather than one NOTICE among many. The smoke RAISEs on the wrong
    # set; this line fails if that assertion's evidence ever stops printing.
    if [ "$id" = "20260924000000" ]; then
      if grep -q 'teams without practice after run 2: exactly P64 Team 4 (had a practice) and P64 Team 8 (never had one), enumerated from 7 season roster teams' $SCRATCH/harness_smoke; then
        echo "  | (checked) the practice writer names every season team left without a practice, from the roster, including one never scheduled"
      else
        echo "FAIL smoke ${id}: it passed without proving the per-team list of teams left without a practice"
        STATUS=1
      fi
    fi
    # **8.6 PR 3b PR 1: coach practice preferences.** The four claims this smoke used to print (the decide
    # RPC is admin-only, the read policy is admin-only, every write is audited, one approved row per coach
    # and dimension) were about the scalar RPCs and the one-approved index, which 20261112010000 replaced;
    # the rules' own claims are printed from `docs/sql/20261112010000_smoke.sql`. What this smoke still
    # says (the store is closed, its audit actions are registered, the three old RPCs are gone) RAISES.
    # **8.6 PR 3b PR 6: writer v3, lock-by-default.** One claim per plan §6
    # witness that has a plant in prove.sh. The smoke RAISEs on each; these
    # fail if its evidence ever stops printing. (The split-keeps-id, scope,
    # non-admin and teams_time_tbd witnesses RAISE in the same smoke and print
    # as NOTICEs above; they carry no plant, so they are not claims.)
    if [ "$id" = "20260929000000" ]; then
      if grep -qF "lock: omitting, moving, re-ranging and overlapping an existing row were each refused 22023 naming that row, 4 of 4; all 4 run-1 rows unchanged" $SCRATCH/harness_smoke; then
        echo "  | (checked) an ordinary practice save that omits, moves, re-ranges or overlaps an existing row is refused as locked, 4 of 4, and changes nothing"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that an ordinary practice save that omits, moves, re-ranges or overlaps an existing row is refused as locked, 4 of 4, and changes nothing"; STATUS=1
      fi
      if grep -qF "unlock is per row: unlocking one of Team 1's two rows left the other locked (refused 22023 naming it) and both rows in place" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice unlock is per row: unlocking one of a team's two rows leaves the other locked"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that a practice unlock is per row: unlocking one of a team's two rows leaves the other locked"; STATUS=1
      fi
      if grep -qF "unlock gate: a service-role caller (no uid) was refused 42501 by the unlock gate itself; a signed-in non-member's unlock and ordinary save were each refused 42501 by the membership check" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an org admin with a uid may unlock a practice row: a service-role caller is refused by the unlock gate itself and a signed-in non-member by the membership check"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that only an org admin with a uid may unlock a practice row: a service-role caller is refused by the unlock gate itself and a signed-in non-member by the membership check"; STATUS=1
      fi
      if grep -qF "unlock audit: 2 of 2 accepted unlocks each left one practice.unlock_accepted row carrying its before-image and reason" $SCRATCH/harness_smoke; then
        echo "  | (checked) every accepted practice unlock leaves one practice.unlock_accepted audit row carrying the row's before-image"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that every accepted practice unlock leaves one practice.unlock_accepted audit row carrying the row's before-image"; STATUS=1
      fi
      if grep -qF "exceptions: stored in practice_exceptions (not as assignment rows) and still live after a later ordinary save -- 5 of 5 roster teams" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice exception is stored in practice_exceptions, not as an assignment row, and survives a later ordinary save"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that a practice exception is stored in practice_exceptions, not as an assignment row, and survives a later ordinary save"; STATUS=1
      fi
      if grep -qF "overridden series: the unlocked prune and a raw DELETE were each refused 23503; admin_cancel_practice_assignment withdrew the exception in the same transaction" $SCRATCH/harness_smoke; then
        echo "  | (checked) deleting a practice series that holds a live exception is refused (23503); cancelling it withdraws the exception in the same transaction, audited"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that deleting a practice series that holds a live exception is refused (23503); cancelling it withdraws the exception in the same transaction, audited"; STATUS=1
      fi
      if grep -qF "time clash (a): a team holding Monday 17:00-18:00 gained Wednesday 17:00-18:00 over the same range in a later save -- accepted, 2 rows" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice save adding a second weekday over the same range to a team is accepted: a double-booking is a time clash, not a range overlap"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that a practice save adding a second weekday over the same range to a team is accepted: a double-booking is a time clash, not a range overlap"; STATUS=1
      fi
      if grep -qF "time clash (b): a second Monday slot at 17:30-18:30 against Monday 17:00-18:00 was refused 22023 naming the Monday row; 2 rows unchanged" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice save adding a same-weekday slot at overlapping minutes to a team is refused as locked, naming the row it clashes with"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that a practice save adding a same-weekday slot at overlapping minutes to a team is refused as locked, naming the row it clashes with"; STATUS=1
      fi
      if grep -qF "time clash (c): a Monday slot at 18:30-19:30 beside Monday 17:00-18:00 was accepted -- 3 rows" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice save adding a same-weekday slot at non-overlapping minutes to a team is accepted"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that a practice save adding a same-weekday slot at non-overlapping minutes to a team is accepted"; STATUS=1
      fi
      if grep -qF "time clash (d): back-to-back Monday 18:00-19:00 after Monday 17:00-18:00 was accepted -- 2 rows" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice save adding a same-weekday slot that only touches an existing one at its boundary is accepted: the minute test is strict"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that a practice save adding a same-weekday slot that only touches an existing one at its boundary is accepted: the minute test is strict"; STATUS=1
      fi
      if grep -qF "fingerprint: a save carrying a stale base_fingerprint was refused 40001 and wrote nothing" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice save carrying a stale base_fingerprint is refused (40001) and writes nothing"
      else
        echo "FAIL smoke ${id}: it passed without printing the evidence that a practice save carrying a stale base_fingerprint is refused (40001) and writes nothing"; STATUS=1
      fi
    fi
    # **8.9 PR 3: venue coordinates (plan §4 W14).** One claim per plant in
    # prove.sh. The smoke RAISEs on each; these fail if its evidence stops.
    # (The clear, the boundary controls and the no-direct-write check RAISE in
    # the same smoke and print as NOTICEs above; they carry no plant, so they
    # are not claims.)
    if [ "$id" = "20260930000000" ]; then
      if grep -qF "a signed-in non-member and another organisation's admin were each refused 42501, 2 of 2, and the pair is unchanged; that admin set their own venue" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an admin of the venue's own organisation sets its coordinates: a signed-in non-member and another organisation's admin are refused"
      else
        echo "FAIL smoke ${id}: it passed without proving a non-member and another organisation's admin cannot set a venue's coordinates"; STATUS=1
      fi
      if grep -qF "the RPC refused both half pairs 22023, 2 of 2" $SCRATCH/harness_smoke; then
        echo "  | (checked) the coordinates RPC refuses a half pair (22023)"
      else
        echo "FAIL smoke ${id}: it passed without proving the coordinates RPC refuses a half pair"; STATUS=1
      fi
      if grep -qF "the both-or-neither CHECK refused both half-pair owner writes 23514, 2 of 2" $SCRATCH/harness_smoke; then
        echo "  | (checked) the both-or-neither CHECK refuses a half-pair coordinates write that bypasses the RPC"
      else
        echo "FAIL smoke ${id}: it passed without proving the both-or-neither CHECK refuses a half-pair write"; STATUS=1
      fi
      if grep -qF "the RPC refused 6 of 6 out-of-range pairs 22023 (lat 90.01, -90.01, 90.004 and NaN; long 180.01, -180.01)" $SCRATCH/harness_smoke; then
        echo "  | (checked) the coordinates RPC refuses an out-of-range pair (22023), judged before rounding"
      else
        echo "FAIL smoke ${id}: it passed without proving the coordinates RPC refuses an out-of-range pair"; STATUS=1
      fi
      if grep -qF "the range CHECK refused both out-of-range owner writes 23514, 2 of 2" $SCRATCH/harness_smoke; then
        echo "  | (checked) the range CHECK refuses an out-of-range coordinates write that bypasses the RPC"
      else
        echo "FAIL smoke ${id}: it passed without proving the range CHECK refuses an out-of-range write"; STATUS=1
      fi
      if grep -qF "40.1250/-75.1250 stored as 40.1300/-75.1300 -- rounded to 2 decimals, set_by the admin" $SCRATCH/harness_smoke; then
        echo "  | (checked) the coordinates RPC stores the pair rounded to 2 decimals"
      else
        echo "FAIL smoke ${id}: it passed without proving the coordinates RPC rounds to 2 decimals"; STATUS=1
      fi
      if grep -qF "every accepted write audited -- 4 of 4 on the venue, the first with before NULL/NULL and after 40.13/-75.13, the clear with before -90/-180 and after NULL/NULL" $SCRATCH/harness_smoke; then
        echo "  | (checked) every accepted coordinates write, a clear included, leaves a location.coordinates_set audit row with its before and after"
      else
        echo "FAIL smoke ${id}: it passed without proving every coordinates write is audited with before and after"; STATUS=1
      fi
    fi
    # **8.6 PR 3b PR 8: the dead preferred_practice columns are dropped.** A
    # column dropped while still read is a live break, so the smoke searches
    # every catalogue reader and proves its scans read something.
    if [ "$id" = "20261001000000" ]; then
      if grep -qF "preferred_practice columns: 0 of 2 remain on coaches, and 0 catalogue objects name them" $SCRATCH/harness_smoke; then
        echo "  | (checked) coaches.preferred_practice_days and _window are gone, and no function, view, policy, constraint, default or index in public names them"
      else
        echo "FAIL smoke ${id}: it passed without proving the preferred_practice columns are gone and unread"; STATUS=1
      fi
    fi
    # **8.9 PR 6b: persisting daylight TIME TBD (plan D13).** One claim per
    # plant in prove.sh. The smoke RAISEs on each; these fail if its evidence
    # stops. (The new_assignment refusals, the withdrawn team and the reader
    # expansion RAISE in the same smoke and print as NOTICEs above; they carry
    # no plant, so they are not claims.)
    if [ "$id" = "20261002000000" ]; then
      if grep -qF "tbd_reason CHECK: past-sunset and sunset-unknown admitted, 2 of 2; the misspelling past-sunet refused 23514" $SCRATCH/harness_smoke; then
        echo "  | (checked) the practice_exceptions tbd_reason CHECK admits past-sunset and sunset-unknown, and refuses a misspelling"
      else
        echo "FAIL smoke ${id}: it passed without proving the tbd_reason CHECK admits both daylight reasons and refuses a misspelling"; STATUS=1
      fi
      if grep -qF "cause_kind CHECK: daylight admitted; the unknown cause dusk and daylight on a contended reason refused 23514, 2 of 2" $SCRATCH/harness_smoke; then
        echo "  | (checked) the practice_exceptions cause_kind CHECK admits daylight, and refuses an unknown cause and a daylight exception of any other shape"
      else
        echo "FAIL smoke ${id}: it passed without proving the cause_kind CHECK admits daylight and refuses an unknown cause"; STATUS=1
      fi
      if grep -qF "new-row exception: 1 of 1 sent recorded on the save's new row (Team A, Monday, [2026-10-01,2026-10-18]), not the team's other row on that slot" $SCRATCH/harness_smoke; then
        echo "  | (checked) a daylight exception naming a same-save new row by its key is recorded on exactly that row, not the team's other row on the slot"
      else
        echo "FAIL smoke ${id}: it passed without proving a same-save new-row exception is recorded on exactly its row"; STATUS=1
      fi
      if grep -qF "daylight guards: a mid-range past-sunset window (22023) and a new_assignment on another season's team (42501) were each refused, 2 of 2; nothing written" $SCRATCH/harness_smoke; then
        echo "  | (checked) the practice writer refuses a mid-range daylight TIME TBD window, and a new_assignment on another season's team"
      else
        echo "FAIL smoke ${id}: it passed without proving the mid-range and season-scope refusals"; STATUS=1
      fi
    fi
    # **8.9 D14 PR B: portable-lighting overrides (plan W30, W24).** One claim
    # per plant in prove.sh. The smoke RAISEs on each; these fail if its
    # evidence stops. (The withdraw refusal and the malformed-window refusals
    # RAISE in the same smoke and print as NOTICEs above; they carry no plant,
    # so they are not claims.)
    if [ "$id" = "20261003000000" ]; then
      # No coach requests lighting since 20261028010000 (admin focus R6): the
      # request RPC is gone, and only an admin withdraws.
      if grep -qF "2 withdrawals by an admin (a requested row and an approved one); the requester and another signed-in user withdrawing were refused 42501, 2 of 2" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an org admin withdraws a lighting override; its requester and another signed-in user are refused"
      else
        echo "FAIL smoke ${id}: it passed without proving a non-admin cannot withdraw a lighting override"; STATUS=1
      fi
      if grep -qF "a signed-in non-member approving was refused (42501), 2 of 2 (their own request and another user's), and the row is still requested" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an org admin decides a lighting override; a signed-in non-member approving is refused, their own request or another's"
      else
        echo "FAIL smoke ${id}: it passed without proving a non-admin cannot approve a lighting override"; STATUS=1
      fi
      if grep -qF "self-approval by the requesting admin was refused (42501) and the row stayed requested; a second admin approved it" $SCRATCH/harness_smoke; then
        echo "  | (checked) the admin who requested a lighting override may not approve it; another admin may"
      else
        echo "FAIL smoke ${id}: it passed without proving self-approval of a lighting override is refused"; STATUS=1
      fi
      if grep -qF "an approval over an approved window and an admin set sharing its last day were each refused 23P01, 2 of 2; the adjacent window and the same dates on another slot were accepted" $SCRATCH/harness_smoke; then
        echo "  | (checked) the database refuses two overlapping approved lighting windows on one slot, a shared last day included"
      else
        echo "FAIL smoke ${id}: it passed without proving overlapping approved lighting windows are refused"; STATUS=1
      fi
      if grep -qF "a reader selecting approved overrides through RLS got exactly the 3 approved of 7 rows; 1 requested, 1 rejected and 2 withdrawn left out" $SCRATCH/harness_smoke; then
        echo "  | (checked) a reader selecting approved lighting overrides gets exactly the approved rows; requested, rejected and withdrawn rows are left out"
      else
        echo "FAIL smoke ${id}: it passed without proving only approved lighting overrides are read as approved"; STATUS=1
      fi
      if grep -qF "every write audited -- 7 of 7 (2 approved, 1 rejected, 2 withdrawn, 2 set), each naming its row" $SCRATCH/harness_smoke; then
        echo "  | (checked) every lighting override write leaves its audit row, 7 of 7, each naming the row it wrote"
      else
        echo "FAIL smoke ${id}: it passed without proving every lighting override write is audited"; STATUS=1
      fi
      if grep -qF "only an admin reads -- two signed-in users with no membership read 0; the admin 7 of 7; another organisation's admin 0" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an admin of the organisation reads its lighting overrides: signed-in users with no membership and another organisation's admin read none"
      else
        echo "FAIL smoke ${id}: it passed without proving the lighting override read policy is admin-only"; STATUS=1
      fi
      if grep -qF "deleting a slot holding 6 override(s) was refused 23503 and all of them survived" $SCRATCH/harness_smoke; then
        echo "  | (checked) a practice slot holding lighting overrides cannot be deleted out from under them (23503); none is destroyed unreported"
      else
        echo "FAIL smoke ${id}: it passed without proving a slot delete cannot destroy its lighting overrides"; STATUS=1
      fi
    fi
    # **8.6 3b PR 11b: enacting one recommendation (plan §6, the 11b
    # witnesses).** One claim per plant in prove.sh. The smoke RAISEs on each;
    # these fail if its evidence stops. (The locked-afterwards save, the TIME
    # TBD enact and the grant posture RAISE in the same smoke and print as
    # NOTICEs above; they carry no plant, so they are not claims.)
    if [ "$id" = "20261004000000" ]; then
      if grep -qF "enact access: two signed-in non-members and a caller with no uid were each refused 42501 by the wrapper, 3 of 3, and wrote nothing" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an org admin with a uid enacts a practice recommendation: two signed-in non-members and a no-uid caller are refused by the wrapper itself"
      else
        echo "FAIL smoke ${id}: it passed without proving a non-admin cannot enact a practice recommendation"; STATUS=1
      fi
      if grep -qF "commit gate: with the cause field's effective_to NULL and with 2026-10-21 stored, the enact was refused 22023, 2 of 2 (not committed, a different date); 0 rows and 0 audit rows changed" $SCRATCH/harness_smoke; then
        echo "  | (checked) an enact is refused while the retirement is uncommitted, or committed with a different date, reading the stored fields.effective_to, and writes nothing"
      else
        echo "FAIL smoke ${id}: it passed without proving the enact commit gate reads the stored retirement date"; STATUS=1
      fi
      if grep -qF "never blind: an enact with no base_fingerprint was refused 22023" $SCRATCH/harness_smoke; then
        echo "  | (checked) an enact with no base_fingerprint is refused (22023): it is never blind"
      else
        echo "FAIL smoke ${id}: it passed without proving a blind enact is refused"; STATUS=1
      fi
      if grep -qF "only S: a payload whose closes and unlock also name another series, and one re-sending another series with its source changed, were each refused 22023, 2 of 2, and rolled back; 0 rows and 0 audit rows changed" $SCRATCH/harness_smoke; then
        echo "  | (checked) an enact that touches any series but its own, by a list the writer returns or by its upsert, is refused (22023) and rolled back"
      else
        echo "FAIL smoke ${id}: it passed without proving an enact touching another series is refused"; STATUS=1
      fi
      if grep -qF "marked: an enact whose new row is assigned_via repair, one adding a row for another season's team, and one whose record declares another slot were each refused 22023, 3 of 3" $SCRATCH/harness_smoke; then
        echo "  | (checked) an enact's new rows, organisation-wide, must be its team's, assigned_via = recommendation, and exactly the rows its record declares, or the enact is refused"
      else
        echo "FAIL smoke ${id}: it passed without proving an enact's new row must be marked recommendation"; STATUS=1
      fi
      if grep -qF "stale: an enact whose base was read before another write was refused 40001; 0 rows and 0 audit rows changed" $SCRATCH/harness_smoke; then
        echo "  | (checked) an enact on a stale base_fingerprint is refused (40001) and writes nothing"
      else
        echo "FAIL smoke ${id}: it passed without proving a stale enact is refused 40001"; STATUS=1
      fi
      if grep -qF "audit atomicity: with practice.recommendation_enacted unregistered the enact itself failed 23503 at its audit row, so its writes rolled back with it" $SCRATCH/harness_smoke; then
        echo "  | (checked) the enact audit row is written in the enact's own transaction: an audit failure fails the enact"
      else
        echo "FAIL smoke ${id}: it passed without proving the enact audit is atomic with its write"; STATUS=1
      fi
      if grep -qF "only S changed: of 3 pre-enact rows, the 2 other than S are unchanged in id, slot, range and assigned_via; S is closed at 2026-10-14; exactly 1 new row (Team 1, Thursday, from 2026-10-15), assigned_via recommendation" $SCRATCH/harness_smoke; then
        echo "  | (checked) an enact changes only its own series: every other pre-enact row unchanged, the series closed the day before D, and exactly one new recommendation row"
      else
        echo "FAIL smoke ${id}: it passed without proving an enact changes only its own series"; STATUS=1
      fi
      if grep -qF "enact audit: 1 practice.recommendation_enacted row on S by the admin, its 19 keys, cause.stored_effective_to 2026-10-14 as stored, result_fingerprint equal to the writer's" $SCRATCH/harness_smoke; then
        echo "  | (checked) an enact leaves one practice.recommendation_enacted row on its series with the plan section 5 keys, the stored retirement date and the writer's result fingerprint"
      else
        echo "FAIL smoke ${id}: it passed without proving the enact audit row carries what the RPC reads and fills"; STATUS=1
      fi
      if grep -qF "idempotency: a second call with the same enact key returned idempotent: true and wrote nothing; 1 enact audit row, 1 new row" $SCRATCH/harness_smoke; then
        echo "  | (checked) a repeated enact key is idempotent: the second call returns idempotent: true and writes nothing"
      else
        echo "FAIL smoke ${id}: it passed without proving a repeated enact is idempotent"; STATUS=1
      fi
    fi
    # **8.6 3b PR 12d: RSVP follows the applied practice calendar (plan W14,
    # W15, Q4).** One claim per plant in prove.sh. The smoke RAISEs on each;
    # these fail if its evidence stops. (The fixture meta-assertion RAISEs in
    # the same smoke and prints as a NOTICE above; it carries no plant, so it
    # is not a claim.) Since 20261022030000 (R2) dropped the RSVP function and
    # table, the head build has no RSVP to make: the smoke checks that both stay
    # gone, and the two RSVP claims went with their plants.
    if [ "$id" = "20261005000000" ]; then
      if grep -qF "exception reads: a staff member read 7 of 7 seeded rows, the same set as the admin; a non-member read 0" $SCRATCH/harness_smoke; then
        echo "  | (checked) a staff member reads the same practice_exceptions rows as an admin, and a signed-in non-member reads none"
      else
        echo "FAIL smoke ${id}: it passed without proving a staff member reads practice exceptions as admins do and a non-member reads none"; STATUS=1
      fi
    fi
    # **Heat forecast: org heat settings.** One claim per plant in prove.sh.
    # The smoke RAISEs on each; these fail if its evidence stops printing.
    if [ "$id" = "20261006000000" ]; then
      if grep -qF "a signed-in non-member and another organisation's admin were each refused 42501, 2 of 2, and the settings are unchanged" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an admin of the organisation sets its heat settings: a signed-in non-member and another organisation's admin are refused"
      else
        echo "FAIL smoke ${id}: it passed without proving a non-member and another organisation's admin cannot set heat settings"; STATUS=1
      fi
      if grep -qF "the RPC refused 4 of 4 invalid categories 22023 (0, 4, -1, NULL)" $SCRATCH/harness_smoke; then
        echo "  | (checked) the heat settings RPC refuses a threshold category outside 1-3 (22023)"
      else
        echo "FAIL smoke ${id}: it passed without proving the heat settings RPC refuses an invalid category"; STATUS=1
      fi
      if grep -qF "the RPC refused 11 of 11 invalid link lists 22023" $SCRATCH/harness_smoke; then
        echo "  | (checked) the heat settings RPC refuses a malformed, non-https or oversized guidance link list (22023)"
      else
        echo "FAIL smoke ${id}: it passed without proving the heat settings RPC refuses invalid guidance links"; STATUS=1
      fi
      if grep -qF "the category and links CHECKs refused both owner writes 23514, 2 of 2" $SCRATCH/harness_smoke; then
        echo "  | (checked) the category and links CHECKs refuse a heat settings write that bypasses the RPC"
      else
        echo "FAIL smoke ${id}: it passed without proving the heat settings CHECKs refuse a write that bypasses the RPC"; STATUS=1
      fi
      if grep -qF "every accepted heat settings write audited -- 2 of 2, the first created with before null and after category 2, the clear updated from category 2 to 1 with no links" $SCRATCH/harness_smoke; then
        echo "  | (checked) every accepted heat settings write, a clear included, leaves a settings.heat_updated audit row with its before and after"
      else
        echo "FAIL smoke ${id}: it passed without proving every heat settings write is audited with before and after"; STATUS=1
      fi
      if grep -qF "an admin reads their own organisation's heat settings and not the other organisation's (1 of 2 rows visible)" $SCRATCH/harness_smoke; then
        echo "  | (checked) an admin reads only their own organisation's heat settings"
      else
        echo "FAIL smoke ${id}: it passed without proving heat settings reads are scoped to the admin's organisation"; STATUS=1
      fi
    fi
    # **Admin only (20261104010000; plan docs/changes/2026-10-27-admin-only.md).** Three
    # claims, each with a plant in prove.sh. The smoke RAISEs on each; these fail if its
    # evidence stops printing.
    if [ "$id" = "20261104010000" ]; then
      if grep -qF "as a user: an admin reads and writes; a non-member and another organization's admin are refused with 42501" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an admin reads the coach data, the permits and the roster: a signed-in non-member and another organization's admin read none and are refused each RPC (42501)"
      else
        echo "FAIL smoke ${id}: it passed without proving a non-member and another organization's admin are refused the admin reads"; STATUS=1
      fi
      if grep -qF "posture: roles, dropped functions, policies, pins, the coach key and the reconcile spec are as designed" $SCRATCH/harness_smoke; then
        echo "  | (checked) no role admits a coach: the member and invite role checks lose it, create_org_invite and admin_change_member_role refuse it (22023), and the coach-only functions are gone"
      else
        echo "FAIL smoke ${id}: it passed without proving the coach role is gone from the checks and the RPCs"; STATUS=1
      fi
      if grep -qF "coach import: one email in two organizations imported as two coaches; 2 of 4 child ids linked in file order, the unknown one and another organization's reported, nothing written for them" $SCRATCH/harness_smoke; then
        echo "  | (checked) the coach import scopes a coach to its organization, links only this organization's players named by registration id, in file order, and reports the ids that match none"
      else
        echo "FAIL smoke ${id}: it passed without proving the coach import scopes by organization and links the named children"; STATUS=1
      fi
    fi
    # **Practice preference rules (20261112010000; plan docs/changes/2026-10-26-coach-preference-rules.md,
    # "Revised 2026-10-27"; Phase D C1).** Seven claims, each with a plant in prove.sh. The smoke RAISES on
    # each; these fail if its evidence stops printing.
    if [ "$id" = "20261112010000" ]; then
      if grep -qF "as a user: an admin writes rules; a signed-in non-member and another organization's admin are refused each of the 6 RPCs (42501), 12 of 12, and no row changed" $SCRATCH/harness_smoke; then
        echo "  | (checked) only an admin writes a practice preference rule or applies a preference file: a signed-in non-member and another organization's admin are refused each of the six RPCs"
      else
        echo "FAIL smoke ${id}: it passed without proving a non-member and another organization's admin are refused each rule RPC"; STATUS=1
      fi
      if grep -qF "musts: a must nobody accepted is refused by the table (23514); Accept all refused a count that was not the confirmation's (22023, nothing accepted) and, with the right count, accepted exactly the file's 2 pending musts" $SCRATCH/harness_smoke; then
        echo "  | (checked) a must is a rule an admin accepted: the table refuses a must nobody accepted, and Accept all refuses a count that is not the confirmation's"
      else
        echo "FAIL smoke ${id}: it passed without proving Accept all checks the confirmation's count"; STATUS=1
      fi
      if grep -qF "rules: 9 of 9 malformed writes refused (an empty set, a duplicate, a weekday outside SUN..SAT, minutes 1440 and -1, another organization's venue, no condition, values with keep-current, a coach who does not coach the team)" $SCRATCH/harness_smoke; then
        echo "  | (checked) the database refuses a rule with an empty or duplicate set, a weekday or minute out of range, another organization's venue, no condition, values with keep-current, or a coach who does not coach the team"
      else
        echo "FAIL smoke ${id}: it passed without proving the malformed rules are refused"; STATUS=1
      fi
      if grep -qF "every rule write audited -- 8 of 8 (4 added, 1 Accept all, 1 edited, 1 decided, 1 removed), each naming its row; a refused write left none" $SCRATCH/harness_smoke; then
        echo "  | (checked) every rule write leaves its audit row, 8 of 8, each naming the rule it wrote"
      else
        echo "FAIL smoke ${id}: it passed without proving every rule write is audited"; STATUS=1
      fi
      if grep -qF "preference import: a blank team for a two-team coach made 2 rules; the unknown coach and the unknown team were listed (and the email is not on the job), nothing was created; 2 musts are pending" $SCRATCH/harness_smoke; then
        echo "  | (checked) a preference file makes one rule per row and team (a blank team for a coach of two teams makes two), lists an unknown coach or team and creates neither, and keeps a coach's email off the job"
      else
        echo "FAIL smoke ${id}: it passed without proving the import's per-team rules and unknown rows"; STATUS=1
      fi
      if grep -qF "re-import: replaced the imported rule of the one team it named (1), left the admin rule and the imported rule of the team it did not name" $SCRATCH/harness_smoke; then
        echo "  | (checked) a re-import replaces the imported rules of the teams the file names and leaves admin rules and other teams alone"
      else
        echo "FAIL smoke ${id}: it passed without proving a re-import replaces only imported rules"; STATUS=1
      fi
      if grep -qF "season: a preference import into a completed season was refused (22023 season_completed)" $SCRATCH/harness_smoke; then
        echo "  | (checked) a preference file is refused for a completed season"
      else
        echo "FAIL smoke ${id}: it passed without proving a completed season takes no preference import"; STATUS=1
      fi
    fi
    # **Editing a pending must leaves it pending (20261116010000; plan docs/changes/2026-11-02-preference-followups.md,
    # item 1).** Two claims, each with a plant in prove.sh. The smoke RAISES on each; these fail if its evidence stops
    # printing. (The refusals of the replaced body, 3 of 3, RAISE in the same smoke and print as a NOTICE above; the
    # earlier smoke of the rules covers the same refusals at head, so they carry no plant of their own here.)
    if [ "$id" = "20261116010000" ]; then
      if grep -qF "pending stays pending: a requested must saved at prefer, and again with the level left out, kept must_decision pending, level prefer, requested_level must and no decided_by or decided_at while its days, priority and window were replaced; 2 of 2 edit audit rows say pending before and after; Keep as prefer then decided it" $SCRATCH/harness_smoke; then
        echo "  | (checked) a requested must that is still pending stays pending when it is saved at prefer: it is not decided, nobody is stamped as deciding it, and the audit says pending before and after"
      else
        echo "FAIL smoke ${id}: it passed without proving an edit leaves a pending must pending"; STATUS=1
      fi
      if grep -qF "explicit decisions: a pending must saved at must was accepted and stamped by the admin; an accepted must saved at prefer was kept as prefer and re-stamped; a rule kept as prefer saved at prefer stayed kept; a rule nobody asked a must of has no decision at prefer and is accepted at must" $SCRATCH/harness_smoke; then
        echo "  | (checked) an edit still decides where the admin changed the level: a pending must saved at must is accepted, an accepted must saved at prefer is kept as prefer, and a rule kept as prefer or never asked as a must is given no new decision"
      else
        echo "FAIL smoke ${id}: it passed without proving an edit that changes the level still decides"; STATUS=1
      fi
    fi
    # **8.6 3b PR 11d-2: enacting a blackout recommendation (plan §5, B8-B11,
    # and the Q10 retirement lock).** One claim per plant in prove.sh. The
    # smoke RAISEs on each; these fail if its evidence stops. (The FOR SHARE
    # premise, the TIME TBD blackout enact, the idempotent repeat, the edit
    # after commit and the grant posture RAISE in the same smoke and print as
    # NOTICEs above; they carry no plant, so they are not claims.)
    if [ "$id" = "20261007000000" ]; then
      if grep -qF "blackout commit gate: an unsaved blackout, each of its 7 stored columns changed, a record claiming another stored row, surface_ids other than its ground, a window outside its dates and a series on other ground were each refused 22023, 12 of 12; 0 rows, 0 exceptions and 0 audit rows changed" $SCRATCH/harness_smoke; then
        echo "  | (checked) only a saved blackout, exactly as saved, is enacted, on its own ground and dates: an unsaved blackout, any stored column changed, another stored claim, other surface_ids, a window outside it or a series off its ground is refused, and writes nothing"
      else
        echo "FAIL smoke ${id}: it passed without proving the blackout commit gate reads the stored field_blackouts row"; STATUS=1
      fi
      if grep -qF "one exception on S: an unlock of S, S re-sent changed, a new row, two exceptions, and one exception of another window, cause, slot or kind were each refused 22023, 8 of 8, and rolled back; 0 rows, 0 exceptions and 0 audit rows changed" $SCRATCH/harness_smoke; then
        echo "  | (checked) a blackout enact that unlocks S, changes any row, creates a row, or records anything but the one declared exception on S is refused (22023) and rolled back"
      else
        echo "FAIL smoke ${id}: it passed without proving a blackout enact writes only its one declared exception"; STATUS=1
      fi
      if grep -qF "blackout audit atomicity: with its practice.recommendation_enacted insert failing, the blackout enact itself failed 23503 at its audit row, and 0 exceptions were written" $SCRATCH/harness_smoke; then
        echo "  | (checked) the blackout enact audit row is written in the enact's own transaction: an audit failure fails the enact and its exception"
      else
        echo "FAIL smoke ${id}: it passed without proving the blackout enact audit is atomic with its exception"; STATUS=1
      fi
      if grep -qF "blackout only S: of 3 pre-enact rows all 3, S included, are unchanged in team, slot, range, source and assigned_via; 0 new rows; exactly 1 exception, on S, relocated to the Thursday slot over [2026-10-20,2026-10-26], cause blackout" $SCRATCH/harness_smoke; then
        echo "  | (checked) a blackout enact writes exactly one exception, on its series, over its window, and changes no row, its own included"
      else
        echo "FAIL smoke ${id}: it passed without proving a blackout enact changes no row and writes one exception"; STATUS=1
      fi
      if grep -qF "blackout enact audit: 1 practice.recommendation_enacted row on S by the admin, its 19 keys, cause.stored as the gate read it, result_fingerprint equal to the writer's; 0 practice.unlock_accepted rows" $SCRATCH/harness_smoke; then
        echo "  | (checked) a blackout enact leaves one practice.recommendation_enacted row on its series, with cause.stored as the gate read it, and no unlock audit"
      else
        echo "FAIL smoke ${id}: it passed without proving the blackout enact audit row carries what the gate read"; STATUS=1
      fi
      if grep -qF "blackout race: while a blackout enact was open, a second session's admin_update_field_blackout of its blackout timed out 55P03 on the FOR SHARE lock; the same session locked an unheld row at once" $SCRATCH/harness_smoke; then
        echo "  | (checked) a blackout edit from a second session waits for an open blackout enact: the enact holds its blackout row FOR SHARE until it commits"
      else
        echo "FAIL smoke ${id}: it passed without proving a blackout edit waits for an open blackout enact"; STATUS=1
      fi
      if grep -qF "retirement race: while a retirement enact was open, a second session's FOR NO KEY UPDATE NOWAIT of the retired field was refused 55P03 by the FOR SHARE lock; the same lock on an unheld field was granted at once" $SCRATCH/harness_smoke; then
        echo "  | (checked) a write of the retired field from a second session waits for an open retirement enact: the enact holds its field row FOR SHARE until it commits"
      else
        echo "FAIL smoke ${id}: it passed without proving a retired field write waits for an open retirement enact"; STATUS=1
      fi
    fi
    # **The production RLS drift replay** is the only evidence that the
    # reconcile fixes production rather than a repo chain where it has nothing
    # to do, so each half of it is a claim. The smoke RAISEs on any failed
    # assertion; these fail if the evidence lines ever stop printing.
    if [ "$id" = "20260928000000" ]; then
      if grep -q 'reconciled over the production drift: broad ALL policy gone from all 10 tables' $SCRATCH/harness_smoke &&
         grep -qF "after reconcile: direct inserts into teams, fields and practice_slots refused by RLS for org A's admin, who could write teams and fields under the drift, and for an outsider; update and delete reached 0 rows" $SCRATCH/harness_smoke; then
        echo "  | (checked) replaying the production drift, the reconcile left no broad ALL policy and an admin who could write teams and fields under the drift could write neither afterwards, nor could an outsider"
      else
        echo "FAIL smoke ${id}: it passed without proving the broad policy gone and member writes refused over the production drift"
        STATUS=1
      fi
      if grep -q '8 read policies restored' $SCRATCH/harness_smoke &&
         grep -qF "after reconcile: org A's admin reads 1 of 1 own-org team and 1 of 1 own-org practice slot, and 0 of org B" $SCRATCH/harness_smoke; then
        echo "  | (checked) replaying the production drift, the reconcile restored the missing read policies and an admin read teams and practice_slots in their own org only, an outsider none"
      else
        echo "FAIL smoke ${id}: it passed without proving the read policies restored and member reads scoped over the production drift"
        STATUS=1
      fi
      if grep -qF 'a member-writable table nobody listed each abort the reconcile' $SCRATCH/harness_smoke; then
        echo "  | (checked) the reconcile's own end-state check refuses a member-writable policy on a table nobody listed"
      else
        echo "FAIL smoke ${id}: it passed without proving the end-state check covers tables nobody listed"
        STATUS=1
      fi
      if grep -qF 'satisfiable by none; a planted any-signed-in-user write policy is flagged' $SCRATCH/harness_smoke; then
        echo "  | (checked) every write policy in public, evaluated as a signed-in outsider on an org A row, is unsatisfiable -- direct-column gates only, a gate through a parent row is not reached"
      else
        echo "FAIL smoke ${id}: it passed without proving the semantic census of every write policy in public"
        STATUS=1
      fi
      if grep -qF 'scheduler_runs: an outsider reads none of org A or org B and cannot insert or update; an admin session inserts and updates' $SCRATCH/harness_smoke; then
        echo "  | (checked) scheduler_runs is closed to an outsider's writes and reads, and an admin session still writes it"
      else
        echo "FAIL smoke ${id}: it passed without proving scheduler_runs closed to members and open to admins"
        STATUS=1
      fi
    fi
  elif [ -n "$needle" ] && grep -qF "$needle" $SCRATCH/harness_smoke &&
       grep -qF "$ctx" $SCRATCH/harness_smoke; then
    echo "PASS smoke ${id} (refused, as recorded)"
    v_ran=$((v_ran + 1))
    echo "  | (refused) it raised its documented refusal: ${needle}"
  elif [ -n "$needle" ]; then
    echo "FAIL smoke ${id}: it failed, but not with its documented refusal (\"${needle}\") raised by ${ctx}...)"
    dump 15 $SCRATCH/harness_smoke; STATUS=1
  else
    echo "FAIL smoke ${id}"; dump 15 $SCRATCH/harness_smoke; STATUS=1
  fi

  [ "$seeded" -eq 1 ] && { smoke_unplant "$id" >$SCRATCH/harness_smoke_seed 2>&1 || {
    echo "FAIL smoke ${id}: the planted estate could not be removed, so later stages would inherit it"
    dump 10 $SCRATCH/harness_smoke_seed; STATUS=1; }; }
done

# --- executed is not asserted, and the split is stated ----------------------
#
# **"33 of 33 executed" is a true sentence that would read as a stronger one
# than it is.** Twenty-one of the thirty-three smokes contain no
# `RAISE EXCEPTION` at all: they are reporting SELECTs with `-- Expected: 1
# row` in a comment, and they print PASS whatever the catalogue says.
# `docs/sql/20260613000005_smoke.sql` is the sharpest case -- this run repaired
# the 42702 that stopped it executing at all, and it still cannot go red if
# `admin_create_registration_form` loses `p_waiver_text`. Rewriting twenty-one
# smokes is not this change; printing the figure so nobody reads the total as
# a guarantee is, and the floor stops the gated count being quietly reduced.
v_gated=0
for smoke in "$SMOKE_DIR"/*_smoke.sql; do
  b="$(basename "$smoke")"; id="${b%%_smoke.sql}"
  if grep -qiE 'raise[[:space:]]+exception' "$smoke" || [ -n "$(smoke_refusal_needle "$id")" ]; then
    v_gated=$((v_gated + 1))
  fi
done
echo "  | (coverage) ${v_gated} of ${v_smokes} smoke(s) can go red at all (a RAISE, or a required refusal); the rest are reporting SELECTs"
if [ "$v_gated" -lt 14 ]; then
  echo "FAIL: only ${v_gated} smoke(s) carry an assertion, down from the 14 this harness was left with"
  STATUS=1
fi

# Meta-assertions on the loop itself. A glob that matched nothing would print
# no FAIL and the stage would read as clean, which is the whole class of
# defect this rewrite is about; and a run that executed fewer smokes than it
# found has skipped some silently, which is the old bug in a new hat.
if [ "$v_smokes" -lt 30 ]; then
  echo "FAIL: only ${v_smokes} smoke(s) found under docs/sql/ -- the glob is wrong"
  STATUS=1
fi
# Its own `if`, and NOT suppressed when something above already failed: a
# per-smoke FAIL and a shortfall in the total are different facts, and the
# reassuring "32 of 33" the else branch would otherwise print over a red run
# is the shape this whole rewrite is about.
if [ "$v_ran" -ne "$v_smokes" ]; then
  echo "FAIL: ${v_smokes} smoke(s) found under docs/sql/ and only ${v_ran} executed cleanly"
  STATUS=1
else
  echo "  | (coverage) ${v_ran} of ${v_smokes} smoke(s) under docs/sql/ executed"
fi

echo "=== shared scenario table, against Postgres ==="
#
# `tests/fixtures/fieldLifecycleScenarios.json` states what the lifecycle and
# blackout RPCs must do; `tests/fieldLifecycleScenarios.test.js` runs it against
# the mock and this runs the same table against a real database. Round 2's
# fixes to admin_retire_field and admin_unretire_field landed in the SQL and
# never reached the mock, and no check existed that would notice -- behaviour
# cannot be shared across PL/pgSQL and JavaScript, but the EXPECTED OUTCOME can.
# **A failed generation must not fall through to a green run.** The `|| { ...
# STATUS=1; }` set the status and then carried on, so psql ran the truncated,
# empty file that the failed redirect had left behind, found nothing to object
# to, and the harness printed "PASS scenario table" over a script that had
# executed nothing. The generator itself refuses to emit for an empty table --
# that guard was fine and this path went round it.
rm -f $SCRATCH/harness_scenarios.sql
if ! python3 "$REPO/scripts/dbharness/scenarios.py" > $SCRATCH/harness_scenarios.sql 2>$SCRATCH/harness_scen_gen; then
  echo "FAIL generating the scenario script"; dump 10 $SCRATCH/harness_scen_gen; STATUS=1
elif [ ! -s $SCRATCH/harness_scenarios.sql ]; then
  echo "FAIL the scenario generator produced an empty script"; STATUS=1
elif psql_file $SCRATCH/harness_scenarios.sql >$SCRATCH/harness_scen_out 2>&1; then
  echo "PASS scenario table"
  # The NOTICE carries `v_ran` of the table size, so a run that executed
  # nothing is visible here rather than hiding behind the word PASS.
  if ! grep -qE 'NOTICE:.*scenarios executed against Postgres' $SCRATCH/harness_scen_out; then
    echo "FAIL scenario table ran without reporting how many scenarios it executed"; STATUS=1
  fi
  grep -E '^(psql:[^ ]+ )?NOTICE:' $SCRATCH/harness_scen_out | sed -E 's/^psql:[^ ]+ //; s/^/  | /' || true
else
  echo "FAIL scenario table"; dump 15 $SCRATCH/harness_scen_out; STATUS=1
fi

# ---------------------------------------------------------------------------
# The sample-seed opt-in nobody was turning on
# ---------------------------------------------------------------------------
#
# `20251208000001_seed_data.sql` returns at its fourth statement unless
# `squadlogic.seed_sample_data` is `on`, which its own header documents as the
# way to use it. Nothing ever set it -- not this harness, not pgTAP, not CI --
# so everything below that guard was unexecuted code that still applied
# cleanly, because PL/pgSQL prepares a statement the first time it RUNS it.
#
# That is not hypothetical. A column added to the INSERT referenced
# `season_settings.timezone`, which `20251214000002` does not add until six
# days later in migration order, and the whole set applied green through the
# harness and pgTAP anyway. Turning the flag on would have aborted the chain
# with `42703`. An opt-in nothing exercises is not a safe default; it is an
# untested path with a documented invitation to use it.
#
# **Two builds, and the first one is what makes the second mean anything.**
# With the flag unset the seed must insert nothing; with it on it must insert
# the sample season. A count that always returned 0 would pass the first and
# fail the second; one that always returned 1 fails the first. Neither can pass
# both unless the guard really works both ways.
#
# Truncated at the seed migration rather than built to head: later migrations
# reshape `season_settings`, so a count taken at head would be measuring their
# behaviour and not the seed's.
seed_opt_in_build() { # on|off  [full]
  local setting="$1" scope="${2:-truncated}" applied=0 reached=0 m
  fresh_db || return 1
  if [ "$setting" = "on" ]; then
    if ! as_pg "psql -v ON_ERROR_STOP=1 -h $RUN_DIR/sock -U postgres -q -c \"ALTER DATABASE $DB SET squadlogic.seed_sample_data = 'on'\"" \
         >$SCRATCH/harness_seedguc 2>&1; then
      echo "FAIL setting squadlogic.seed_sample_data=on"; dump 10 $SCRATCH/harness_seedguc; return 1
    fi
  fi
  for m in "$REPO"/supabase/migrations/*.sql; do
    if ! psql_file "$m" >$SCRATCH/harness_seedopt 2>&1; then
      echo "FAIL applying $(basename "$m") with squadlogic.seed_sample_data=${setting}"
      dump 20 $SCRATCH/harness_seedopt
      return 1
    fi
    applied=$((applied + 1))
    if [[ "$(basename "$m")" == 20251208000001* ]]; then
      reached=1
      [ "$scope" = "truncated" ] && break
    fi
  done
  # Meta-assertion: a glob that matched nothing, or a renamed seed migration,
  # would build a database the counts below then pass against for the wrong
  # reason -- the empty-database shape `apply_all` already guards.
  if [ "$reached" -ne 1 ]; then
    echo "FAIL: no 20251208000001* in the migration set, so the seed opt-in was never reached (applied ${applied})"
    return 1
  fi
  # Its twin for the full build: `apply_all` refuses a set of under 100, and a
  # loop that stopped early here would report a clean full run having built a
  # fraction of the schema.
  if [ "$scope" = "full" ] && [ "$applied" -lt 100 ]; then
    echo "FAIL: the seeded full build applied only ${applied} migrations"
    return 1
  fi
  return 0
}

seed_sample_count() {
  psql_cmd "SELECT count(*) FROM public.season_settings WHERE season_label = 'Fall Recreation'" \
    2>/dev/null || echo "QUERY-FAILED"
}

echo "=== the documented sample-seed opt-in (squadlogic.seed_sample_data) ==="
if ! seed_opt_in_build off; then
  echo "FAIL building the sample-seed control (flag unset)"; STATUS=1
else
  v_seed_off="$(seed_sample_count)"
  if [ "$v_seed_off" != "0" ]; then
    echo "FAIL the seed inserted with squadlogic.seed_sample_data unset: ${v_seed_off} sample season(s). The guard is the only thing keeping this migration inert by default."
    STATUS=1
  else
    # **`(unplantable)` rather than `(checked)`, and the demotion is measured.**
    #
    # `prove.sh`'s census requires one plant per `(checked)` line, and no
    # mutation this harness can place makes THIS one go red. Every defect that
    # would falsify it -- a guard that stops firing, a guard reading a setting
    # nothing sets -- lets the seed insert on the FLAG-UNSET build, and those
    # rows abort `20260310000002_unified_rls_schema` back in the "applying
    # migration set" stage, three stages before this check runs. The harness
    # exits there. Executed, not reasoned about: with the guard replaced by
    # `if false then` the whole transcript is `FAIL applying
    # 20260310000002_unified_rls_schema.sql / HARNESS FAILED`.
    #
    # Nor can the row arrive from anywhere else. The only writers this
    # truncated build reaches are migrations at or before 20251208000001;
    # every row one of them leaves is still there when 20260331000000 refuses
    # to replay over a non-empty `season_settings` (it is on that migration's
    # thirty-table emptiness list); and no migration in between deletes one.
    #
    # So the guard IS enforced -- by the migration build, loudly, in a stage
    # nobody can miss -- and this line reports it rather than claiming a check
    # of its own that nothing could ever falsify. Declared is not enforced;
    # neither is enforced-elsewhere the same as checked here, and the word is
    # what says which. Its twin below is plantable and keeps `(checked)`.
    echo "  | (unplantable) with the flag unset the seed migration inserts nothing -- enforced by the migration build, which aborts if it ever stops being true"
  fi

  if ! seed_opt_in_build on; then
    echo "FAIL applying the migration set with squadlogic.seed_sample_data=on -- the documented opt-in does not work"
    STATUS=1
  else
    v_seed_on="$(seed_sample_count)"
    if [ "$v_seed_on" != "1" ]; then
      echo "FAIL with squadlogic.seed_sample_data=on the seed left ${v_seed_on} 'Fall Recreation' season(s), wanted 1"
      STATUS=1
    else
      echo "  | (checked) with the flag on the seed migration applies and inserts its sample season"
    fi
  fi

  # **And the whole chain, seeded -- which does NOT apply, and that is the
  # finding rather than an omission.**
  #
  # The two builds above stop at the seed, so between them they prove the
  # guard works and that the seed's own statements apply. They do not prove
  # the chain survives the rows. Running it does, and it does not: the sample
  # season predates multi-tenancy entirely -- 31 INSERTs, not one of them
  # naming `organization_id` -- so `20260310000002_unified_rls_schema` aborts
  # with `column "organization_id" of relation "divisions" contains null
  # values` the moment it tries to make the column NOT NULL.
  #
  # That is a pre-existing defect in the documented opt-in, not something this
  # PR introduced.
  #
  # **The repair is NOT "thread an organization through the seed", and that
  # was measured rather than assumed.** Backfilling `organization_id` onto the
  # seeded rows carries the chain exactly one migration further, to
  # `20260331000000_definitive_schema`, which DROPs and recreates every table
  # and refuses outright -- `Refusing definitive schema replay reset because
  # public.organizations contains data` -- if any of thirty listed tables holds
  # a row. `season_settings` is on that list, so ANY data inserted at
  # 20251208000001 aborts the chain at 20260331000000 whatever columns it
  # names. The seed migration is not missing a column; it is inserting rows
  # before a barrier that requires emptiness, and no edit to its INSERTs can
  # fix that. The two candidate repairs are to drop the seed from the chain
  # (it is inert by construction) or to re-issue it as a new migration after
  # the barrier.
  #
  # `supabase/seed.sql` is the same script without the guard and is NOT in the
  # chain -- it runs against the finished schema, so the barrier never applies
  # to it and threading an organization through really is its repair. It has
  # further drift of its own: run against a head build it fails on its first
  # statement, `on conflict (season_label, season_year)`, a unique constraint
  # the current `season_settings` no longer has, and seven of its thirteen
  # ON CONFLICT targets are likewise gone. The two copies need different
  # repairs and no longer move together.
  #
  # **So the failure is PINNED rather than tolerated.** This stage fails if the
  # build starts succeeding (good news -- promote it to a plain "must apply"
  # and delete this paragraph) and fails if it breaks anywhere ELSE (the pin
  # has gone stale and is no longer describing what it claims). The one thing
  # it will not do is print a reassuring PASS over an opt-in that aborts, which
  # is what leaving the third build out would have done.
  if seed_opt_in_build on full >$SCRATCH/harness_seedfull 2>&1; then
    echo "FAIL the seeded full build now SUCCEEDS. This is good news and a stale pin: the sample seed has been given organization_id, so replace this branch with a plain 'must apply' assertion."
    STATUS=1
  elif grep -q 'FAIL applying 20260310000002_unified_rls_schema.sql' $SCRATCH/harness_seedfull &&
       grep -q 'organization_id' $SCRATCH/harness_seedfull; then
    echo "  | (known gap, pinned) the seeded full build still aborts at 20260310000002: the 2024 sample seed predates multi-tenancy and names no organization_id. Backfilling one only moves the abort to 20260331000000, which refuses to replay over any data at all -- see the comment above."
  else
    echo "FAIL the seeded full build failed somewhere other than the known 20260310000002 organization_id gap"
    dump 25 $SCRATCH/harness_seedfull
    STATUS=1
  fi
fi

echo "=== reverts (each applied on a database built up to its own migration) ==="
#
# **This stage keeps a list, which needs saying now that the smoke stage above
# does not.** The list used to be called `NEW_MIGRATIONS` and scoped BOTH
# stages, which is how a smoke came to be skipped by omission. Reverts are
# genuinely different: each one below is checked against a bespoke planted
# estate written for that migration, on a fresh database migrated up to the
# revert's own forward migration. A revert with no plant reports zeroes and
# proves only that the code parses -- the failure every seed in this loop
# exists to prevent. So the list names the reverts that have that scaffolding,
# it is checked below to name only real ones, and the coverage question --
# does every smoke-era migration HAVE a revert -- is asserted rather than left
# to whoever remembered.
REVERT_CHECKS=(20260906000000 20260906000100 20260907000000 20260908000000 20260909000000 20260910000000 20260911000000 20260912000000 20260913000000 20260917000000 20260920000000 20260923000000 20260924000000 20260927000000 20260928000000 20260929000000 20260930000000 20261001000000 20261002000000 20261003000000 20261004000000 20261005000000 20261006000000 20261007000000 20261014000000 20261017000000 20261018030000 20261018050000 20261018060000 20261018070000 20261019010000 20261020010000 20261020020000 20261020030000 20261020040000 20261021010000 20261021020000 20261021030000 20261021040000 20261022010000 20261022020000 20261022030000 20261023010000 20261024010000 20261025010000 20261026010000 20261028010000 20261029010000 20261029020000 20261030010000 20261031010000 20261101010000 20261101020000 20261102010000 20261103020000 20261104010000 20261104020000 20261105010000 20261106010000 20261108010000 20261108020000 20261110010000 20261111010000 20261112010000 20261113010000 20261114010000 20261115010000 20261116010000 20261117010000 20261118010000 20261119010000 20261120010000 20261121010000 20261122010000 20261123010000 20261124010000 20261125010000 20261126010000 20261127010000)
REVERT_CHECKS+=(20261129010000)
REVERT_CHECKS+=(20261130010000)
REVERT_CHECKS+=(20261201010000)
REVERT_CHECKS+=(20261202010000)
REVERT_CHECKS+=(20261203010000 20261204010000)
REVERT_CHECKS+=(20261205010000 20261205120000 20261205130000 20261205140000 20261205150000 20261205160000 20261205170000 20261205180000 20261205190000 20261206010000 20261206020000 20261206030000)
REVERT_CHECKS+=(20261207010000 20261207020000 20261207030000 20261207040000 20261207050000 20261207060000 20261207070000)
REVERT_CHECKS+=(20261207080000 20261207090000)
REVERT_CHECKS+=(20261207100000 20261207110000)
REVERT_CHECKS+=(20261207120000)
REVERT_CHECKS+=(20261207130000)
REVERT_CHECKS+=(20261207140000)
REVERT_CHECKS+=(20261207150000)
REVERT_CHECKS+=(20261207160000)
REVERT_CHECKS+=(20261207170000 20261207180000 20261207190000)
REVERT_CHECKS+=(20261207200000)
REVERT_CHECKS+=(20261207210000)
REVERT_CHECKS+=(20261207220000 20261207230000)

# Every migration that must carry a smoke must carry a revert too, and the
# reverts named for execution must exist. The first is the coverage the old
# list could not state; the second stops a rename leaving an entry pointing at
# nothing, which would skip its stage in silence.
# The reverts that exist but are NOT applied here. This list is what stops
# `REVERT_CHECKS` reproducing the smoke stage's defect one column along:
# every smoke-era migration's revert must be in ONE of the two lists, so a new
# migration's revert cannot be skipped by omission -- only by being typed in
# here, with the plant it is still owed.
REVERT_DEBT=(
  20260530000000 20260530000100 20260602000000 20260603000000 20260603120000
  20260610000000 20260611000000 20260611000100 20260611000200 20260611000300
  20260611000400 20260613000000 20260613000001 20260613000002 20260613000003
  20260613000004 20260613000005 20260613000006 20260614000000
  20260726000000 20260726000100 20260726000200 20260726000300
)

v_rev_era=0 v_norevert=() v_unlisted=()
for m in "$MIGRATION_DIR"/*.sql; do
  b="$(basename "$m")"; id="${b%%_*}"
  [ "$id" \< "$SMOKE_ERA_BASELINE" ] && continue
  in_list "$id" "${SMOKE_DEBT[@]}" && continue
  v_rev_era=$((v_rev_era + 1))
  if [ ! -r "$SMOKE_DIR/${id}_revert.sql" ]; then
    v_norevert+=("$b")
    continue
  fi
  in_list "$id" "${REVERT_CHECKS[@]}" && continue
  in_list "$id" "${REVERT_DEBT[@]}" && continue
  v_unlisted+=("$b")
done
# Meta-assertion, the twin of the smoke stage's: a baseline naming no
# migration, or a glob that matched nothing, leaves every array below empty
# and this stage reports health having examined nothing.
if [ "$v_rev_era" -lt 30 ]; then
  echo "FAIL: the revert coverage check examined only ${v_rev_era} migration(s); the baseline or the migration glob is wrong"
  STATUS=1
fi
if [ "${#v_norevert[@]}" -ne 0 ]; then
  echo "FAIL: ${#v_norevert[@]} migration(s) at or after ${SMOKE_ERA_BASELINE} have no docs/sql/<id>_revert.sql:"
  printf '    %s\n' "${v_norevert[@]}"
  STATUS=1
fi
if [ "${#v_unlisted[@]}" -ne 0 ]; then
  echo "FAIL: ${#v_unlisted[@]} revert(s) are in neither REVERT_CHECKS nor REVERT_DEBT, so nothing applies them and nothing records that:"
  printf '    %s\n' "${v_unlisted[@]}"
  echo "    Add the id to REVERT_CHECKS with the estate its checks need planted, or to REVERT_DEBT."
  STATUS=1
fi
if [ "${#v_norevert[@]}" -eq 0 ] && [ "${#v_unlisted[@]}" -eq 0 ] && [ "$v_rev_era" -ge 30 ]; then
  echo "  | (coverage) ${v_rev_era} smoke-era migration(s) all carry a revert; ${#REVERT_CHECKS[@]} applied here, ${#REVERT_DEBT[@]} recorded as debt"
fi
# A list entry that names nothing is the unread field this project keeps
# finding, in both directions.
for id in "${REVERT_CHECKS[@]}"; do
  [ -r "$SMOKE_DIR/${id}_revert.sql" ] ||
    { echo "FAIL: REVERT_CHECKS names ${id}, which has no docs/sql/${id}_revert.sql"; STATUS=1; }
done
for id in "${REVERT_DEBT[@]}"; do
  if [ ! -r "$SMOKE_DIR/${id}_revert.sql" ]; then
    echo "FAIL: REVERT_DEBT names ${id}, which has no docs/sql/${id}_revert.sql"
    STATUS=1
  elif in_list "$id" "${REVERT_CHECKS[@]}"; then
    echo "FAIL: ${id} is in both REVERT_CHECKS and REVERT_DEBT -- it is applied here, so remove the debt entry"
    STATUS=1
  fi
done
if [ "${#REVERT_CHECKS[@]}" -lt 10 ]; then
  echo "FAIL: REVERT_CHECKS has shrunk to ${#REVERT_CHECKS[@]} entries"
  STATUS=1
fi
#
# A revert is only meaningful directly after its forward migration. Applying
# every revert to a fully-migrated database, as the first draft did, fails on
# ordering that says nothing about the revert -- 20260610's revert cannot drop a
# column a later migration built a view on. So each revert is checked on a fresh
# database migrated up to and including its own forward migration.
for id in "${REVERT_CHECKS[@]}"; do
  if ! fresh_db; then echo "FAIL building a fresh database for ${id}"; STATUS=1; continue; fi
  if ! apply_all "$id"; then echo "FAIL building up to ${id}"; STATUS=1; continue; fi

  if [[ "$id" =~ ^(20261203010000|20261204010000|20261207020000|20261207050000|20261207060000)$ ]]; then
    # An ordinary successful reversal would prove nothing about the promise to
    # preserve a league's history. Seed the protected row in the same transaction
    # as the exact revert. A refusal rolls the seed back when the session exits.
    org='83000000-0000-4000-8000-000000000001'
    case "$id" in
      20261203010000)
        seed="INSERT INTO public.league_record_versions(organization_id,transaction_id,kind,record_id,current_value) VALUES('$org',pg_current_xact_id(),'team',gen_random_uuid(),'{}');"
        expected='Preserve the recorded league versions' ;;
      20261204010000)
        seed="INSERT INTO public.league_restore_receipts VALUES('$org',gen_random_uuid(),gen_random_uuid(),1,'before',1,'{}');"
        expected='Preserve the confirmed restore receipts' ;;
      20261207020000)
        seed="WITH e AS (INSERT INTO public.evaluation_runs(organization_id,status,scheduler_run_type) VALUES('$org','completed','team') RETURNING id)
          INSERT INTO public.desktop_evaluation_origins SELECT '$org',id,NULL,gen_random_uuid() FROM e;"
        expected='Export the accepted evaluation history before rollback' ;;
      20261207050000)
        seed="WITH p AS (INSERT INTO public.publication_baselines(organization_id,baseline_version,document_version,snapshot_id,label,channel,published_at,published_by,export_columns,export_rows,row_count,digest)
          VALUES('$org',1,1,'test','Schedule','Office','2027-01-01T12:00:00','Committee',jsonb_build_array('Team'),jsonb_build_array(jsonb_build_object('Team','North')),1,'0123456789abcdef') RETURNING id)
          INSERT INTO public.desktop_publication_origins SELECT '$org',id,'{}' FROM p;"
        expected='Export and review the transferred publications before reverting' ;;
      20261207060000)
        seed="WITH r AS (INSERT INTO public.scheduler_runs(organization_id,status,run_type) VALUES('$org','completed','practice') RETURNING id)
          INSERT INTO public.desktop_hosted_run_origins SELECT '$org',id,NULL FROM r;"
        expected='Export the accepted scheduling reports before rollback' ;;
    esac
    {
      echo "BEGIN; INSERT INTO public.organizations(id,name,slug) VALUES('$org','History check','history-check');"
      echo "$seed"
      cat "$REPO/docs/sql/${id}_revert.sql"
    } >"$SCRATCH/history_guard.sql"
    if psql_file "$SCRATCH/history_guard.sql" >"$SCRATCH/history_guard.log" 2>&1 ||
       ! grep -Fq "ERROR:  $expected" "$SCRATCH/history_guard.log"; then
      echo "FAIL revert ${id}: did not preserve the recorded history with its documented refusal"
      dump 5 "$SCRATCH/history_guard.log"; STATUS=1; continue
    fi
    echo "  revert ${id}: refused the protected row; checking the empty reversal below"
  fi

  # **Give the revert something to lose.** 20260906000000's revert now names
  # every future-dated retirement before it drops the column that records them,
  # because dropping it silently leaves a field that reads as permanently open.
  # On a freshly migrated database that loop iterates zero times and prints
  # "nothing to record" -- a pass that proves only that the code parses. So the
  # harness plants a field that IS about to lose its retirement, and then
  # requires the warning to appear. A check that matches zero rows is a loud
  # failure here, not a quiet pass.
  # **The same reasoning for 20260907000000's revert.** It counts the
  # practice_assignments that are about to lose the foreign key protecting
  # their field_id, and on a freshly migrated database there are none -- so the
  # report would print "exposes no existing row" and prove only that the code
  # parses. A row that IS about to be exposed is planted, and the warning is
  # then required. practice_assignments.team_id is NOT NULL and references
  # teams, so the plant needs the season/division/team chain behind it.
  #
  # **Both seeds threw `psql_cmd`'s status away, and a seed that never landed
  # reads exactly like a revert that ignored it.** A column renamed by a later
  # migration, a constraint added, the chain reordered -- any of those left the
  # table empty, and the check below then printed "the revert did not count it"
  # for a revert that had nothing to count. `prove.sh` scores that FAIL as a
  # CAUGHT, so the harness would have been MANUFACTURING evidence for a check
  # that never ran, which is worse than having no check at all. A failed seed
  # now fails the stage in its own words and skips the checks it would have
  # made meaningless.
  if [ "$id" = "20260907000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug)
              VALUES ('33333333-3333-3333-3333-333333333333','Expose Org','expose-org');
              INSERT INTO public.locations (id, organization_id, name)
              VALUES ('44444444-4444-4444-4444-444444444444','33333333-3333-3333-3333-333333333333','Expose Park');
              INSERT INTO public.fields (id, organization_id, location_id, name, active)
              VALUES ('55555555-5555-5555-5555-555555555555','33333333-3333-3333-3333-333333333333','44444444-4444-4444-4444-444444444444','Expose Pitch', true);
              INSERT INTO public.season_settings (id, organization_id, name)
              VALUES ('66666666-6666-6666-6666-666666666666','33333333-3333-3333-3333-333333333333','Expose Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name)
              VALUES ('77777777-7777-7777-7777-777777777777','33333333-3333-3333-3333-333333333333','66666666-6666-6666-6666-666666666666','Expose Division');
              INSERT INTO public.teams (id, organization_id, division_id, name)
              VALUES ('88888888-8888-8888-8888-888888888888','33333333-3333-3333-3333-333333333333','77777777-7777-7777-7777-777777777777','Expose Team');
              INSERT INTO public.practice_assignments (organization_id, team_id, field_id)
              VALUES ('33333333-3333-3333-3333-333333333333','88888888-8888-8888-8888-888888888888','55555555-5555-5555-5555-555555555555');" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the practice_assignment the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **The same reasoning for 20260908000000's revert.** It counts the profiles
  # that already have no field before restoring a body that will make more of
  # them, and on a freshly migrated database there are none -- so it would
  # report zero and prove only that the code parses. A profile that IS in that
  # state, carrying a blackout window, is planted, and the count is then
  # required to be non-zero. `field_blackout_windows.profile_id` is NOT NULL,
  # so the window needs the profile; the profile needs a location name and a
  # field name as TEXT and no field row at all, which is exactly the state the
  # unguarded import produced.
  if [ "$id" = "20260908000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug)
              VALUES ('99999999-9999-9999-9999-999999999999','Orphan Org','orphan-org');
              INSERT INTO public.field_availability_profiles
                (id, organization_id, season_label, field_id, location, field_name, available_from, available_until)
              VALUES ('9a999999-9999-9999-9999-999999999999','99999999-9999-9999-9999-999999999999','Fall 2026',NULL,'Orphan Park','Ghost Pitch','2026-08-01','2026-11-30');
              INSERT INTO public.field_blackout_windows
                (organization_id, profile_id, blackout_from, blackout_until, reason)
              VALUES ('99999999-9999-9999-9999-999999999999','9a999999-9999-9999-9999-999999999999','2026-09-01','2026-09-30','blackout_months');
              INSERT INTO public.import_jobs (id, organization_id, job_type, storage_path, status, total_rows)
              VALUES ('9b999999-9999-9999-9999-999999999999','99999999-9999-9999-9999-999999999999','field_availability','orphan/fa.csv','importing',1);
              INSERT INTO public.staging_import_rows
                (organization_id, import_job_id, import_type, source_row_number, raw_payload, normalized_payload, validation_errors)
              VALUES ('99999999-9999-9999-9999-999999999999','9b999999-9999-9999-9999-999999999999','field_availability',1,'{}','{}',
                      jsonb_build_array(jsonb_build_object('reason','field_unresolved','location','Orphan Park','field_name','Ghost Pitch')));" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the field-less profile the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **The same reasoning for 20260909000000's revert**, and it needs the
  # OPPOSITE seed to 20260908000000's. That revert counts profiles that have
  # ALREADY lost their field; this one counts profiles that are still
  # ATTACHED to one, because those are the rows a future delete will strand
  # once the foreign key goes back to SET NULL. On a freshly migrated database
  # both counts are zero and the warning reads as reassuring.
  #
  # The import job with a `field_rollback.blocked` list is the second seed,
  # for the fourth warning: `blocked` is a key 20260909000000 added to the
  # rollback result and the revert removes, and a count of zero would prove
  # only that the jsonb operator parses.
  #
  # The THIRD seed is a field-less profile, and it is there for the forward
  # migration rather than the revert: 20260909000000 counts the profiles it is
  # LEAVING behind, and on a database built from scratch that branch has never
  # executed -- the same unreached warning LIVE-2's round 1 found in
  # 20260908000000. The re-apply below runs it against real rows.
  #
  # **The cardinalities here are load-bearing and must stay unequal.** This
  # seed used to be one attached profile with one window and one field-less
  # profile with one window, and two mutation plants proved that symmetric.
  # Every count in the migration and its revert -- profiles with field_id
  # IS NULL, profiles with field_id IS NOT NULL, and the windows each set
  # carries -- returned 1 against that seed, so a check counting the WRONG set
  # printed the RIGHT number. `M5 the LEAVING report counts the wrong set` and
  # `R5 revert counts the wrong profiles` both flip exactly that predicate, and
  # both scored NOT CAUGHT: the assertions were reading a figure that could not
  # distinguish the sets it was there to tell apart.
  #
  # So: attached = 1 profile carrying 1 window; field-less = 2 profiles
  # carrying 3 windows. Four figures, no two equal, and each of the two plants
  # now changes one of them. Do not "tidy" the second field-less profile or its
  # two windows away, and do not give the attached profile a second window --
  # any of those restores a coincidence, not a simplification.
  if [ "$id" = "20260909000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug)
              VALUES ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Attached Org','attached-org');
              INSERT INTO public.locations (id, organization_id, name)
              VALUES ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Attached Park');
              INSERT INTO public.fields (id, organization_id, location_id, name, active)
              VALUES ('cccccccc-cccc-cccc-cccc-cccccccccccc','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','Attached Pitch', true);
              INSERT INTO public.field_availability_profiles
                (id, organization_id, season_label, field_id, location, field_name, available_from, available_until)
              VALUES ('dddddddd-dddd-dddd-dddd-dddddddddddd','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Fall 2026','cccccccc-cccc-cccc-cccc-cccccccccccc','Attached Park','Attached Pitch','2026-08-01','2026-11-30');
              INSERT INTO public.field_blackout_windows
                (organization_id, profile_id, blackout_from, blackout_until, reason)
              VALUES ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','dddddddd-dddd-dddd-dddd-dddddddddddd','2026-09-01','2026-09-30','blackout_months');
              INSERT INTO public.field_availability_profiles
                (id, organization_id, season_label, field_id, location, field_name, available_from, available_until)
              VALUES ('daaaaaaa-dddd-dddd-dddd-dddddddddddd','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Fall 2026',NULL,'Attached Park','Vanished Pitch','2026-08-01','2026-11-30');
              INSERT INTO public.field_blackout_windows
                (organization_id, profile_id, blackout_from, blackout_until, reason)
              VALUES ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','daaaaaaa-dddd-dddd-dddd-dddddddddddd','2026-09-01','2026-09-30','blackout_months');
              INSERT INTO public.field_availability_profiles
                (id, organization_id, season_label, field_id, location, field_name, available_from, available_until)
              VALUES ('dbbbbbbb-dddd-dddd-dddd-dddddddddddd','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Fall 2026',NULL,'Attached Park','Second Vanished Pitch','2026-08-01','2026-11-30');
              INSERT INTO public.field_blackout_windows
                (organization_id, profile_id, blackout_from, blackout_until, reason)
              VALUES ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','dbbbbbbb-dddd-dddd-dddd-dddddddddddd','2026-10-01','2026-10-15','blackout_months'),
                     ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','dbbbbbbb-dddd-dddd-dddd-dddddddddddd','2026-11-01','2026-11-15','blackout_months');
              INSERT INTO public.import_jobs (id, organization_id, job_type, storage_path, status, total_rows, warning_summary)
              VALUES ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','fields','attached/fields.csv','completed_with_warnings',1,
                      jsonb_build_object('field_rollback', jsonb_build_object('blocked_records',1,'blocked',jsonb_build_object('total',1,'omitted',0,'by_kind',jsonb_build_object('fields',1),'sample',jsonb_build_array(jsonb_build_object('kind','fields','reason','bookings_exist'))))));" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the attached profile and blocked-carrying job the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **The same reasoning for 20260910000000's revert**, which names three costs
  # and counts all three: the admin-authored windows that go back to losing
  # their id on an edit, the audit rows whose `admin_update_field_blackout`
  # vocabulary stops having a writer, and the frozen import windows that lose
  # their server-side "not yours to edit" answer. On a freshly migrated database
  # all three are zero and the revert reads as costless.
  #
  # **The three cardinalities are deliberately unequal -- 2, 1, 3.** 20260909's
  # seed records why: with every count at 1 a check reading the WRONG set prints
  # the RIGHT number, and two plants proved exactly that. Do not "tidy" the
  # second blackout or the second and third windows away.
  if [ "$id" = "20260910000000" ]; then
    if ! psql_cmd "INSERT INTO auth.users (id, email, raw_user_meta_data)
              VALUES ('f0000000-0000-0000-0000-00000000000f','revert-edit@example.test', jsonb_build_object('password_length', 16));
              INSERT INTO public.organizations (id, name, slug)
              VALUES ('f1111111-1111-1111-1111-111111111111','Edit Org','edit-org');
              INSERT INTO public.locations (id, organization_id, name)
              VALUES ('f2222222-2222-2222-2222-222222222222','f1111111-1111-1111-1111-111111111111','Edit Park');
              INSERT INTO public.fields (id, organization_id, location_id, name)
              VALUES ('f3333333-3333-3333-3333-333333333333','f1111111-1111-1111-1111-111111111111','f2222222-2222-2222-2222-222222222222','Edit Pitch');
              INSERT INTO public.field_blackouts (id, organization_id, field_id, blackout_from, blackout_until, reason)
              VALUES ('f4444444-4444-4444-4444-444444444444','f1111111-1111-1111-1111-111111111111','f3333333-3333-3333-3333-333333333333','2026-09-01','2026-09-02','maintenance'),
                     ('f5555555-5555-5555-5555-555555555555','f1111111-1111-1111-1111-111111111111','f3333333-3333-3333-3333-333333333333','2026-10-01','2026-10-02','weather');
              INSERT INTO public.audit_log (user_id, organization_id, action, resource_type, resource_id, metadata)
              VALUES ('f0000000-0000-0000-0000-00000000000f','f1111111-1111-1111-1111-111111111111','settings.updated','field_blackout','f4444444-4444-4444-4444-444444444444',
                      jsonb_build_object('operation','admin_update_field_blackout','phase','update','before','{}'::jsonb,'after','{}'::jsonb));
              INSERT INTO public.field_availability_profiles
                (id, organization_id, season_label, field_id, location, field_name, available_from, available_until)
              VALUES ('f6666666-6666-6666-6666-666666666666','f1111111-1111-1111-1111-111111111111','Fall 2026','f3333333-3333-3333-3333-333333333333','Edit Park','Edit Pitch','2026-08-01','2026-11-30');
              INSERT INTO public.field_blackout_windows (organization_id, profile_id, blackout_from, blackout_until, reason)
              VALUES ('f1111111-1111-1111-1111-111111111111','f6666666-6666-6666-6666-666666666666','2026-09-01','2026-09-30','blackout_months'),
                     ('f1111111-1111-1111-1111-111111111111','f6666666-6666-6666-6666-666666666666','2026-10-01','2026-10-31','blackout_months'),
                     ('f1111111-1111-1111-1111-111111111111','f6666666-6666-6666-6666-666666666666','2026-11-01','2026-11-30','blackout_months');" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the windows, the edit audit row and the import windows the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **The same reasoning for 20260911000000's revert**, which names five costs
  # and counts three of them: the venues losing a recorded closure, the
  # sub-surfaces losing theirs, and the fields each venue's date was closing by
  # containment. On a freshly migrated database all three are zero and the
  # revert reads as costless.
  #
  # **The three cardinalities are deliberately unequal -- 1, 2, 3.** 20260909's
  # seed records why: with every count at 1 a check reading the WRONG set
  # prints the RIGHT number. One venue retired, THREE fields at it, TWO of
  # those fields carrying a retired sub-surface. A second venue is left
  # unretired so the loop cannot pass by printing every row it sees.
  # Do not "tidy" the third field or the second sub-surface away.
  # **The same reasoning for 20260912000000's revert**, and its seed has to be
  # the OPPOSITE shape to 20260911000000's. That revert counts venues that ARE
  # retired, because their retirements are what the dropped column erases. This
  # one counts venues that are NOT retired and still hold an undated node,
  # because those are the venues that lose a GATE: from the moment the revert
  # runs, retiring one of them with nothing booked commits unconfirmed.
  #
  # On a freshly migrated database there are no venues at all -- and the revert
  # RAISES on that rather than printing reassuring zeroes, so an unseeded run
  # fails loudly here instead of proving only that the code parses. The seed is
  # what lets it run, and the grep below is what makes the figure mean
  # something.
  #
  # **The cardinalities are load-bearing and no two PRINTED figures are equal.**
  # Three venues are planted: one exposed, holding THREE undated nodes (two
  # pitches and a sub-surface); one live but holding only a node that already
  # carries a date, so it is examined and NOT counted as exposed; and one
  # already retired, which the revert's `effective_to IS NULL` loop skips
  # entirely. So the transcript must say examined 2, exposed 1, floor 3
  # -- and a check reading the wrong set cannot print the right number for any
  # of the three. That is the defect the 20260909000000 seed's own comment
  # records two plants finding, which happened because every figure in that
  # seed was 1.
  if [ "$id" = "20260912000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug)
              VALUES ('d1111111-1111-1111-1111-11111111111d','Gate Org','gate-org');
              INSERT INTO public.locations (id, organization_id, name)
              VALUES ('d2222222-2222-2222-2222-22222222222d','d1111111-1111-1111-1111-11111111111d','Gate Exposed Park');
              INSERT INTO public.locations (id, organization_id, name)
              VALUES ('d3333333-3333-3333-3333-33333333333d','d1111111-1111-1111-1111-11111111111d','Gate Closed Children Park');
              INSERT INTO public.locations (id, organization_id, name, effective_to)
              VALUES ('d4444444-4444-4444-4444-44444444444d','d1111111-1111-1111-1111-11111111111d','Gate Already Retired Park', current_date + 30);
              INSERT INTO public.fields (id, organization_id, location_id, name, active)
              VALUES ('d5555555-5555-5555-5555-55555555555d','d1111111-1111-1111-1111-11111111111d','d2222222-2222-2222-2222-22222222222d','Gate Exposed Pitch', true),
                     ('d8888888-8888-8888-8888-88888888888d','d1111111-1111-1111-1111-11111111111d','d2222222-2222-2222-2222-22222222222d','Gate Exposed Pitch Two', true);
              INSERT INTO public.field_subunits (id, organization_id, field_id, label)
              VALUES ('d6666666-6666-6666-6666-66666666666d','d1111111-1111-1111-1111-11111111111d','d5555555-5555-5555-5555-55555555555d','Gate Exposed Pitch North');
              INSERT INTO public.fields (id, organization_id, location_id, name, active, effective_to)
              VALUES ('d7777777-7777-7777-7777-77777777777d','d1111111-1111-1111-1111-11111111111d','d3333333-3333-3333-3333-33333333333d','Gate Dated Pitch', true, current_date + 20);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the venues the revert's exposure count requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  if [ "$id" = "20260911000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug)
              VALUES ('c1111111-1111-1111-1111-11111111111c','Gap B Org','gap-b-org');
              INSERT INTO public.locations (id, organization_id, name, effective_to)
              VALUES ('c2222222-2222-2222-2222-22222222222c','c1111111-1111-1111-1111-11111111111c','Gap B Park', current_date + 30);
              INSERT INTO public.locations (id, organization_id, name)
              VALUES ('c2aaaaaa-2222-2222-2222-22222222222c','c1111111-1111-1111-1111-11111111111c','Gap B Control Park');
              INSERT INTO public.fields (id, organization_id, location_id, name, active)
              VALUES ('c3333333-3333-3333-3333-33333333333c','c1111111-1111-1111-1111-11111111111c','c2222222-2222-2222-2222-22222222222c','Gap B Pitch One', true),
                     ('c4444444-4444-4444-4444-44444444444c','c1111111-1111-1111-1111-11111111111c','c2222222-2222-2222-2222-22222222222c','Gap B Pitch Two', true),
                     ('c5555555-5555-5555-5555-55555555555c','c1111111-1111-1111-1111-11111111111c','c2222222-2222-2222-2222-22222222222c','Gap B Pitch Three', true);
              INSERT INTO public.field_subunits (id, organization_id, field_id, label, effective_to)
              VALUES ('c6666666-6666-6666-6666-66666666666c','c1111111-1111-1111-1111-11111111111c','c3333333-3333-3333-3333-33333333333c','Gap B Pitch One North', current_date + 45),
                     ('c7777777-7777-7777-7777-77777777777c','c1111111-1111-1111-1111-11111111111c','c4444444-4444-4444-4444-44444444444c','Gap B Pitch Two North', current_date + 50);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the venue and sub-surface retirements the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **The same reasoning for 20260920000000's revert.** It DESTROYS the
  # published baselines, and on a freshly migrated database there are none --
  # so it prints "0 baselines; this revert destroys no operator data" and
  # proves only that the file parses. That is the empty-universe pass this
  # harness exists to refuse, on the one revert in the set whose cost is
  # unrecoverable data loss.
  #
  # **The two printed figures are deliberately unequal, 3 and 2**, following
  # 20260909000000's own lesson: with every cardinality at 1 a check reading
  # the wrong set prints the right number. THREE baselines across TWO
  # organisations, split 2 + 1, and a third organisation with none so a count
  # over `organizations` rather than over baselines cannot pass either.
  #
  # Inserted directly rather than through the RPC: `admin_publish_schedule_baseline`
  # gates on `is_org_admin` and `psql_cmd` carries no JWT. The trigger only
  # refuses UPDATE and DELETE, so a plain INSERT as the table owner is the
  # cheapest way to give the revert something real to destroy. The RPC path
  # itself is exercised in docs/sql/20260920000000_smoke.sql.
  # **The same reasoning for 20260923000000's revert.** It drops
  # team_coach_assignments, and the ENDED rows in it are the only record of
  # who coached a team before its current coach -- the columns the restored
  # writers go on writing hold today's state only. On a fresh database there
  # are no rows and the warning prints zeroes. So the harness plants THREE
  # rows across TWO teams, ONE of them ended: unequal figures, split 2 + 1 by
  # team, so a count of rows where teams were meant (or of open rows where
  # ended were meant) prints a different number. Inserted as the table owner
  # because the writer runs only inside the definer RPCs, which gate on a JWT
  # psql_cmd does not carry; the RPC path is exercised in the smoke.
  if [ "$id" = "20260923000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e4444444-4444-4444-4444-44444444444e','Assignment Org','assignment-org');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('e5555555-5555-5555-5555-55555555555e','e4444444-4444-4444-4444-44444444444e','Assignment Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('e6666666-6666-6666-6666-66666666666e','e4444444-4444-4444-4444-44444444444e','e5555555-5555-5555-5555-55555555555e','Assignment Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('e7777777-7777-7777-7777-77777777777e','e4444444-4444-4444-4444-44444444444e','e6666666-6666-6666-6666-66666666666e','Assignment Team X'),
                ('e8888888-8888-8888-8888-88888888888e','e4444444-4444-4444-4444-44444444444e','e6666666-6666-6666-6666-66666666666e','Assignment Team Y');
              INSERT INTO public.team_coach_assignments
                (organization_id, team_id, coach_id, role, effective_from, effective_to, started_via, ended_via)
              VALUES
                ('e4444444-4444-4444-4444-44444444444e','e7777777-7777-7777-7777-77777777777e',gen_random_uuid(),'lead','2026-08-01','2026-08-31','harness','harness'),
                ('e4444444-4444-4444-4444-44444444444e','e7777777-7777-7777-7777-77777777777e',gen_random_uuid(),'lead','2026-09-01',NULL,'harness',NULL),
                ('e4444444-4444-4444-4444-44444444444e','e8888888-8888-8888-8888-88888888888e',gen_random_uuid(),'assistant','2026-09-01',NULL,'harness',NULL);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the three assignment rows the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi
  # **20260929000000's revert refuses to destroy unresolved practice
  # exceptions** unless told to archive them. The seed plants 3 exceptions on
  # ONE run -- 2 unresolved, 1 withdrawn -- and the revert is first applied
  # WITHOUT archive mode, where it must refuse; archive mode is then set for
  # the database, and the ordinary revert step below must archive all 3.
  if [ "$id" = "20260929000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('f9999999-9999-4999-8999-99999999999f','Exception Org','exception-org');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('f9999999-9999-4999-8999-9999999999a1','f9999999-9999-4999-8999-99999999999f','Exception Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('f9999999-9999-4999-8999-9999999999a2','f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a1','Exception Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('f9999999-9999-4999-8999-9999999999a3','f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a2','Exception Team A'),
                ('f9999999-9999-4999-8999-9999999999a4','f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a2','Exception Team B');
              INSERT INTO public.scheduler_runs (id, organization_id, run_type, status, results) VALUES
                ('f9999999-9999-4999-8999-9999999999a5','f9999999-9999-4999-8999-99999999999f','practice','completed','{}'::jsonb);
              INSERT INTO public.practice_assignments (id, organization_id, team_id, effective_date_range, source) VALUES
                ('f9999999-9999-4999-8999-9999999999b1','f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a3','[2026-09-01,2026-11-30]','auto'),
                ('f9999999-9999-4999-8999-9999999999b2','f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a4','[2026-09-01,2026-11-30]','auto');
              -- column order, because the column named window cannot be quoted inside psql_cmd
              INSERT INTO public.practice_exceptions VALUES
                (DEFAULT,'f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a1','f9999999-9999-4999-8999-9999999999a3','f9999999-9999-4999-8999-9999999999b1','[2026-10-01,2026-10-07]','time_tbd',NULL,'contended',NULL,NULL,'f9999999-9999-4999-8999-9999999999a5',NULL,DEFAULT,NULL,NULL),
                (DEFAULT,'f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a1','f9999999-9999-4999-8999-9999999999a4','f9999999-9999-4999-8999-9999999999b2','[2026-10-01,2026-10-07]','time_tbd',NULL,'contended',NULL,NULL,'f9999999-9999-4999-8999-9999999999a5',NULL,DEFAULT,NULL,NULL),
                (DEFAULT,'f9999999-9999-4999-8999-99999999999f','f9999999-9999-4999-8999-9999999999a1','f9999999-9999-4999-8999-9999999999a3','f9999999-9999-4999-8999-9999999999b1','[2026-10-01,2026-10-07]','time_tbd',NULL,'contended',NULL,NULL,'f9999999-9999-4999-8999-9999999999a5',NULL,DEFAULT,now(),NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the three practice exceptions the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refuse 2>&1; then
      echo "FAIL revert ${id}: it dropped practice_exceptions while 2 unresolved exceptions existed and archive mode was off"
      STATUS=1; continue
    elif ! grep -q 'refusing to revert: 2 unresolved practice exception(s) would be destroyed' $SCRATCH/harness_rev_refuse; then
      echo "FAIL revert ${id}: it failed without the unresolved-exception refusal"
      dump 10 $SCRATCH/harness_rev_refuse; STATUS=1; continue
    fi
    if ! psql_cmd "ALTER DATABASE $DB SET squadlogic.revert_practice_exceptions = 'archive'" >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: could not set archive mode"; dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi
  # **20261002000000's revert narrows the CHECKs back**, which every row
  # carrying a daylight reason or cause would violate, so it refuses unless
  # told to archive them. The seed plants 3 exceptions on ONE run: a live
  # past-sunset/daylight one, a withdrawn sunset-unknown/blackout one, and a
  # live `contended` one the old CHECKs admit -- 2 to archive (1 live), 1 to
  # keep. The revert is first applied WITHOUT archive mode, where it must
  # refuse; archive mode is then set, and the ordinary step below must archive
  # exactly the 2 and restore the old CHECKs and writer.
  if [ "$id" = "20261002000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('f6b00000-0000-4000-8000-00000000000f','Daylight Org','daylight-org');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('f6b00000-0000-4000-8000-0000000000a1','f6b00000-0000-4000-8000-00000000000f','Daylight Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('f6b00000-0000-4000-8000-0000000000a2','f6b00000-0000-4000-8000-00000000000f','f6b00000-0000-4000-8000-0000000000a1','Daylight Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('f6b00000-0000-4000-8000-0000000000a3','f6b00000-0000-4000-8000-00000000000f','f6b00000-0000-4000-8000-0000000000a2','Daylight Team');
              INSERT INTO public.scheduler_runs (id, organization_id, run_type, status, results) VALUES
                ('f6b00000-0000-4000-8000-0000000000a5','f6b00000-0000-4000-8000-00000000000f','practice','completed','{}'::jsonb);
              INSERT INTO public.practice_assignments (id, organization_id, team_id, effective_date_range, source) VALUES
                ('f6b00000-0000-4000-8000-0000000000b1','f6b00000-0000-4000-8000-00000000000f','f6b00000-0000-4000-8000-0000000000a3','[2026-09-01,2026-10-18]','auto');
              -- column order, because the column named window cannot be quoted inside psql_cmd
              INSERT INTO public.practice_exceptions VALUES
                (DEFAULT,'f6b00000-0000-4000-8000-00000000000f','f6b00000-0000-4000-8000-0000000000a1','f6b00000-0000-4000-8000-0000000000a3','f6b00000-0000-4000-8000-0000000000b1','[2026-10-19,2026-11-30]','time_tbd',NULL,'past-sunset','daylight',NULL,'f6b00000-0000-4000-8000-0000000000a5',NULL,DEFAULT,NULL,NULL),
                (DEFAULT,'f6b00000-0000-4000-8000-00000000000f','f6b00000-0000-4000-8000-0000000000a1','f6b00000-0000-4000-8000-0000000000a3','f6b00000-0000-4000-8000-0000000000b1','[2026-09-07,2026-09-13]','time_tbd',NULL,'sunset-unknown','blackout',NULL,'f6b00000-0000-4000-8000-0000000000a5',NULL,DEFAULT,now(),NULL),
                (DEFAULT,'f6b00000-0000-4000-8000-00000000000f','f6b00000-0000-4000-8000-0000000000a1','f6b00000-0000-4000-8000-0000000000a3','f6b00000-0000-4000-8000-0000000000b1','[2026-09-14,2026-09-20]','time_tbd',NULL,'contended',NULL,NULL,'f6b00000-0000-4000-8000-0000000000a5',NULL,DEFAULT,NULL,NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the three practice exceptions the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refuse 2>&1; then
      echo "FAIL revert ${id}: it narrowed the CHECKs while 2 daylight exceptions existed and archive mode was off"
      STATUS=1; continue
    elif ! grep -q 'refusing to revert: 2 practice exception(s), 1 live, carry a daylight reason or cause' $SCRATCH/harness_rev_refuse; then
      echo "FAIL revert ${id}: it failed without the daylight-exception refusal"
      dump 10 $SCRATCH/harness_rev_refuse; STATUS=1; continue
    fi
    if ! psql_cmd "ALTER DATABASE $DB SET squadlogic.revert_practice_exceptions_daylight = 'archive'" >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: could not set archive mode"; dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi
  # **20260924000000's revert cannot restore what the pruning writer removed**,
  # so its warning counts the before-images it leaves on scheduler_runs. The
  # seed plants THREE runs holding 2, 1 and 0 superseded rows: 3 rows on 2
  # runs, and a count of runs that includes the empty one prints 3, not 2.
  if [ "$id" = "20260924000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('f4444444-4444-4444-4444-44444444444f','Superseded Org','superseded-org');
              INSERT INTO public.scheduler_runs (organization_id, run_type, status, results) VALUES
                ('f4444444-4444-4444-4444-44444444444f','practice','completed',jsonb_build_object('superseded_rows', jsonb_build_array(1, 2))),
                ('f4444444-4444-4444-4444-44444444444f','practice','completed',jsonb_build_object('superseded_rows', jsonb_build_array(3))),
                ('f4444444-4444-4444-4444-44444444444f','practice','completed',jsonb_build_object('superseded_rows', jsonb_build_array()));" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the three scheduler runs the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi
  # **20260927000000's revert DESTROYS every coach practice preference**, so
  # its warning is the check. THREE rows across TWO coaches, ONE approved: all
  # figures distinct, so a count of rows where coaches were meant (or of every
  # row where approved ones were meant) prints a different number. Inserted as
  # the table owner: the RPCs gate on a JWT psql_cmd does not carry, and the
  # RPC path is exercised in the smoke.
  if [ "$id" = "20260927000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e9999999-9999-4999-8999-99999999999e','Preference Org','preference-org');
              INSERT INTO public.coach_practice_preferences
                (organization_id, coach_id, dimension, level, value, status, decided_at, effective_from)
              VALUES
                ('e9999999-9999-4999-8999-99999999999e','e9a00000-0000-4000-8000-000000000001','weekday','must_keep',to_jsonb('TUE'::text),'approved',now(),'2026-09-01'),
                ('e9999999-9999-4999-8999-99999999999e','e9a00000-0000-4000-8000-000000000001','start_time','prefer_keep',to_jsonb(1020),'requested',NULL,NULL),
                ('e9999999-9999-4999-8999-99999999999e','e9a00000-0000-4000-8000-000000000002','venue','dont_care',NULL,'requested',NULL,NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the three preference rows the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261003000000's revert DESTROYS every portable-lighting override**, so
  # its warning is the check. THREE rows across TWO slots, ONE approved: all
  # figures distinct, so a count of rows where slots were meant (or of every
  # row where approved ones were meant) prints a different number. Inserted as
  # the table owner: the RPCs gate on a JWT psql_cmd does not carry, and the
  # RPC path is exercised in the smoke. Every name is synthetic.
  if [ "$id" = "20261003000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('ed000000-0000-4000-8000-00000000000a','Lighting Org','lighting-org');
              INSERT INTO public.locations (id, organization_id, name) VALUES
                ('ed000000-0000-4000-8000-00000000000b','ed000000-0000-4000-8000-00000000000a','Lighting Park');
              INSERT INTO public.fields (id, organization_id, location_id, name, active) VALUES
                ('ed000000-0000-4000-8000-00000000000c','ed000000-0000-4000-8000-00000000000a','ed000000-0000-4000-8000-00000000000b','Lighting Pitch', true);
              INSERT INTO public.practice_slots (id, organization_id, field_id, day_of_week, start_time, end_time) VALUES
                ('ed000000-0000-4000-8000-000000000001','ed000000-0000-4000-8000-00000000000a','ed000000-0000-4000-8000-00000000000c','mon','17:00','18:00'),
                ('ed000000-0000-4000-8000-000000000002','ed000000-0000-4000-8000-00000000000a','ed000000-0000-4000-8000-00000000000c','wed','17:00','18:00');
              INSERT INTO public.practice_lighting_overrides
                (organization_id, practice_slot_id, \\\"window\\\", status, requested_by, decided_by, decided_at)
              VALUES
                ('ed000000-0000-4000-8000-00000000000a','ed000000-0000-4000-8000-000000000001','[2026-10-01,2026-10-16)','approved','ed000000-0000-4000-8000-0000000000f1','ed000000-0000-4000-8000-0000000000f2',now()),
                ('ed000000-0000-4000-8000-00000000000a','ed000000-0000-4000-8000-000000000001','[2026-10-10,2026-10-21)','requested','ed000000-0000-4000-8000-0000000000f1',NULL,NULL),
                ('ed000000-0000-4000-8000-00000000000a','ed000000-0000-4000-8000-000000000002','[2026-10-01,2026-10-16)','requested','ed000000-0000-4000-8000-0000000000f1',NULL,NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the three lighting override rows the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261029010000's revert DESTROYS every slot reservation and every
  # practice-only flag**, so its warning is the check. THREE reserved slots
  # and TWO practice-only divisions, beside an open slot and a division that
  # plays: every figure distinct, so counting every slot, or every division,
  # prints a different number. Inserted as the table owner (the RPC is the
  # smoke's); every name is synthetic.
  if [ "$id" = "20261029010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('d2000000-0000-4000-8000-00000000000a','Reserve Org','reserve-org');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('d2000000-0000-4000-8000-00000000000d','d2000000-0000-4000-8000-00000000000a','Reserve Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name, plays_games) VALUES
                ('d2000000-0000-4000-8000-0000000000d1','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000d','Reserve U4', false),
                ('d2000000-0000-4000-8000-0000000000d2','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000d','Reserve U5', false),
                ('d2000000-0000-4000-8000-0000000000d3','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000d','Reserve U10', true);
              INSERT INTO public.locations (id, organization_id, name) VALUES
                ('d2000000-0000-4000-8000-00000000000b','d2000000-0000-4000-8000-00000000000a','Reserve Park');
              INSERT INTO public.fields (id, organization_id, location_id, name, active) VALUES
                ('d2000000-0000-4000-8000-00000000000c','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000b','Reserve Pitch', true);
              INSERT INTO public.practice_slots (id, organization_id, field_id, day_of_week, start_time, end_time, division_id) VALUES
                ('d2000000-0000-4000-8000-000000000001','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000c','sat','09:00','09:30','d2000000-0000-4000-8000-0000000000d1'),
                ('d2000000-0000-4000-8000-000000000002','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000c','sat','09:45','10:15','d2000000-0000-4000-8000-0000000000d1'),
                ('d2000000-0000-4000-8000-000000000003','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000c','sat','10:30','11:00','d2000000-0000-4000-8000-0000000000d2'),
                ('d2000000-0000-4000-8000-000000000004','d2000000-0000-4000-8000-00000000000a','d2000000-0000-4000-8000-00000000000c','mon','17:00','18:00',NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the reserved slots and practice-only divisions the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261030010000's revert DESTROYS every demo organization and removes the
  # anonymous visitors who own them**, so its warning is the check. FOUR demo
  # organizations, TWO live, THREE owners (one demo has none) and one anonymous
  # user who owns nothing, beside a real organization and a real user: every
  # figure distinct, so counting every organization, every owner or only the live
  # ones prints a different number, and the orphan must survive. Inserted as the table owner (the RPC is
  # the smoke's); every name is synthetic.
  if [ "$id" = "20261030010000" ]; then
    if ! psql_cmd "INSERT INTO auth.users (id, email, raw_user_meta_data, is_anonymous) VALUES
                ('d3000000-0000-4000-8000-0000000000a1', NULL, jsonb_build_object('password_length', 12), true),
                ('d3000000-0000-4000-8000-0000000000a2', NULL, jsonb_build_object('password_length', 12), true),
                ('d3000000-0000-4000-8000-0000000000a3', NULL, jsonb_build_object('password_length', 12), true),
                ('d3000000-0000-4000-8000-0000000000a4', NULL, jsonb_build_object('password_length', 12), true),
                ('d3000000-0000-4000-8000-0000000000f1', 'revert-demo-real@example.test', jsonb_build_object('password_length', 12), false);
              INSERT INTO public.organizations (id, name, slug, demo_expires_at, demo_owner) VALUES
                ('d3000000-0000-4000-8000-00000000000a','Demo A','revert-demo-a', now() + interval '10 minutes', 'd3000000-0000-4000-8000-0000000000a1'),
                ('d3000000-0000-4000-8000-00000000000b','Demo B','revert-demo-b', now() + interval '20 minutes', 'd3000000-0000-4000-8000-0000000000a2'),
                ('d3000000-0000-4000-8000-00000000000c','Demo C','revert-demo-c', now() - interval '5 minutes', 'd3000000-0000-4000-8000-0000000000a3'),
                ('d3000000-0000-4000-8000-0000000000e1','Demo D','revert-demo-d', now() - interval '45 minutes', NULL),
                ('d3000000-0000-4000-8000-00000000000d','Real Org','revert-demo-real', NULL, NULL);
              INSERT INTO public.organization_members (organization_id, profile_id, role) VALUES
                ('d3000000-0000-4000-8000-00000000000d','d3000000-0000-4000-8000-0000000000f1','admin');" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the demo organizations and anonymous users the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261031010000's revert keeps the anonymous users the migration let in**, so
  # one is planted before it runs (inserted while the exemption stands: with the
  # revert applied the same insert is refused, which is the point), and the probe
  # below requires it, and its profile, to survive.
  if [ "$id" = "20261031010000" ]; then
    if ! psql_cmd "INSERT INTO auth.users (id, email, is_anonymous)
                VALUES ('e3000000-0000-4000-8000-0000000000a1', NULL, true);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the anonymous user the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261101010000's revert DESTROYS every import job's season**, so its warning is the check.
  # FOUR jobs of one organization: ONE for the active season, TWO for a draft season, ONE with no
  # season (made before the migration): every figure distinct, so counting every job (4), the jobs
  # naming a season (3) or the ones naming the draft (2) prints a different number. Inserted as the
  # table owner; every name is synthetic.
  if [ "$id" = "20261101010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e5000000-0000-4000-8000-00000000000a','Season Revert Org','season-revert-org');
              INSERT INTO public.season_settings (id, organization_id, name, status) VALUES
                ('e5000000-0000-4000-8000-0000000000a1','e5000000-0000-4000-8000-00000000000a','Revert Active','active'),
                ('e5000000-0000-4000-8000-0000000000a2','e5000000-0000-4000-8000-00000000000a','Revert Draft','draft');
              INSERT INTO public.import_jobs (id, organization_id, job_type, storage_path, status, season_settings_id) VALUES
                ('e5000000-0000-4000-8000-000000000b01','e5000000-0000-4000-8000-00000000000a','registration','revert/active.csv','importing','e5000000-0000-4000-8000-0000000000a1'),
                ('e5000000-0000-4000-8000-000000000b02','e5000000-0000-4000-8000-00000000000a','registration','revert/draft-1.csv','importing','e5000000-0000-4000-8000-0000000000a2'),
                ('e5000000-0000-4000-8000-000000000b03','e5000000-0000-4000-8000-00000000000a','registration','revert/draft-2.csv','importing','e5000000-0000-4000-8000-0000000000a2'),
                ('e5000000-0000-4000-8000-000000000b04','e5000000-0000-4000-8000-00000000000a','registration','revert/legacy.csv','importing',NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the four import jobs the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261101020000's revert DESTROYS every program and every division's membership of one**, so
  # its warning is the check. TWO programs beyond the default, THREE divisions in them (two in one,
  # one in the other), and ONE division left in the default: every figure distinct, so counting
  # every program (3), every division (4) or the programs holding divisions per division prints a
  # different number. The default program is the trigger's, not seeded here. Inserted as the table
  # owner; every name is synthetic.
  if [ "$id" = "20261101020000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e6000000-0000-4000-8000-00000000000a','Program Revert Org','program-revert-org');
              INSERT INTO public.season_settings (id, organization_id, name, status) VALUES
                ('e6000000-0000-4000-8000-0000000000a1','e6000000-0000-4000-8000-00000000000a','Program Active','active');
              INSERT INTO public.programs (id, organization_id, season_settings_id, name) VALUES
                ('e6000000-0000-4000-8000-0000000000b1','e6000000-0000-4000-8000-00000000000a','e6000000-0000-4000-8000-0000000000a1','Junior'),
                ('e6000000-0000-4000-8000-0000000000b2','e6000000-0000-4000-8000-00000000000a','e6000000-0000-4000-8000-0000000000a1','Micro');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name, program_id) VALUES
                ('e6000000-0000-4000-8000-0000000000d1','e6000000-0000-4000-8000-00000000000a','e6000000-0000-4000-8000-0000000000a1','Revert U7B','e6000000-0000-4000-8000-0000000000b1'),
                ('e6000000-0000-4000-8000-0000000000d2','e6000000-0000-4000-8000-00000000000a','e6000000-0000-4000-8000-0000000000a1','Revert U7G','e6000000-0000-4000-8000-0000000000b1'),
                ('e6000000-0000-4000-8000-0000000000d3','e6000000-0000-4000-8000-00000000000a','e6000000-0000-4000-8000-0000000000a1','Revert U5B','e6000000-0000-4000-8000-0000000000b2');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('e6000000-0000-4000-8000-0000000000d4','e6000000-0000-4000-8000-00000000000a','e6000000-0000-4000-8000-0000000000a1','Revert U9B');" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the programs and divisions the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261102010000's revert DESTROYS every permit, its scopes and its record of a file**, so its
  # warning is the check. THREE permits, TWO of them with a file, FOUR scopes (one on a field, one on
  # a venue and a field, one on a field), plus ONE object in the bucket: every figure distinct, so
  # counting the permits (3), the files (2), the scopes (4) or the objects (1) prints a different
  # number. The object makes the bucket non-empty, so the revert must leave it in place and say so.
  # Inserted as the table owner; every name is synthetic.
  if [ "$id" = "20261102010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e7000000-0000-4000-8000-00000000000a','Permit Revert Org','permit-revert-org');
              INSERT INTO public.locations (id, organization_id, name) VALUES
                ('e7000000-0000-4000-8000-0000000000c1','e7000000-0000-4000-8000-00000000000a','Permit Revert Park');
              INSERT INTO public.fields (id, organization_id, location_id, name) VALUES
                ('e7000000-0000-4000-8000-0000000000f1','e7000000-0000-4000-8000-00000000000a','e7000000-0000-4000-8000-0000000000c1','Revert Pitch 1'),
                ('e7000000-0000-4000-8000-0000000000f2','e7000000-0000-4000-8000-00000000000a','e7000000-0000-4000-8000-0000000000c1','Revert Pitch 2');
              INSERT INTO public.facility_permits (id, organization_id, issuer, valid_from, valid_to, file_path, file_name, file_mime, file_size) VALUES
                ('e7000000-0000-4000-8000-0000000000b1','e7000000-0000-4000-8000-00000000000a','Revert Issuer 1','2026-01-01','2026-12-31',
                 'e7000000-0000-4000-8000-00000000000a/e7000000-0000-4000-8000-0000000000b1/e7000000-0000-4000-8000-0000000000d1.pdf','one.pdf','application/pdf',1000),
                ('e7000000-0000-4000-8000-0000000000b2','e7000000-0000-4000-8000-00000000000a','Revert Issuer 2','2026-01-01','2026-12-31',
                 'e7000000-0000-4000-8000-00000000000a/e7000000-0000-4000-8000-0000000000b2/e7000000-0000-4000-8000-0000000000d2.png','two.png','image/png',2000);
              INSERT INTO public.facility_permits (id, organization_id, issuer, valid_from, valid_to) VALUES
                ('e7000000-0000-4000-8000-0000000000b3','e7000000-0000-4000-8000-00000000000a','Revert Issuer 3','2026-01-01','2026-12-31');
              INSERT INTO public.facility_permit_scopes (permit_id, organization_id, field_id, location_id) VALUES
                ('e7000000-0000-4000-8000-0000000000b1','e7000000-0000-4000-8000-00000000000a','e7000000-0000-4000-8000-0000000000f1',NULL),
                ('e7000000-0000-4000-8000-0000000000b2','e7000000-0000-4000-8000-00000000000a',NULL,'e7000000-0000-4000-8000-0000000000c1'),
                ('e7000000-0000-4000-8000-0000000000b2','e7000000-0000-4000-8000-00000000000a','e7000000-0000-4000-8000-0000000000f2',NULL),
                ('e7000000-0000-4000-8000-0000000000b3','e7000000-0000-4000-8000-00000000000a','e7000000-0000-4000-8000-0000000000f2',NULL);
              INSERT INTO storage.objects (bucket_id, name, metadata) VALUES
                ('facility-permits','e7000000-0000-4000-8000-00000000000a/e7000000-0000-4000-8000-0000000000b1/e7000000-0000-4000-8000-0000000000d1.pdf',jsonb_build_object('size',1000,'mimetype','application/pdf'));" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the permits, scopes and object the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261105010000's revert DESTROYS every division's practice settings**, so its warning is the
  # check. FOUR divisions: ONE at 2 a week, ONE at 3 a week of 60 minutes, ONE at the default count
  # with a 45-minute length, and ONE at the defaults; their teams are 2, 1, 1 and 3 (so the teams in
  # divisions that lose settings are 4, not 7); the third division's team and the defaults' team each
  # hold TWO practice rows, so the divisions already over their count are 1 (the third), not 2: the
  # default division is not losing anything. Every figure distinct. Inserted as the table owner, past
  # the writer's gate; every name is synthetic.
  if [ "$id" = "20261105010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e8000000-0000-4000-8000-00000000000a','Practice Settings Revert Org','practice-settings-revert-org');
              INSERT INTO public.season_settings (id, organization_id, name, status) VALUES
                ('e8000000-0000-4000-8000-0000000000a1','e8000000-0000-4000-8000-00000000000a','Practice Settings Active','active');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name, practices_per_week, practice_minutes) VALUES
                ('e8000000-0000-4000-8000-0000000000d1','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000a1','Settings U7',2,NULL),
                ('e8000000-0000-4000-8000-0000000000d2','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000a1','Settings U9',3,60),
                ('e8000000-0000-4000-8000-0000000000d3','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000a1','Settings U11',1,45),
                ('e8000000-0000-4000-8000-0000000000d4','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000a1','Settings U13',1,NULL);
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('e8000000-0000-4000-8000-0000000000e1','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000d1','Settings T1'),
                ('e8000000-0000-4000-8000-0000000000e2','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000d1','Settings T2'),
                ('e8000000-0000-4000-8000-0000000000e3','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000d2','Settings T3'),
                ('e8000000-0000-4000-8000-0000000000e4','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000d3','Settings T4'),
                ('e8000000-0000-4000-8000-0000000000e5','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000d4','Settings T5'),
                ('e8000000-0000-4000-8000-0000000000e6','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000d4','Settings T6'),
                ('e8000000-0000-4000-8000-0000000000e7','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000d4','Settings T7');
              INSERT INTO public.locations (id, organization_id, name) VALUES
                ('e8000000-0000-4000-8000-0000000000c1','e8000000-0000-4000-8000-00000000000a','Settings Park');
              INSERT INTO public.fields (id, organization_id, location_id, name) VALUES
                ('e8000000-0000-4000-8000-0000000000f1','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000c1','Settings Pitch');
              INSERT INTO public.practice_slots (id, organization_id, field_id, day_of_week, start_time, end_time, valid_from, valid_until, capacity) VALUES
                ('e8000000-0000-4000-8000-0000000000a5','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000f1','mon','17:00','17:45','2026-09-01','2026-11-30',5),
                ('e8000000-0000-4000-8000-0000000000a6','e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000f1','wed','17:00','17:45','2026-09-01','2026-11-30',5);
              INSERT INTO public.practice_assignments (organization_id, team_id, slot_id, practice_slot_id, effective_date_range, source) VALUES
                ('e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000e4','e8000000-0000-4000-8000-0000000000a5','e8000000-0000-4000-8000-0000000000a5','[2026-09-01,2026-11-30]','auto'),
                ('e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000e4','e8000000-0000-4000-8000-0000000000a6','e8000000-0000-4000-8000-0000000000a6','[2026-09-01,2026-11-30]','auto'),
                ('e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000e5','e8000000-0000-4000-8000-0000000000a5','e8000000-0000-4000-8000-0000000000a5','[2026-09-01,2026-11-30]','auto'),
                ('e8000000-0000-4000-8000-00000000000a','e8000000-0000-4000-8000-0000000000e5','e8000000-0000-4000-8000-0000000000a6','e8000000-0000-4000-8000-0000000000a6','[2026-09-01,2026-11-30]','auto');" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the divisions, teams and practice rows the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261108020000's revert DESTROYS the TIME TBD list**, so its warning is the check: THREE rows (a
  # team two practices short, another team one short, one game not placed), on two teams of one division,
  # which the revert must leave standing. Inserted as the table owner; every name is synthetic.
  if [ "$id" = "20261108020000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e9000000-0000-4000-8000-00000000000a','TIME TBD Revert Org','time-tbd-revert-org');
              INSERT INTO public.season_settings (id, organization_id, name, status) VALUES
                ('e9000000-0000-4000-8000-0000000000a1','e9000000-0000-4000-8000-00000000000a','TIME TBD Active','active');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name, practices_per_week) VALUES
                ('e9000000-0000-4000-8000-0000000000d1','e9000000-0000-4000-8000-00000000000a','e9000000-0000-4000-8000-0000000000a1','TBD U7',2);
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('e9000000-0000-4000-8000-0000000000e1','e9000000-0000-4000-8000-00000000000a','e9000000-0000-4000-8000-0000000000d1','TBD T1'),
                ('e9000000-0000-4000-8000-0000000000e2','e9000000-0000-4000-8000-00000000000a','e9000000-0000-4000-8000-0000000000d1','TBD T2');
              INSERT INTO public.schedule_tbd (organization_id, season_settings_id, kind, division_id, team_id, home_team_id, away_team_id, week_index, missing_count, reason) VALUES
                ('e9000000-0000-4000-8000-00000000000a','e9000000-0000-4000-8000-0000000000a1','practice','e9000000-0000-4000-8000-0000000000d1','e9000000-0000-4000-8000-0000000000e1',NULL,NULL,NULL,2,'no-slot-available'),
                ('e9000000-0000-4000-8000-00000000000a','e9000000-0000-4000-8000-0000000000a1','practice','e9000000-0000-4000-8000-0000000000d1','e9000000-0000-4000-8000-0000000000e2',NULL,NULL,NULL,1,'not-scheduled-yet'),
                ('e9000000-0000-4000-8000-00000000000a','e9000000-0000-4000-8000-0000000000a1','game','e9000000-0000-4000-8000-0000000000d1',NULL,'e9000000-0000-4000-8000-0000000000e1','e9000000-0000-4000-8000-0000000000e2',3,NULL,'no-slot-available');" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the teams and TIME TBD rows the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261110010000's revert drops the seeded practice schedule and leaves the demos started with it**, so its
  # warning is the check. TWO demo organizations, ONE of them live, beside a real organization: every figure
  # distinct (the seeded rows are in the hundreds), so counting every demo (2), every organization (3) or the
  # seeded rows as demos prints a different number. Inserted as the table owner (the RPC is the smoke's);
  # every name is synthetic.
  if [ "$id" = "20261110010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug, demo_expires_at) VALUES
                ('ea000000-0000-4000-8000-00000000000a','Practice Demo Live','revert-demo-practices-live', now() + interval '20 minutes'),
                ('ea000000-0000-4000-8000-00000000000b','Practice Demo Ended','revert-demo-practices-ended', now() - interval '5 minutes'),
                ('ea000000-0000-4000-8000-00000000000c','Practice Real Org','revert-demo-practices-real', NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the demo organizations the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261114010000's revert leaves the demos started with a chosen season to expire**, so its warning is the
  # check: it counts the LIVE demo organizations whose season is a chosen one (labelled Fall or Spring). FIVE
  # organizations, every figure distinct: two live demos in a chosen season (the figure, 2), one live demo from
  # before the choice (its season is "2026 Season"), one ENDED demo in a chosen season, and a REAL organization
  # whose own season is called Fall. Counting every live demo prints 3, every Fall/Spring season 4, every
  # organization 5. Inserted as the table owner (the RPC is the smoke's); every name is synthetic.
  if [ "$id" = "20261114010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug, demo_expires_at) VALUES
                ('eb000000-0000-4000-8000-00000000000a','Season Demo Fall','revert-demo-season-a', now() + interval '20 minutes'),
                ('eb000000-0000-4000-8000-00000000000b','Season Demo Spring','revert-demo-season-b', now() + interval '20 minutes'),
                ('eb000000-0000-4000-8000-00000000000c','Season Demo Before','revert-demo-season-c', now() + interval '20 minutes'),
                ('eb000000-0000-4000-8000-00000000000d','Season Demo Ended','revert-demo-season-d', now() - interval '5 minutes'),
                ('eb000000-0000-4000-8000-00000000000e','Season Real Org','revert-demo-season-e', NULL);
              INSERT INTO public.season_settings (id, organization_id, name, season_label) VALUES
                ('eb000000-0000-4000-8000-0000000000a1','eb000000-0000-4000-8000-00000000000a','Fall 2027','Fall'),
                ('eb000000-0000-4000-8000-0000000000b1','eb000000-0000-4000-8000-00000000000b','Spring 2027','Spring'),
                ('eb000000-0000-4000-8000-0000000000c1','eb000000-0000-4000-8000-00000000000c','2026 Season','2026 Season'),
                ('eb000000-0000-4000-8000-0000000000d1','eb000000-0000-4000-8000-00000000000d','Fall 2027','Fall'),
                ('eb000000-0000-4000-8000-0000000000e1','eb000000-0000-4000-8000-00000000000e','Fall 2027','Fall');" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the demo organizations and seasons the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261115010000's revert leaves the demos dated in the fall that runs to 31 October to expire**, so its
  # warning is the check: it counts the LIVE demo organizations whose season is labelled Fall and ends on
  # 31 October. FIVE organizations, every figure distinct: two live demos in such a fall (the figure, 2), one
  # live demo from the early fall (a Fall ending 12 September: counting every live Fall prints 3), one ENDED
  # demo in a fall to 31 October and a REAL organization whose own season is called Fall and ends on 31
  # October (counting every such season prints 4), and every organization is 5. Inserted as the table owner;
  # every name is synthetic.
  if [ "$id" = "20261115010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug, demo_expires_at) VALUES
                ('ec000000-0000-4000-8000-00000000000a','Fall Demo One','revert-demo-fall-a', now() + interval '20 minutes'),
                ('ec000000-0000-4000-8000-00000000000b','Fall Demo Two','revert-demo-fall-b', now() + interval '20 minutes'),
                ('ec000000-0000-4000-8000-00000000000c','Fall Demo Early','revert-demo-fall-c', now() + interval '20 minutes'),
                ('ec000000-0000-4000-8000-00000000000d','Fall Demo Ended','revert-demo-fall-d', now() - interval '5 minutes'),
                ('ec000000-0000-4000-8000-00000000000e','Fall Real Org','revert-demo-fall-e', NULL);
              INSERT INTO public.season_settings (id, organization_id, name, season_label, season_start, season_end) VALUES
                ('ec000000-0000-4000-8000-0000000000a1','ec000000-0000-4000-8000-00000000000a','Fall 2027','Fall','2027-08-23','2027-10-31'),
                ('ec000000-0000-4000-8000-0000000000b1','ec000000-0000-4000-8000-00000000000b','Fall 2028','Fall','2028-08-21','2028-10-31'),
                ('ec000000-0000-4000-8000-0000000000c1','ec000000-0000-4000-8000-00000000000c','Fall 2027','Fall','2027-08-02','2027-09-12'),
                ('ec000000-0000-4000-8000-0000000000d1','ec000000-0000-4000-8000-00000000000d','Fall 2027','Fall','2027-08-23','2027-10-31'),
                ('ec000000-0000-4000-8000-0000000000e1','ec000000-0000-4000-8000-00000000000e','Fall 2027','Fall','2027-08-23','2027-10-31');" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the demo organizations and seasons the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261116010000's revert gives an edit its old meaning back**, so the check is a rule it must decide again: a
  # requested must that is pending, in an organization with an admin, is planted, and after the revert an edit of
  # it at prefer (as that admin) must keep it as prefer (decided) where the migration left it pending. A revert
  # that restored nothing, or the wrong body, leaves it pending. Inserted as the table owner; every name is
  # synthetic.
  if [ "$id" = "20261116010000" ]; then
    if ! psql_cmd "INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
                ('ef000000-0000-4000-8000-0000000000a0','pending-revert-admin@example.test', jsonb_build_object('password_length', 16));
              INSERT INTO public.profiles (id, email) VALUES
                ('ef000000-0000-4000-8000-0000000000a0','pending-revert-admin@example.test') ON CONFLICT DO NOTHING;
              INSERT INTO public.organizations (id, name, slug) VALUES
                ('ef000000-0000-4000-8000-00000000000a','Pending Revert Org','pending-revert');
              INSERT INTO public.organization_members (organization_id, profile_id, role) VALUES
                ('ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a0','admin');
              INSERT INTO public.season_settings (id, organization_id, name, status) VALUES
                ('ef000000-0000-4000-8000-0000000000a1','ef000000-0000-4000-8000-00000000000a','Pending Revert Season','active');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('ef000000-0000-4000-8000-0000000000a2','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a1','Pending Revert Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('ef000000-0000-4000-8000-0000000000b1','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a2','Pending Revert Team');
              INSERT INTO public.coaches (id, organization_id, season_settings_id, full_name, email, status) VALUES
                ('ef000000-0000-4000-8000-0000000000c1','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a1','Pending Revert Coach','pending-revert-c@example.test','active');
              INSERT INTO public.team_coach_assignments (organization_id, team_id, coach_id, role, effective_from, started_via) VALUES
                ('ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000b1','ef000000-0000-4000-8000-0000000000c1','lead', current_date - 30, 'harness');
              INSERT INTO public.coach_practice_preferences
                (id, organization_id, coach_id, team_id, weekdays, level, requested_level, must_decision, status, source) VALUES
                ('ef000000-0000-4000-8000-0000000000d1','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c1','ef000000-0000-4000-8000-0000000000b1', ARRAY['WED'], 'prefer','must','pending','in_force','import');" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the organization, admin and pending must the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261112010000's revert writes the rules back as scalar rows**, so it REFUSES (55000) while it would
  # have to guess: a rule holding more than one value in a condition, and two rules of one coach that disagree
  # on a dimension. Seeded: six rules in force (two of them pending musts, one accepted must) for two coaches
  # on four teams (two of the musts kept as a prefer by the admin, one of them beside an ordinary prefer for the same coach, weekday and value: both come back the one approved row), one date window, three priorities, and three removed/replaced history rows, with a
  # multi-value rule first (refused), then a disagreement (refused), then both made agree. A staged
  # preference row rides on an import job, which the revert deletes. Every figure is distinct where a
  # plausible miscount would swap it, and every name is synthetic.
  if [ "$id" = "20261112010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('ee000000-0000-4000-8000-00000000000a','Rules Revert Org','rules-revert');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('ee000000-0000-4000-8000-0000000000a1','ee000000-0000-4000-8000-00000000000a','Rules Revert Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('ee000000-0000-4000-8000-0000000000a2','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000a1','Rules Revert Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('ee000000-0000-4000-8000-0000000000b1','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000a2','Rules Revert X'),
                ('ee000000-0000-4000-8000-0000000000b2','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000a2','Rules Revert Y'),
                ('ee000000-0000-4000-8000-0000000000b3','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000a2','Rules Revert Z'),
                ('ee000000-0000-4000-8000-0000000000b4','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000a2','Rules Revert W');
              INSERT INTO public.coaches (id, organization_id, season_settings_id, full_name, email, status) VALUES
                ('ee000000-0000-4000-8000-0000000000c1','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000a1','Rules Revert Coach A','rules-revert-a@example.test','active'),
                ('ee000000-0000-4000-8000-0000000000c2','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000a1','Rules Revert Coach B','rules-revert-b@example.test','active');
              INSERT INTO public.coach_practice_preferences
                (id, organization_id, coach_id, team_id, weekdays, start_minutes, keep_venue,
                 level, requested_level, must_decision, status, coach_priority, effective_to, source) VALUES
                ('ee000000-0000-4000-8000-0000000000d1','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c1','ee000000-0000-4000-8000-0000000000b1', ARRAY['TUE','THU'], NULL, false, 'prefer','prefer',NULL,'in_force', NULL, current_date + 60, 'admin'),
                ('ee000000-0000-4000-8000-0000000000d2','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c1','ee000000-0000-4000-8000-0000000000b2', ARRAY['WED'], NULL, false, 'prefer','prefer',NULL,'in_force', 'high', NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000d3','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c1','ee000000-0000-4000-8000-0000000000b4', NULL, ARRAY[1020], false, 'prefer','prefer',NULL,'in_force', 'low', NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000d4','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c2','ee000000-0000-4000-8000-0000000000b3', ARRAY['FRI'], NULL, false, 'prefer','must','pending','in_force', NULL, NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000d5','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c2','ee000000-0000-4000-8000-0000000000b3', NULL, NULL, true, 'prefer','must','pending','in_force', NULL, NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000d6','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c2','ee000000-0000-4000-8000-0000000000b3', NULL, ARRAY[1080], false, 'must','must','accepted','in_force', 'medium', NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000d7','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c2','ee000000-0000-4000-8000-0000000000b1', ARRAY['FRI'], NULL, false, 'prefer','must','kept_prefer','in_force', NULL, NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000d8','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c1','ee000000-0000-4000-8000-0000000000b4', ARRAY['TUE'], NULL, false, 'prefer','must','kept_prefer','in_force', NULL, NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000e1','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c1','ee000000-0000-4000-8000-0000000000b1', ARRAY['MON'], NULL, false, 'prefer','prefer',NULL,'removed', NULL, NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000e2','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c1','ee000000-0000-4000-8000-0000000000b1', NULL, ARRAY[960], false, 'prefer','prefer',NULL,'removed', NULL, NULL, 'admin'),
                ('ee000000-0000-4000-8000-0000000000e3','ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000c2','ee000000-0000-4000-8000-0000000000b3', ARRAY['SAT'], NULL, false, 'prefer','prefer',NULL,'replaced', NULL, NULL, 'admin');
              INSERT INTO public.import_jobs (id, organization_id, job_type, storage_path, status, season_settings_id) VALUES
                ('ee000000-0000-4000-8000-0000000000f1','ee000000-0000-4000-8000-00000000000a','registration','imports/revert/rules.csv','importing','ee000000-0000-4000-8000-0000000000a1');
              INSERT INTO public.staging_import_rows (organization_id, import_job_id, import_type, source_row_number, raw_payload, normalized_payload) VALUES
                ('ee000000-0000-4000-8000-00000000000a','ee000000-0000-4000-8000-0000000000f1','practice_preferences',1,'{}'::jsonb, jsonb_build_object('email','rules-revert-a@example.test','weekdays','Tue'));" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the rules, history rows and staged preference row the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refuse 2>&1; then
      echo "FAIL revert ${id}: it wrote a rule holding two weekdays back as a scalar row"
      STATUS=1; continue
    elif ! grep -q 'refusing to revert: 1 in-force rule(s) hold more than one value in a condition' $SCRATCH/harness_rev_refuse; then
      echo "FAIL revert ${id}: it failed without the multi-value refusal"
      dump 10 $SCRATCH/harness_rev_refuse; STATUS=1; continue
    fi
    if ! psql_cmd "UPDATE public.coach_practice_preferences SET weekdays = ARRAY['TUE'] WHERE id = 'ee000000-0000-4000-8000-0000000000d1';" >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: could not narrow the multi-value rule"; dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refuse 2>&1; then
      echo "FAIL revert ${id}: it wrote back two rules of one coach that disagree on the weekday"
      STATUS=1; continue
    elif ! grep -q 'refusing to revert: 1 coach/dimension pair(s) hold in-force rules that disagree' $SCRATCH/harness_rev_refuse; then
      echo "FAIL revert ${id}: it failed without the disagreement refusal"
      dump 10 $SCRATCH/harness_rev_refuse; STATUS=1; continue
    fi
    if ! psql_cmd "UPDATE public.coach_practice_preferences SET weekdays = ARRAY['TUE'] WHERE id = 'ee000000-0000-4000-8000-0000000000d2';" >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: could not make the disagreeing rules agree"; dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261104010000's revert RESTORES the global unique on coaches.email**, so it REFUSES (55000) while
  # one address is held in two organizations, and it KEEPS every coach_team_requests row (a link an
  # import wrote cannot be put back, and nothing deletes it). Seeded: two organizations holding the
  # same coach address, which the revert must refuse; then the twin removed, leaving one coach with
  # two players and TWO links, the figure the revert's NOTICE must carry.
  if [ "$id" = "20261104010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('ea000000-0000-4000-8000-00000000000a','Admin Only Revert A','ao-revert-a'),
                ('ea000000-0000-4000-8000-00000000000b','Admin Only Revert B','ao-revert-b');
              INSERT INTO public.coaches (id, organization_id, full_name, email, status) VALUES
                ('ea000000-0000-4000-8000-0000000000c1','ea000000-0000-4000-8000-00000000000a','Revert Coach','revert-coach@example.test','active'),
                ('ea000000-0000-4000-8000-0000000000c2','ea000000-0000-4000-8000-00000000000b','Revert Coach Twin','revert-coach@example.test','active');
              INSERT INTO public.players (id, organization_id, first_name, last_name, external_registration_id) VALUES
                ('ea000000-0000-4000-8000-0000000000d1','ea000000-0000-4000-8000-00000000000a','Revert','One','REV-1'),
                ('ea000000-0000-4000-8000-0000000000d2','ea000000-0000-4000-8000-00000000000a','Revert','Two','REV-2');
              INSERT INTO public.coach_team_requests (organization_id, coach_id, player_id, slot) VALUES
                ('ea000000-0000-4000-8000-00000000000a','ea000000-0000-4000-8000-0000000000c1','ea000000-0000-4000-8000-0000000000d1',1),
                ('ea000000-0000-4000-8000-00000000000a','ea000000-0000-4000-8000-0000000000c1','ea000000-0000-4000-8000-0000000000d2',2);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the organizations, coaches, players and links the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refuse 2>&1; then
      echo "FAIL revert ${id}: it restored the global coach email unique while one address was held in two organizations"
      STATUS=1; continue
    elif ! grep -q 'refusing to restore the global unique on coaches.email: 1 address(es) belong to coaches in more than one organization' $SCRATCH/harness_rev_refuse; then
      echo "FAIL revert ${id}: it failed without the shared-address refusal"
      dump 10 $SCRATCH/harness_rev_refuse; STATUS=1; continue
    fi
    if ! psql_cmd "DELETE FROM public.coaches WHERE id = 'ea000000-0000-4000-8000-0000000000c2';" >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: could not remove the twin coach"; dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261104020000's revert adds two EMPTY columns back**, so the data it must keep is the check:
  # one organization with one coach.
  if [ "$id" = "20261104020000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('eb100000-0000-4000-8000-00000000000a','Drop Link Revert','dl-revert');
              INSERT INTO public.coaches (id, organization_id, full_name, email, status) VALUES
                ('eb100000-0000-4000-8000-0000000000c1','eb100000-0000-4000-8000-00000000000a','Drop Link Coach','dl-revert@example.test','active');" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the coach the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261006000000's revert DESTROYS every organisation's heat settings**, so
  # its warning is the check. THREE organisations' settings, TWO of them with
  # links, THREE links in all: every figure distinct, so counting rows for
  # organisations-with-links, or links as rows, prints a different number.
  if [ "$id" = "20261006000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('eb000000-0000-4000-8000-00000000000a','Heat Org A','heat-org-a'),
                ('eb000000-0000-4000-8000-00000000000b','Heat Org B','heat-org-b'),
                ('eb000000-0000-4000-8000-00000000000c','Heat Org C','heat-org-c');
              INSERT INTO public.organization_heat_settings (organization_id, threshold_category, guidance_links) VALUES
                ('eb000000-0000-4000-8000-00000000000a', 2,
                 jsonb_build_array(jsonb_build_object('label','One','url','https://example.org/1'),
                                   jsonb_build_object('label','Two','url','https://example.org/2'))),
                ('eb000000-0000-4000-8000-00000000000b', 1,
                 jsonb_build_array(jsonb_build_object('label','Three','url','https://example.org/3'))),
                ('eb000000-0000-4000-8000-00000000000c', 3, jsonb_build_array());" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the three heat settings rows the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20260930000000's revert DESTROYS every venue's coordinates**, so its
  # warning is the check. THREE venues with coordinates across TWO
  # organisations, plus ONE without: all figures distinct, so counting every
  # venue, or organisations non-distinctly, prints a different number. The
  # coordinates are synthetic. Inserted as the table owner: the RPC gates on a
  # JWT psql_cmd does not carry, and the RPC path is exercised in the smoke.
  if [ "$id" = "20260930000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('ec000000-0000-4000-8000-00000000000a','Coordinate Org A','coordinate-org-a'),
                ('ec000000-0000-4000-8000-00000000000b','Coordinate Org B','coordinate-org-b');
              INSERT INTO public.locations (organization_id, name, latitude, longitude) VALUES
                ('ec000000-0000-4000-8000-00000000000a','Coordinate Park 1',40.00,-75.00),
                ('ec000000-0000-4000-8000-00000000000a','Coordinate Park 2',41.50,-73.50),
                ('ec000000-0000-4000-8000-00000000000b','Coordinate Park 3',40.00,-75.00),
                ('ec000000-0000-4000-8000-00000000000b','Coordinate Park 4',NULL,NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the four venues the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  if [ "$id" = "20260920000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('e1111111-1111-1111-1111-11111111111e','Baseline Org A','baseline-org-a'),
                ('e2222222-2222-2222-2222-22222222222e','Baseline Org B','baseline-org-b'),
                ('e3333333-3333-3333-3333-33333333333e','Baseline Org None','baseline-org-none');
              INSERT INTO public.publication_baselines
                (organization_id, baseline_version, document_version, snapshot_id, label,
                 channel, published_at, published_by, export_columns, export_rows, row_count, digest)
              VALUES
                ('e1111111-1111-1111-1111-11111111111e',1,1,'rev-a-1','A week 1','harness','2026-09-20T09:00:00','harness',
                 jsonb_build_array('Start'),
                 jsonb_build_array(jsonb_build_object('Start','2026-09-26T09:00:00')), 1, '00000000000000a1'),
                ('e1111111-1111-1111-1111-11111111111e',2,1,'rev-a-2','A week 2','harness','2026-09-21T09:00:00','harness',
                 jsonb_build_array('Start'),
                 jsonb_build_array(jsonb_build_object('Start','2026-10-03T09:00:00')), 1, '00000000000000a2'),
                ('e2222222-2222-2222-2222-22222222222e',1,1,'rev-b-1','B week 1','harness','2026-09-20T09:00:00','harness',
                 jsonb_build_array('Start'),
                 jsonb_build_array(jsonb_build_object('Start','2026-09-26T09:00:00')), 1, '00000000000000b1');" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the published baselines the revert's destruction warning requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  if [ "$id" = "20260906000000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug)
              VALUES ('11111111-1111-1111-1111-111111111111','Revert Org','revert-org');
              INSERT INTO public.locations (id, organization_id, name)
              VALUES ('22222222-2222-2222-2222-222222222222','11111111-1111-1111-1111-111111111111','Revert Park');
              INSERT INTO public.fields (organization_id, location_id, name, active, effective_to)
              VALUES ('11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','Closing Soon', true, current_date + 30);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the future-dated retirement the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **The migration's own PRE-EXISTING warning, on a database that has some.**
  #
  # That branch had never executed. `apply_all` builds from scratch, so when
  # 20260908000000 applies the table is always empty and only its NOTICE branch
  # fires -- and `apply_all` sends migration output to a file it prints only on
  # failure, so nothing was displayed either. The one thing telling a production
  # operator how many field-less profiles they already hold, and pointing at the
  # listing query, was unreached and unseen, while its byte-for-byte twin in the
  # revert had a seed, two greps and a census entry.
  #
  # The seed above has just planted an orphan, so re-applying the migration here
  # runs that branch against real rows. The migration is idempotent -- CREATE OR
  # REPLACE, COMMENT ON, and a reporting DO block -- so this leaves the database
  # exactly as the revert expects to find it.
  if [ "$id" = "20260908000000" ]; then
    if psql_file "$REPO/supabase/migrations/20260908000000_field_availability_profile_field_resolution.sql" \
         >$SCRATCH/harness_reapply 2>&1; then
      if grep -q 'PRE-EXISTING: 1 field_availability_profiles row(s) have field_id IS NULL, carrying 1 blackout window(s)' $SCRATCH/harness_reapply; then
        echo "  | (checked) applying the migration onto a database that already holds a field-less profile warns and counts it"
      else
        echo "FAIL ${id}: re-applied onto a seeded database and the PRE-EXISTING warning did not name the orphan it found"
        dump 10 $SCRATCH/harness_reapply; STATUS=1
      fi
    else
      echo "FAIL ${id}: the migration is not idempotent -- re-applying it failed"
      dump 15 $SCRATCH/harness_reapply; STATUS=1
    fi
  fi

  # **The smoke's two stale-comment needles are proved against the revert.**
  # Section 7 of docs/sql/20260909000000_smoke.sql refuses a comment that still
  # claims a field delete orphans the profile. A NOT-LIKE needle that matches
  # nothing passes vacuously -- the plant `M5 the collapse-blocker comment is
  # left stale` proved exactly that, scoring NOT CAUGHT -- so the smoke now
  # matches each needle against the superseded sentence it was written from,
  # held in the smoke as a literal.
  #
  # That literal is a COPY of wording owned by the revert, and a copy drifts.
  # This check reads the two literals OUT OF THE SMOKE and requires each to
  # appear in the revert. Hard-coding the sentences here instead would have
  # compared this file against the revert and left the smoke -- the file that
  # actually uses them -- unexamined, which is the same self-comparison this
  # harness has been caught making before.
  if [ "$id" = "20260909000000" ]; then
    if ! python3 - "$REPO" <<'NEEDLES'
import io, re, sys
repo = sys.argv[1]
smoke = io.open(repo + '/docs/sql/20260909000000_smoke.sql', encoding='utf8').read()
revert = io.open(repo + '/docs/sql/20260909000000_revert.sql', encoding='utf8').read()
found = re.findall(r"v_stale_(?:view|table) := '((?:[^']|'')*)'", smoke)
if len(found) != 2:
    print('the smoke no longer declares exactly two stale-comment literals; found %d' % len(found))
    sys.exit(1)
bad = [n for n in found if n not in revert]
for n in bad:
    print('the smoke pins a needle to wording the revert does not restore: %s' % n[:90])
sys.exit(1 if bad else 0)
NEEDLES
    then
      echo "FAIL ${id}: the smoke's stale-comment needles no longer match the wording its revert puts back"
      STATUS=1
    else
      echo "  | (checked) both stale-comment literals in the smoke are wording the revert actually restores"
    fi
  fi

  # **The same reasoning for 20260909000000**, whose own WARNING branch counts
  # the field-less profiles it is leaving in place. The seed above planted one,
  # so re-applying here runs the branch that a from-scratch build never
  # reaches. The migration is idempotent -- a reporting DO block, a
  # DROP/ADD CONSTRAINT pair, CREATE OR REPLACE and COMMENT ON -- so this
  # leaves the database exactly as the revert expects to find it.
  if [ "$id" = "20260909000000" ]; then
    if psql_file "$REPO/supabase/migrations/20260909000000_rollback_field_import_booking_guard.sql" \
         >$SCRATCH/harness_reapply 2>&1; then
      if grep -q 'LEAVING 2 field-less availability profile(s), carrying 3 blackout window(s)' $SCRATCH/harness_reapply; then
        echo "  | (checked) applying the migration onto a database that already holds a field-less profile counts what it leaves behind"
      else
        echo "FAIL ${id}: re-applied onto a seeded database and the LEAVING warning did not name the orphan it found"
        dump 10 $SCRATCH/harness_reapply; STATUS=1
      fi
    else
      echo "FAIL ${id}: the migration is not idempotent -- re-applying it failed"
      dump 15 $SCRATCH/harness_reapply; STATUS=1
    fi
  fi

  # **20261117010000 codifies an index production already has**, so the case that matters is not the
  # build from scratch (the smoke) but the migration applied onto a database that holds the index, which
  # is production. This database is built up to the migration, so the index is there. Three things are
  # measured, each of which a smoke run afterwards cannot reach (it cannot run the migration again):
  # applying it again succeeds and does not rebuild the index (an unchanged relfilenode: a rebuild would
  # lock `players` for writes in production); an index of the same name that is not the GIN index (a btree
  # here) is refused, because IF NOT EXISTS compares the name alone; and the GIN index put back afterwards
  # is what the revert check below finds.
  if [ "$id" = "20261117010000" ]; then
    v_gin_mig="$REPO/supabase/migrations/20261117010000_players_custom_attributes_gin_index.sql"
    v_gin_q="SELECT relfilenode FROM pg_class WHERE oid = 'public.players_custom_attributes_gin_idx'::regclass;"
    v_gin_node="$(psql_cmd "$v_gin_q" 2>$SCRATCH/harness_gin_node)"
    if [ -z "$v_gin_node" ]; then
      echo "FAIL ${id}: the index the migration creates is not there on a database built up to it"
      dump 5 $SCRATCH/harness_gin_node; STATUS=1; continue
    fi
    if ! psql_file "$v_gin_mig" >$SCRATCH/harness_gin_reapply 2>&1; then
      echo "FAIL ${id}: re-applied onto a database that already holds the index, the migration failed"
      dump 10 $SCRATCH/harness_gin_reapply; STATUS=1
    else
      v_gin_after="$(psql_cmd "$v_gin_q" 2>/dev/null)"
      if [ "$v_gin_after" != "$v_gin_node" ]; then
        echo "FAIL ${id}: re-applied onto a database that already holds the index, the migration rebuilt it (relfilenode ${v_gin_node} became ${v_gin_after})"
        STATUS=1
      else
        echo "  migration ${id}: applied again onto a database that already holds the index it leaves it as it was (not rebuilt)"
      fi
    fi
    if ! psql_cmd "DROP INDEX public.players_custom_attributes_gin_idx; CREATE INDEX players_custom_attributes_gin_idx ON public.players USING btree (custom_attributes);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the btree index of the same name the refusal check requires was never created"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$v_gin_mig" >$SCRATCH/harness_gin_refuse 2>&1; then
      echo "FAIL ${id}: re-applied onto a database whose players_custom_attributes_gin_idx is a btree index, the migration accepted it"
      STATUS=1
    elif ! grep -qF 'players_custom_attributes_gin_idx is not the GIN index on public.players (custom_attributes) that production holds: it is a btree index' $SCRATCH/harness_gin_refuse; then
      echo "FAIL ${id}: re-applied onto a database whose players_custom_attributes_gin_idx is a btree index, the migration failed without naming the index and the access method"
      dump 10 $SCRATCH/harness_gin_refuse; STATUS=1
    else
      echo "  migration ${id}: applied onto a btree index of the same name it refuses, naming the index and the access method"
    fi
    if ! psql_cmd "DROP INDEX public.players_custom_attributes_gin_idx; CREATE INDEX players_custom_attributes_gin_idx ON public.players USING gin (custom_attributes);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the GIN index could not be put back after the refusal check"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    v_gin_node="$(psql_cmd "$v_gin_q" 2>/dev/null)"
  fi

  # **20261118010000's revert gives a dropped column back to rows that exist**, so the revert is applied onto a
  # database that holds two players (none held the column, which is gone here) and must say that two come back
  # true and leave them true. Every name is synthetic.
  if [ "$id" = "20261118010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('dc000000-0000-4000-8000-00000000000a','Drop Revert Org','drop-revert');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('dc000000-0000-4000-8000-0000000000a1','dc000000-0000-4000-8000-00000000000a','Drop Revert Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('dc000000-0000-4000-8000-0000000000a2','dc000000-0000-4000-8000-00000000000a','dc000000-0000-4000-8000-0000000000a1','Drop Revert Division');
              INSERT INTO public.players (id, organization_id, season_settings_id, division_id, first_name, last_name) VALUES
                ('dc000000-0000-4000-8000-0000000000b1','dc000000-0000-4000-8000-00000000000a','dc000000-0000-4000-8000-0000000000a1','dc000000-0000-4000-8000-0000000000a2','Revert','One'),
                ('dc000000-0000-4000-8000-0000000000b2','dc000000-0000-4000-8000-00000000000a','dc000000-0000-4000-8000-0000000000a1','dc000000-0000-4000-8000-0000000000a2','Revert','Two');" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the two players the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261120010000's revert keeps a column that holds data and puts the old bodies back over rows the new save
  # wrote**, so it is applied onto a database that holds two games with a season (one of them Published) and must say
  # that two carry a season, leave both rows and the Published flag, bring the guard back WHEN (OLD.published) and
  # take the predicate away. Every name is synthetic.
  if [ "$id" = "20261120010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('1d000000-0000-4000-8000-00000000000a','Identity Revert Org','identity-revert');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('1d000000-0000-4000-8000-0000000000a1','1d000000-0000-4000-8000-00000000000a','Identity Revert Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('1d000000-0000-4000-8000-0000000000a2','1d000000-0000-4000-8000-00000000000a','1d000000-0000-4000-8000-0000000000a1','Identity Revert Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('1d000000-0000-4000-8000-0000000000b1','1d000000-0000-4000-8000-00000000000a','1d000000-0000-4000-8000-0000000000a2','Revert One'),
                ('1d000000-0000-4000-8000-0000000000b2','1d000000-0000-4000-8000-00000000000a','1d000000-0000-4000-8000-0000000000a2','Revert Two');
              INSERT INTO public.game_assignments (id, organization_id, home_team_id, away_team_id, division, week_index, season_settings_id) VALUES
                ('1d000000-0000-4000-8000-0000000000c1','1d000000-0000-4000-8000-00000000000a','1d000000-0000-4000-8000-0000000000b1','1d000000-0000-4000-8000-0000000000b2','Identity Revert Division',1,'1d000000-0000-4000-8000-0000000000a1'),
                ('1d000000-0000-4000-8000-0000000000c2','1d000000-0000-4000-8000-00000000000a','1d000000-0000-4000-8000-0000000000b2','1d000000-0000-4000-8000-0000000000b1','Identity Revert Division',2,'1d000000-0000-4000-8000-0000000000a1');
              UPDATE public.game_assignments SET published = true WHERE id = '1d000000-0000-4000-8000-0000000000c1';" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the two games the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261121010000's revert refuses while a games import is applied, and keeps every game when it is not.** An
  # applied import is planted (two application records not rolled back, an outside club, a TIME TBD game from a file,
  # two games that carry a Game ID, one of them the club's opponent), and the revert is run onto it FIRST: it must refuse
  # in its own words, change nothing and leave every column of the migration standing. The import is then taken back by
  # hand (the records marked rolled back, the club's game, the club and the TIME TBD game deleted: what the rollback does)
  # and the revert runs again, as every other revert in this set does, below. Every name is synthetic.
  if [ "$id" = "20261121010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('1e000000-0000-4000-8000-00000000000a','Import Revert Org','import-revert');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('1e000000-0000-4000-8000-0000000000a1','1e000000-0000-4000-8000-00000000000a','Import Revert Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('1e000000-0000-4000-8000-0000000000a2','1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000a1','Import Revert Division');
              INSERT INTO public.teams (id, organization_id, division_id, name, is_external) VALUES
                ('1e000000-0000-4000-8000-0000000000b1','1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000a2','Revert One', false),
                ('1e000000-0000-4000-8000-0000000000b2','1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000a2','Revert Two', false),
                ('1e000000-0000-4000-8000-0000000000b3','1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000a2','Revert Club', true);
              INSERT INTO public.import_jobs (id, organization_id, job_type, storage_path, status, season_settings_id) VALUES
                ('1e000000-0000-4000-8000-0000000000d1','1e000000-0000-4000-8000-00000000000a','games','imports/x/revert.csv','completed','1e000000-0000-4000-8000-0000000000a1');
              INSERT INTO public.staging_import_rows (organization_id, import_job_id, import_type, source_row_number, raw_payload, normalized_payload, validation_errors) VALUES
                ('1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000d1','games',1,'{}'::jsonb,NULL,'[]'::jsonb);
              INSERT INTO public.game_assignments (id, organization_id, home_team_id, away_team_id, division, week_index, season_settings_id, external_ref, import_job_id) VALUES
                ('1e000000-0000-4000-8000-0000000000c1','1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000b1','1e000000-0000-4000-8000-0000000000b3','Import Revert Division',1,'1e000000-0000-4000-8000-0000000000a1','RV-1','1e000000-0000-4000-8000-0000000000d1'),
                ('1e000000-0000-4000-8000-0000000000c2','1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000b2','1e000000-0000-4000-8000-0000000000b1','Import Revert Division',2,'1e000000-0000-4000-8000-0000000000a1','RV-2','1e000000-0000-4000-8000-0000000000d1');
              INSERT INTO public.import_application_records (organization_id, import_job_id, import_type, target_table, target_id, operation, previous_payload, applied_payload) VALUES
                ('1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000d1','games','game_assignments','1e000000-0000-4000-8000-0000000000c1','inserted',NULL,'{}'::jsonb),
                ('1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000d1','games','teams','1e000000-0000-4000-8000-0000000000b3','inserted',NULL,'{}'::jsonb);
              INSERT INTO public.schedule_tbd (organization_id, season_settings_id, kind, division_id, home_team_id, away_team_id, week_index, reason) VALUES
                ('1e000000-0000-4000-8000-00000000000a','1e000000-0000-4000-8000-0000000000a1','game','1e000000-0000-4000-8000-0000000000a2','1e000000-0000-4000-8000-0000000000b2','1e000000-0000-4000-8000-0000000000b1',3,'imported-without-time');" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the applied games import the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refused 2>&1; then
      echo "FAIL revert ${id}: planted an applied games import (2 records not rolled back, 1 outside club, 1 TIME TBD game from a file) and the revert ran onto it"
      STATUS=1
    elif ! grep -qF 'a games import is still applied: 2 record(s) not rolled back, 1 outside club(s), 1 TIME TBD game(s) from a file.' $SCRATCH/harness_rev_refused; then
      echo "FAIL revert ${id}: refused an applied games import, but not in the words that name the 2 records, the club and the TIME TBD game"
      dump 10 $SCRATCH/harness_rev_refused; STATUS=1
    elif [ "$(psql_cmd "SELECT (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'teams' AND column_name = 'is_external') || ':' ||
                      (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'game_assignments' AND column_name IN ('external_ref', 'import_job_id')) || ':' ||
                      (SELECT count(*) FROM public.import_jobs WHERE id = '1e000000-0000-4000-8000-0000000000d1') || ':' ||
                      (SELECT count(*) FROM public.game_assignments WHERE organization_id = '1e000000-0000-4000-8000-00000000000a');" 2>/dev/null)" != "1:2:1:2" ]; then
      echo "FAIL revert ${id}: the refused revert changed the database (a column, the job or a game is not as it was)"
      STATUS=1
    else
      echo "  revert ${id}: refused an applied games import in its words (2 records not rolled back, 1 outside club, 1 TIME TBD game) and changed nothing"
    fi
    if ! psql_cmd "UPDATE public.import_application_records SET rolled_back_at = now() WHERE import_job_id = '1e000000-0000-4000-8000-0000000000d1';
              DELETE FROM public.game_assignments WHERE id = '1e000000-0000-4000-8000-0000000000c1';
              DELETE FROM public.teams WHERE id = '1e000000-0000-4000-8000-0000000000b3';
              DELETE FROM public.schedule_tbd WHERE reason = 'imported-without-time';" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the import could not be taken back by hand before the revert"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261122010000's revert never discards a recorded score.** A scored game is planted (a saved game and its row of
  # game_scores) and the revert is run onto it FIRST: it must refuse in its own words, naming the count, and leave the
  # table standing with the score in it. The score is then removed (what clearing it does) and the revert runs again, as
  # every other revert in this set does, below. Every name is synthetic.
  if [ "$id" = "20261122010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('1f000000-0000-4000-8000-00000000000a','Scores Revert Org','scores-revert');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('1f000000-0000-4000-8000-0000000000a1','1f000000-0000-4000-8000-00000000000a','Scores Revert Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('1f000000-0000-4000-8000-0000000000a2','1f000000-0000-4000-8000-00000000000a','1f000000-0000-4000-8000-0000000000a1','Scores Revert Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('1f000000-0000-4000-8000-0000000000b1','1f000000-0000-4000-8000-00000000000a','1f000000-0000-4000-8000-0000000000a2','Revert One'),
                ('1f000000-0000-4000-8000-0000000000b2','1f000000-0000-4000-8000-00000000000a','1f000000-0000-4000-8000-0000000000a2','Revert Two');
              INSERT INTO public.game_assignments (id, organization_id, home_team_id, away_team_id, division, week_index, season_settings_id) VALUES
                ('1f000000-0000-4000-8000-0000000000c1','1f000000-0000-4000-8000-00000000000a','1f000000-0000-4000-8000-0000000000b1','1f000000-0000-4000-8000-0000000000b2','Scores Revert Division',1,'1f000000-0000-4000-8000-0000000000a1');
              INSERT INTO public.game_scores (game_id, organization_id, home_team_id, away_team_id, score_home, score_away) VALUES
                ('1f000000-0000-4000-8000-0000000000c1','1f000000-0000-4000-8000-00000000000a','1f000000-0000-4000-8000-0000000000b1','1f000000-0000-4000-8000-0000000000b2',2,1);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the scored game the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refused 2>&1; then
      echo "FAIL revert ${id}: planted 1 recorded score and the revert ran onto it"
      STATUS=1
    elif ! grep -qF 'game_scores holds 1 score(s): this revert never discards a recorded score.' $SCRATCH/harness_rev_refused; then
      echo "FAIL revert ${id}: refused a recorded score, but not in the words that name the 1 score"
      dump 10 $SCRATCH/harness_rev_refused; STATUS=1
    elif [ "$(psql_cmd "SELECT (SELECT score_home || '-' || score_away FROM public.game_scores WHERE game_id = '1f000000-0000-4000-8000-0000000000c1') || ':' ||
                      (to_regclass('public.current_game_runs') IS NOT NULL) || ':' ||
                      (SELECT (p.prosrc ~ 'game_scores')::text FROM pg_proc p WHERE p.oid = to_regprocedure('public.game_held_ids(uuid[])'));" 2>/dev/null)" != "2-1:true:true" ]; then
      echo "FAIL revert ${id}: the refused revert changed the database (the score, the runs view or the predicate is not as it was)"
      STATUS=1
    else
      echo "  revert ${id}: refused 1 recorded score in its words and changed nothing"
    fi
    if ! psql_cmd "DELETE FROM public.game_scores WHERE game_id = '1f000000-0000-4000-8000-0000000000c1';" >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the planted score could not be removed before the second revert run"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261124010000's revert writes the organization values back into feature_flags and drops the others, counted.**
  # Planted: an organization whose row says true and whose flags lack the key, an organization whose flags still say true
  # but which has no row (an admin unset it after the move), and one division value. After the revert org_flag must
  # read what the resolver read at the organization level (true, false), and the revert must say it dropped one value.
  if [ "$id" = "20261124010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug, feature_flags) VALUES
                ('5d000000-0000-4000-8000-00000000000a','Scope Revert Row','scope-revert-row', jsonb_build_object('score_entry', true)),
                ('5d000000-0000-4000-8000-00000000000b','Scope Revert Unset','scope-revert-unset', jsonb_build_object('standings_count_outside_results', true));
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('5d000000-0000-4000-8000-0000000000a1','5d000000-0000-4000-8000-00000000000a','Scope Revert Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('5d000000-0000-4000-8000-0000000000a2','5d000000-0000-4000-8000-00000000000a','5d000000-0000-4000-8000-0000000000a1','Scope Revert U10');
              INSERT INTO public.scoped_settings (organization_id, key, value) VALUES
                ('5d000000-0000-4000-8000-00000000000a','standings_count_outside_results','true'::jsonb);
              INSERT INTO public.scoped_settings (organization_id, division_id, key, value) VALUES
                ('5d000000-0000-4000-8000-00000000000a','5d000000-0000-4000-8000-0000000000a2','standings_count_outside_results','false'::jsonb);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the settings the revert check requires were never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  # **20261123010000's revert refuses while a practice schedule import is applied, and keeps every practice when it is
  # not.** An applied import is planted (a job, a staged row, a practice it wrote and the application record of it, not
  # rolled back), and the revert is run onto it FIRST: it must refuse in its own words, naming the count, and change
  # nothing. The record is then marked rolled back (the practice is left standing, as one a rollback kept would be) and
  # the revert runs again, as every other revert in this set does, below. Every name is synthetic.
  if [ "$id" = "20261123010000" ]; then
    if ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                ('2a000000-0000-4000-8000-00000000000a','Practice Import Revert Org','practice-import-revert');
              INSERT INTO public.season_settings (id, organization_id, name) VALUES
                ('2a000000-0000-4000-8000-0000000000a1','2a000000-0000-4000-8000-00000000000a','Practice Import Revert Season');
              INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
                ('2a000000-0000-4000-8000-0000000000a2','2a000000-0000-4000-8000-00000000000a','2a000000-0000-4000-8000-0000000000a1','Practice Revert Division');
              INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
                ('2a000000-0000-4000-8000-0000000000b1','2a000000-0000-4000-8000-00000000000a','2a000000-0000-4000-8000-0000000000a2','Practice Revert One');
              INSERT INTO public.locations (id, organization_id, name) VALUES
                ('2a000000-0000-4000-8000-0000000000e1','2a000000-0000-4000-8000-00000000000a','Practice Revert Park');
              INSERT INTO public.fields (id, organization_id, location_id, name) VALUES
                ('2a000000-0000-4000-8000-0000000000e2','2a000000-0000-4000-8000-00000000000a','2a000000-0000-4000-8000-0000000000e1','Practice Revert Field');
              INSERT INTO public.practice_slots (id, organization_id, field_id, day_of_week, start_time, end_time, capacity) VALUES
                ('2a000000-0000-4000-8000-0000000000e3','2a000000-0000-4000-8000-00000000000a','2a000000-0000-4000-8000-0000000000e2','mon','17:00','18:00',1);
              INSERT INTO public.practice_assignments (id, organization_id, team_id, slot_id, practice_slot_id, effective_date_range, source, assigned_via) VALUES
                ('2a000000-0000-4000-8000-0000000000c1','2a000000-0000-4000-8000-00000000000a','2a000000-0000-4000-8000-0000000000b1','2a000000-0000-4000-8000-0000000000e3','2a000000-0000-4000-8000-0000000000e3','[2026-09-07,2026-11-21)','manual','manual');
              INSERT INTO public.import_jobs (id, organization_id, job_type, storage_path, status, season_settings_id) VALUES
                ('2a000000-0000-4000-8000-0000000000d1','2a000000-0000-4000-8000-00000000000a','practice_schedule','imports/x/revert.csv','completed','2a000000-0000-4000-8000-0000000000a1');
              INSERT INTO public.staging_import_rows (organization_id, import_job_id, import_type, source_row_number, raw_payload, normalized_payload, validation_errors) VALUES
                ('2a000000-0000-4000-8000-00000000000a','2a000000-0000-4000-8000-0000000000d1','practice_schedule',1,'{}'::jsonb,NULL,'[]'::jsonb);
              INSERT INTO public.import_application_records (organization_id, import_job_id, import_type, target_table, target_id, operation, previous_payload, applied_payload) VALUES
                ('2a000000-0000-4000-8000-00000000000a','2a000000-0000-4000-8000-0000000000d1','practice_schedule','practice_assignments','2a000000-0000-4000-8000-0000000000c1','inserted',NULL,'{}'::jsonb);" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the applied practice import the revert check requires was never inserted"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
    if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev_refused 2>&1; then
      echo "FAIL revert ${id}: planted an applied practice import (1 record not rolled back) and the revert ran onto it"
      STATUS=1
    elif ! grep -qF 'a practice schedule import is still applied: 1 record(s) not rolled back.' $SCRATCH/harness_rev_refused; then
      echo "FAIL revert ${id}: refused an applied practice import, but not in the words that name the 1 record"
      dump 10 $SCRATCH/harness_rev_refused; STATUS=1
    elif [ "$(psql_cmd "SELECT (SELECT count(*) FROM public.import_jobs WHERE id = '2a000000-0000-4000-8000-0000000000d1') || ':' ||
                      (SELECT count(*) FROM public.practice_assignments WHERE id = '2a000000-0000-4000-8000-0000000000c1') || ':' ||
                      (to_regprocedure('public.apply_practice_import_job(uuid, boolean)') IS NOT NULL);" 2>/dev/null)" != "1:1:true" ]; then
      echo "FAIL revert ${id}: the refused revert changed the database (the job, the practice or a function is not as it was)"
      STATUS=1
    else
      echo "  revert ${id}: refused an applied practice import in its words (1 record not rolled back) and changed nothing"
    fi
    if ! psql_cmd "UPDATE public.import_application_records SET rolled_back_at = now() WHERE import_job_id = '2a000000-0000-4000-8000-0000000000d1';" \
         >$SCRATCH/harness_seed 2>&1; then
      echo "FAIL seeding ${id}: the import's record could not be marked rolled back before the second revert run"
      dump 10 $SCRATCH/harness_seed; STATUS=1; continue
    fi
  fi

  if psql_file "$REPO/docs/sql/${id}_revert.sql" >$SCRATCH/harness_rev 2>&1; then
    echo "PASS revert ${id}"
    grep -E '^(psql:[^ ]+ )?(NOTICE|WARNING):' $SCRATCH/harness_rev |
      sed -E 's/^psql:[^ ]+ //; s/^/  | /' || true
    if [ "$id" = "20260920000000" ]; then
      # **The one revert in this set whose cost is unrecoverable**, so the
      # figure it prints before destroying anything is the check. The seed
      # planted 3 baselines across 2 organisations -- unequal on purpose, and
      # a third organisation holds none, so a count over the wrong table
      # cannot print this line.
      if grep -q 'this revert DESTROYS 3 published baseline(s) across 2 organisation(s)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the published baselines it was about to destroy, and the organisations they span"
      else
        echo "FAIL revert ${id}: planted 3 baselines across 2 organisations and the revert did not warn with those figures"
        STATUS=1
      fi
      # And the store really is gone, read from the catalogue rather than from
      # the revert's own NOTICE. **Three printed tokens, and all three are
      # reachable**: `gone` is the pass, `present` is the failure, and
      # `unreadable` fires when the catalogue lookup itself cannot see a table
      # that is certainly there -- a wrong database, or a lookup that has
      # stopped resolving anything. Without that arm a broken query would
      # print `gone` and be read as a clean revert, which is the reading
      # 20260912000000's gate check records having been caught out by.
      if psql_cmd "SELECT 'STORE-VERDICT:' || CASE
               WHEN to_regclass('public.audit_log') IS NULL THEN 'unreadable'
               WHEN to_regclass('public.publication_baselines') IS NOT NULL THEN 'present'
               ELSE 'gone' END AS verdict;" \
         >$SCRATCH/harness_store 2>&1 && grep -q 'STORE-VERDICT:gone' $SCRATCH/harness_store; then
        echo "  | (checked) publication_baselines is gone from the catalogue after the revert"
      else
        echo "FAIL revert ${id}: publication_baselines survived its own revert"
        dump 10 $SCRATCH/harness_store; STATUS=1
      fi
    fi
    if [ "$id" = "20260923000000" ]; then
      # The seed planted 3 rows across 2 teams, 1 of them ended -- all three
      # figures distinct, so a count over the wrong column cannot print this.
      if grep -q 'this revert DESTROYS 3 coach assignment row(s) across 2 team(s); 1 of them are ENDED' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the coach assignment rows it was about to destroy, the teams they span, and the ended ones"
      else
        echo "FAIL revert ${id}: planted 3 assignment rows across 2 teams, 1 ended, and the revert did not warn with those figures"
        STATUS=1
      fi
    fi
    if [ "$id" = "20260924000000" ]; then
      # The seed planted 3 superseded rows on 2 runs, plus a run holding none.
      if grep -q '3 superseded row(s) recorded on 2 run(s) stay deleted' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the superseded practice rows it leaves deleted, and the runs recording them"
      else
        echo "FAIL revert ${id}: planted 3 superseded rows on 2 runs (and 1 empty run) and the revert did not warn with those figures"
        STATUS=1
      fi
      # Read from the catalogue, not from the revert's own NOTICE: a statement
      # drifting after its verification block is only visible from outside.
      if psql_cmd "SELECT 'WRITER-VERDICT:' || CASE
               WHEN count(*) = 0 THEN 'unreadable'
               WHEN count(*) = 1 AND max(pg_get_function_result(p.oid)) = 'uuid'
                    AND max(p.prosrc) NOT LIKE '%DELETE FROM public.practice_assignments%' THEN 'restored'
               ELSE 'wrong' END
             FROM pg_proc p
            WHERE p.pronamespace = 'public'::regnamespace
              AND p.proname = 'persist_practice_schedule';" \
         >$SCRATCH/harness_writer 2>&1 && grep -q 'WRITER-VERDICT:restored' $SCRATCH/harness_writer; then
        echo "  | (checked) exactly one public.persist_practice_schedule survives the revert, returning uuid, and it no longer prunes"
      else
        echo "FAIL revert ${id}: the pruning writer, or a second overload, survived its own revert"
        dump 10 $SCRATCH/harness_writer; STATUS=1
      fi
    fi
    if [ "$id" = "20260929000000" ]; then
      # Refused above with archive mode off; here it archived all 3 onto the
      # one seeded run. Read back from the run, not only from the NOTICE.
      if grep -q 'archived 3 practice exception(s), 2 unresolved, onto 1 run(s)' $SCRATCH/harness_rev &&
         psql_cmd "SELECT 'ARCHIVE-VERDICT:' || jsonb_array_length(results->'archived_exceptions')
                     FROM public.scheduler_runs WHERE id = 'f9999999-9999-4999-8999-9999999999a5'" \
           >$SCRATCH/harness_archive 2>&1 && grep -q 'ARCHIVE-VERDICT:3' $SCRATCH/harness_archive; then
        echo "  | (checked) the writer-v3 revert refused while 2 unresolved practice exceptions existed, then archived all 3 onto their run before dropping the table"
      else
        echo "FAIL revert ${id}: planted 3 exceptions (2 unresolved) on 1 run and the revert did not archive them onto it"
        STATUS=1
      fi
    fi
    if [ "$id" = "20261002000000" ]; then
      # Refused above with archive mode off; here it archived the 2 daylight
      # rows onto the seeded run and kept the `contended` one. Read back from
      # the run and the table, not only from the NOTICE.
      if grep -q 'archived 2 daylight practice exception(s), 1 live, onto 1 run(s)' $SCRATCH/harness_rev &&
         psql_cmd "SELECT 'ARCHIVE-VERDICT:' || jsonb_array_length(sr.results->'archived_exceptions')
                          || ':' || (SELECT count(*) FROM public.practice_exceptions pe
                                      WHERE pe.run_id = sr.id AND pe.tbd_reason = 'contended')
                     FROM public.scheduler_runs sr WHERE sr.id = 'f6b00000-0000-4000-8000-0000000000a5'" \
           >$SCRATCH/harness_archive 2>&1 && grep -q 'ARCHIVE-VERDICT:2:1' $SCRATCH/harness_archive; then
        echo "  | (checked) the daylight-exceptions revert refused while 2 daylight exceptions existed, then archived both onto their run and kept the older exception"
      else
        echo "FAIL revert ${id}: planted 2 daylight exceptions and 1 older one on 1 run and the revert did not archive exactly the 2 onto it"
        dump 10 $SCRATCH/harness_archive; STATUS=1
      fi
      # The old writer and CHECKs, read from the catalogue rather than from
      # the revert's own NOTICE. `unreadable` fires when the lookup finds no
      # writer at all, so a broken query cannot read as a clean revert.
      if psql_cmd "SELECT 'WRITER-VERDICT:' || CASE
               WHEN count(*) = 0 THEN 'unreadable'
               WHEN count(*) = 1 AND max(p.prosrc) NOT LIKE '%new_assignment%'
                    AND max(p.prosrc) LIKE '%practice_exceptions%'
                    AND (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
                          WHERE c.conname = 'practice_exceptions_tbd_reason_check') NOT LIKE '%sunset%'
                    AND (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
                          WHERE c.conname = 'practice_exceptions_cause_kind_check') NOT LIKE '%daylight%'
                 THEN 'restored'
               ELSE 'wrong' END
             FROM pg_proc p
            WHERE p.pronamespace = 'public'::regnamespace
              AND p.proname = 'persist_practice_schedule';" \
         >$SCRATCH/harness_writer 2>&1 && grep -q 'WRITER-VERDICT:restored' $SCRATCH/harness_writer; then
        echo "  | (checked) the daylight-exceptions revert leaves exactly one persist_practice_schedule, the 20260929000000 writer without new_assignment, and the old tbd_reason and cause_kind CHECKs"
      else
        echo "FAIL revert ${id}: the 20261002000000 writer or CHECKs survived their own revert"
        dump 10 $SCRATCH/harness_writer; STATUS=1
      fi
    fi
    if [ "$id" = "20260930000000" ]; then
      # The seed planted 3 venues with coordinates across 2 organisations,
      # and 1 without -- all figures distinct.
      if grep -q 'this revert DESTROYS the coordinates of 3 venue(s) across 2 organisation(s)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the venue coordinates it was about to destroy, and the organisations they span"
      else
        echo "FAIL revert ${id}: planted 3 venues with coordinates across 2 organisations (and 1 without) and the revert did not warn with those figures"
        STATUS=1
      fi
    fi
    if [ "$id" = "20261001000000" ]; then
      # The revert re-adds both columns, nullable, with their original types.
      if psql_cmd "SELECT 'COLUMNS-VERDICT:' || count(*) FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'coaches' AND is_nullable = 'YES'
                      AND ((column_name = 'preferred_practice_days' AND udt_name = '_day_of_week')
                        OR (column_name = 'preferred_practice_window' AND udt_name = 'tsrange'))" \
           >$SCRATCH/harness_cols 2>&1 && grep -q 'COLUMNS-VERDICT:2' $SCRATCH/harness_cols; then
        echo "  | (checked) the revert re-adds coaches.preferred_practice_days and _window, nullable, with their original types"
      else
        echo "FAIL revert ${id}: the revert did not re-add both preferred_practice columns, nullable, with their original types"
        dump 10 $SCRATCH/harness_cols; STATUS=1
      fi
      # The forward migration's guard: with the columns back and ONE coach
      # holding a value, re-applying the drop must refuse and drop nothing.
      # The coach is synthetic (an @example.test address, no real person).
      if psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
                  ('ed000000-0000-4000-8000-00000000000a','Preference Column Org','preference-column-org');
                INSERT INTO public.coaches (organization_id, full_name, email, preferred_practice_days) VALUES
                  ('ed000000-0000-4000-8000-00000000000a','Harness Coach','harness.coach@example.test',
                   ARRAY['tue']::public.day_of_week[]);" >$SCRATCH/harness_seed 2>&1; then
        if psql_file "$REPO/supabase/migrations/20261001000000_drop_coach_preferred_practice_columns.sql" \
             >$SCRATCH/harness_reapply 2>&1; then
          echo "FAIL revert ${id}: re-applying the drop while a coach holds a preferred_practice value SUCCEEDED -- the value was destroyed"
          STATUS=1
        elif grep -q 'refusing to drop coaches.preferred_practice_days/_window: 1 coach(es) hold a value' $SCRATCH/harness_reapply &&
             psql_cmd "SELECT 'SURVIVED:' || count(*) FROM information_schema.columns
                        WHERE table_schema = 'public' AND table_name = 'coaches'
                          AND column_name IN ('preferred_practice_days', 'preferred_practice_window')" \
               >$SCRATCH/harness_cols 2>&1 && grep -q 'SURVIVED:2' $SCRATCH/harness_cols; then
          echo "  | (checked) the drop refuses while any coach holds a preferred_practice value, and both columns survive"
        else
          echo "FAIL revert ${id}: re-applying the drop over a held value did not refuse with the count, or dropped a column anyway"
          dump 10 $SCRATCH/harness_reapply; STATUS=1
        fi
      else
        echo "FAIL seeding ${id}: the coach holding a preferred_practice value was never inserted"
        dump 10 $SCRATCH/harness_seed; STATUS=1
      fi
    fi
    if [ "$id" = "20261004000000" ]; then
      # The wrapper gone and the writer untouched, read from the catalogue
      # rather than from the revert's own NOTICE. `unreadable` fires when the
      # lookup finds no writer at all, so a broken query cannot read as clean.
      if psql_cmd "SELECT 'ENACT-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                        AND p.proname = 'persist_practice_schedule') = 0 THEN 'unreadable'
               WHEN EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                        AND p.proname = 'enact_practice_recommendation') THEN 'present'
               WHEN (SELECT max(p.prosrc) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                        AND p.proname = 'persist_practice_schedule') LIKE '%new_assignment%' THEN 'gone'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_enact 2>&1 && grep -q 'ENACT-VERDICT:gone' $SCRATCH/harness_enact; then
        echo "  | (checked) the enact revert drops enact_practice_recommendation and leaves the 20261002000000 writer in place"
      else
        echo "FAIL revert ${id}: the enact wrapper survived its own revert, or the writer did not"
        dump 10 $SCRATCH/harness_enact; STATUS=1
      fi
    fi
    if [ "$id" = "20261007000000" ]; then
      # The wrapper body read back from the catalogue, not from the revert's
      # own NOTICE: md5 of the 20261004000000 dollar-quoted text, SECURITY
      # INVOKER, and the helper gone. `missing` fires when the lookup finds no
      # wrapper, so a broken query cannot read as restored.
      if psql_cmd "SELECT 'BLACKOUT-ENACT-VERDICT:' || CASE
               WHEN to_regprocedure('public.enact_practice_recommendation(jsonb, jsonb, jsonb, jsonb, jsonb, text, jsonb)') IS NULL THEN 'missing'
               WHEN to_regprocedure('public.enact_lock_cause_row(uuid, text, uuid)') IS NOT NULL THEN 'helper-present'
               WHEN (SELECT md5(p.prosrc) = '67175ed38f1c3852813e7eda745920a5' AND NOT p.prosecdef
                       FROM pg_proc p
                      WHERE p.oid = 'public.enact_practice_recommendation(jsonb, jsonb, jsonb, jsonb, jsonb, text, jsonb)'::regprocedure)
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_enact_bo 2>&1 && grep -q 'BLACKOUT-ENACT-VERDICT:restored' $SCRATCH/harness_enact_bo; then
        echo "  | (checked) the blackout enact revert restores the 20261004000000 enact_practice_recommendation body byte for byte, SECURITY INVOKER, and drops enact_lock_cause_row"
      else
        echo "FAIL revert ${id}: the blackout enact revert did not restore the retirement-only wrapper body, or left enact_lock_cause_row behind"
        dump 10 $SCRATCH/harness_enact_bo; STATUS=1
      fi
    fi
    if [ "$id" = "20261005000000" ]; then
      # The body read back from the catalogue, not from the revert's own
      # NOTICE: md5 of the 20260504070000 dollar-quoted text, and the posture.
      # `missing` fires when the lookup finds no function, so a broken query
      # cannot read as restored.
      if psql_cmd "SELECT 'RSVP-VERDICT:' || CASE
               WHEN to_regprocedure('public.upsert_team_event_rsvp(uuid, uuid, uuid, text, date, text)') IS NULL THEN 'missing'
               WHEN (SELECT md5(p.prosrc) = '1e07e31e5b2f9391a8a4b7a2d83d3e0e' AND p.prosecdef
                            AND p.proconfig = ARRAY['search_path=public']
                       FROM pg_proc p
                      WHERE p.oid = 'public.upsert_team_event_rsvp(uuid, uuid, uuid, text, date, text)'::regprocedure)
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_rsvp 2>&1 && grep -q 'RSVP-VERDICT:restored' $SCRATCH/harness_rsvp; then
        echo "  | (checked) the RSVP revert restores the 20260504070000 upsert_team_event_rsvp body byte for byte, SECURITY DEFINER with search_path=public"
      else
        echo "FAIL revert ${id}: the RSVP revert did not restore the previous upsert_team_event_rsvp body and posture"
        dump 10 $SCRATCH/harness_rsvp; STATUS=1
      fi
    fi
    if [ "$id" = "20261018050000" ]; then
      # The body read back from the catalogue, not from the revert's own
      # NOTICE: md5 of the 20260522130000 dollar-quoted text (the body
      # production runs, read back 2026-10-18), and the posture. `missing`
      # fires when the lookup finds no function, so a broken query cannot read
      # as restored.
      if psql_cmd "SELECT 'IMPORT-JOB-VERDICT:' || CASE
               WHEN to_regprocedure('public.create_import_job(uuid, text, text)') IS NULL THEN 'missing'
               WHEN (SELECT md5(p.prosrc) = '08b6ffefe1e48615a786a64449128386' AND p.prosecdef
                            AND p.proconfig = ARRAY['search_path=public']
                       FROM pg_proc p
                      WHERE p.oid = 'public.create_import_job(uuid, text, text)'::regprocedure)
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_import_job 2>&1 && grep -q 'IMPORT-JOB-VERDICT:restored' $SCRATCH/harness_import_job; then
        echo "  | (checked) the create_import_job revert restores the 20260522130000 body byte for byte, SECURITY DEFINER with search_path=public"
      else
        echo "FAIL revert ${id}: the create_import_job revert did not restore the previous body and posture"
        dump 10 $SCRATCH/harness_import_job; STATUS=1
      fi
    fi
    if [ "$id" = "20261018070000" ]; then
      # Both bodies read back from the catalogue, not from the revert's own
      # NOTICE: md5 of the 20260923000000 and 20260503030000 dollar-quoted
      # texts (the bodies production ran before this change, read back
      # 2026-10-18), and the posture. `missing` fires when the lookup finds
      # either function absent, so a broken query cannot read as restored.
      if psql_cmd "SELECT 'SAVE-RPC-VERDICT:' || CASE
               WHEN to_regprocedure('public.persist_team_schedule(jsonb, jsonb, jsonb)') IS NULL
                 OR to_regprocedure('public.persist_game_schedule(jsonb, jsonb)') IS NULL THEN 'missing'
               WHEN (SELECT count(*) FROM pg_proc p
                      WHERE p.prosecdef AND p.proconfig = ARRAY['search_path=public']
                        AND ((p.oid = 'public.persist_team_schedule(jsonb, jsonb, jsonb)'::regprocedure
                              AND md5(p.prosrc) = '8c4b31f70f0bbfb68c1c09d24e2f6d89')
                          OR (p.oid = 'public.persist_game_schedule(jsonb, jsonb)'::regprocedure
                              AND md5(p.prosrc) = '2beda365936ae8964338bcf6f2deb5ba'))) = 2
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_save_rpcs 2>&1 && grep -q 'SAVE-RPC-VERDICT:restored' $SCRATCH/harness_save_rpcs; then
        echo "  | (checked) the save-audit revert restores the 20260923000000 persist_team_schedule and 20260503030000 persist_game_schedule bodies byte for byte, SECURITY DEFINER with search_path=public"
      else
        echo "FAIL revert ${id}: the save-audit revert did not restore both previous save RPC bodies and their posture"
        dump 10 $SCRATCH/harness_save_rpcs; STATUS=1
      fi
    fi
    if [ "$id" = "20261019010000" ]; then
      # The body read back from the catalogue, not from the revert's own
      # NOTICE: md5 of the 20260602010000 dollar-quoted text, the posture, no
      # throttle left in it, the index gone, and registrations back to its one
      # FOR ALL policy. `missing` fires when the
      # lookup finds no function, so a broken query cannot read as restored.
      if psql_cmd "SELECT 'SUBMIT-REG-VERDICT:' || CASE
               WHEN to_regprocedure('public.submit_registration(uuid, uuid, uuid, jsonb, uuid, text, text)') IS NULL THEN 'missing'
               WHEN to_regclass('public.registrations_profile_form_created_idx') IS NOT NULL THEN 'index-left'
               WHEN (SELECT array_agg(polname::text || ':' || polcmd::text ORDER BY polname)
                       FROM pg_policy WHERE polrelid = 'public.registrations'::regclass)
                    IS DISTINCT FROM ARRAY['registrations_user_own_or_admin:*'] THEN 'policies-wrong'
               WHEN (SELECT md5(p.prosrc) = '311952a6b46dec9141313d13789dad12' AND p.prosecdef
                            AND p.proconfig = ARRAY['search_path=public']
                       FROM pg_proc p
                      WHERE p.oid = 'public.submit_registration(uuid, uuid, uuid, jsonb, uuid, text, text)'::regprocedure)
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_submit_reg 2>&1 && grep -q 'SUBMIT-REG-VERDICT:restored' $SCRATCH/harness_submit_reg; then
        echo "  | (checked) the submit_registration revert restores the 20260602010000 body byte for byte, SECURITY DEFINER with search_path=public, drops the throttle index, and restores the one FOR ALL registrations policy"
      else
        echo "FAIL revert ${id}: the submit_registration revert did not restore the previous body and posture"
        dump 10 $SCRATCH/harness_submit_reg; STATUS=1
      fi
    fi
    if [ "$id" = "20261020010000" ]; then
      # The body read back from the catalogue, not from the revert's own
      # NOTICE: md5 of production's prosrc before the change (the
      # 20260407000000 body without its comment lines, read back 2026-10-20),
      # the posture, and the key's index and column gone. `missing` fires when
      # the lookup finds no function, so a broken query cannot read as restored.
      if psql_cmd "SELECT 'EVAL-RUN-VERDICT:' || CASE
               WHEN to_regprocedure('public.persist_evaluation_run(jsonb, jsonb, jsonb)') IS NULL THEN 'missing'
               WHEN to_regclass('public.evaluation_runs_org_idempotency_key_idx') IS NOT NULL THEN 'index-left'
               WHEN EXISTS (SELECT 1 FROM pg_attribute
                             WHERE attrelid = 'public.evaluation_runs'::regclass
                               AND attname = 'idempotency_key' AND NOT attisdropped) THEN 'column-left'
               WHEN (SELECT md5(p.prosrc) = '9184eba3248acce85fa1ccdd64ccddde' AND p.prosecdef
                            AND p.proconfig = ARRAY['search_path=public']
                       FROM pg_proc p
                      WHERE p.oid = 'public.persist_evaluation_run(jsonb, jsonb, jsonb)'::regprocedure)
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_eval_run 2>&1 && grep -q 'EVAL-RUN-VERDICT:restored' $SCRATCH/harness_eval_run; then
        echo "  | (checked) the persist_evaluation_run revert restores production's pre-change body byte for byte, SECURITY DEFINER with search_path=public, and drops the idempotency index and column"
      else
        echo "FAIL revert ${id}: the persist_evaluation_run revert did not restore the previous body and posture, or left the idempotency key behind"
        dump 10 $SCRATCH/harness_eval_run; STATUS=1
      fi
    fi
    if [ "$id" = "20261020020000" ]; then
      # The body read back from the catalogue: md5 of production's prosrc
      # before the change (the 20260726000300 body byte for byte, read back
      # 2026-10-20), the posture, and both dropped columns back. `missing`
      # fires when the lookup finds no function, so a broken query cannot read
      # as restored.
      if psql_cmd "SELECT 'NO-MEDICAL-VERDICT:' || CASE
               WHEN to_regprocedure('public.finalize_import_job(uuid, jsonb)') IS NULL THEN 'missing'
               WHEN (SELECT count(*) FROM pg_attribute
                      WHERE attrelid = 'public.players'::regclass
                        AND attname IN ('medical_info', 'emergency_contacts')
                        AND NOT attisdropped) <> 2 THEN 'columns-missing'
               WHEN (SELECT md5(p.prosrc) = '32e607cb8154b91fb7b3cda8e3265ee7' AND p.prosecdef
                            AND p.proconfig = ARRAY['search_path=public']
                       FROM pg_proc p
                      WHERE p.oid = 'public.finalize_import_job(uuid, jsonb)'::regprocedure)
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_no_medical 2>&1 && grep -q 'NO-MEDICAL-VERDICT:restored' $SCRATCH/harness_no_medical; then
        echo "  | (checked) the finalize_import_job revert restores production's pre-change body byte for byte, SECURITY DEFINER with search_path=public, and both medical columns"
      else
        echo "FAIL revert ${id}: the finalize_import_job revert did not restore the previous body and posture, or left a medical column out"
        dump 10 $SCRATCH/harness_no_medical; STATUS=1
      fi
    fi
    if [ "$id" = "20261020030000" ]; then
      # The three bodies read back from the catalogue against production's
      # before the change (read back 2026-10-20), their posture, and no policy
      # in public naming staff. `missing` fires when a lookup finds no
      # function, so a broken query cannot read as restored.
      if psql_cmd "SELECT 'STAFF-ADMIN-VERDICT:' || CASE
               WHEN to_regprocedure('public.is_org_admin(uuid)') IS NULL
                 OR to_regprocedure('public.admin_remove_member(uuid, uuid)') IS NULL
                 OR to_regprocedure('public.admin_change_member_role(uuid, uuid, text)') IS NULL THEN 'missing'
               WHEN EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public'
                             AND (coalesce(qual, '') || coalesce(with_check, '')) LIKE '%''staff''%') THEN 'policy-left'
               WHEN (SELECT bool_and(p.prosecdef AND p.proconfig = ARRAY['search_path=public'])
                            AND array_agg(md5(p.prosrc) ORDER BY p.proname)
                                = ARRAY['4ea420746df7e9f34a01614999811b5f',
                                        '75a16391fa48fcc6b045ede4f482a634',
                                        '3ea7674ca3cd4876d38129798d1f98d4']
                       FROM pg_proc p
                      WHERE p.oid IN ('public.is_org_admin(uuid)'::regprocedure,
                                      'public.admin_remove_member(uuid, uuid)'::regprocedure,
                                      'public.admin_change_member_role(uuid, uuid, text)'::regprocedure))
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_staff_admin 2>&1 && grep -q 'STAFF-ADMIN-VERDICT:restored' $SCRATCH/harness_staff_admin; then
        echo "  | (checked) the staff-is-admin revert restores the three functions' pre-change bodies byte for byte, SECURITY DEFINER with search_path=public, and leaves no policy naming staff"
      else
        echo "FAIL revert ${id}: the staff-is-admin revert did not restore the three functions, or left a policy naming staff"
        dump 10 $SCRATCH/harness_staff_admin; STATUS=1
      fi
    fi
    if [ "$id" = "20261020040000" ]; then
      # The function gone and the table-level UPDATE grant back, read from the
      # catalogue. `table-grant-missing` names the half that did not come back.
      if psql_cmd "SELECT 'IDENTITY-VERDICT:' || CASE
               WHEN to_regprocedure('public.link_my_coach_record()') IS NOT NULL THEN 'function-left'
               WHEN NOT has_table_privilege('authenticated', 'public.profiles', 'UPDATE')
                 OR NOT has_table_privilege('anon', 'public.profiles', 'UPDATE') THEN 'table-grant-missing'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_identity 2>&1 && grep -q 'IDENTITY-VERDICT:restored' $SCRATCH/harness_identity; then
        echo "  | (checked) the identity revert drops link_my_coach_record and restores the table-level UPDATE grant on profiles to anon and authenticated"
      else
        echo "FAIL revert ${id}: the identity revert left link_my_coach_record or did not restore the profiles UPDATE grant"
        dump 10 $SCRATCH/harness_identity; STATUS=1
      fi
    fi
    if [ "$id" = "20261021010000" ]; then
      # Every function and contact card column gone, read from the catalogue.
      if psql_cmd "SELECT 'READS-VERDICT:' || CASE
               WHEN to_regprocedure('public.get_team_roster(uuid)') IS NOT NULL
                 OR to_regprocedure('public.get_team_staff(uuid)') IS NOT NULL
                 OR to_regprocedure('public.get_coach_directory(uuid)') IS NOT NULL
                 OR to_regprocedure('public.link_my_guardian_records()') IS NOT NULL
                 OR to_regprocedure('public.guardian_contacts_view(uuid,jsonb,boolean)') IS NOT NULL
                 OR to_regprocedure('public.is_current_team_coach(uuid)') IS NOT NULL
                 OR to_regprocedure('public.is_team_guardian(uuid)') IS NOT NULL
                 OR to_regprocedure('public.get_my_coached_team_ids(uuid)') IS NOT NULL
                 OR to_regprocedure('public.coached_team_ids_of(uuid,uuid)') IS NOT NULL
                 OR to_regprocedure('public.admin_get_coached_team_ids(uuid,uuid)') IS NOT NULL
                 OR to_regprocedure('public.org_flag(uuid,text,boolean)') IS NOT NULL
                 OR to_regprocedure('public.set_my_contact_card(text,text,boolean)') IS NOT NULL
                 OR to_regprocedure('public.team_local_today(uuid)') IS NOT NULL THEN 'function-left'
               WHEN EXISTS (SELECT 1 FROM information_schema.columns
                             WHERE table_schema = 'public'
                               AND ((table_name = 'profiles'
                                     AND column_name IN ('contact_phone', 'contact_email', 'share_contact'))
                                 OR (table_name = 'profile_players' AND column_name = 'matched_email')))
                 THEN 'column-left'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_reads 2>&1 && grep -q 'READS-VERDICT:restored' $SCRATCH/harness_reads; then
        echo "  | (checked) the server-side reads revert drops every read, helper and contact card column"
      else
        echo "FAIL revert ${id}: the server-side reads revert left a function or a contact card column"
        dump 10 $SCRATCH/harness_reads; STATUS=1
      fi
    fi
    if [ "$id" = "20261021020000" ]; then
      # The member-wide reads back by name, the token columns back on teams and
      # the table gone, and the three function bodies byte for byte: the md5s
      # are production's, read 2026-10-21 (the revert restores production's
      # own rotate_calendar_token text, which differs from its migration file).
      if psql_cmd "SELECT 'RESTRICT-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM pg_policies WHERE schemaname = 'public' AND (tablename, policyname) IN (
                       ('players', 'players_select_member'), ('team_players', 'team_players_select_member'),
                       ('coaches', 'Coaches: members access'),
                       ('team_coach_assignments', 'Team coach assignments: members read'),
                       ('profile_players', 'Profile Players: users view own'),
                       ('staging_players', 'staging_players_select_member'),
                       ('staging_import_rows', 'Staging Import Rows: members can view'))) <> 7 THEN 'policies-missing'
               WHEN to_regclass('public.team_calendar_tokens') IS NOT NULL THEN 'table-left'
               WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
                       AND table_name = 'teams' AND column_name IN ('calendar_token', 'calendar_token_expires_at')
                       AND is_nullable = 'NO') <> 2 THEN 'columns-missing'
               WHEN md5(pg_get_functiondef('public.update_game_score(uuid,uuid,smallint,smallint,jsonb)'::regprocedure))
                    <> '7d683ee6443ed1ca2faf9b29ac8b5d34' THEN 'score-body:' || md5(pg_get_functiondef('public.update_game_score(uuid,uuid,smallint,smallint,jsonb)'::regprocedure))
               WHEN md5(pg_get_functiondef('public.rotate_calendar_token(uuid)'::regprocedure))
                    <> 'd47c818320136fa14dee844ada7ab955' THEN 'rotate-body:' || md5(pg_get_functiondef('public.rotate_calendar_token(uuid)'::regprocedure))
               WHEN md5(pg_get_functiondef('public.reconcile_prod_rls_drift()'::regprocedure))
                    <> '01cb96b8daef392da71b62d0c561b711' THEN 'reconcile-body:' || md5(pg_get_functiondef('public.reconcile_prod_rls_drift()'::regprocedure))
               ELSE 'restored' END;" \
         >$SCRATCH/harness_restrict 2>&1 && grep -q 'RESTRICT-VERDICT:restored' $SCRATCH/harness_restrict; then
        echo "  | (checked) the restriction revert restores the seven member-wide read policies, the calendar token columns on teams, and the three function bodies byte for byte"
      else
        echo "FAIL revert ${id}: the restriction revert left a policy, the token table or a function body different from before"
        dump 10 $SCRATCH/harness_restrict; STATUS=1
      fi
    fi
    if [ "$id" = "20261021030000" ]; then
      # Both bodies byte for byte: admin_delete_team as production ran it (md5
      # read 2026-10-21; its migration file's text differs) and
      # upsert_team_event_rsvp as 20261005000000 defined it.
      if psql_cmd "SELECT 'DELTEAM-VERDICT:' || CASE
               WHEN md5(pg_get_functiondef('public.admin_delete_team(uuid)'::regprocedure))
                    <> '83448d4265528e033924d035a4a40c04' THEN 'delete-body:' || md5(pg_get_functiondef('public.admin_delete_team(uuid)'::regprocedure))
               WHEN md5(pg_get_functiondef('public.upsert_team_event_rsvp(uuid, uuid, uuid, text, date, text)'::regprocedure))
                    <> '867b3603e208b86387cf9122a2572243' THEN 'rsvp-body:' || md5(pg_get_functiondef('public.upsert_team_event_rsvp(uuid, uuid, uuid, text, date, text)'::regprocedure))
               ELSE 'restored' END;" \
         >$SCRATCH/harness_delteam 2>&1 && grep -q 'DELTEAM-VERDICT:restored' $SCRATCH/harness_delteam; then
        echo "  | (checked) the team-delete revert restores admin_delete_team and upsert_team_event_rsvp byte for byte"
      else
        echo "FAIL revert ${id}: the team-delete revert left admin_delete_team or upsert_team_event_rsvp different from before"
        dump 10 $SCRATCH/harness_delteam; STATUS=1
      fi
    fi
    if [ "$id" = "20261021040000" ]; then
      # No function pinned to UTC, the 79 column defaults back on the idiom,
      # and fail_stale_import_jobs as production ran it (md5 read 2026-10-21).
      if psql_cmd "SELECT 'UTC-VERDICT:' || CASE
               WHEN EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                             AND EXISTS (SELECT 1 FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) c
                                          WHERE lower(c) = 'timezone=utc')) THEN 'still-pinned'
               WHEN (SELECT count(*) FROM pg_attrdef d JOIN pg_class c ON c.oid = d.adrelid
                      WHERE c.relnamespace = 'public'::regnamespace
                        AND pg_get_expr(d.adbin, d.adrelid) = 'timezone(''utc''::text, now())') <> 79 THEN 'defaults:'
                    || (SELECT count(*) FROM pg_attrdef d JOIN pg_class c ON c.oid = d.adrelid
                         WHERE c.relnamespace = 'public'::regnamespace
                           AND pg_get_expr(d.adbin, d.adrelid) = 'timezone(''utc''::text, now())')
               WHEN md5(pg_get_functiondef('public.fail_stale_import_jobs(uuid,timestamptz)'::regprocedure))
                    <> '3769fe4ed61e117129300d27ee9f5fe4' THEN 'stale-body:' || md5(pg_get_functiondef('public.fail_stale_import_jobs(uuid,timestamptz)'::regprocedure))
               ELSE 'restored' END;" \
         >$SCRATCH/harness_utc 2>&1 && grep -q 'UTC-VERDICT:restored' $SCRATCH/harness_utc; then
        echo "  | (checked) the UTC revert unpins every function, restores the 79 column defaults, and restores fail_stale_import_jobs byte for byte"
      else
        echo "FAIL revert ${id}: the UTC revert left a pin, a column default or fail_stale_import_jobs different from before"
        dump 10 $SCRATCH/harness_utc; STATUS=1
      fi
    fi
    if [ "$id" = "20261022010000" ]; then
      # Structure only (the purge cannot be undone): both finalizers back to
      # the bodies before the allowlist -- 20261020020000's finalize_import_job
      # and 20260726000300's finalize_coach_import_job, md5 of prosrc computed
      # from those files 2026-10-22 -- still pinned to UTC; the custom-attributes
      # trigger function back to 20260405120000's body (md5 computed from that
      # file, trailing spaces aside: the revert carries none, for git diff
      # --check) with its search_path; the six new functions and the new retention
      # job gone, and cleanup-staging-players back on its 20260416000002 command. `missing` fires when a lookup
      # finds no function, so a broken query cannot read as restored.
      if psql_cmd "SELECT 'ALLOWLIST-VERDICT:' || CASE
               WHEN to_regprocedure('public.finalize_import_job(uuid, jsonb)') IS NULL
                 OR to_regprocedure('public.finalize_coach_import_job(uuid, jsonb)') IS NULL THEN 'missing'
               WHEN to_regprocedure('public.import_declared_attributes(jsonb, jsonb)') IS NOT NULL
                 OR to_regprocedure('public.import_declared_fields(uuid, text)') IS NOT NULL
                 OR to_regprocedure('public.import_kept_player_attributes(jsonb, jsonb)') IS NOT NULL
                 OR to_regprocedure('public.import_allowed_payload(text, jsonb, jsonb)') IS NOT NULL
                 OR to_regprocedure('public.import_allowed_keys(text)') IS NOT NULL
                 OR to_regprocedure('public.minimise_import_people_data()') IS NOT NULL THEN 'new-functions-left'
               WHEN EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'cleanup-staging-import-rows') THEN 'cron-left'
               WHEN NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'cleanup-staging-players'
                                   AND btrim(command) = 'DELETE FROM public.staging_players WHERE created_at < now() - interval ''30 days''')
                 THEN 'players-cron'
               WHEN (SELECT md5(regexp_replace(p.prosrc, '[ \t]+\n', E'\n', 'g')) <> '130088e86b2bfe2d701f156adfd9d4c0' OR p.prosecdef
                            OR p.proconfig IS DISTINCT FROM ARRAY['search_path=public']
                       FROM pg_proc p
                      WHERE p.oid = 'public.validate_custom_attributes()'::regprocedure) THEN 'trigger'
               WHEN (SELECT count(*) FROM pg_proc p
                      WHERE p.prosecdef
                        AND p.proconfig = ARRAY['search_path=public', 'TimeZone=UTC']
                        AND ((p.oid = 'public.finalize_import_job(uuid, jsonb)'::regprocedure
                              AND md5(p.prosrc) = 'cdd20848e435a09c75730247519a4b69')
                          OR (p.oid = 'public.finalize_coach_import_job(uuid, jsonb)'::regprocedure
                              AND md5(p.prosrc) = '0535034115867366d8faf327e3ebece3'))) = 2
                 THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_allowlist 2>&1 && grep -q 'ALLOWLIST-VERDICT:restored' $SCRATCH/harness_allowlist; then
        echo "  | (checked) the allowlist revert restores both finalizers' previous bodies byte for byte and the custom-attributes trigger's bar trailing spaces, drops the six new functions and the new retention job, and restores the staging_players job"
      else
        echo "FAIL revert ${id}: the allowlist revert did not restore both finalizers' or the trigger's previous bodies and posture, left a new function or the new retention job, or did not restore the staging_players job"
        dump 10 $SCRATCH/harness_allowlist; STATUS=1
      fi
    fi
    if [ "$id" = "20261022020000" ]; then
      # Structure only (the dropped rows cannot come back). One fingerprint of
      # every object the migration dropped or replaced, read off the catalogue:
      # the ten functions (signature, security, volatility, SET clauses, result,
      # arguments, sorted grants, comment, md5 of the body), the two tables and
      # the view (kind, row security, sorted grants, options, view definition),
      # their columns and the three players columns (type, NOT NULL, default,
      # comment), the tables' constraints, index, triggers and policies. The
      # expected md5 was read 2026-10-22 off a build at 20261022010000 with the
      # same query; a lookup that finds nothing hashes differently, so an empty
      # read cannot pass.
      if psql_cmd "SELECT 'REGISTRATION-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) = '00b38107fd66e454be5b846f870dff66'
               THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('submit_registration', 'admin_create_registration_form', 'admin_update_registration_form',
                           'admin_delete_registration_form', 'admin_update_registration_medical_status',
                           'get_team_portal_medical_status', 'coach_update_player_compliance',
                           'sanitize_player_patch', 'apply_player_patch', 'finalize_import_job')
      UNION ALL
      SELECT 'c|' || c.relname || '|' || c.relkind::text || '|' || c.relrowsecurity || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(c.relacl) e), '') || '|'
             || coalesce(array_to_string(c.reloptions, ','), '') || '|'
             || CASE WHEN c.relkind = 'v' THEN pg_get_viewdef(c.oid) ELSE '' END
        FROM pg_class c
       WHERE c.relnamespace = 'public'::regnamespace
         AND c.relname IN ('registration_forms', 'registrations', 'view_compliance_stats')
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
             || CASE WHEN c.relname = 'players' THEN '' ELSE '|' || a.attnum END
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND (c.relname IN ('registration_forms', 'registrations', 'view_compliance_stats')
              OR (c.relname = 'players' AND a.attname IN ('paid', 'waiver_received', 'medical_form_received')))
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint WHERE conrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace
                                               AND relname IN ('registration_forms', 'registrations'))
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace
                                          AND relname IN ('registration_forms', 'registrations'))
      UNION ALL
      SELECT 't|' || pg_get_triggerdef(t.oid) FROM pg_trigger t
       WHERE NOT t.tgisinternal AND t.tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace
                                                   AND relname IN ('registration_forms', 'registrations'))
      UNION ALL
      SELECT 'p|' || tablename || '|' || policyname || '|' || permissive || '|' || cmd || '|' || roles::text || '|'
             || coalesce(qual, '') || '|' || coalesce(with_check, '')
        FROM pg_policies WHERE schemaname = 'public' AND tablename IN ('registration_forms', 'registrations')
             ) s;" \
         >$SCRATCH/harness_registration 2>&1 && grep -q 'REGISTRATION-VERDICT:restored' $SCRATCH/harness_registration; then
        echo "  | (checked) the registration revert restores the seven functions, both tables, the view and the three players columns, and the three replaced functions' previous bodies, each with its grants, policies, triggers and posture as before"
      else
        echo "FAIL revert ${id}: the registration revert did not restore every dropped or replaced object as it was at 20261022010000"
        dump 10 $SCRATCH/harness_registration; STATUS=1
      fi
    fi
    if [ "$id" = "20261022030000" ]; then
      # Structure only (the dropped rows cannot come back). One fingerprint of
      # every object the migration dropped or replaced, read off the catalogue:
      # the four functions (signature, security, volatility, SET clauses,
      # result, arguments, sorted grants, md5 of the body, comment), the two
      # tables (kind, row security, sorted grants, options, comment), their
      # columns, constraints, index, trigger and policies. Publication
      # membership is left out: the revert re-adds team_messages to
      # supabase_realtime as 20251217000000 did, which on this build (where the
      # publication was created later) it never was. The expected md5 was read
      # 2026-10-23 off a build at 20261022020000 with the same query; a lookup
      # that finds nothing hashes differently, so an empty read cannot pass.
      if psql_cmd "SELECT 'RSVPCHAT-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) = 'dc822ef619573c1261be1e26372474be'
               THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('upsert_team_event_rsvp', 'create_team_message', 'admin_delete_team', 'reconcile_prod_rls_drift')
      UNION ALL
      SELECT 'c|' || c.relname || '|' || c.relkind::text || '|' || c.relrowsecurity || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(c.relacl) e), '') || '|'
             || coalesce(array_to_string(c.reloptions, ','), '') || '|' || coalesce(obj_description(c.oid, 'pg_class'), '')
        FROM pg_class c
       WHERE c.relnamespace = 'public'::regnamespace
         AND c.relname IN ('event_rsvps', 'team_messages')
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '') || '|' || a.attnum
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND c.relname IN ('event_rsvps', 'team_messages')
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint WHERE conrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace
                                               AND relname IN ('event_rsvps', 'team_messages'))
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace
                                          AND relname IN ('event_rsvps', 'team_messages'))
      UNION ALL
      SELECT 't|' || pg_get_triggerdef(t.oid) FROM pg_trigger t
       WHERE NOT t.tgisinternal AND t.tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace
                                                   AND relname IN ('event_rsvps', 'team_messages'))
      UNION ALL
      SELECT 'p|' || tablename || '|' || policyname || '|' || permissive || '|' || cmd || '|' || roles::text || '|'
             || coalesce(qual, '') || '|' || coalesce(with_check, '')
        FROM pg_policies WHERE schemaname = 'public' AND tablename IN ('event_rsvps', 'team_messages')
             ) s;" \
         >$SCRATCH/harness_rsvpchat 2>&1 && grep -q 'RSVPCHAT-VERDICT:restored' $SCRATCH/harness_rsvpchat; then
        echo "  | (checked) the RSVP and chat revert restores both tables with their keys, index, trigger, policies and grants, the two dropped functions, and the two replaced functions' previous bodies, each with its grants, comment and posture as before"
      else
        echo "FAIL revert ${id}: the RSVP and chat revert did not restore every dropped or replaced object as it was at 20261022020000"
        dump 10 $SCRATCH/harness_rsvpchat; STATUS=1
      fi
    fi
    if [ "$id" = "20261023010000" ]; then
      # A fresh build had both views before the migration (production did
      # not; see the revert's header), and the revert drops the standings
      # view's appended `division` by recreating it. So the fingerprint of
      # both views after it -- owner, sorted ACL, options,
      # definition, and each column's position, name and type -- must equal the
      # one read 2026-10-23 off a build at 20261022020000 with the same query.
      # The row count is part of the verdict, so a view the revert drops or
      # never finds cannot hash its way to a pass.
      if psql_cmd "SELECT 'VIEWS-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*)
                    = '6bb6e91fec22743f635174925b94cea1:19' THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'c|' || c.relname || '|' || c.relkind::text || '|' || pg_get_userbyid(c.relowner) || '|'
             || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(c.relacl) e), '') || '|'
             || coalesce(array_to_string(c.reloptions, ','), '') || '|' || pg_get_viewdef(c.oid) AS x
        FROM pg_class c
       WHERE c.relnamespace = 'public'::regnamespace AND c.relname IN ('view_org_metrics', 'view_league_standings')
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attnum || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod)
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
       WHERE c.relnamespace = 'public'::regnamespace AND c.relname IN ('view_org_metrics', 'view_league_standings')
         AND a.attnum > 0 AND NOT a.attisdropped
             ) s;" \
         >$SCRATCH/harness_views 2>&1 && grep -q 'VIEWS-VERDICT:restored' $SCRATCH/harness_views; then
        echo "  | (checked) the reporting views revert leaves view_org_metrics and view_league_standings as a build at 20261022020000 has them: definition, columns, security_invoker and grants"
      else
        echo "FAIL revert ${id}: the reporting views revert did not leave both views as they were at 20261022020000"
        dump 10 $SCRATCH/harness_views; STATUS=1
      fi
    fi
    if [ "$id" = "20261024010000" ]; then
      # Structure only (the dropped guardian links cannot come back). One
      # fingerprint of every object the migration dropped or replaced, read off
      # the catalogue: the seven functions (signature, security, volatility, SET
      # clauses, result, arguments, sorted grants, md5 of the body, comment),
      # `profile_players` and `team_calendar_tokens` (kind, row security, sorted
      # grants, options, comment), the link table's columns, constraints and
      # index, the two role checks, and every policy on `profile_players`,
      # `players`, `team_players` and `team_calendar_tokens`. The expected md5
      # and row count were read 2026-10-24 off a build at 20261023010000 with
      # the same query; the count is part of the verdict, so a lookup that
      # finds nothing cannot pass.
      if psql_cmd "SELECT 'GUARDIAN-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*)
               = 'b8556e5110d761fdd9798644792d79cc:31' THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('get_team_roster', 'get_team_staff', 'is_team_guardian', 'guardian_contacts_view',
                           'link_my_guardian_records', 'create_org_invite', 'admin_change_member_role')
      UNION ALL
      SELECT 'c|' || c.relname || '|' || c.relkind::text || '|' || c.relrowsecurity || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(c.relacl) e), '') || '|'
             || coalesce(array_to_string(c.reloptions, ','), '') || '|' || coalesce(obj_description(c.oid, 'pg_class'), '')
        FROM pg_class c
       WHERE c.relnamespace = 'public'::regnamespace
         AND c.relname IN ('profile_players', 'team_calendar_tokens')
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '') || '|' || a.attnum
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND c.relname = 'profile_players'
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint
       WHERE conrelid = to_regclass('public.profile_players')
          OR conname IN ('organization_members_role_check', 'organization_invites_role_check')
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid = to_regclass('public.profile_players')
      UNION ALL
      SELECT 'p|' || tablename || '|' || policyname || '|' || permissive || '|' || cmd || '|' || roles::text || '|'
             || coalesce(qual, '') || '|' || coalesce(with_check, '')
        FROM pg_policies WHERE schemaname = 'public'
         AND tablename IN ('profile_players', 'players', 'team_players', 'team_calendar_tokens')
             ) s;" \
         >$SCRATCH/harness_guardian 2>&1 && grep -q 'GUARDIAN-VERDICT:restored' $SCRATCH/harness_guardian; then
        echo "  | (checked) the guardian revert restores profile_players with its keys, policy and grants, the three guardian functions, the roster and staff reads' guardian arms, the people and calendar token read policies and the parent and player roles, each with its grants, comment and posture as at 20261023010000"
      else
        echo "FAIL revert ${id}: the guardian revert did not restore every dropped or replaced object as it was at 20261023010000"
        dump 10 $SCRATCH/harness_guardian; STATUS=1
      fi
    fi
    if [ "$id" = "20261025010000" ]; then
      # Structure only (the dropped contacts, cards and leads cannot come
      # back). One fingerprint of every object the migration dropped or
      # replaced, read off the catalogue: the thirteen functions (signature,
      # security, volatility, SET clauses, result, arguments, sorted grants,
      # md5 of the body, comment), `coach_interested_programs` (kind, row
      # security, sorted grants, options, comment) with its columns,
      # constraints, indexes, trigger and policy, the restored columns of
      # `players` and `profiles` (name, type, nullability, default, comment;
      # not their position, which a re-added column cannot keep) with the two
      # card checks, and the comment on `coaches.status`. The expected md5 and
      # row count were read 2026-10-25 off a build at 20261024010000 with the
      # same query; the count is part of the verdict, so a lookup that finds
      # nothing cannot pass.
      if psql_cmd "SELECT 'CONTACTS-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*)
               = '059f7fab3794efbf3d40826284b6412d:41' THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('get_team_staff', 'get_team_roster', 'get_organization_members', 'get_coach_directory',
                           'set_my_contact_card', 'sanitize_player_patch', 'apply_player_patch',
                           'admin_bulk_update_players', 'finalize_import_job', 'minimise_import_people_data',
                           'upsert_coach_leads', 'set_import_job_coach_lead_summary',
                           'enforce_coach_interested_programs_org_scope')
      UNION ALL
      SELECT 'c|' || c.relname || '|' || c.relkind::text || '|' || c.relrowsecurity || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(c.relacl) e), '') || '|'
             || coalesce(array_to_string(c.reloptions, ','), '') || '|' || coalesce(obj_description(c.oid, 'pg_class'), '')
        FROM pg_class c
       WHERE c.relnamespace = 'public'::regnamespace AND c.relname = 'coach_interested_programs'
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
             || '|' || CASE WHEN c.relname = 'coach_interested_programs' THEN a.attnum::text ELSE '' END
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND (c.relname = 'coach_interested_programs'
              OR (c.relname = 'players' AND a.attname IN ('guardian_contacts', 'contact_info'))
              OR (c.relname = 'profiles' AND a.attname IN ('contact_phone', 'contact_email', 'share_contact'))
              OR (c.relname = 'coaches' AND a.attname = 'status'))
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint
       WHERE conrelid = to_regclass('public.coach_interested_programs')
          OR conname IN ('profiles_contact_phone_check', 'profiles_contact_email_check')
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid = to_regclass('public.coach_interested_programs')
      UNION ALL
      SELECT 't|' || pg_get_triggerdef(t.oid) FROM pg_trigger t
       WHERE NOT t.tgisinternal AND t.tgrelid = to_regclass('public.coach_interested_programs')
      UNION ALL
      SELECT 'p|' || tablename || '|' || policyname || '|' || permissive || '|' || cmd || '|' || roles::text || '|'
             || coalesce(qual, '') || '|' || coalesce(with_check, '')
        FROM pg_policies WHERE schemaname = 'public' AND tablename = 'coach_interested_programs'
             ) s;" \
         >$SCRATCH/harness_contacts 2>&1 && grep -q 'CONTACTS-VERDICT:restored' $SCRATCH/harness_contacts; then
        echo "  | (checked) the contact surfaces revert restores the players and contact card columns, the coach interest table with its keys, policy, trigger and grants, the directory, card and lead functions, the staff and roster reads' contact columns, the member list open to members and the player writers' previous bodies, each with its grants, comment and posture as at 20261024010000"
      else
        echo "FAIL revert ${id}: the contact surfaces revert did not restore every dropped or replaced object as it was at 20261024010000"
        dump 10 $SCRATCH/harness_contacts; STATUS=1
      fi
    fi
    if [ "$id" = "20261026010000" ]; then
      # Structure only (the dropped birth dates cannot come back). One
      # fingerprint of every object the migration dropped or replaced, read
      # off the catalogue: the five functions (signature, security,
      # volatility, SET clauses, result, arguments, sorted grants, md5 of the
      # body, comment), every column of `players` (name, type, nullability,
      # default, comment; not its position, which a re-added column cannot
      # keep), so the birth columns are back and `natural_age` is gone, and
      # every constraint on `players`. The expected md5 and row count were
      # read 2026-10-25 off a build at 20261025010000 with the same query; the
      # count is part of the verdict, so a lookup that finds nothing cannot
      # pass.
      if psql_cmd "SELECT 'BIRTH-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*)
               = '9a62ab154ebcf960d137ef3d9b3540d8:50' THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('import_allowed_keys', 'sanitize_player_patch', 'apply_player_patch',
                           'admin_bulk_update_players', 'finalize_import_job')
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND c.relname = 'players'
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint WHERE conrelid = to_regclass('public.players')
             ) s;" \
         >$SCRATCH/harness_birth 2>&1 && grep -q 'BIRTH-VERDICT:restored' $SCRATCH/harness_birth; then
        echo "  | (checked) the birthdates revert restores the players birth columns empty, drops the natural age with its check, and restores the allowlist and the player writers' previous bodies, each with its grants, comment and posture as at 20261025010000"
      else
        echo "FAIL revert ${id}: the birthdates revert did not restore every dropped or replaced object as it was at 20261025010000"
        dump 10 $SCRATCH/harness_birth; STATUS=1
      fi
    fi
    if [ "$id" = "20261028010000" ]; then
      # One fingerprint of every object the migration dropped, replaced or
      # added, read off the catalogue: the six functions (signature, security,
      # volatility, SET clauses, result, arguments, sorted grants, md5 of the
      # body, comment), so the three division reads are gone and the score,
      # request and withdraw writers are back as they were, and the comment
      # on practice_lighting_overrides. The expected md5 and row count were
      # read 2026-10-25 off a build at 20261026010000 with the same query; the
      # count is part of the verdict, so a lookup that finds nothing cannot
      # pass.
      if psql_cmd "SELECT 'COACHVIEW-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*)
               = '759f924fab34d90bf3c71276d90fd33d:4' THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('update_game_score', 'request_practice_lighting_override',
                           'withdraw_practice_lighting_override', 'division_teams_of',
                           'get_my_division_teams', 'admin_get_division_teams')
      UNION ALL
      SELECT 't|' || c.relname || '|' || coalesce(obj_description(c.oid, 'pg_class'), '')
        FROM pg_class c
       WHERE c.oid = to_regclass('public.practice_lighting_overrides')
             ) s;" \
         >$SCRATCH/harness_coachview 2>&1 && grep -q 'COACHVIEW-VERDICT:restored' $SCRATCH/harness_coachview; then
        echo "  | (checked) the coach view revert restores the coach arm of update_game_score, the coach lighting request and the requester's withdraw, and the lighting table's comment, and drops the three division reads, each with its grants, comment and posture as at 20261026010000"
      else
        echo "FAIL revert ${id}: the coach view revert did not restore every dropped or replaced object as it was at 20261026010000"
        dump 10 $SCRATCH/harness_coachview; STATUS=1
      fi
    fi
    if [ "$id" = "20261029010000" ]; then
      # The seed planted 3 reserved slots (and 1 open) and 2 practice-only
      # divisions (and 1 that plays).
      if grep -q 'this revert DESTROYS 3 practice slot reservation(s), which open to every division, and 2 practice-only division flag(s), which play games again' $SCRATCH/harness_rev; then
        echo "  | (checked) the practice-only revert counted the slot reservations and practice-only divisions it was about to destroy"
      else
        echo "FAIL revert ${id}: planted 3 reserved slots and 2 practice-only divisions and the revert did not warn with those figures"
        STATUS=1
      fi
      # One fingerprint of every object the migration replaced or added, read
      # off the catalogue: the five functions (signature, security,
      # volatility, SET clauses, result, arguments, sorted grants, md5 of the
      # body, comment), so the slot RPC and the clash helper are gone and the
      # division settings, finalize and rollback writers are back as they
      # were; and every column (name, type, nullability, default, comment),
      # constraint and index of divisions and practice_slots, so plays_games,
      # division_id, the composite key and the reference are gone. The
      # expected md5 and row count were read 2026-10-25 off a build at
      # 20261028010000 with the same query; the count is part of the verdict,
      # so a lookup that finds nothing cannot pass.
      if psql_cmd "SELECT 'PRACTICEONLY-VERDICT:' || CASE WHEN md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*)
               = '4a7321df503bfe4ca450cd7d14c774fd:65' THEN 'restored' ELSE 'wrong' END FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('admin_upsert_division_settings', 'finalize_field_import_job', 'rollback_field_import_job',
                           'admin_set_practice_slot_division', 'practice_slot_conflicts')
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND c.relname IN ('divisions', 'practice_slots')
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint WHERE conrelid IN (to_regclass('public.divisions'), to_regclass('public.practice_slots'))
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid IN (to_regclass('public.divisions'), to_regclass('public.practice_slots'))
             ) s;" \
         >$SCRATCH/harness_practiceonly 2>&1 && grep -q 'PRACTICEONLY-VERDICT:restored' $SCRATCH/harness_practiceonly; then
        echo "  | (checked) the practice-only revert restores the division settings, field finalize and rollback writers as at 20261028010000 and drops the slot reservation RPC, the clash helper, practice_slots.division_id with its reference and index, and divisions.plays_games with its key, each function with its grants, comment and posture"
      else
        echo "FAIL revert ${id}: the practice-only revert did not restore every replaced object and drop every added one as at 20261028010000"
        dump 10 $SCRATCH/harness_practiceonly; STATUS=1
      fi
    fi
    if [ "$id" = "20261030010000" ]; then
      # The seed planted 4 demo organizations (2 live) with 3 owners.
      if ! grep -q 'this revert DESTROYS 4 demo organization(s), 2 of them live, and removes the 3 anonymous visitor(s) who own them' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 4 demo organizations (2 live) with 3 owners and the revert did not warn with those figures"
        STATUS=1
      fi
      # One fingerprint of everything the migration replaced or added, read off
      # the catalogue: the four functions it replaced or re-granted (signature,
      # security, volatility, SET clauses, result, arguments, sorted grants, md5
      # of the body with carriage returns removed, comment: is_org_member's is
      # production's text, which has none), the storage policies, the columns,
      # constraints and indexes of organizations, the triggers on the eight
      # tables it fenced, and the absence of every demo object (schema, functions,
      # table, cron job, audit action). The expected md5 and row count were read
      # 2026-10-26 off a build at 20261029010000 with the same query; the count is
      # part of the verdict, so a lookup that finds nothing cannot pass. The seed
      # also required: the real organization and its admin survive, no demo owner
      # does and the anonymous user who owned nothing does.
      if psql_cmd "SELECT 'DEMO-SESSIONS-VERDICT:' || CASE
               WHEN NOT EXISTS (SELECT 1 FROM public.organizations WHERE id = 'd3000000-0000-4000-8000-00000000000d')
                 OR NOT EXISTS (SELECT 1 FROM auth.users WHERE id = 'd3000000-0000-4000-8000-0000000000f1') THEN 'real-lost'
               WHEN (SELECT array_agg(id::text) FROM auth.users WHERE is_anonymous)
                    IS DISTINCT FROM ARRAY['d3000000-0000-4000-8000-0000000000a4'] THEN 'anonymous-wrong'
               WHEN (SELECT md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*) FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(replace(p.prosrc, E'\\r', ''))
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('is_org_member', 'is_org_admin', 'prune_old_audit_logs', 'prune_old_evaluation_runs')
      UNION ALL
      SELECT 'p|' || policyname || '|' || cmd || '|' || roles::text || '|' || coalesce(qual, '') || '|' || coalesce(with_check, '')
        FROM pg_policies WHERE schemaname = 'storage'
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped AND c.relname = 'organizations'
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint WHERE conrelid = to_regclass('public.organizations')
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid = to_regclass('public.organizations')
      UNION ALL
      SELECT 't|' || tgrelid::regclass::text || '|' || tgname
        FROM pg_trigger WHERE NOT tgisinternal
         AND tgrelid::regclass::text IN ('organizations', 'players', 'coaches', 'import_jobs', 'staging_players',
                                         'staging_import_rows', 'organization_members', 'organization_invites')
      UNION ALL
      SELECT 'x|' || x FROM (
          SELECT 'schema ' || nspname AS x FROM pg_namespace WHERE nspname = 'demo_seed'
          UNION ALL SELECT 'function ' || p.oid::regprocedure::text FROM pg_proc p
           WHERE p.pronamespace = 'public'::regnamespace
             AND (p.proname LIKE 'demo\\_%' OR p.proname IN ('start_demo_session', 'purge_expired_demos', 'is_demo_org',
                                                            'caller_is_anonymous', 'organizations_guard_demo_columns'))
          UNION ALL SELECT 'table ' || relname FROM pg_class WHERE relname = 'demo_purge_log'
          UNION ALL SELECT 'job ' || jobname FROM cron.job WHERE jobname = 'purge-expired-demos'
          UNION ALL SELECT 'action ' || action FROM public.audit_actions WHERE action = 'demo.started'
      ) absent
             ) s) = 'f2fa576428fa08162274b75766fd9d42:27' THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_demo_sessions 2>&1 && grep -q 'DEMO-SESSIONS-VERDICT:restored' $SCRATCH/harness_demo_sessions; then
        echo "  revert ${id}: the demo organizations and their anonymous owners are gone, the real organization and user are not, and every replaced object is back as at 20261029010000 and every added one gone"
      else
        echo "FAIL revert ${id}: the demo sessions revert did not remove the demos and restore every replaced object as at 20261029010000"
        dump 10 $SCRATCH/harness_demo_sessions; STATUS=1
      fi
    fi
    if [ "$id" = "20261031010000" ]; then
      # The password-length check back as 20240405180000 made it, read from the catalogue: the
      # function's text (md5 with carriage returns and trailing blanks removed, since the build's text
      # has CRLF and two blank lines carrying spaces, the revert has neither), still a trigger-
      # returning definer with search_path=public; the one original trigger over it, untouched; and
      # it behaves as it did: an anonymous insert with no password_length refused again, the
      # anonymous user the seed planted kept with its profile, a real insert with 12 still accepted.
      # The refusal is caught by its message, so any other failure is rethrown, not read as a refusal.
      rm -f $SCRATCH/harness_pwd_probe.sql
      if ! cat >$SCRATCH/harness_pwd_probe.sql <<'PROBE'
DO $probe$
DECLARE
    v_defs text;
    v_md5 text;
    v_accepted boolean := false;
BEGIN
    SELECT string_agg(pg_get_triggerdef(t.oid), E'\n' ORDER BY t.tgname) INTO v_defs
      FROM pg_trigger t
     WHERE t.tgrelid = 'auth.users'::regclass AND NOT t.tgisinternal
       AND t.tgfoid = 'public.check_password_length_on_auth_users()'::regprocedure;
    IF v_defs IS DISTINCT FROM 'CREATE TRIGGER check_password_length_trigger BEFORE INSERT OR UPDATE ON auth.users FOR EACH ROW EXECUTE FUNCTION check_password_length_on_auth_users()' THEN
        RAISE EXCEPTION 'UNRESOLVED: the password-length trigger is not the original single one: %', v_defs;
    END IF;
    SELECT md5(regexp_replace(replace(p.prosrc, E'\r', ''), '[ \t]+$', '', 'gn')) INTO v_md5
      FROM pg_proc p
     WHERE p.oid = 'public.check_password_length_on_auth_users()'::regprocedure
       AND p.prosecdef AND p.prorettype = 'trigger'::regtype
       AND EXISTS (SELECT 1 FROM unnest(p.proconfig) c WHERE c = 'search_path=public');
    IF v_md5 IS DISTINCT FROM '3a276b042eca8c7dab98bf46b26a55e2' THEN
        RAISE EXCEPTION 'UNRESOLVED: the check function is not the 20240405180000 definer body with search_path=public (md5 %)', v_md5;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM auth.users u JOIN public.profiles pr ON pr.id = u.id
                    WHERE u.id = 'e3000000-0000-4000-8000-0000000000a1' AND u.is_anonymous) THEN
        RAISE EXCEPTION 'UNRESOLVED: the revert lost the anonymous user and profile it keeps';
    END IF;
    BEGIN
        INSERT INTO auth.users (id, email, is_anonymous)
        VALUES ('e3000000-0000-4000-8000-0000000000a2', NULL, true);
        v_accepted := true;
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM NOT LIKE '%Password must be at least 12 characters%' THEN RAISE; END IF;
    END;
    IF v_accepted THEN
        RAISE EXCEPTION 'UNRESOLVED: an anonymous insert with no password_length is still accepted after the revert';
    END IF;
    INSERT INTO auth.users (id, email, raw_user_meta_data)
    VALUES ('e3000000-0000-4000-8000-0000000000a3', 'revert-pwd@example.test', '{"password_length": 12}');
    RAISE NOTICE 'RESOLVED: the password-length trigger is as 20240405180000 made it';
END
$probe$;
PROBE
      then
        echo "FAIL revert ${id} probe: the probe script could not be staged"
        STATUS=1
      elif psql_file $SCRATCH/harness_pwd_probe.sql >$SCRATCH/harness_pwd_probe 2>&1; then
        echo "  revert ${id}: the anonymous-sign-up revert restores the 20240405180000 password-length function under its untouched trigger, refuses an anonymous insert again and keeps the anonymous user it let in"
      else
        echo "FAIL revert ${id}: the anonymous-sign-up revert did not restore the password-length trigger"
        dump 10 $SCRATCH/harness_pwd_probe; STATUS=1
      fi
    fi
    if [ "$id" = "20261101010000" ]; then
      # The seed planted 4 jobs: 1 for the active season, 2 for the draft, 1 with none.
      if ! grep -q 'this revert DESTROYS the season of 3 import job(s), 2 of them for a season that is not the active one' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 4 import jobs (3 naming a season, 2 of them a draft) and the revert did not warn with those figures"
        STATUS=1
      fi
      # One fingerprint of everything the migration replaced or added, read off the catalogue: the
      # five functions (signature, security, volatility, SET clauses, result, arguments, sorted
      # grants, md5 of the body, comment), the policies, columns, constraints and indexes of
      # season_settings and import_jobs. The expected md5 and row count were read 2026-10-26 off a
      # build at 20261031010000 with the same query; the count is part of the verdict, so a lookup
      # that finds nothing cannot pass. The seed also required: the four jobs and two seasons survive.
      if psql_cmd "SELECT 'SEASONS-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.import_jobs WHERE organization_id = 'e5000000-0000-4000-8000-00000000000a') <> 4
                 OR (SELECT count(*) FROM public.season_settings WHERE organization_id = 'e5000000-0000-4000-8000-00000000000a') <> 2 THEN 'seed-lost'
               WHEN (SELECT md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*) FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('create_import_job', 'finalize_import_job', 'finalize_field_import_job',
                           'upsert_division_for_import', 'admin_upsert_division_settings')
      UNION ALL
      SELECT 'p|' || policyname || '|' || cmd || '|' || roles::text || '|' || coalesce(qual, '') || '|' || coalesce(with_check, '')
        FROM pg_policies WHERE schemaname = 'public' AND tablename = 'season_settings'
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND c.relname IN ('season_settings', 'import_jobs')
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint WHERE conrelid IN (to_regclass('public.season_settings'), to_regclass('public.import_jobs'))
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid IN (to_regclass('public.season_settings'), to_regclass('public.import_jobs'))
             ) s) = '0c4a3ecc409c170985d13be99910048e:55' THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_seasons 2>&1 && grep -q 'SEASONS-VERDICT:restored' $SCRATCH/harness_seasons; then
        echo "  revert ${id}: the one-active-season revert restores the five replaced functions, the three write policies and the nullable status as at 20261031010000, drops the job season column, the 4-argument create_import_job and both unique indexes, and keeps the jobs and seasons"
      else
        echo "FAIL revert ${id}: the one-active-season revert did not restore every replaced object and drop every added one as at 20261031010000"
        dump 10 $SCRATCH/harness_seasons; STATUS=1
      fi
    fi
    if [ "$id" = "20261101020000" ]; then
      # The seed planted 2 programs beyond the default holding 3 divisions, and 1 division in the default.
      if ! grep -q 'this revert DESTROYS 2 program(s) beyond the default, and the program of 3 division(s)' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 2 programs holding 3 divisions (and 1 division in the default) and the revert did not warn with those figures"
        STATUS=1
      fi
      # One fingerprint of everything the migration replaced or added: the demo start, the four
      # writers and both trigger functions, the columns, constraints, indexes and triggers of
      # divisions and season_settings, and the absence of the programs table, the demo seed table
      # and the four audit actions. The expected md5 and row count were read 2026-10-26 off a build
      # at 20261101010000 with the same query. The seed also required: the four divisions survive.
      if psql_cmd "SELECT 'PROGRAMS-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.divisions WHERE organization_id = 'e6000000-0000-4000-8000-00000000000a') <> 4 THEN 'seed-lost'
               WHEN (SELECT md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*) FROM (
      SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
             || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
             || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
             || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
        FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('start_demo_session', 'admin_upsert_program', 'admin_set_division_program',
                           'admin_delete_program', 'admin_merge_programs', 'season_settings_default_program',
                           'divisions_default_program')
      UNION ALL
      SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
             || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
        FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped
         AND c.relname IN ('divisions', 'season_settings')
      UNION ALL
      SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
        FROM pg_constraint WHERE conrelid IN (to_regclass('public.divisions'), to_regclass('public.season_settings'))
      UNION ALL
      SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid)
        FROM pg_index WHERE indrelid IN (to_regclass('public.divisions'), to_regclass('public.season_settings'))
      UNION ALL
      SELECT 't|' || tgrelid::regclass::text || '|' || tgname
        FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (to_regclass('public.divisions'), to_regclass('public.season_settings'))
      UNION ALL
      SELECT 'x|' || x FROM (
          SELECT 'table ' || relname AS x FROM pg_class WHERE relnamespace IN ('public'::regnamespace, 'demo_seed'::regnamespace)
             AND relname IN ('programs', 'division_programs')
          UNION ALL SELECT 'action ' || action FROM public.audit_actions
           WHERE action IN ('program.upserted', 'program.deleted', 'program.merged', 'division.program_changed')
      ) absent
             ) s) = '2a4210295156ac3c95b186db33ab9835:70' THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_programs 2>&1 && grep -q 'PROGRAMS-VERDICT:restored' $SCRATCH/harness_programs; then
        echo "  revert ${id}: the programs revert restores the demo start as at 20261101010000, drops the programs, their writers, triggers and the division column, and keeps the divisions"
      else
        echo "FAIL revert ${id}: the programs revert did not restore every replaced object and drop every added one as at 20261101010000"
        dump 10 $SCRATCH/harness_programs; STATUS=1
      fi
    fi
    if [ "$id" = "20261102010000" ]; then
      # The seed planted 3 permits (2 with a file), 4 scopes and 1 bucket object.
      if ! grep -q 'this revert DESTROYS 3 permit(s), 2 of them with a file, and 4 scope(s)' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 3 permits (2 with a file) and 4 scopes and the revert did not warn with those figures"
        STATUS=1
      fi
      if ! grep -q 'the facility-permits bucket still holds 1 object(s) and is LEFT IN PLACE' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted one object in the bucket and the revert did not leave the bucket in place and say so"
        STATUS=1
      fi
      # What the revert must leave: admin_delete_field as at 20260909000000 (by md5 of its body and
      # its pin), no permit table, function, policy or audit-free trace; the bucket row, its object
      # and the seed's organization. The expected md5 was read 2026-10-27 off a build at
      # 20261101020000. The row counts are part of the verdict, so a lookup that finds nothing
      # cannot pass.
      if psql_cmd "SELECT 'PERMITS-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.fields WHERE organization_id = 'e7000000-0000-4000-8000-00000000000a') <> 2 THEN 'seed-lost'
               WHEN (SELECT count(*) FROM storage.objects WHERE bucket_id = 'facility-permits') <> 1 THEN 'object-lost'
               WHEN (SELECT count(*) FROM storage.buckets WHERE id = 'facility-permits') <> 1 THEN 'bucket-dropped'
               WHEN (SELECT count(*) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname LIKE 'facility_permit%') <> 0 THEN 'table-left'
               WHEN (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace
                      AND proname IN ('admin_create_facility_permit', 'admin_update_facility_permit', 'admin_set_facility_permit_file',
                                      'admin_delete_facility_permit', 'get_facility_permits', 'facility_permit_check', 'facility_permit_json',
                                      'facility_permit_status', 'coach_reads_facility_permit_file', 'coach_reads_facility_permit',
                                      'coach_covers_permit_scope', 'coach_field_ids_of', 'org_local_today')) <> 0 THEN 'function-left'
               WHEN (SELECT count(*) FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects'
                      AND (policyname LIKE 'facility-permits%' OR qual LIKE '%''facility-permits''%' OR with_check LIKE '%''facility-permits''%')) <> 0 THEN 'policy-left'
               WHEN (SELECT md5(p.prosrc) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',') FROM pg_proc p
                      WHERE p.oid = 'public.admin_delete_field(uuid, uuid, boolean)'::regprocedure)
                    = '51c2d435c860594feba15f00d18c708a:true:search_path=public' THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_permits 2>&1 && grep -q 'PERMITS-VERDICT:restored' $SCRATCH/harness_permits; then
        echo "  revert ${id}: the permits revert drops both tables, the five RPCs, the helpers and the bucket's policies, restores admin_delete_field as at 20260909000000, and leaves a non-empty bucket and its object in place"
      else
        echo "FAIL revert ${id}: the permits revert did not restore every replaced object and drop every added one"
        dump 10 $SCRATCH/harness_permits; STATUS=1
      fi
    fi
    if [ "$id" = "20261105010000" ]; then
      # The seed planted 4 divisions (3 off the defaults) with 7 teams (4 of them in those 3) and 4 rows
      # on two teams, one in a division that loses its settings and one in a default division.
      if ! grep -q 'this revert DESTROYS the practice settings of 3 division(s) (4 team(s) in them); 1 of them already have a team holding more practices than its count' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 3 divisions off the defaults with 4 teams, 1 of them over its count, and the revert did not warn with those figures"
        STATUS=1
      fi
      # What the revert must leave: both bodies as production's (by md5, carriage returns stripped, and
      # the pin), no helper, no column, one of each writer, and the four practice rows as saved.
      if psql_cmd "SELECT 'PPW-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.practice_assignments WHERE organization_id = 'e8000000-0000-4000-8000-00000000000a') <> 4 THEN 'rows-lost'
               WHEN (SELECT count(*) FROM public.teams WHERE organization_id = 'e8000000-0000-4000-8000-00000000000a') <> 7 THEN 'teams-lost'
               WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'divisions'
                      AND column_name IN ('practices_per_week', 'practice_minutes')) <> 0 THEN 'column-left'
               WHEN (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname = 'practice_new_auto_row_refusals') <> 0 THEN 'helper-left'
               WHEN (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname = 'admin_upsert_division_settings') <> 1 THEN 'overload-left'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',') FROM pg_proc p
                      WHERE p.oid = 'public.admin_upsert_division_settings(uuid, uuid, uuid, text, integer, integer, integer, integer, integer, integer, boolean)'::regprocedure)
                    <> 'fe36f0e26a724e81b7883e14e8dd2079:true:search_path=public,TimeZone=UTC' THEN 'settings-writer-wrong'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',') FROM pg_proc p
                      WHERE p.oid = 'public.persist_practice_schedule(jsonb, jsonb, boolean, jsonb, jsonb, jsonb, jsonb, text)'::regprocedure)
                    <> '2d3b68c192d881a153c1bec102779ea0:false:search_path=public,TimeZone=UTC' THEN 'practice-writer-wrong'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_ppw 2>&1 && grep -q 'PPW-VERDICT:restored' $SCRATCH/harness_ppw; then
        echo "  revert ${id}: the practices-per-division revert restores both writers' bodies as production's, drops the helper and both columns, and leaves the teams and the saved practice rows"
      else
        echo "FAIL revert ${id}: the practices-per-division revert did not restore both writers or left something of the migration"
        dump 10 $SCRATCH/harness_ppw; STATUS=1
      fi
    fi
    if [ "$id" = "20261108020000" ]; then
      # The seed planted 3 TIME TBD rows on 2 teams; the revert counts them, drops the list, and leaves the
      # teams. The three functions it replaced are back to the bodies they had (by md5, carriage returns
      # stripped, with their posture): the practice writer as 20261105010000 builds it, the game writer and
      # admin_delete_team as production's.
      if ! grep -q 'this revert DESTROYS 3 TIME TBD row(s), which the next practice save and game run rebuild' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 3 TIME TBD rows and the revert did not count them"
        STATUS=1
      fi
      if psql_cmd "SELECT 'TBD-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.teams WHERE organization_id = 'e9000000-0000-4000-8000-00000000000a') <> 2 THEN 'teams-lost'
               WHEN to_regclass('public.schedule_tbd') IS NOT NULL THEN 'table-left'
               WHEN to_regprocedure('public.get_schedule_tbd(uuid)') IS NOT NULL THEN 'read-left'
               WHEN to_regprocedure('public.sync_schedule_tbd_practices(uuid, uuid, uuid, jsonb)') IS NOT NULL THEN 'sync-left'
               WHEN to_regprocedure('public.refresh_schedule_tbd_practices(uuid)') IS NOT NULL THEN 'refresh-left'
               WHEN to_regprocedure('public.schedule_tbd_enforce_tenancy()') IS NOT NULL THEN 'trigger-function-left'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',') FROM pg_proc p
                      WHERE p.oid = 'public.persist_practice_schedule(jsonb, jsonb, boolean, jsonb, jsonb, jsonb, jsonb, text)'::regprocedure)
                    <> 'a63d385e37a7d5e71965ba0fb093b531:false:search_path=public,TimeZone=UTC' THEN 'practice-writer-wrong'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',') FROM pg_proc p
                      WHERE p.oid = 'public.persist_game_schedule(jsonb, jsonb)'::regprocedure)
                    <> '1a9ad54a5c4f4f3dc71793b53b2e4f61:true:search_path=public,TimeZone=UTC' THEN 'game-writer-wrong'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',') FROM pg_proc p
                      WHERE p.oid = 'public.admin_delete_team(uuid)'::regprocedure)
                    <> '4e44a5dec60c5eecae4c4e47644cd610:true:search_path=public' THEN 'delete-team-wrong'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_tbd 2>&1 && grep -q 'TBD-VERDICT:restored' $SCRATCH/harness_tbd; then
        echo "  revert ${id}: the TIME TBD revert drops the list, its read, its refresh, its practice sync and its tenancy trigger function, restores the practice writer, the game writer and admin_delete_team as they were, and leaves the teams"
      else
        echo "FAIL revert ${id}: the TIME TBD revert did not restore the three functions or left something of the migration"
        dump 10 $SCRATCH/harness_tbd; STATUS=1
      fi
    fi
    if [ "$id" = "20261110010000" ]; then
      # The seed planted 2 demo organizations, 1 live. The seeded rows are counted from the seed table
      # itself, so only their presence is pinned here (the fixture sets the figure).
      if ! grep -Eq 'this revert drops [0-9]+ seeded practice row\(s\); 1 live demo organization\(s\) keep the schedule they were started with' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 2 demo organizations, 1 live, and the revert did not warn with those figures"
        STATUS=1
      fi
      # What the revert must leave: the demo start as at 20261108010000 (md5 of its body without carriage
      # returns, and its comment), no practice seed table and none of the added columns, the previous
      # 196-slot grid on 3 venues, and the planted organizations.
      if psql_cmd "SELECT 'DEMOPRACTICES-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.organizations WHERE slug LIKE 'revert-demo-practices-%') <> 3 THEN 'seed-lost'
               WHEN to_regclass('demo_seed.practice_schedule') IS NOT NULL THEN 'table-left'
               WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'demo_seed'
                      AND ((table_name = 'divisions' AND column_name IN ('practices_per_week', 'practice_minutes'))
                           OR (table_name = 'locations' AND column_name = 'lighting_available'))) <> 0 THEN 'column-left'
               WHEN (SELECT count(*) FROM demo_seed.practice_slots) <> 196 OR (SELECT count(*) FROM demo_seed.locations) <> 3 THEN 'grid-not-restored'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',')
                       FROM pg_proc p WHERE p.oid = 'public.start_demo_session()'::regprocedure)
                    = '19ff62ceb791a167b426aadf999b7efe:true:search_path=public,TimeZone=UTC'
                AND (SELECT obj_description('public.start_demo_session()'::regprocedure, 'pg_proc'))
                    LIKE '%with the league''s programs. Returns%' THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_demopractices 2>&1 && grep -q 'DEMOPRACTICES-VERDICT:restored' $SCRATCH/harness_demopractices; then
        echo "  revert ${id}: the demo-practices revert restores the demo start as at 20261108010000, the previous 196-slot grid and the seed's columns, drops the seeded schedule table, and keeps the organizations"
      else
        echo "FAIL revert ${id}: the demo-practices revert did not restore the demo start, the grid or the seed's columns"
        dump 10 $SCRATCH/harness_demopractices; STATUS=1
      fi
    fi
    if [ "$id" = "20261114010000" ]; then
      # The seed planted 5 organizations: 2 live demos in a chosen season (the figure), a live demo from before
      # the choice, an ended demo in a chosen season, and a real organization whose season is called Fall.
      if ! grep -q 'this revert leaves 2 live demo organization(s) started with a chosen season to expire' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 2 live demos in a chosen season among 5 organizations, and the revert did not warn with that figure"
        STATUS=1
      fi
      # What the revert must leave: the demo start as at 20261110010000 (md5 of its body without carriage
      # returns, a definer with its search path and time zone pinned, its comment), the only signature of that
      # name, no overload and no season rule, and the planted organizations.
      if psql_cmd "SELECT 'DEMOSEASON-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.organizations WHERE slug LIKE 'revert-demo-season-%') <> 5 THEN 'seed-lost'
               WHEN to_regprocedure('public.start_demo_session(text)') IS NOT NULL THEN 'overload-left'
               WHEN to_regprocedure('demo_seed.season_window(text, date)') IS NOT NULL THEN 'rule-left'
               WHEN (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname = 'start_demo_session') <> 1 THEN 'signatures-wrong'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',')
                       FROM pg_proc p WHERE p.oid = 'public.start_demo_session()'::regprocedure)
                    = 'b0d65c16975551bcc8e839ea2371b0fc:true:search_path=public,TimeZone=UTC'
                AND (SELECT obj_description('public.start_demo_session()'::regprocedure, 'pg_proc'))
                    LIKE '%its applied weekly practice schedule for U4 and U5 to U8. Returns {organization_id, expires_at, existing}.' THEN 'restored'
               ELSE 'wrong' END;" \
         >$SCRATCH/harness_demoseason 2>&1 && grep -q 'DEMOSEASON-VERDICT:restored' $SCRATCH/harness_demoseason; then
        echo "  revert ${id}: the demo-season revert restores the demo start as at 20261110010000 (the only signature, a pinned definer), drops the choosing function and the season rule, and keeps the organizations"
      else
        echo "FAIL revert ${id}: the demo-season revert did not restore the demo start or left the choosing function or the season rule"
        dump 10 $SCRATCH/harness_demoseason; STATUS=1
      fi
    fi
    if [ "$id" = "20261115010000" ]; then
      # The seed planted 5 organizations: 2 live demos in a fall to 31 October (the figure), a live demo in the
      # early fall, an ended demo and a real organization in a fall to 31 October.
      if ! grep -q 'this revert leaves 2 live demo organization(s) dated in a fall that runs to 31 October to expire' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 2 live demos in a fall to 31 October among 5 organizations, and the revert did not warn with that figure"
        STATUS=1
      fi
      # What the revert must leave: the season rule as 20261114010000 created it (md5 of its body without
      # carriage returns, STABLE, an empty search path, its comment), dating the fall as the early fall; the
      # choosing function untouched and still naming the rule; the planted organizations.
      if psql_cmd "SELECT 'DEMOFALL-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.organizations WHERE slug LIKE 'revert-demo-fall-%') <> 5 THEN 'seed-lost'
               WHEN to_regprocedure('public.start_demo_session(text)') IS NULL
                 OR (SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure('public.start_demo_session(text)')) !~ 'demo_seed\.season_window' THEN 'choice-lost'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.provolatile::text || ':' || array_to_string(p.proconfig, ',')
                       FROM pg_proc p WHERE p.oid = 'demo_seed.season_window(text, date)'::regprocedure)
                    <> ('f295e02cdf5917c7ccbf012e356a8a8a:s:search_path=' || chr(34) || chr(34)) THEN 'body-wrong'
               WHEN (SELECT w.season_start || ' ' || w.season_end FROM demo_seed.season_window('fall', DATE '2027-01-01') w)
                    <> '2027-08-02 2027-09-12' THEN 'rule-wrong'
               WHEN (SELECT obj_description('demo_seed.season_window(text, date)'::regprocedure, 'pg_proc'))
                    NOT LIKE '%fall (the Monday on or after 2 August, 6 weeks)%' THEN 'comment-wrong'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_demofall 2>&1 && grep -q 'DEMOFALL-VERDICT:restored' $SCRATCH/harness_demofall; then
        echo "  revert ${id}: the demo-fall revert restores the season rule as at 20261114010000 (the early fall, its body and comment), leaves the choosing function and keeps the organizations"
      else
        echo "FAIL revert ${id}: the demo-fall revert did not restore the season rule as at 20261114010000"
        dump 10 $SCRATCH/harness_demofall; STATUS=1
      fi
    fi
    if [ "$id" = "20261116010000" ]; then
      # What the revert must leave: the edit function as 20261112010000 created it (md5 of its body without
      # carriage returns, its only signature, a definer with its search path and time zone pinned, executable by
      # authenticated and not anon, the old comment), and its OLD MEANING, run as the planted admin: an edit of the
      # planted pending must at prefer keeps it as prefer, where the migration left it pending.
      if psql_cmd "SELECT set_config('request.jwt.claim.sub', 'ef000000-0000-4000-8000-0000000000a0', false);
             SELECT 'EDITPENDING-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.coach_practice_preferences
                      WHERE id = 'ef000000-0000-4000-8000-0000000000d1' AND must_decision = 'pending') <> 1 THEN 'seed-lost'
               WHEN (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace
                                                    AND proname = 'admin_edit_practice_preference') <> 1 THEN 'signatures-wrong'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) || ':' || p.prosecdef || ':' || array_to_string(p.proconfig, ',')
                       FROM pg_proc p WHERE p.oid = to_regprocedure('public.admin_edit_practice_preference(uuid, text, text[], integer[], uuid[], boolean, boolean, boolean, text, date, date)'))
                    <> '4d909e3ea286460367c2ca7c8671f89d:true:search_path=public,TimeZone=UTC' THEN 'body-wrong'
               WHEN NOT has_function_privilege('authenticated', to_regprocedure('public.admin_edit_practice_preference(uuid, text, text[], integer[], uuid[], boolean, boolean, boolean, text, date, date)'), 'EXECUTE')
                 OR has_function_privilege('anon', to_regprocedure('public.admin_edit_practice_preference(uuid, text, text[], integer[], uuid[], boolean, boolean, boolean, text, date, date)'), 'EXECUTE') THEN 'grants-wrong'
               WHEN (SELECT obj_description(to_regprocedure('public.admin_edit_practice_preference(uuid, text, text[], integer[], uuid[], boolean, boolean, boolean, text, date, date)'), 'pg_proc'))
                    <> 'Admin-only: replace an in-force rule''s conditions, level, priority and window (the coach and team stay). Audited as practice_preference.edited with before and after. 20261112010000.' THEN 'comment-wrong'
               WHEN public.admin_edit_practice_preference('ef000000-0000-4000-8000-0000000000d1'::uuid, 'prefer', ARRAY['THU']) ->> 'must_decision'
                    IS DISTINCT FROM 'kept_prefer' THEN 'meaning-wrong'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_editpending 2>&1 && grep -q 'EDITPENDING-VERDICT:restored' $SCRATCH/harness_editpending; then
        echo "  revert ${id}: the pending-edit revert restores the edit function as at 20261112010000 (its body, comment and grants) and an edit of a pending must at prefer decides it again"
      else
        echo "FAIL revert ${id}: the pending-edit revert did not restore the edit function or its old meaning"
        dump 10 $SCRATCH/harness_editpending; STATUS=1
      fi
    fi
    if [ "$id" = "20261117010000" ]; then
      # A revert that changes nothing, because the index exists in production independently of the
      # migration: it must say so, and leave the index there, the same GIN index, valid and not rebuilt
      # (the relfilenode read after the check above put the GIN index back).
      if ! grep -q 'this revert changes nothing: players_custom_attributes_gin_idx is present' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: the revert did not say it changes nothing and that the index is present"
        STATUS=1
      fi
      if psql_cmd "SELECT 'GININDEX-VERDICT:' || CASE
               WHEN to_regclass('public.players_custom_attributes_gin_idx') IS NULL THEN 'index-dropped'
               WHEN (SELECT relfilenode FROM pg_class WHERE oid = 'public.players_custom_attributes_gin_idx'::regclass) <> ${v_gin_node}::oid THEN 'index-rebuilt'
               WHEN pg_get_indexdef('public.players_custom_attributes_gin_idx'::regclass)
                    <> 'CREATE INDEX players_custom_attributes_gin_idx ON public.players USING gin (custom_attributes)' THEN 'definition-changed'
               WHEN NOT (SELECT indisvalid AND indisready FROM pg_index WHERE indexrelid = 'public.players_custom_attributes_gin_idx'::regclass) THEN 'not-valid'
               ELSE 'left-alone' END;" \
         >$SCRATCH/harness_gin_verdict 2>&1 && grep -q 'GININDEX-VERDICT:left-alone' $SCRATCH/harness_gin_verdict; then
        echo "  revert ${id}: the revert changes nothing: the GIN index on players (custom_attributes) is still there, valid, not rebuilt and as production defines it"
      else
        echo "FAIL revert ${id}: the revert did not leave players_custom_attributes_gin_idx as it was"
        dump 10 $SCRATCH/harness_gin_verdict; STATUS=1
      fi
    fi
    if [ "$id" = "20261118010000" ]; then
      # What the revert must leave: the column back as `boolean NOT NULL DEFAULT true`, both planted players
      # holding true, and the fence as 20261030010000 created it (md5 of its body without carriage returns,
      # naming the column again). Read from the catalogue, not from the revert's own NOTICE.
      if ! grep -qF 'this revert re-adds players.placement_eligible at its default: 2 player row(s) come back true' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 2 players and the revert did not say that 2 player row(s) come back true"
        STATUS=1
      fi
      if psql_cmd "SELECT 'DROPREVERT-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.players WHERE organization_id = 'dc000000-0000-4000-8000-00000000000a') <> 2 THEN 'seed-lost'
               WHEN NOT EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = 'public.players'::regclass AND a.attname = 'placement_eligible'
                                  AND NOT a.attisdropped AND format_type(a.atttypid, a.atttypmod) = 'boolean' AND a.attnotnull) THEN 'column-wrong'
               WHEN (SELECT pg_get_expr(d.adbin, d.adrelid) FROM pg_attrdef d JOIN pg_attribute a ON a.attrelid = d.adrelid AND a.attnum = d.adnum
                      WHERE a.attrelid = 'public.players'::regclass AND a.attname = 'placement_eligible') IS DISTINCT FROM 'true' THEN 'default-wrong'
               WHEN (SELECT count(*) FROM public.players WHERE organization_id = 'dc000000-0000-4000-8000-00000000000a' AND placement_eligible) <> 2 THEN 'rows-not-true'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) FROM pg_proc p WHERE p.oid = to_regprocedure('public.demo_fence_player_write()'))
                    IS DISTINCT FROM 'fb4c627e18ebaf5309750e6a177eac6c' THEN 'body-wrong'
               WHEN (SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure('public.demo_fence_player_write()')) !~ 'placement_eligible' THEN 'name-missing'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_droprevert 2>&1 && grep -q 'DROPREVERT-VERDICT:restored' $SCRATCH/harness_droprevert; then
        echo "  revert ${id}: the revert gives the two planted players the column back at true (boolean NOT NULL DEFAULT true) and restores the demo fence as at 20261030010000 (its body, naming the column)"
      else
        echo "FAIL revert ${id}: the revert did not restore the column and the demo fence as they were before the migration"
        dump 10 $SCRATCH/harness_droprevert; STATUS=1
      fi
    fi
    if [ "$id" = "20261120010000" ]; then
      # What the revert must leave: both games, the Published one still Published, the season column and its values
      # (it stays), the guard trigger WHEN (OLD.published) and no predicate function, the four bodies as 20261119010000
      # defines them (the revert checks the md5 itself; the verdict reads the catalogue again), and a save that goes back
      # to the tuple: a game sent WITH its id and a new place is then a new row, the old one left behind.
      if ! grep -qF 'this revert keeps game_assignments.season_settings_id (nullable): 2 game(s) carry a season' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 2 games with a season and the revert did not say that 2 carry one"
        STATUS=1
      fi
      if psql_cmd "SELECT 'IDREVERT-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.game_assignments WHERE organization_id = '1d000000-0000-4000-8000-00000000000a') <> 2 THEN 'seed-lost'
               WHEN (SELECT count(*) FROM public.game_assignments WHERE organization_id = '1d000000-0000-4000-8000-00000000000a' AND season_settings_id = '1d000000-0000-4000-8000-0000000000a1') <> 2 THEN 'season-lost'
               WHEN NOT (SELECT published FROM public.game_assignments WHERE id = '1d000000-0000-4000-8000-0000000000c1') THEN 'published-lost'
               WHEN to_regprocedure('public.game_is_held(uuid)') IS NOT NULL OR to_regprocedure('public.game_held_ids(uuid[])') IS NOT NULL THEN 'predicate-left'
               WHEN NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.game_assignments'::regclass AND t.tgname = 'game_assignments_published_guard'
                                  AND pg_get_triggerdef(t.oid) ~ 'WHEN \\(old\\.published\\)') THEN 'guard-wrong'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) FROM pg_proc p WHERE p.oid = to_regprocedure('public.persist_game_schedule(jsonb, jsonb)'))
                    IS DISTINCT FROM '906ee9c96d70fe3360800a07e73bc135' THEN 'save-wrong'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_idrevert 2>&1 && grep -q 'IDREVERT-VERDICT:restored' $SCRATCH/harness_idrevert; then
        echo "  revert ${id}: the revert keeps the two planted games, their season and the Published flag, brings the guard back WHEN (OLD.published), restores the save as at 20261119010000 and removes the predicate"
      else
        echo "FAIL revert ${id}: the revert did not leave the planted games and the 20261119010000 bodies as they were"
        dump 10 $SCRATCH/harness_idrevert; STATUS=1
      fi
    fi
    if [ "$id" = "20261124010000" ]; then
      # What the revert must leave: the organization level back in feature_flags (the row's true written, the key of an
      # organization with no row removed, so org_flag reads true and false as the resolver did), the one division value
      # counted as dropped, and no object of the migration. The revert checks the md5 of the two restored bodies itself.
      if ! grep -qF 'settings scope revert: 1 program or division value(s) dropped' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 1 division value, and the revert did not say it dropped 1"
        STATUS=1
      fi
      if psql_cmd "SELECT 'SCOPEREVERT-VERDICT:' || CASE
               WHEN public.org_flag('5d000000-0000-4000-8000-00000000000a', 'standings_count_outside_results', false) IS NOT TRUE THEN 'row-not-written-back'
               WHEN (SELECT feature_flags ? 'standings_count_outside_results' FROM public.organizations WHERE id = '5d000000-0000-4000-8000-00000000000b') THEN 'unset-key-left'
               WHEN to_regclass('public.scoped_settings') IS NOT NULL OR to_regclass('public.scoped_setting_keys') IS NOT NULL THEN 'table-left'
               WHEN to_regprocedure('public.scoped_setting_value(uuid,text)') IS NOT NULL OR to_regprocedure('public.admin_set_scoped_setting(text,text,uuid,jsonb)') IS NOT NULL
                    OR to_regprocedure('public.admin_set_division_practice_settings(uuid,integer,integer)') IS NOT NULL
                    OR to_regprocedure('public.scoped_settings_enforce_tenancy()') IS NOT NULL THEN 'function-left'
               WHEN (SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.standings_counts_outside(uuid)')) !~ 'org_flag' THEN 'seam-not-restored'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_ssrevert 2>&1 && grep -q 'SCOPEREVERT-VERDICT:restored' $SCRATCH/harness_ssrevert; then
        echo "  revert ${id}: the organization values are back in feature_flags (a row's true written, an unset key removed), the division value dropped and counted, no object of the migration left, the seam reading org_flag again"
      else
        echo "FAIL revert ${id}: the revert did not leave feature_flags and the catalogue as the model says"
        dump 10 $SCRATCH/harness_ssrevert; STATUS=1
      fi
    fi
    if [ "$id" = "20261123010000" ]; then
      # What the revert must leave: the practice (a rollback kept it, or an earlier writer made it: it is an ordinary row
      # now), the job, its staged row and its record gone, no function of the migration, and practice_schedule out of the
      # lists. The revert checks the md5 of the four restored bodies itself.
      if ! grep -qF 'this revert deletes 1 practice schedule import job(s), 1 staged row(s) and 1 rolled-back record(s)' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 1 job, 1 staged row and 1 record, and the revert did not say so"
        STATUS=1
      fi
      if psql_cmd "SELECT 'PIREVERT-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.practice_assignments WHERE id = '2a000000-0000-4000-8000-0000000000c1') <> 1 THEN 'practice-lost'
               WHEN (SELECT count(*) FROM public.import_jobs WHERE id = '2a000000-0000-4000-8000-0000000000d1') <> 0 THEN 'job-left'
               WHEN (SELECT count(*) FROM public.import_application_records WHERE import_job_id = '2a000000-0000-4000-8000-0000000000d1') <> 0 THEN 'records-left'
               WHEN to_regprocedure('public.apply_practice_import_job(uuid, boolean)') IS NOT NULL OR to_regprocedure('public.rollback_practice_import_job(uuid)') IS NOT NULL
                    OR to_regprocedure('public.map_practice_import_job(uuid, jsonb)') IS NOT NULL OR to_regprocedure('public.practice_import_referenced_ids(regclass, uuid[])') IS NOT NULL THEN 'function-left'
               WHEN (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'import_jobs_job_type_check') ~ 'practice_schedule' THEN 'list-left'
               WHEN cardinality(public.import_allowed_keys('practice_schedule')) <> 0 THEN 'allowlist-left'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_pirevert 2>&1 && grep -q 'PIREVERT-VERDICT:restored' $SCRATCH/harness_pirevert; then
        echo "  revert ${id}: the revert keeps the practice, deletes the job, its staged row and its record, leaves no function of the migration and takes practice_schedule out of the lists"
      else
        echo "FAIL revert ${id}: the revert did not leave the practice and the pre-migration lists as they were"
        dump 10 $SCRATCH/harness_pirevert; STATUS=1
      fi
    fi
    if [ "$id" = "20261122010000" ]; then
      # What the revert must leave: the planted game (a score is all it refuses over), no object of the migration, the
      # standings view over the legacy table again with its fourteen columns, and the predicate and the score function as a
      # build to 20261121010000 holds them (the revert checks the md5 of all ten bodies itself; the verdict reads the
      # catalogue again for two).
      if psql_cmd "SELECT 'SCOREREVERT-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.game_assignments WHERE id = '1f000000-0000-4000-8000-0000000000c1') <> 1 THEN 'game-lost'
               WHEN to_regclass('public.game_scores') IS NOT NULL OR to_regclass('public.current_game_runs') IS NOT NULL THEN 'relation-left'
               WHEN to_regprocedure('public.game_hold_code(uuid)') IS NOT NULL OR to_regprocedure('public.standings_counts_outside(uuid)') IS NOT NULL
                    OR to_regprocedure('public.copy_legacy_game_scores()') IS NOT NULL THEN 'function-left'
               WHEN (SELECT string_agg(a.attname, ',' ORDER BY a.attnum) FROM pg_attribute a WHERE a.attrelid = 'public.view_league_standings'::regclass AND a.attnum > 0 AND NOT a.attisdropped)
                    IS DISTINCT FROM 'team_id,organization_id,team_name,division_id,games_played,wins,losses,draws,goals_for,goals_against,goal_differential,points,division,season_settings_id' THEN 'view-columns'
               WHEN NOT EXISTS (SELECT 1 FROM pg_depend d JOIN pg_rewrite r ON r.oid = d.objid
                                 WHERE r.ev_class = 'public.view_league_standings'::regclass AND d.refobjid = 'public.games'::regclass) THEN 'view-not-legacy'
               WHEN NOT has_table_privilege('authenticated', 'public.view_league_standings', 'SELECT') THEN 'view-grant-lost'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) FROM pg_proc p WHERE p.oid = to_regprocedure('public.game_held_ids(uuid[])'))
                    IS DISTINCT FROM '3fba2e17e088e26fbd244f5faf9512f2' THEN 'predicate-wrong'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) FROM pg_proc p WHERE p.oid = to_regprocedure('public.update_game_score(uuid, uuid, smallint, smallint, jsonb)'))
                    IS DISTINCT FROM '645d8b408dc332795d6fa340dcb59643' THEN 'score-function-wrong'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_scorerevert 2>&1 && grep -q 'SCOREREVERT-VERDICT:restored' $SCRATCH/harness_scorerevert; then
        echo "  revert ${id}: the revert keeps the planted game, leaves no table, view or function of the migration, puts the standings view back over the legacy table and the predicate and score function back as at 20261121010000"
      else
        echo "FAIL revert ${id}: the revert did not leave the planted game and the pre-migration objects as they were"
        dump 10 $SCRATCH/harness_scorerevert; STATUS=1
      fi
    fi
    if [ "$id" = "20261121010000" ]; then
      # What the revert must leave: the one game that stays (its Game ID gone with the column), the NOTICE counts of what it
      # dropped, the job, its staged row and its records gone, no column or function of the migration, the five lists as they
      # were, and the audit action kept (an audit row may cite it). The revert checks the md5 of each restored body itself.
      if ! grep -qF 'this revert drops game_assignments.external_ref (1 game(s) carry a Game ID, which is lost)' $SCRATCH/harness_rev \
         || ! grep -qF 'it deletes 1 games import job(s), 1 staged row(s) and 2 rolled-back record(s)' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 1 game with a Game ID, 1 job, 1 staged row and 2 records, and the revert did not say so"
        STATUS=1
      fi
      if psql_cmd "SELECT 'IMPREVERT-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.game_assignments WHERE id = '1e000000-0000-4000-8000-0000000000c2') <> 1 THEN 'game-lost'
               WHEN (SELECT count(*) FROM public.import_jobs WHERE id = '1e000000-0000-4000-8000-0000000000d1') <> 0 THEN 'job-left'
               WHEN (SELECT count(*) FROM public.staging_import_rows WHERE import_job_id = '1e000000-0000-4000-8000-0000000000d1') <> 0 THEN 'rows-left'
               WHEN (SELECT count(*) FROM public.import_application_records WHERE import_job_id = '1e000000-0000-4000-8000-0000000000d1') <> 0 THEN 'records-left'
               WHEN EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = 'public.teams'::regclass AND a.attname = 'is_external' AND NOT a.attisdropped)
                    OR EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = 'public.game_assignments'::regclass AND a.attname IN ('external_ref', 'import_job_id') AND NOT a.attisdropped)
                    OR EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = 'public.schedule_tbd'::regclass AND a.attname IN ('external_ref', 'game_date') AND NOT a.attisdropped) THEN 'column-left'
               WHEN to_regprocedure('public.apply_game_import_job(uuid, boolean)') IS NOT NULL OR to_regprocedure('public.rollback_game_import_job(uuid)') IS NOT NULL
                    OR to_regprocedure('public.map_game_import_job(uuid, jsonb)') IS NOT NULL OR to_regprocedure('public.game_import_image(jsonb)') IS NOT NULL OR to_regprocedure('public.game_import_row_unchanged(jsonb, jsonb)') IS NOT NULL
                    OR to_regprocedure('public.normalise_external_label(text)') IS NOT NULL THEN 'function-left'
               WHEN (SELECT count(*) FROM public.audit_actions WHERE action IN ('game.slot_created', 'import.mapped')) <> 2 THEN 'action-lost'
               WHEN (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'import_jobs_job_type_check') ~ 'games' THEN 'list-left'
               WHEN (SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'schedule_tbd_reason_check') ~ 'imported-without-time' THEN 'reason-left'
               WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) FROM pg_proc p WHERE p.oid = to_regprocedure('public.game_assignments_published_guard()'))
                    IS DISTINCT FROM '2ffcfb1f9651757594b63d273cd65206' THEN 'guard-wrong'
               ELSE 'restored' END;" \
         >$SCRATCH/harness_impreverts 2>&1 && grep -q 'IMPREVERT-VERDICT:restored' $SCRATCH/harness_impreverts; then
        echo "  revert ${id}: the revert keeps the planted game, deletes the job, its staged row and records, leaves no column or function of the migration, puts the lists and the guard back and keeps the audit action"
      else
        echo "FAIL revert ${id}: the revert did not leave the planted game and the pre-migration objects as they were"
        dump 10 $SCRATCH/harness_impreverts; STATUS=1
      fi
    fi
    if [ "$id" = "20261112010000" ]; then
      # The seed planted 8 rules in force (2 pending musts, 2 musts kept as a prefer), 3 history rows, 4 teams, 1 window, 3 priorities.
      if ! grep -qF 'this revert writes 8 in-force rule(s) back as scalar rows (2 pending must(s) as requested rows); it drops 3 removed/replaced history row(s) and loses the team of the rules (4 team(s)), 1 date window(s) and 3 priority(ies)' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 8 rules in force (2 pending, 2 kept as a prefer), 3 history rows, 4 teams, 1 window and 3 priorities, and the revert did not warn with those figures"
        STATUS=1
      fi
      # A must the admin kept as a prefer comes back a prefer (approved), never an enforced must; the pending
      # one comes back a requested must; the only approved must left is the accepted start (review of #683).
      # What the revert must leave: the two coaches, 6 scalar rows (4 approved, 2 requested: two rules of one
      # coach on one weekday are one row), the pending keep-venue as a NULL value, the staged preference row
      # gone with its job kept, and the whole public catalogue equal to a build at 20261111010000 (read
      # 2026-10-27 with the same query: 10968167...:1643). The count is part of the verdict.
      if psql_cmd "SELECT 'RULES-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.coaches WHERE organization_id = 'ee000000-0000-4000-8000-00000000000a') <> 2
                 OR (SELECT count(*) FROM public.import_jobs WHERE id = 'ee000000-0000-4000-8000-0000000000f1') <> 1 THEN 'seed-lost'
               WHEN (SELECT count(*) FROM public.staging_import_rows WHERE import_job_id = 'ee000000-0000-4000-8000-0000000000f1') <> 0 THEN 'staged-left'
               WHEN (SELECT count(*) FROM public.coach_practice_preferences) <> 6
                 OR (SELECT count(*) FROM public.coach_practice_preferences WHERE status = 'approved') <> 4
                 OR (SELECT count(*) FROM public.coach_practice_preferences WHERE status = 'requested') <> 2 THEN 'rows-wrong'
               WHEN NOT EXISTS (SELECT 1 FROM public.coach_practice_preferences WHERE dimension = 'weekday' AND level = 'prefer_keep'
                                  AND value = to_jsonb('FRI'::text) AND status = 'approved'
                                  AND coach_id = 'ee000000-0000-4000-8000-0000000000c2')
                 OR NOT EXISTS (SELECT 1 FROM public.coach_practice_preferences WHERE dimension = 'weekday' AND level = 'must_keep'
                                  AND value = to_jsonb('FRI'::text) AND status = 'requested'
                                  AND coach_id = 'ee000000-0000-4000-8000-0000000000c2')
                 OR EXISTS (SELECT 1 FROM public.coach_practice_preferences WHERE level = 'must_keep' AND status = 'approved'
                              AND dimension <> 'start_time') THEN 'kept-prefer-became-must'
               WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE dimension = 'weekday' AND status = 'approved'
                        AND coach_id = 'ee000000-0000-4000-8000-0000000000c1') <> 1 THEN 'weekday-not-one-row'
               WHEN NOT EXISTS (SELECT 1 FROM public.coach_practice_preferences WHERE dimension = 'weekday' AND level = 'prefer_keep'
                                  AND value = to_jsonb('TUE'::text) AND status = 'approved'
                                  AND coach_id = 'ee000000-0000-4000-8000-0000000000c1')
                 OR NOT EXISTS (SELECT 1 FROM public.coach_practice_preferences WHERE dimension = 'venue' AND level = 'must_keep'
                                  AND value IS NULL AND status = 'requested'
                                  AND coach_id = 'ee000000-0000-4000-8000-0000000000c2') THEN 'rows-wrong'
               WHEN fp = '109681677951bbb57f3769ed70c29853:1643' THEN 'restored'
               ELSE 'wrong ' || fp END
             FROM (SELECT (SELECT md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*) FROM (
  SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
         || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
         || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
         || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
    FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
  UNION ALL
  SELECT 'p|' || schemaname || '|' || tablename || '|' || policyname || '|' || cmd || '|' || roles::text || '|' || coalesce(qual, '') || '|' || coalesce(with_check, '')
    FROM pg_policies WHERE schemaname IN ('public', 'storage')
  UNION ALL
  SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
    FROM pg_constraint WHERE connamespace = 'public'::regnamespace
  UNION ALL
  SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
         || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
    FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
   WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped
  UNION ALL
  SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid) FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid WHERE c.relnamespace = 'public'::regnamespace
  UNION ALL
  SELECT 't|' || tgrelid::regclass::text || '|' || tgname FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)
  UNION ALL
  SELECT 'c|' || c.relname || '|' || coalesce(obj_description(c.oid, 'pg_class'), '') FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r'

) s) AS fp) t;" \
         >$SCRATCH/harness_rules 2>&1 && grep -q 'RULES-VERDICT:restored' $SCRATCH/harness_rules; then
        echo "  revert ${id}: the rules revert refuses a multi-value rule and a disagreement, writes the rest back as 6 scalar rows with the pending musts requested and a kept-as-prefer must still a prefer, deletes the staged preference rows, and restores the catalogue as at 20261111010000"
      else
        echo "FAIL revert ${id}: the rules revert did not restore the catalogue as at 20261111010000, or lost the rules' data"
        dump 10 $SCRATCH/harness_rules; STATUS=1
      fi
    fi
    if [ "$id" = "20261104010000" ]; then
      # The seed kept one coach with two links; the revert counts them and deletes none. The whole
      # public catalogue (every function with its posture, grants, comment and body md5, every
      # policy in public and storage, constraint, column, index, trigger and table comment) must
      # equal a build at 20261103020000, read 2026-10-27 with the same query: 87060e9a...:1562. The
      # count is part of the verdict, so a lookup that finds nothing cannot pass.
      if ! grep -q 'this revert restores the coach arms and the global coach email key; 2 coach_team_requests row(s) stay as data' $SCRATCH/harness_rev; then
        echo "FAIL revert ${id}: planted 2 coach links and the revert did not count them"
        STATUS=1
      fi
      if psql_cmd "SELECT 'ADMINONLY-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.coaches WHERE organization_id = 'ea000000-0000-4000-8000-00000000000a') <> 1
                 OR (SELECT count(*) FROM public.coach_team_requests WHERE organization_id = 'ea000000-0000-4000-8000-00000000000a') <> 2 THEN 'seed-lost'
               WHEN fp = '87060e9a2305e59b3ec68eca858d0bec:1562' THEN 'restored'
               ELSE 'wrong ' || fp END
             FROM (SELECT (SELECT md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*) FROM (
  SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
         || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
         || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
         || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
    FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
  UNION ALL
  SELECT 'p|' || schemaname || '|' || tablename || '|' || policyname || '|' || cmd || '|' || roles::text || '|' || coalesce(qual, '') || '|' || coalesce(with_check, '')
    FROM pg_policies WHERE schemaname IN ('public', 'storage')
  UNION ALL
  SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
    FROM pg_constraint WHERE connamespace = 'public'::regnamespace
  UNION ALL
  SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
         || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
    FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
   WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped
  UNION ALL
  SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid) FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid WHERE c.relnamespace = 'public'::regnamespace
  UNION ALL
  SELECT 't|' || tgrelid::regclass::text || '|' || tgname FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)
  UNION ALL
  SELECT 'c|' || c.relname || '|' || coalesce(obj_description(c.oid, 'pg_class'), '') FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r'

) s) AS fp) t;" \
         >$SCRATCH/harness_adminonly 2>&1 && grep -q 'ADMINONLY-VERDICT:restored' $SCRATCH/harness_adminonly; then
        echo "  revert ${id}: the admin-only revert restores the fourteen coach functions, the replaced bodies, the eight read policies, both role checks and the global coach email key as at 20261103020000, and keeps the coaches and their links"
      else
        echo "FAIL revert ${id}: the admin-only revert did not restore the catalogue as at 20261103020000"
        dump 10 $SCRATCH/harness_adminonly; STATUS=1
      fi
    fi
    if [ "$id" = "20261104020000" ]; then
      # The columns come back empty with their three constraints; the whole catalogue must equal a
      # build at 20261104010000 (read 2026-10-27 with the same query: b38478dc...:1549, after the rollback finalizer's deleted-coach guard), and the
      # coach survives.
      if psql_cmd "SELECT 'DROPLINK-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM public.coaches WHERE organization_id = 'eb100000-0000-4000-8000-00000000000a' AND user_id IS NULL AND profile_id IS NULL) <> 1 THEN 'seed-lost'
               WHEN fp = 'b38478dc186c9afffe147586add71e8c:1549' THEN 'restored'
               ELSE 'wrong ' || fp END
             FROM (SELECT (SELECT md5(string_agg(x, E'\\n' ORDER BY x)) || ':' || count(*) FROM (
  SELECT 'f|' || p.oid::regprocedure::text || '|' || p.prosecdef || '|' || p.provolatile::text || '|'
         || coalesce(array_to_string(p.proconfig, ','), '') || '|' || pg_get_function_result(p.oid) || '|'
         || pg_get_function_arguments(p.oid) || '|' || coalesce((SELECT string_agg(e::text, ',' ORDER BY e::text) FROM unnest(p.proacl) e), '') || '|' || md5(p.prosrc)
         || '|' || coalesce(obj_description(p.oid, 'pg_proc'), '') AS x
    FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
  UNION ALL
  SELECT 'p|' || schemaname || '|' || tablename || '|' || policyname || '|' || cmd || '|' || roles::text || '|' || coalesce(qual, '') || '|' || coalesce(with_check, '')
    FROM pg_policies WHERE schemaname IN ('public', 'storage')
  UNION ALL
  SELECT 'k|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid)
    FROM pg_constraint WHERE connamespace = 'public'::regnamespace
  UNION ALL
  SELECT 'a|' || c.relname || '|' || a.attname || '|' || format_type(a.atttypid, a.atttypmod) || '|' || a.attnotnull
         || '|' || coalesce(pg_get_expr(d.adbin, d.adrelid), '') || '|' || coalesce(col_description(c.oid, a.attnum), '')
    FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
   WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped
  UNION ALL
  SELECT 'i|' || indexrelid::regclass::text || '|' || pg_get_indexdef(indexrelid) FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid WHERE c.relnamespace = 'public'::regnamespace
  UNION ALL
  SELECT 't|' || tgrelid::regclass::text || '|' || tgname FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)
  UNION ALL
  SELECT 'c|' || c.relname || '|' || coalesce(obj_description(c.oid, 'pg_class'), '') FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r'

) s) AS fp) t;" \
         >$SCRATCH/harness_droplink 2>&1 && grep -q 'DROPLINK-VERDICT:restored' $SCRATCH/harness_droplink; then
        echo "  revert ${id}: the drop-link revert adds coaches.user_id and profile_id back empty with their foreign keys and unique, as at 20261104010000, and keeps the coach"
      else
        echo "FAIL revert ${id}: the drop-link revert did not restore the catalogue as at 20261104010000"
        dump 10 $SCRATCH/harness_droplink; STATUS=1
      fi
    fi
    if [ "$id" = "20261103020000" ]; then
      # Nothing to lose: the views derive from tables. The two views must be back, each security_invoker,
      # with the columns a fresh build had, and the four other views untouched. The column lists are the
      # catalogue snapshot's own entries (supabase/catalog-snapshot.json at 20261102010000).
      if grep -q 'this revert creates 2 view(s)' $SCRATCH/harness_rev &&
         psql_cmd "SELECT 'VIEWS-VERDICT:' || CASE
               WHEN (SELECT count(*) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind = 'v'
                      AND relname IN ('view_org_metrics', 'view_league_standings', 'field_closures', 'import_efficiency_metrics')) <> 4 THEN 'others-lost'
               WHEN (SELECT string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod), ', ' ORDER BY a.attnum)
                       FROM pg_attribute a WHERE a.attrelid = 'public.coach_team_map'::regclass AND a.attnum > 0 AND NOT a.attisdropped)
                    <> 'coach_user_id uuid, team_id uuid' THEN 'coach_team_map-wrong'
               WHEN (SELECT string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod), ', ' ORDER BY a.attnum)
                       FROM pg_attribute a WHERE a.attrelid = 'public.view_facility_usage'::regclass AND a.attnum > 0 AND NOT a.attisdropped)
                    <> 'field_id uuid, organization_id uuid, field_name text, practice_count bigint, game_count bigint, total_events bigint' THEN 'view_facility_usage-wrong'
               WHEN (SELECT count(*) FROM pg_class WHERE oid IN ('public.coach_team_map'::regclass, 'public.view_facility_usage'::regclass)
                      AND (reloptions::text LIKE '%security_invoker=true%' OR reloptions::text LIKE '%security_invoker=on%')) <> 2 THEN 'not-invoker'
               ELSE 'restored' END;" \
           >$SCRATCH/harness_views 2>&1 && grep -q 'VIEWS-VERDICT:restored' $SCRATCH/harness_views; then
        echo "  revert ${id}: the views revert recreates coach_team_map and view_facility_usage with a fresh build's columns, both security_invoker, and leaves the four views the app reads"
      else
        echo "FAIL revert ${id}: the views revert did not recreate both views as a fresh build had them"
        dump 10 $SCRATCH/harness_views; STATUS=1
      fi
    fi
    if [ "$id" = "20261006000000" ]; then
      # The seed planted 3 organisations' settings, 2 with links, 3 links.
      if grep -q 'this revert DESTROYS the heat settings of 3 organisation(s), 2 of them with guidance links (3 link(s) in total)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the heat settings it was about to destroy, the organisations with links, and the links"
      else
        echo "FAIL revert ${id}: planted 3 organisations' heat settings (2 with links, 3 links) and the revert did not warn with those figures"
        STATUS=1
      fi
    fi
    if [ "$id" = "20261003000000" ]; then
      # The seed planted 3 rows across 2 slots, 1 approved -- all distinct.
      if grep -q 'this revert DESTROYS 3 practice lighting override row(s) across 2 slot(s); 1 of them are APPROVED' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the lighting overrides it was about to destroy, the slots they span, and the approved ones"
      else
        echo "FAIL revert ${id}: planted 3 lighting override rows across 2 slots, 1 approved, and the revert did not warn with those figures"
        STATUS=1
      fi
    fi
    if [ "$id" = "20260927000000" ]; then
      # The seed planted 3 rows across 2 coaches, 1 approved -- all distinct.
      if grep -q 'this revert DESTROYS 3 coach practice preference row(s) across 2 coach(es); 1 of them are APPROVED' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the coach practice preferences it was about to destroy, the coaches they span, and the approved ones"
      else
        echo "FAIL revert ${id}: planted 3 preference rows across 2 coaches, 1 approved, and the revert did not warn with those figures"
        STATUS=1
      fi
    fi
    if [ "$id" = "20260912000000" ]; then
      # **The exposure the revert creates, read back from its own transcript.**
      # Two figures, both made unique by the seed: the venue that loses a gate
      # is NAMED, and the totals separate "examined" from "exposed".
      if grep -q 'venue Gate Exposed Park' $SCRATCH/harness_rev &&
         grep -q 'loses its containment gate: at least 3 node(s) have no end date of their own' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the venue that loses its containment gate and counted the nodes exposed whatever date is chosen"
      else
        echo "FAIL revert ${id}: planted a live venue with three undated nodes and the revert did not name it, or miscounted them"
        STATUS=1
      fi
      # **Examined 2, exposed 1** -- three venues are PLANTED, and the
      # already-retired one is skipped by the revert's `effective_to IS NULL`
      # loop, so only two are examined. A check reading the wrong set gets one
      # of these wrong: the already-retired venue must be excluded from BOTH,
      # and the venue whose only child carries its own date must be examined and
      # NOT exposed.
      # **The venue-level claim is EXACT and needs no bound.** A venue holding
      # at least one undated node loses its gate for every date that could be
      # chosen, so `examined` and `of which` are totals rather than floors --
      # which is why the reword that turned the PER-VENUE figure into a stated
      # lower bound left this line untouched.
      if grep -q 'live venues examined: 2, of which 1 lose a gate' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert examined both live venues and counted only the one that loses a gate"
      else
        echo "FAIL revert ${id}: the revert's examined/exposed totals do not match the planted estate"
        STATUS=1
      fi
      # **The bound is STATED, not merely intended.** The per-venue figure is a
      # floor; a transcript that prints the floor without saying which way it is
      # loose reads as a total, which is the overclaim the reword removed. If
      # this clause is ever dropped the numbers silently go back to overclaiming.
      if grep -q 'the per-venue counts are a FLOOR' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert says its per-venue exposure figure is a floor and which way it moves"
      else
        echo "FAIL revert ${id}: the revert printed a per-venue exposure count without naming it a floor"
        STATUS=1
      fi
      # The restore really happened, confirmed from the catalogue rather than
      # from the revert's own NOTICE.
      # **No dollar-quoted block here, and that is not a style choice.** The
      # first version used `DO $chk$ ... $chk$`, and `psql_cmd` reaches the
      # cluster through `runuser -- bash -lc "..."`, so the string is expanded
      # by a SECOND shell: `$chk` became empty and PostgreSQL received
      # `DO $ BEGIN`, a syntax error the stage then reported as "the gate
      # survived the revert". A check that fails for a reason other than the
      # one it names is worse than no check, because its failure is read as
      # evidence about the thing it was pointed at.
      #
      # So the verdict is a single printed token, and there are THREE of them:
      # `true` (the gate survived), `false` (it is gone) and `unreadable` (the
      # function is missing, so `prosrc` is NULL and `LIKE` yields NULL). Only
      # `false` passes -- a missing function cannot masquerade as a clean
      # revert, which is exactly what a bare "no match" test would have let it
      # do.
      if psql_cmd "SELECT 'GATE-VERDICT:' || COALESCE((
             (SELECT p.prosrc FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
               WHERE n.nspname='public' AND p.proname='admin_retire_location')
             LIKE '%contained_estate_after_effective_to%')::text, 'unreadable') AS verdict;" \
         >$SCRATCH/harness_gate 2>&1 && grep -q 'GATE-VERDICT:false' $SCRATCH/harness_gate; then
        echo "  | (checked) the containment gate is gone from admin_retire_location after the revert"
      else
        echo "FAIL revert ${id}: admin_retire_location did not come back without the containment gate"
        dump 10 $SCRATCH/harness_gate; STATUS=1
      fi
    fi

    if [ "$id" = "20260911000000" ]; then
      # Three counts, three checks, each against a figure the seed above made
      # unique. `closing 3 field(s)` is the containment figure, and it is
      # derived from `fields` rather than from anything the retirement wrote --
      # a retirement writes nothing to a child, so a check reading child state
      # would report zero for a total loss.
      if grep -q 'LOSING venue retirement: Gap B Park' $SCRATCH/harness_rev &&
         grep -q 'closing 3 field(s)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the venue retirement it was about to erase and the fields its containment was closing"
      else
        echo "FAIL revert ${id}: planted a retired venue with three fields and the revert did not name it, or miscounted the containment"
        STATUS=1
      fi
      if grep -q 'LOSING sub-surface retirement: Gap B Pitch One North' $SCRATCH/harness_rev &&
         grep -q 'erasing 1 venue retirement(s) and 2 sub-surface retirement(s)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named both sub-surface retirements and totalled the two kinds separately"
      else
        echo "FAIL revert ${id}: planted two retired sub-surfaces and the revert did not name or total them"
        STATUS=1
      fi
      # **The restore is the dangerous half.** Dropping the scoped producer
      # without putting the three-argument one back leaves admin_retire_field,
      # admin_delete_field and rollback_field_import_job raising 42883 on every
      # call -- the three guards standing between an admin click and a
      # destroyed schedule. The revert asserts this itself; this is the
      # independent confirmation, read from the catalogue rather than from the
      # revert's own NOTICE.
      if grep -q 'the three-argument producer is restored with all 6 arms' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert proved its own restore of the three-argument producer"
      else
        echo "FAIL revert ${id}: the revert did not prove it restored the three-argument producer"
        STATUS=1
      fi
      # **There is deliberately NO catalogue verdict on field_bookings here**,
      # and its absence is the finding rather than an omission. The first
      # version of this stage asked the catalogue for GONE / AMBIGUOUS:n /
      # STILL-SCOPED / RESTORED exactly as the 20260909000000 stage does --
      # and it could not fail. The revert asserts its own restore IN THE SAME
      # TRANSACTION: a missing function raises, a wrong signature raises, and
      # two functions make its `oidvectortypes((SELECT proargtypes ...))`
      # scalar subquery raise 21000. Every state this verdict could have
      # reported fails the revert before the verdict runs.
      #
      # Measured, not reasoned about: the plant `R7 revert drops a producer
      # signature that does not exist` leaves two functions standing, and it
      # is CAUGHT by the revert's own assertion -- so the verdict scored
      # CAUGHT ELSEWHERE, which is how a check that cannot fail announces
      # itself. Deleting it is right; keeping it with a prover that exercises
      # something else would be the hollow guarantee this harness exists to
      # find. The claim it printed is covered by `R7 revert never restores the
      # three-argument producer`, against the assertion that really runs.
      # And every lifecycle object this migration added is gone. A revert that
      # leaves an RPC calling a producer that can no longer answer its question
      # is worse than one that leaves nothing.
      v_left=$(psql_cmd "SELECT coalesce(string_agg(p.proname, ',' ORDER BY p.proname), 'none')
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('admin_retire_location','admin_unretire_location',
                          'admin_retire_field_subunit','admin_unretire_field_subunit',
                          'estate_scope_covers','estate_contained_nodes')" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_left" != "none" ]; then
        echo "FAIL revert ${id}: these objects survived the revert: ${v_left}"
        STATUS=1
      else
        echo "  | (checked) all six lifecycle objects this migration added are gone"
      fi
      # **Both halves, because the claim names both.** This printed "and
      # fields.effective_to is untouched" while querying only the two tables
      # this migration adds -- a revert that also dropped `fields.effective_to`,
      # destroying every retirement 20260906000000 recorded, would have printed
      # that reassurance and exited green. Caught by /code-review at high. The
      # verdict is one string so a survivor and a casualty are distinguishable.
      v_cols=$(psql_cmd "SELECT
        coalesce((SELECT string_agg(table_name, ',' ORDER BY table_name)
                    FROM information_schema.columns
                   WHERE table_schema = 'public' AND column_name = 'effective_to'
                     AND table_name IN ('locations','field_subunits')), 'none')
        || '/' ||
        (SELECT count(*)::text FROM information_schema.columns
          WHERE table_schema = 'public' AND table_name = 'fields'
            AND column_name = 'effective_to')" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_cols" != "none/1" ]; then
        echo "FAIL revert ${id}: expected none/1 (both new columns gone, fields.effective_to intact), got ${v_cols}"
        STATUS=1
      else
        echo "  | (checked) both effective_to columns are gone, and fields.effective_to is untouched"
      fi
    fi
    if [ "$id" = "20260906000000" ]; then
      if grep -q 'LOSING future retirement: field Closing Soon' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the retirement it was about to erase"
      else
        echo "FAIL revert ${id}: planted a future-dated retirement and the revert did not name it"
        STATUS=1
      fi
    fi
    if [ "$id" = "20260908000000" ]; then
      # It counted what the database already holds. The seed above planted
      # exactly one, so a revert that counted nothing -- or counted rows it
      # should not -- fails here instead of printing a reassuring zero.
      if grep -q 'ORPHANS: 1 field-less availability profile' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the field-less profile already in the database"
      else
        echo "FAIL revert ${id}: planted a field-less profile with a blackout window and the revert did not count it"
        STATUS=1
      fi
      # And it named what restoring the old body costs. A revert that quietly
      # reinstates a silent accretion is the same silence one level up.
      if grep -q 'RESTORING finalize_field_availability_import_job' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the import guard it was putting back"
      else
        echo "FAIL revert ${id}: restored the unguarded finalize without naming what that costs"
        STATUS=1
      fi
      # **The migration bundles three fixes and the revert undoes all three.**
      # Restoring the body verbatim also reinstates the outright
      # `warning_summary` assignment and drops the `validation_errors` clearing,
      # and a warning naming one cost of three reads as complete to an operator
      # reverting during an incident. The seed above plants a row refused with
      # reason=field_unresolved so the count in that warning cannot pass on an
      # empty table -- the same reasoning as the orphaned profile beside it.
      if grep -q 'ALSO REVERTING two fixes bundled into 20260908000000' $SCRATCH/harness_rev &&
         grep -q '1 staged row(s) currently refused' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the two bundled fixes it also undoes, and counted the rows one of them strands"
      else
        echo "FAIL revert ${id}: planted a row refused with reason=field_unresolved and the revert did not name the two bundled fixes it undoes, or did not count it"
        STATUS=1
      fi
      # **Present in the catalogue is not the same as reverted.** The verdict
      # enumerates the ways this can be wrong rather than testing for the one
      # way it can be right: no function at all, two of them (a second overload
      # is a route round whichever body a caller means), or a body that still
      # carries the guard because the revert was a no-op. `field_unresolved`
      # has no prefix-sibling in this repository, so unlike the
      # field_bookings/field_bookings_digest pair this LIKE cannot fire on a
      # different identifier.
      v_fin_verdict=$(psql_cmd "SELECT CASE
             WHEN count(*) = 0 THEN 'GONE'
             WHEN count(*) > 1 THEN 'AMBIGUOUS:' || count(*)
             WHEN bool_or(p.prosrc LIKE '%field_unresolved%') THEN 'STILL-GUARDED'
             ELSE 'RESTORED'
           END
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'finalize_field_availability_import_job'" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_fin_verdict" != "RESTORED" ]; then
        echo "FAIL revert ${id}: finalize_field_availability_import_job after the revert reads ${v_fin_verdict}, wanted RESTORED"
        STATUS=1
      else
        echo "  | (checked) exactly one public.finalize_field_availability_import_job survives the revert, and its body no longer carries the resolution guard"
      fi
    fi
    if [ "$id" = "20260909000000" ]; then
      # **Four warnings, four checks, and two of them carry a count.** LIVE-2's
      # round 1 found a revert naming one cost of three; the answer was not
      # "write three sentences" but "make each sentence a check, and make the
      # countable ones count something that is really there". The seed above
      # planted exactly one attached profile with one window, and exactly one
      # import job carrying a field_rollback.blocked list.
      if grep -q 'EXPOSING 1 availability profile(s) currently attached to a field, carrying 1 blackout window' $SCRATCH/harness_rev &&
         grep -q '2 profile(s) in this database are already in that state' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the attached profile and its window it was about to expose, and the orphan already there"
      else
        echo "FAIL revert ${id}: planted an attached profile with a window and an already-orphaned one, and the revert did not count all three"
        STATUS=1
      fi
      if grep -q 'RESTORING public.field_bookings to five kinds' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the sixth booking kind it was removing"
      else
        echo "FAIL revert ${id}: restored the five-kind producer without naming what that costs"
        STATUS=1
      fi
      if grep -q 'RESTORING rollback_field_import_job to its two-table guard' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the rollback guard it was putting back"
      else
        echo "FAIL revert ${id}: restored the two-table rollback guard without naming what that costs"
        STATUS=1
      fi
      if grep -q 'ALSO REVERTING two silent switch arms and the blocked list' $SCRATCH/harness_rev &&
         grep -q '1 existing import job(s) carry a field_rollback.blocked list' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the two silent arms it restores, and counted the jobs whose blocked list is stranded"
      else
        echo "FAIL revert ${id}: planted a job carrying field_rollback.blocked and the revert did not name the silent arms it restores, or did not count it"
        STATUS=1
      fi
      # **Present in the catalogue is not the same as reverted**, and the two
      # functions fail differently. The producer can be gone, duplicated, or
      # still carrying the sixth arm; the rollback can be gone, duplicated, or
      # still calling the producer. `availability_profile` has no
      # prefix-sibling in this schema, so unlike field_bookings /
      # field_bookings_digest this LIKE cannot fire on a different identifier.
      v_prod_verdict=$(psql_cmd "SELECT CASE
             WHEN count(*) = 0 THEN 'GONE'
             WHEN count(*) > 1 THEN 'AMBIGUOUS:' || count(*)
             WHEN bool_or(p.prosrc LIKE '%availability_profile%') THEN 'STILL-SIX-KINDS'
             ELSE 'RESTORED'
           END
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'field_bookings'" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_prod_verdict" != "RESTORED" ]; then
        echo "FAIL revert ${id}: field_bookings after the revert reads ${v_prod_verdict}, wanted RESTORED"
        STATUS=1
      else
        echo "  | (checked) exactly one public.field_bookings survives the revert, and it no longer enumerates the profile"
      fi
      v_roll_verdict=$(psql_cmd "SELECT CASE
             WHEN count(*) = 0 THEN 'GONE'
             WHEN count(*) > 1 THEN 'AMBIGUOUS:' || count(*)
             WHEN bool_or(p.prosrc LIKE '%field_bookings%') THEN 'STILL-CALLS-PRODUCER'
             ELSE 'RESTORED'
           END
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'rollback_field_import_job'" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_roll_verdict" != "RESTORED" ]; then
        echo "FAIL revert ${id}: rollback_field_import_job after the revert reads ${v_roll_verdict}, wanted RESTORED"
        STATUS=1
      else
        echo "  | (checked) exactly one public.rollback_field_import_job survives the revert, and it no longer calls the producer"
      fi
      # And the restored constraint is the one that matters, read from the
      # catalogue rather than inferred from the ALTER having parsed.
      v_fk=$(psql_cmd "SELECT COALESCE(max(con.confdeltype::text), 'MISSING')
        FROM pg_constraint con
        JOIN pg_class src ON src.oid = con.conrelid
        JOIN pg_class tgt ON tgt.oid = con.confrelid
       WHERE con.contype = 'f' AND src.relname = 'field_availability_profiles'
         AND tgt.relname = 'fields'" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_fk" != "n" ]; then
        echo "FAIL revert ${id}: field_availability_profiles.field_id reads ON DELETE '${v_fk}' after the revert, wanted n (SET NULL)"
        STATUS=1
      else
        echo "  | (checked) field_availability_profiles.field_id is back to ON DELETE SET NULL"
      fi
      # **The revert DROPS two helpers, so the body it restores must not call
      # them.** A restored body that still does raises undefined_function on
      # every subsequent delete -- present in the catalogue and not callable,
      # which is the R3 shape one migration along. Enumerated by the ways it
      # can be wrong rather than tested for the one way it can be right.
      v_adf_verdict=$(psql_cmd "SELECT CASE
             WHEN count(*) = 0 THEN 'GONE'
             WHEN count(*) > 1 THEN 'AMBIGUOUS:' || count(*)
             WHEN bool_or(p.prosrc LIKE '%field_availability_scenario_ids_on_field%'
                       OR p.prosrc LIKE '%prune_empty_field_availability_scenarios%')
               THEN 'STILL-PRUNES'
             ELSE 'RESTORED'
           END
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'admin_delete_field'" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_adf_verdict" != "RESTORED" ]; then
        echo "FAIL revert ${id}: admin_delete_field after the revert reads ${v_adf_verdict}, wanted RESTORED"
        STATUS=1
      else
        echo "  | (checked) exactly one public.admin_delete_field survives the revert, and it no longer calls the dropped scenario helpers"
      fi
    fi
    if [ "$id" = "20260910000000" ]; then
      # **Three costs, three checks, and every one of them counts.** The seed
      # above planted 2 admin windows, 1 edit audit row and 3 import windows --
      # three different figures, so a warning counting the WRONG set cannot
      # print the RIGHT number.
      if grep -q 'RESTORING remove-and-re-add as the only way to change a blackout: each of the 2 admin-authored window(s)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the admin-authored windows that go back to losing their id on an edit"
      else
        echo "FAIL revert ${id}: planted 2 admin-authored blackouts and the revert did not name or count what they lose"
        STATUS=1
      fi
      if grep -q 'ALSO REVERTING the single-entry edit audit shape: 1 existing audit row(s)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the edit audit rows whose operation stops having a writer"
      else
        echo "FAIL revert ${id}: planted an admin_update_field_blackout audit row and the revert did not name or count the vocabulary it closes"
        STATUS=1
      fi
      if grep -q 'ALSO REVERTING the 0A000 import-owned refusal: 3 window(s)' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the frozen import windows that lose their server-side refusal"
      else
        echo "FAIL revert ${id}: planted 3 import-owned windows and the revert did not name or count the refusal they lose"
        STATUS=1
      fi
      # **Present in the catalogue is not the same as reverted.** This revert
      # drops a function, so the only right answer is GONE -- and the ways it
      # can be wrong are enumerated rather than one way it can be right, the
      # shape LIVE-2's R3 plants established. `SURVIVES` covers a DROP whose
      # argument list drifted from the CREATE's, which is exactly how
      # docs/sql/reverts/20260504060000 became a silent no-op.
      v_upd_verdict=$(psql_cmd "SELECT CASE
             WHEN count(*) = 0 THEN 'GONE'
             WHEN count(*) > 1 THEN 'AMBIGUOUS:' || count(*)
             ELSE 'SURVIVES'
           END
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'admin_update_field_blackout'" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_upd_verdict" != "GONE" ]; then
        echo "FAIL revert ${id}: admin_update_field_blackout after the revert reads ${v_upd_verdict}, wanted GONE"
        STATUS=1
      else
        echo "  | (checked) no overload of public.admin_update_field_blackout survives the revert"
      fi
      # ... and its two siblings are untouched. This migration adds a function
      # and changes none, so a revert that took a sibling with it would be
      # destroying capability the operator never asked to lose -- and nothing
      # else here would notice, because every check above is about the new one.
      v_sib=$(psql_cmd "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public'
         AND p.proname IN ('admin_create_field_blackout','admin_delete_field_blackout')" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_sib" != "2" ]; then
        echo "FAIL revert ${id}: the create/delete siblings read ${v_sib} after the revert, wanted 2"
        STATUS=1
      else
        echo "  | (checked) both blackout siblings survive the revert untouched"
      fi
    fi
    if [ "$id" = "20260907000000" ]; then
      if grep -q 'EXPOSING 1 practice_assignment' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert counted the practice assignment it was about to expose"
      else
        echo "FAIL revert ${id}: planted a practice_assignment with a field_id and the revert did not count it"
        STATUS=1
      fi
      # It also puts admin_retire_field back on its own four-arm union, and must
      # say so: a revert that silently reinstates an under-reporting guard is
      # the same silence this PR exists to remove, one level up.
      if grep -q 'RESTORING admin_retire_field' $SCRATCH/harness_rev; then
        echo "  | (checked) the revert named the retirement guard it was putting back"
      else
        echo "FAIL revert ${id}: restored the old admin_retire_field without naming what that costs"
        STATUS=1
      fi
      # And the restored RPC must actually WORK -- the producer it used to call
      # is gone by now, so a revert that left the call in place would leave the
      # function raising undefined_function on the next retirement.
      #
      # **Both halves of this check used to pass on the failure they name.** The
      # resolve probe had `:` in one branch and nothing in the other, so it set
      # no status and printed nothing whatever happened. The prosrc probe read
      # `... | grep -q '^t$'`, and a revert that DROPPED admin_retire_field
      # returns zero rows -- no `t`, so the else branch fired and reported the
      # restored function as clean, for a database that no longer has one. Both
      # are now one verdict that a zero-row answer fails loudly, and
      # `R3 revert drops the retirement RPC instead of restoring it` in
      # prove.sh is the positive control for exactly that scenario.
      # **`LIKE '%field_bookings%'` also matched `field_bookings_digest`.** The
      # two helpers share a prefix, so the verdict fired on a body that
      # mentioned only the digest -- which meant the plant aimed at the probe
      # below was caught HERE as well, and scored on borrowed evidence. The
      # digest name is stripped before the producer is looked for.
      v_verdict=$(psql_cmd "SELECT CASE
             WHEN count(*) = 0 THEN 'GONE'
             WHEN count(*) > 1 THEN 'AMBIGUOUS:' || count(*)
             WHEN bool_or(regexp_replace(p.prosrc, 'field_bookings_digest', '', 'g')
                            LIKE '%field_bookings%') THEN 'STILL-CALLS-PRODUCER'
             ELSE 'RESTORED'
           END
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'admin_retire_field'" 2>/dev/null || echo "QUERY-FAILED")
      if [ "$v_verdict" != "RESTORED" ]; then
        echo "FAIL revert ${id}: admin_retire_field after the revert reads ${v_verdict}, wanted RESTORED"
        STATUS=1
      else
        echo "  | (checked) exactly one public.admin_retire_field survives the revert, and it no longer calls the dropped producer"
      fi
      # Present in the catalogue is not the same as callable. A NULL org makes
      # it raise -- the point is WHICH error: 22023 from its own validation
      # means the body ran, 42883 means the revert left it calling something
      # that is no longer there.
      # Written to a FILE rather than passed through `psql_cmd`: that helper
      # interpolates its argument through a second shell (`as_pg ... bash -lc`),
      # which ate the `$probe$` dollar-quote tags and left psql parsing a bare
      # `DO $`. A heredoc keeps the SQL as SQL.
      #
      # **The probe has to REACH the enumeration.** Its first version called the
      # RPC with a NULL organisation, which the function rejects in its opening
      # statement -- so it never got as far as the `field_bookings` call, and a
      # reverted retire still referencing the dropped producer printed RESOLVED.
      # That is the third check in this file to report health without exercising
      # the thing it names, after the `:`-in-one-branch probe and the
      # zero-rows-reads-clean probe. A probe that cannot fail is worse than no
      # probe, because it occupies the place where a real one would go.
      #
      # So it builds a real org, a real admin session and a booked field -- the
      # same prelude the scenario generator uses -- and requires the call to run
      # all the way to a decision. `field_bookings` is dropped by this revert, so
      # a retire still calling it raises 42883 here and the harness goes red.
      #
      # **Staged with an unchecked `cat`, to a path reused across runs.** A
      # write that failed left the PREVIOUS run's probe on disk and psql ran
      # that one -- the identical stale-staging shape `psql_file` was fixed for
      # last round, on the one call site that does its own staging. Removed
      # first so a failed write leaves nothing to run, and the write is checked.
      rm -f $SCRATCH/harness_rev_probe.sql
      if ! cat >$SCRATCH/harness_rev_probe.sql <<'PROBE'
DO $probe$
DECLARE
    v_org uuid; v_loc uuid; v_field uuid; v_user uuid := gen_random_uuid();
    v_res jsonb;
BEGIN
    INSERT INTO auth.users (id, email, raw_user_meta_data)
    VALUES (v_user, 'revert-probe@example.test', jsonb_build_object('password_length', 16))
    ON CONFLICT DO NOTHING;
    INSERT INTO public.organizations (name, slug) VALUES ('Revert Probe Org','revert-probe-org')
    RETURNING id INTO v_org;
    INSERT INTO public.profiles (id, email) VALUES (v_user, 'revert-probe@example.test')
    ON CONFLICT DO NOTHING;
    INSERT INTO public.organization_members (organization_id, profile_id, role)
    VALUES (v_org, v_user, 'admin');
    PERFORM set_config('request.jwt.claim.sub', v_user::text, true);
    INSERT INTO public.locations (organization_id, name) VALUES (v_org,'Revert Probe Park')
    RETURNING id INTO v_loc;
    INSERT INTO public.fields (organization_id, location_id, name)
    VALUES (v_org, v_loc, 'Revert Probe Pitch') RETURNING id INTO v_field;
    -- A booking AFTER the retirement date, so every arm of the enumeration runs
    -- and returns a row rather than short-circuiting on an empty field.
    INSERT INTO public.game_slots (organization_id, field_id, slot_date, week_index)
    VALUES (v_org, v_field, current_date + 30, 1);

    v_res := public.admin_retire_field(v_org, v_field, current_date + 10, false);
    IF v_res IS NULL OR NOT (v_res ? 'retired') THEN
        RAISE EXCEPTION 'UNRESOLVED: the restored admin_retire_field returned %', v_res;
    END IF;
    -- It enumerated, found the slot, and refused. Anything else means the body
    -- did not run the enumeration this check exists to exercise.
    IF (v_res->>'retired')::boolean IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'UNRESOLVED: the restored admin_retire_field did not refuse a booked field: %', v_res;
    END IF;
    RAISE NOTICE 'RESOLVED: the restored admin_retire_field enumerated % booking(s) and refused',
        v_res->>'affected_count';

    -- **And the CONFIRMED path, which the refusal above never reaches.** A
    -- revert that restored the refusal branch but left the confirmed branch on
    -- `field_bookings_digest` -- the before-audit, the UPDATE, the after-audit,
    -- the success RETURN -- passed every check here while raising 42883 on the
    -- first confirmed retirement anyone ran: the `pg_proc` verdict strips the
    -- digest name by design, and a probe that only ever refuses never executes
    -- those statements. A broken revert scoring clean is the exact failure this
    -- stage exists to make impossible, so the probe drives both halves.
    v_res := public.admin_retire_field(v_org, v_field, current_date + 10, true);
    IF v_res IS NULL OR (v_res->>'retired')::boolean IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'UNRESOLVED: the restored admin_retire_field did not complete a confirmed retirement: %', v_res;
    END IF;
    RAISE NOTICE 'RESOLVED: the restored admin_retire_field also ran its confirmed path to completion';

    DELETE FROM public.organizations WHERE id = v_org;
    DELETE FROM auth.users WHERE id = v_user;
END
$probe$;
PROBE
      then
        echo "FAIL revert ${id} probe: the probe script could not be staged"
        STATUS=1
      # **`probe` is no longer enough to name this check, and the commit that
      # made that true said the opposite here.** This comment used to read "the
      # failure line carries `probe` so `prove.sh`'s `expect` can name THIS
      # check rather than the stage" -- and then the staging branch directly
      # above it added a SECOND line beginning `FAIL revert <id> probe:`, in the
      # same commit, leaving the assertion describing the state it had just
      # ended. Six lines in this stage now begin `FAIL revert 20260907000000`.
      # Both plants aimed here carry `^` and the whole line, which is the only
      # form that separates the probe that RAN from the probe that could not be
      # staged.
      elif psql_file $SCRATCH/harness_rev_probe.sql >$SCRATCH/harness_rev_probe 2>&1; then
        echo "  | (checked) the restored admin_retire_field resolves and runs both its refusal and its confirmed path"
      else
        echo "FAIL revert ${id} probe: the restored admin_retire_field does not resolve"
        dump 5 $SCRATCH/harness_rev_probe
        STATUS=1
      fi
    fi
  else
    echo "FAIL revert ${id}"; dump 10 $SCRATCH/harness_rev; STATUS=1
  fi
done

# ---------------------------------------------------------------------------
# The legacy scores: rows of `games` planted, then 20261122010000 applied onto them
# ---------------------------------------------------------------------------
#
# 20261122010000 copies each result of the legacy `games` table to the saved game that matches it by home, away and slot,
# and stops (nothing applied) when a scored legacy row matches none. Production holds no `games` row, so a build from
# scratch runs the step over an empty table and proves only that it parses (lesson 67). So the harness builds to the
# migration before it and plants three legacy rows: one scored that matches a saved game of the season's current run (4-2), one with no score, and
# one with ONE score (never a result). The migration must copy exactly the first. Then a fourth is planted, scored and
# matching nothing, on a second build: the migration must refuse in its words and leave no score table behind.
echo "=== legacy scores: the copy to game_scores (planted, then 20261122010000 applied) ==="
LS_ID=20261122010000
LS_FILE="$(ls "$REPO"/supabase/migrations/${LS_ID}_*.sql 2>/dev/null | head -n 1)"
LS_PREV="$(ls "$REPO"/supabase/migrations/*.sql | sort | grep -B1 "/${LS_ID}_" | head -n 1 | xargs -r basename | cut -c1-14)"
LS_SEED="$REPO/docs/sql/tests/20261122010000_legacy_fixture.sql"
if [ -z "$LS_FILE" ] || [ -z "$LS_PREV" ] || [ "$LS_PREV" = "$LS_ID" ]; then
  echo "FAIL legacy scores ${LS_ID}: could not find the migration or the one before it (${LS_FILE:-none} / ${LS_PREV:-none})"; STATUS=1
elif ! fresh_db; then
  echo "FAIL legacy scores ${LS_ID}: could not build a fresh database"; STATUS=1
elif ! apply_all "$LS_PREV"; then
  echo "FAIL legacy scores ${LS_ID}: could not build up to ${LS_PREV}"; STATUS=1
elif ! psql_file "$LS_SEED" >$SCRATCH/harness_ls_seed 2>&1; then
  echo "FAIL legacy scores ${LS_ID}: the legacy rows could not be planted"; dump 10 $SCRATCH/harness_ls_seed; STATUS=1
elif ! psql_file "$LS_FILE" >$SCRATCH/harness_ls 2>&1; then
  echo "FAIL legacy scores ${LS_ID}: the migration did not apply onto one matching result, one unscored row and one one-sided row"
  dump 10 $SCRATCH/harness_ls; STATUS=1
elif ! psql_file "$REPO/docs/sql/tests/20261122010000_legacy_check.sql" >$SCRATCH/harness_ls_check 2>&1; then
  echo "FAIL legacy scores ${LS_ID}: planted one matching result (4-2), one unscored row and one one-sided row; game_scores does not hold exactly the first, or a legacy row was changed"
  STATUS=1
else
  echo "PASS legacy scores ${LS_ID}: the one result that matches a saved game was copied (4-2), the unscored and the one-sided rows were not, and the legacy rows stay"
  # The refusal: a scored legacy row that matches no saved game stops the migration, and nothing of it is applied.
  if ! fresh_db || ! apply_all "$LS_PREV" >/dev/null || ! psql_file "$LS_SEED" >$SCRATCH/harness_ls_seed 2>&1 || ! psql_file "$REPO/docs/sql/tests/20261122010000_unmatched_score.sql" >$SCRATCH/harness_ls_seed 2>&1; then
    echo "FAIL legacy scores ${LS_ID}: could not build and plant the unmatched result"; dump 10 $SCRATCH/harness_ls_seed; STATUS=1
  elif psql_file "$LS_FILE" >$SCRATCH/harness_ls 2>&1; then
    echo "FAIL legacy scores ${LS_ID}: planted a scored legacy row that matches no saved game and the migration applied"; STATUS=1
  elif ! grep -qF 'legacy_score_unmatched count=1 ids=2a000000-0000-4000-8000-0000000000f4' $SCRATCH/harness_ls; then
    echo "FAIL legacy scores ${LS_ID}: refused the unmatched result, but not by naming it"; dump 10 $SCRATCH/harness_ls; STATUS=1
  elif [ "$(psql_cmd "SELECT (to_regclass('public.game_scores') IS NULL)::text || ':' || (to_regclass('public.current_game_runs') IS NULL)::text;" 2>/dev/null)" != "true:true" ]; then
    echo "FAIL legacy scores ${LS_ID}: the refused migration left part of itself behind"; STATUS=1
  else
    echo "PASS legacy scores ${LS_ID}: a scored legacy row that matches no saved game refuses the migration by name, and nothing of it is applied"
  fi
fi

# Retiring the legacy table must preserve every row when the table is populated.
echo "=== legacy games retirement: refusal on a populated table ==="
LG_FILE="$MIGRATION_DIR/20261126010000_retire_legacy_games.sql"
if ! fresh_db || ! apply_all 20261125010000; then
  echo "FAIL legacy games retirement: could not build the previous schema"; STATUS=1
elif ! psql_file "$LS_SEED" >$SCRATCH/harness_lg_seed 2>&1; then
  echo "FAIL legacy games retirement: could not plant the legacy rows"; dump 10 $SCRATCH/harness_lg_seed; STATUS=1
elif psql_file "$LG_FILE" >$SCRATCH/harness_lg 2>&1; then
  echo "FAIL legacy games retirement: a populated table was retired"; STATUS=1
elif ! grep -Fq '3 row(s) remain' $SCRATCH/harness_lg || ! grep -Fq 'legacy_games_not_empty' $SCRATCH/harness_lg; then
  echo "FAIL legacy games retirement: the refusal did not report the three rows"; dump 10 $SCRATCH/harness_lg; STATUS=1
elif ! psql_file "$REPO/docs/sql/tests/20261126010000_refused_intact.sql" >$SCRATCH/harness_lg_check 2>&1; then
  echo "FAIL legacy games retirement: the refusal changed the previous state"; dump 10 $SCRATCH/harness_lg_check; STATUS=1
else
  echo "PASS legacy games retirement: three legacy fixtures refused the migration and all survived"
fi

# ---------------------------------------------------------------------------
# The settings cascade: organizations' standings flags planted, then 20261124010000 applied onto them
# ---------------------------------------------------------------------------
#
# 20261124010000 moves the organization's standings value out of `feature_flags` (decision S2 of
# docs/changes/2026-11-13-settings-scope.md): one organization row for each organization whose flags hold the key as a
# boolean, none for any other, so every division resolves exactly as org_flag(org, key, false) answered before. A build
# from scratch has no organization with the key, so the move would run over nothing and prove only that it parses
# (lesson 67). So the harness builds to the migration before it and plants four organizations, the key true, false,
# absent and a string, each with a division; it reads org_flag for each, applies the migration, and requires each
# division's resolved value to equal what org_flag said, with exactly two organization rows.
echo "=== settings scope: the organization flags carried over (planted, then 20261124010000 applied) ==="
SS_ID=20261124010000
SS_FILE="$(ls "$REPO"/supabase/migrations/${SS_ID}_*.sql 2>/dev/null | head -n 1)"
SS_PREV="$(ls "$REPO"/supabase/migrations/*.sql | sort | grep -B1 "/${SS_ID}_" | head -n 1 | xargs -r basename | cut -c1-14)"
SS_SEED="INSERT INTO public.organizations (id, name, slug, feature_flags) VALUES
            ('5c000000-0000-4000-8000-00000000000a','Scope True','scope-carry-true', jsonb_build_object('standings_count_outside_results', true, 'score_entry', true)),
            ('5c000000-0000-4000-8000-00000000000b','Scope False','scope-carry-false', jsonb_build_object('standings_count_outside_results', false)),
            ('5c000000-0000-4000-8000-00000000000c','Scope Absent','scope-carry-absent', jsonb_build_object('score_entry', true)),
            ('5c000000-0000-4000-8000-00000000000d','Scope String','scope-carry-string', jsonb_build_object('standings_count_outside_results', 'true'));
          DELETE FROM public.season_settings WHERE organization_id::text LIKE '5c000000-%';
          INSERT INTO public.season_settings (id, organization_id, name) VALUES
            ('5c000000-0000-4000-8000-0000000000a1','5c000000-0000-4000-8000-00000000000a','Carry A'),
            ('5c000000-0000-4000-8000-0000000000b1','5c000000-0000-4000-8000-00000000000b','Carry B'),
            ('5c000000-0000-4000-8000-0000000000c1','5c000000-0000-4000-8000-00000000000c','Carry C'),
            ('5c000000-0000-4000-8000-0000000000d1','5c000000-0000-4000-8000-00000000000d','Carry D');
          INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
            ('5c000000-0000-4000-8000-0000000000a2','5c000000-0000-4000-8000-00000000000a','5c000000-0000-4000-8000-0000000000a1','Carry U10'),
            ('5c000000-0000-4000-8000-0000000000b2','5c000000-0000-4000-8000-00000000000b','5c000000-0000-4000-8000-0000000000b1','Carry U10'),
            ('5c000000-0000-4000-8000-0000000000c2','5c000000-0000-4000-8000-00000000000c','5c000000-0000-4000-8000-0000000000c1','Carry U10'),
            ('5c000000-0000-4000-8000-0000000000d2','5c000000-0000-4000-8000-00000000000d','5c000000-0000-4000-8000-0000000000d1','Carry U10');"
SS_BEFORE_Q="SELECT string_agg(o.name || '=' || public.org_flag(o.id, 'standings_count_outside_results', false)::text, ',' ORDER BY o.name)
               FROM public.organizations o WHERE o.id::text LIKE '5c000000-%';"
SS_AFTER_Q="SELECT string_agg(o.name || '=' || (public.scoped_setting_value(d.id, 'standings_count_outside_results') = 'true'::jsonb)::text, ',' ORDER BY o.name)
              FROM public.organizations o JOIN public.divisions d ON d.organization_id = o.id WHERE o.id::text LIKE '5c000000-%';"
if [ -z "$SS_FILE" ] || [ -z "$SS_PREV" ] || [ "$SS_PREV" = "$SS_ID" ]; then
  echo "FAIL settings scope ${SS_ID}: could not find the migration or the one before it (${SS_FILE:-none} / ${SS_PREV:-none})"; STATUS=1
elif ! fresh_db; then
  echo "FAIL settings scope ${SS_ID}: could not build a fresh database"; STATUS=1
elif ! apply_all "$SS_PREV"; then
  echo "FAIL settings scope ${SS_ID}: could not build up to ${SS_PREV}"; STATUS=1
elif ! psql_cmd "$SS_SEED" >$SCRATCH/harness_ss_seed 2>&1; then
  echo "FAIL settings scope ${SS_ID}: the organizations could not be planted"; dump 10 $SCRATCH/harness_ss_seed; STATUS=1
else
  v_ss_before="$(psql_cmd "$SS_BEFORE_Q" 2>/dev/null)"
  if [ "$v_ss_before" != "Scope Absent=false,Scope False=false,Scope String=false,Scope True=true" ]; then
    echo "FAIL settings scope ${SS_ID}: before the migration org_flag read the planted organizations as '${v_ss_before}'"; STATUS=1
  elif ! psql_file "$SS_FILE" >$SCRATCH/harness_ss 2>&1; then
    echo "FAIL settings scope ${SS_ID}: the migration did not apply onto organizations with the flag true, false, absent and a string"
    dump 10 $SCRATCH/harness_ss; STATUS=1
  else
    v_ss_after="$(psql_cmd "$SS_AFTER_Q" 2>/dev/null)"
    v_ss_rows="$(psql_cmd "SELECT string_agg(o.name || '=' || s.value::text, ',' ORDER BY o.name) FROM public.scoped_settings s JOIN public.organizations o ON o.id = s.organization_id
                           WHERE o.id::text LIKE '5c000000-%' AND s.program_id IS NULL AND s.division_id IS NULL;" 2>/dev/null)"
    if [ "$v_ss_after" != "$v_ss_before" ]; then
      echo "FAIL settings scope ${SS_ID}: after the migration the divisions resolve as '${v_ss_after}', not as org_flag did ('${v_ss_before}')"; STATUS=1
    elif [ "$v_ss_rows" != "Scope False=false,Scope True=true" ]; then
      echo "FAIL settings scope ${SS_ID}: the organization rows carried are '${v_ss_rows}', not one per boolean flag (Scope False=false,Scope True=true)"; STATUS=1
    else
      echo "PASS settings scope ${SS_ID}: four organizations (the flag true, false, absent, a string) resolve after the move exactly as org_flag read them before (${v_ss_after}); the two boolean flags became organization rows, the others none"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# The preference rules' backfill: old scalar rows planted, then the migration applied onto them
# ---------------------------------------------------------------------------
#
# 20261112010000 turns each old one-dimension, one-value preference row into rules (one per team the coach
# coaches today), keeps the old id on the first copy, drops a `dont_care` row, and keeps a row for a coach
# with no team as history. Production holds no rows, so a build from scratch (and every smoke) runs this
# migration over an empty table and proves only that the code parses. So the harness builds to the migration
# before it, plants the old shape, and applies the migration onto it. Eight old rows (a `dont_care`, a pending
# request, a superseded one, a rejected one, a coach with no team, a coach of two teams) become nine rules;
# every figure is distinct enough that copying a `dont_care` row, or one copy per row instead of per team,
# prints a different number.
echo "=== preference rules: the backfill of the old scalar rows (planted, then 20261112010000 applied) ==="
BF_ID=20261112010000
BF_FILE="$(ls "$REPO"/supabase/migrations/${BF_ID}_*.sql 2>/dev/null | head -n 1)"
BF_PREV="$(ls "$REPO"/supabase/migrations/*.sql | sort | grep -B1 "/${BF_ID}_" | head -n 1 | xargs -r basename | cut -c1-14)"
if [ -z "$BF_FILE" ] || [ -z "$BF_PREV" ] || [ "$BF_PREV" = "$BF_ID" ]; then
  echo "FAIL backfill ${BF_ID}: could not find the migration or the one before it (${BF_FILE:-none} / ${BF_PREV:-none})"; STATUS=1
elif ! fresh_db; then
  echo "FAIL backfill ${BF_ID}: could not build a fresh database"; STATUS=1
elif ! apply_all "$BF_PREV"; then
  echo "FAIL backfill ${BF_ID}: could not build up to ${BF_PREV}"; STATUS=1
elif ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
            ('ef000000-0000-4000-8000-00000000000a','Backfill Org','backfill-rules');
          INSERT INTO public.season_settings (id, organization_id, name) VALUES
            ('ef000000-0000-4000-8000-0000000000a1','ef000000-0000-4000-8000-00000000000a','Backfill Season');
          INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
            ('ef000000-0000-4000-8000-0000000000a2','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a1','Backfill Division');
          INSERT INTO public.teams (id, organization_id, division_id, name) VALUES
            ('ef000000-0000-4000-8000-0000000000b1','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a2','Backfill X'),
            ('ef000000-0000-4000-8000-0000000000b2','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a2','Backfill Y');
          INSERT INTO public.coaches (id, organization_id, season_settings_id, full_name, email, status) VALUES
            ('ef000000-0000-4000-8000-0000000000c1','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a1','Backfill Coach A','backfill-a@example.test','active'),
            ('ef000000-0000-4000-8000-0000000000c2','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a1','Backfill Coach B','backfill-b@example.test','active'),
            ('ef000000-0000-4000-8000-0000000000c3','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000a1','Backfill Coach C','backfill-c@example.test','active');
          INSERT INTO public.locations (id, organization_id, name) VALUES
            ('ef000000-0000-4000-8000-0000000000e1','ef000000-0000-4000-8000-00000000000a','Backfill Park');
          INSERT INTO public.team_coach_assignments
            (organization_id, team_id, coach_id, role, effective_from, effective_to, started_via, ended_via) VALUES
            ('ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000b1','ef000000-0000-4000-8000-0000000000c1','lead', current_date - 30, NULL, 'harness', NULL),
            ('ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000b2','ef000000-0000-4000-8000-0000000000c1','lead', current_date - 30, NULL, 'harness', NULL),
            ('ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000b1','ef000000-0000-4000-8000-0000000000c2','assistant', current_date - 30, NULL, 'harness', NULL),
            ('ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000b2','ef000000-0000-4000-8000-0000000000c3','lead', current_date - 60, current_date - 10, 'harness', 'harness');
          INSERT INTO public.coach_practice_preferences
            (id, organization_id, coach_id, dimension, level, value, status, decided_at, effective_from, effective_to) VALUES
            ('ef000000-0000-4000-8000-0000000000d1','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c1','weekday','must_keep', to_jsonb('TUE'::text), 'approved', now(), current_date - 5, NULL),
            ('ef000000-0000-4000-8000-0000000000d2','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c1','start_time','prefer_keep', NULL, 'approved', now(), current_date - 5, NULL),
            ('ef000000-0000-4000-8000-0000000000d3','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c2','venue','prefer_keep', to_jsonb('ef000000-0000-4000-8000-0000000000e1'::text), 'approved', now(), current_date - 5, NULL),
            ('ef000000-0000-4000-8000-0000000000d4','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c2','weekday','must_keep', to_jsonb('WED'::text), 'requested', NULL, NULL, NULL),
            ('ef000000-0000-4000-8000-0000000000d5','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c2','weekday','must_keep', to_jsonb('MON'::text), 'superseded', now(), current_date - 20, current_date - 6),
            ('ef000000-0000-4000-8000-0000000000d6','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c1','venue','dont_care', NULL, 'approved', now(), current_date - 5, NULL),
            ('ef000000-0000-4000-8000-0000000000d7','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c3','start_time','prefer_keep', to_jsonb(1020), 'approved', now(), current_date - 5, NULL),
            ('ef000000-0000-4000-8000-0000000000d8','ef000000-0000-4000-8000-00000000000a','ef000000-0000-4000-8000-0000000000c2','weekday','prefer_keep', to_jsonb('THU'::text), 'rejected', now(), NULL, NULL);" \
       >$SCRATCH/harness_seed 2>&1; then
  echo "FAIL backfill ${BF_ID}: the eight old preference rows the check requires were never inserted"
  dump 10 $SCRATCH/harness_seed; STATUS=1
elif ! psql_file "$BF_FILE" >$SCRATCH/harness_backfill 2>&1; then
  echo "FAIL backfill ${BF_ID}: the migration did not apply onto the planted old-shape rows"
  dump 15 $SCRATCH/harness_backfill; STATUS=1
else
  echo "PASS backfill ${BF_ID}"
  if ! grep -qF 'practice preferences: 8 old row(s) -> 9 rule(s) (1 dont_care row(s) carry no rule and are not copied; 1 rule(s) kept as history with no team)' $SCRATCH/harness_backfill; then
    echo "FAIL backfill ${BF_ID}: planted 8 old rows (1 dont_care, 1 coach with no team, a coach of two teams) and the migration did not report 9 rules with those figures"
    dump 10 $SCRATCH/harness_backfill; STATUS=1
  elif psql_cmd "SELECT 'BACKFILL-VERDICT:' || CASE
           WHEN (SELECT count(*) FROM public.coach_practice_preferences) <> 9 THEN 'count-' || (SELECT count(*) FROM public.coach_practice_preferences)
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE id = 'ef000000-0000-4000-8000-0000000000d6') <> 0 THEN 'dont-care-copied'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE coach_id = 'ef000000-0000-4000-8000-0000000000c1' AND venue_ids IS NOT NULL) <> 0 THEN 'dont-care-copied'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE id = 'ef000000-0000-4000-8000-0000000000d1'
                    AND weekdays = ARRAY['TUE'] AND level = 'must' AND requested_level = 'must' AND must_decision = 'accepted'
                    AND status = 'in_force' AND source = 'admin') <> 1 THEN 'first-copy-id-lost'
           WHEN (SELECT count(DISTINCT team_id) FROM public.coach_practice_preferences WHERE coach_id = 'ef000000-0000-4000-8000-0000000000c1'
                    AND weekdays = ARRAY['TUE'] AND level = 'must' AND status = 'in_force') <> 2 THEN 'not-one-per-team'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE coach_id = 'ef000000-0000-4000-8000-0000000000c1'
                    AND keep_start AND start_minutes IS NULL AND weekdays IS NULL AND level = 'prefer' AND status = 'in_force') <> 2 THEN 'keep-not-kept'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE id = 'ef000000-0000-4000-8000-0000000000d3'
                    AND venue_ids = ARRAY['ef000000-0000-4000-8000-0000000000e1'::uuid] AND level = 'prefer' AND status = 'in_force'
                    AND team_id = 'ef000000-0000-4000-8000-0000000000b1') <> 1 THEN 'venue-wrong'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE id = 'ef000000-0000-4000-8000-0000000000d4'
                    AND status = 'removed' AND level = 'prefer' AND requested_level = 'must' AND must_decision = 'kept_prefer') <> 1 THEN 'pending-request-wrong'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE id = 'ef000000-0000-4000-8000-0000000000d5'
                    AND status = 'replaced' AND level = 'must' AND must_decision = 'accepted') <> 1 THEN 'superseded-wrong'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE id = 'ef000000-0000-4000-8000-0000000000d7'
                    AND team_id IS NULL AND status = 'removed' AND start_minutes = ARRAY[1020]) <> 1 THEN 'no-team-wrong'
           WHEN (SELECT count(*) FROM public.coach_practice_preferences WHERE id = 'ef000000-0000-4000-8000-0000000000d8'
                    AND status = 'removed' AND level = 'prefer' AND requested_level = 'prefer' AND must_decision IS NULL) <> 1 THEN 'rejected-wrong'
           WHEN EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public'
                          AND table_name = 'coach_practice_preferences' AND column_name IN ('dimension', 'value')) THEN 'old-columns-left'
           ELSE 'ok' END;" \
         >$SCRATCH/harness_backfill_v 2>&1 && grep -q 'BACKFILL-VERDICT:ok' $SCRATCH/harness_backfill_v; then
    echo "  | (checked) the backfill gives each old preference row one rule per team its coach coaches today, keeps the old id on the first copy, drops a dont_care row, and keeps a pending, superseded, rejected or teamless row as history"
  else
    echo "FAIL backfill ${BF_ID}: the rules the backfill made from the planted rows are not the ones the model says"
    dump 5 $SCRATCH/harness_backfill_v; STATUS=1
  fi
fi

# ---------------------------------------------------------------------------
# Dropping players.placement_eligible: refused while a player holds false, then applied onto planted players
# ---------------------------------------------------------------------------
#
# 20261118010000 drops a column production holds no rows of, behind a refusal for a player that holds `false`.
# A build from scratch (and every smoke) runs it over an empty table, which proves only that it parses and that
# an empty table loses nothing, and a smoke runs after the migration and cannot run it again. So the harness
# builds to the migration before it, plants three players (two true, one false, in an organization that is not a
# demo) and applies the migration onto them twice: first it must REFUSE, naming the one player, and leave the
# column, the fence body and every row exactly as they were (the migration rolls back whole); then, with that row
# set to true, it must apply and leave every other column of all three players as it was. The stage prints PASS
# and FAIL lines and no `(checked)` claim; prove.sh holds the plants (the guard counting the wrong set, the fence
# keeping the name).
echo "=== dropping players.placement_eligible: refused while a player holds false, then applied onto planted players (20261118010000) ==="
DP_ID=20261118010000
DP_FILE="$(ls "$REPO"/supabase/migrations/${DP_ID}_*.sql 2>/dev/null | head -n 1)"
DP_PREV="$(ls "$REPO"/supabase/migrations/*.sql | sort | grep -B1 "/${DP_ID}_" | head -n 1 | xargs -r basename | cut -c1-14)"
# Every column of every planted player but the dropped one: the same figure before the refusal, after it, and
# (taken again once the false row has been set to true) after the drop, so "everything else was left as it was"
# is a comparison and not a sentence.
DP_FP="SELECT md5(string_agg((to_jsonb(p) - 'placement_eligible')::text, ',' ORDER BY p.id)) || ':' || count(*) FROM public.players p WHERE p.organization_id = 'dd000000-0000-4000-8000-00000000000a'"
if [ -z "$DP_FILE" ] || [ -z "$DP_PREV" ] || [ "$DP_PREV" = "$DP_ID" ]; then
  echo "FAIL drop ${DP_ID}: could not find the migration or the one before it (${DP_FILE:-none} / ${DP_PREV:-none})"; STATUS=1
elif ! fresh_db; then
  echo "FAIL drop ${DP_ID}: could not build a fresh database"; STATUS=1
elif ! apply_all "$DP_PREV"; then
  echo "FAIL drop ${DP_ID}: could not build up to ${DP_PREV}"; STATUS=1
elif ! psql_cmd "INSERT INTO public.organizations (id, name, slug) VALUES
            ('dd000000-0000-4000-8000-00000000000a','Drop Column Org','drop-column');
          INSERT INTO public.season_settings (id, organization_id, name) VALUES
            ('dd000000-0000-4000-8000-0000000000a1','dd000000-0000-4000-8000-00000000000a','Drop Column Season');
          INSERT INTO public.divisions (id, organization_id, season_settings_id, name) VALUES
            ('dd000000-0000-4000-8000-0000000000a2','dd000000-0000-4000-8000-00000000000a','dd000000-0000-4000-8000-0000000000a1','Drop Column Division');
          INSERT INTO public.players (id, organization_id, season_settings_id, division_id, first_name, last_name, placement_eligible) VALUES
            ('dd000000-0000-4000-8000-0000000000b1','dd000000-0000-4000-8000-00000000000a','dd000000-0000-4000-8000-0000000000a1','dd000000-0000-4000-8000-0000000000a2','Drop','One', true),
            ('dd000000-0000-4000-8000-0000000000b2','dd000000-0000-4000-8000-00000000000a','dd000000-0000-4000-8000-0000000000a1','dd000000-0000-4000-8000-0000000000a2','Drop','Two', false),
            ('dd000000-0000-4000-8000-0000000000b3','dd000000-0000-4000-8000-00000000000a','dd000000-0000-4000-8000-0000000000a1','dd000000-0000-4000-8000-0000000000a2','Drop','Three', true);" \
       >$SCRATCH/harness_seed 2>&1; then
  echo "FAIL drop ${DP_ID}: the three players the check requires were never inserted"
  dump 10 $SCRATCH/harness_seed; STATUS=1
else
  v_dp_cols="$(psql_cmd "SELECT count(*) FROM pg_attribute WHERE attrelid = 'public.players'::regclass AND attnum > 0 AND NOT attisdropped" 2>/dev/null)"
  v_dp_f0="$(psql_cmd "$DP_FP" 2>/dev/null)"
  if [ -z "$v_dp_cols" ] || [ -z "$v_dp_f0" ] || [ "${v_dp_f0##*:}" != "3" ]; then
    echo "FAIL drop ${DP_ID}: could not read the planted players back (columns '${v_dp_cols}', figure '${v_dp_f0}')"; STATUS=1
  elif psql_file "$DP_FILE" >$SCRATCH/harness_drop_refused 2>&1; then
    echo "FAIL drop ${DP_ID}: the migration accepted a player holding false: it dropped the column over a value somebody chose"
    STATUS=1
  elif ! grep -qF 'refusing to drop players.placement_eligible: 1 player(s) hold false' $SCRATCH/harness_drop_refused; then
    echo "FAIL drop ${DP_ID}: refused, but without naming the 1 player that holds false (planted two true and one false)"
    dump 10 $SCRATCH/harness_drop_refused; STATUS=1
  elif ! psql_cmd "SELECT 'DROPREFUSED-VERDICT:' || CASE
           WHEN NOT EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = 'public.players'::regclass AND a.attname = 'placement_eligible' AND NOT a.attisdropped) THEN 'column-dropped'
           WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) FROM pg_proc p WHERE p.oid = to_regprocedure('public.demo_fence_player_write()'))
                IS DISTINCT FROM 'fb4c627e18ebaf5309750e6a177eac6c' THEN 'fence-replaced'
           WHEN (SELECT count(*) FROM public.players WHERE organization_id = 'dd000000-0000-4000-8000-00000000000a' AND NOT placement_eligible) <> 1 THEN 'value-changed'
           WHEN ($DP_FP) IS DISTINCT FROM '${v_dp_f0}' THEN 'rows-changed'
           ELSE 'untouched' END;" \
         >$SCRATCH/harness_drop_v1 2>&1 || ! grep -q 'DROPREFUSED-VERDICT:untouched' $SCRATCH/harness_drop_v1; then
    echo "FAIL drop ${DP_ID}: the refused migration left something changed (it must roll back whole)"
    dump 10 $SCRATCH/harness_drop_v1; STATUS=1
  elif ! psql_cmd "UPDATE public.players SET placement_eligible = true WHERE id = 'dd000000-0000-4000-8000-0000000000b2';" >$SCRATCH/harness_seed 2>&1; then
    echo "FAIL drop ${DP_ID}: the false row could not be set to true"
    dump 10 $SCRATCH/harness_seed; STATUS=1
  else
    echo "  migration ${DP_ID}: onto three planted players, one holding false, it refused, naming that one, and changed nothing"
    v_dp_f1="$(psql_cmd "$DP_FP" 2>/dev/null)"
    if ! psql_file "$DP_FILE" >$SCRATCH/harness_drop 2>&1; then
      echo "FAIL drop ${DP_ID}: the migration did not apply onto the planted players once none held false"
      dump 15 $SCRATCH/harness_drop; STATUS=1
    elif psql_cmd "SELECT 'DROP-VERDICT:' || CASE
             WHEN EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = 'public.players'::regclass AND a.attname = 'placement_eligible' AND NOT a.attisdropped) THEN 'column-left'
             WHEN (SELECT count(*) FROM pg_attribute WHERE attrelid = 'public.players'::regclass AND attnum > 0 AND NOT attisdropped) <> ${v_dp_cols} - 1 THEN 'not-one-column'
             WHEN ($DP_FP) IS DISTINCT FROM '${v_dp_f1}' THEN 'players-changed'
             WHEN (SELECT md5(replace(p.prosrc, chr(13), '')) FROM pg_proc p WHERE p.oid = to_regprocedure('public.demo_fence_player_write()'))
                  = 'fb4c627e18ebaf5309750e6a177eac6c' THEN 'fence-not-replaced'
             WHEN (SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure('public.demo_fence_player_write()')) ~ 'placement_eligible' THEN 'fence-names-it'
             WHEN (SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure('public.demo_fence_player_write()')) !~ 'willing_to_coach' THEN 'fence-list-lost'
             ELSE 'dropped' END;" \
           >$SCRATCH/harness_drop_v2 2>&1 && grep -q 'DROP-VERDICT:dropped' $SCRATCH/harness_drop_v2; then
      echo "PASS drop ${DP_ID}"
      echo "  migration ${DP_ID}: with none holding false it dropped the one column (${v_dp_cols} became $((v_dp_cols - 1))), left every other column of the 3 planted players as it was, and replaced the demo fence with a body that no longer names it"
    else
      echo "FAIL drop ${DP_ID}: after the migration the column, the planted players or the demo fence are not as the model says"
      dump 10 $SCRATCH/harness_drop_v2; STATUS=1
    fi
  fi
fi

# ---------------------------------------------------------------------------
# The emergency rollback nobody was running
# ---------------------------------------------------------------------------
#
# `docs/sql/reverts/20260504060000_admin_facility_mutation_rpcs.sql` is the file
# an operator runs at 2am when the admin facility RPCs have to go. Nothing
# executed it, and 20260907000000 invalidated it: it drops
# `admin_delete_field(uuid, uuid)`, a signature that no longer exists, so the
# DROP became a silent no-op and the script COMMITTED and reported success while
# leaving the guarded three-argument function in place.
#
# A fix to a rollback nothing runs is a claim, not a fix. So it runs here, on a
# database built to head -- the state it would actually be used against -- and
# the assertion is that no overload of any of the four names survives.
echo "=== emergency rollback docs/sql/reverts/20260504060000 (on a database built to head) ==="
if ! fresh_db; then
  echo "FAIL building a fresh database for the emergency rollback"; STATUS=1
else
  if ! apply_all; then
    echo "FAIL building to head for the emergency rollback"; STATUS=1
  else
    # The precondition, asserted rather than assumed: if the guarded delete were
    # already absent the rollback would have nothing to remove and would pass
    # for the reason this whole stage exists to rule out.
    v_before=$(psql_cmd "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                          WHERE n.nspname = 'public' AND p.proname = 'admin_delete_field'" 2>/dev/null || echo 0)
    if [ "$v_before" != "1" ]; then
      echo "FAIL emergency rollback 20260504060000: expected exactly one admin_delete_field before it runs, found ${v_before}"
      STATUS=1
    elif psql_file "$REPO/docs/sql/reverts/20260504060000_admin_facility_mutation_rpcs.sql" \
           >$SCRATCH/harness_emerg 2>&1; then
      echo "PASS emergency rollback 20260504060000"
      grep -E '^(psql:[^ ]+ )?(NOTICE|WARNING):' $SCRATCH/harness_emerg |
        sed -E 's/^psql:[^ ]+ //; s/^/  | /' || true
      v_left=$(psql_cmd "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                          WHERE n.nspname = 'public' AND p.proname IN
                            ('admin_delete_field','admin_update_field','admin_create_field','admin_create_location')" 2>/dev/null || echo -1)
      if [ "$v_left" = "0" ]; then
        echo "  | (checked) the rollback removed every overload of all four admin facility RPCs"
      else
        echo "FAIL emergency rollback 20260504060000: ${v_left} admin facility RPC(s) survived a rollback that reported success"
        STATUS=1
      fi
      # And it must NOT take the producer with it: admin_retire_field belongs to
      # a different migration and still calls public.field_bookings.
      if psql_cmd "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                    WHERE n.nspname = 'public' AND p.proname = 'field_bookings'" 2>/dev/null |
           grep -q '^1$'; then
        echo "  | (checked) it left public.field_bookings standing, which admin_retire_field still calls"
      else
        echo "FAIL emergency rollback 20260504060000: it dropped public.field_bookings, breaking admin_retire_field"
        STATUS=1
      fi
    else
      echo "FAIL emergency rollback 20260504060000"; dump 10 $SCRATCH/harness_emerg; STATUS=1
    fi
  fi
fi

[ "$STATUS" -eq 0 ] && echo "HARNESS OK" || echo "HARNESS FAILED"
exit $STATUS
