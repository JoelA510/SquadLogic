"""Run against the disposable, migrated Supabase CI database after the rollback-only suites."""
import argparse
import atexit
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import time
import uuid

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--container", default="supabase_db_squadlogic")
parser.add_argument("--source-database", default="postgres", help="The migrated local Supabase schema to test")
args = parser.parse_args()
docker = ["docker", "exec", "-i", args.container]
# Concurrent sessions need committed fixtures. Copy only the schema and the static
# audit-action dictionary, so the test never commits a row to the source database.
test_database = "league_history_test_" + uuid.uuid4().hex
subprocess.run(docker + ["createdb", "-U", "supabase_admin", "-T", "template0", test_database], check=True)
atexit.register(subprocess.run, docker + ["dropdb", "-U", "supabase_admin", test_database], check=True)
source_dump = docker + ["pg_dump", "-U", "supabase_admin", "-d", args.source_database, "--no-owner"]
schema = subprocess.check_output(source_dump + ["--schema-only", "-n", "auth", "-n", "storage", "-n", "public", "-n", "extensions"])
marker = b"CREATE SCHEMA extensions;"
if schema.count(marker) != 1:
    raise RuntimeError("The Supabase schema copy is missing its extensions namespace")
required = b' CREATE EXTENSION btree_gist WITH SCHEMA extensions; CREATE EXTENSION pgcrypto WITH SCHEMA extensions; CREATE EXTENSION "uuid-ossp" WITH SCHEMA extensions;'
catalog = subprocess.check_output(source_dump + ["--data-only", "-t", "public.audit_actions"])
subprocess.run(docker + ["psql", "-Xq", "-v", "ON_ERROR_STOP=1", "-U", "supabase_admin", "-d", test_database],
               check=True, input=b"DROP SCHEMA public;\n" + schema.replace(marker, marker + required) + catalog)
psql = ["docker", "exec", "-i", args.container, "psql", "-XqAt", "-v", "ON_ERROR_STOP=1",
        "-U", "supabase_admin", "-d", test_database]
org = "a1111111-1111-1111-1111-111111111111"
season = "a1111111-1111-1111-1111-111111111aaa"
division = "a1111111-1111-1111-1111-11111111abcd"
actor = "11111111-1111-1111-1111-111111111111"
# The bulk writer visits teams in UUID order. A is created before updating B.
team_a = "aaaaaaaa-0000-0000-0000-000000000000"
team_b = "aaaaaaaa-0000-0000-0000-000000000001"
barrier = 786003


def sql(statement):
    result = subprocess.run(psql, input=statement.encode(), capture_output=True, timeout=30)
    if result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace"))
    return result.stdout.decode().strip()


def wait_for(query, failure):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if sql(query) == "t":
            return
        time.sleep(0.1)
    raise RuntimeError(failure)


def wait_for_block(waiter, holder):
    query = f"""SELECT EXISTS(SELECT FROM pg_stat_activity w JOIN pg_stat_activity h
        ON h.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.datname=current_database()
        AND w.application_name='{waiter}' AND h.application_name='{holder}')"""
    wait_for(query, f"{waiter} did not reach the expected lock held by {holder}")


def admin_session(name, command):
    return sql(f"""SET application_name='{name}'; BEGIN; SET LOCAL statement_timeout='15s';
        SET LOCAL ROLE authenticated; SET LOCAL request.jwt.claim.sub='{actor}';
        {command} COMMIT;""")


fixture = Path(__file__).resolve().parents[2] / "supabase/tests/_fixtures.sql"
# Refuse an occupied fixture namespace before attaching any test triggers.
if sql(f"SELECT EXISTS(SELECT FROM public.organizations WHERE id='{org}' OR slug='org-b-pgtap')") != "f":
    raise RuntimeError("An existing fixture is present. Run on a fresh disposable test database.")
sql("\\set squadlogic_fixture_include 1\nBEGIN;\n" + fixture.read_text(encoding="utf-8") + f"""
CREATE FUNCTION public.test_hold_first_roster_row() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_advisory_xact_lock({barrier});
  RETURN NULL;
END $fn$;
CREATE TRIGGER zz_history_barrier AFTER INSERT ON public.teams FOR EACH ROW
 WHEN (NEW.id='{team_a}') EXECUTE FUNCTION public.test_hold_first_roster_row();
COMMIT;""")

bulk = f"""SELECT public.persist_team_schedule(jsonb_build_object('organization_id','{org}',
    'season_settings_id','{season}','run_type','team','status','completed'), jsonb_build_array(
    jsonb_build_object('id','{team_a}','division_id','{division}','name','Synthetic First'),
    jsonb_build_object('id','{team_b}','division_id','{division}','name','Original',
       'notes','Reviewed roster','preserve_existing_name',true)), '[]');"""
rename = f"""SELECT public.admin_update_team('{team_b}','{{"name":"Reviewed Name"}}');"""
controller = subprocess.Popen(psql, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    controller.stdin.write(f"SET application_name='history_barrier'; SELECT pg_advisory_lock({barrier});\n".encode())
    controller.stdin.flush()
    wait_for("""SELECT EXISTS(SELECT FROM pg_locks l JOIN pg_stat_activity a USING(pid)
      WHERE a.datname=current_database() AND a.application_name='history_barrier'
      AND l.locktype='advisory' AND l.granted)""", "The test barrier did not acquire its lock")
    with ThreadPoolExecutor(max_workers=2) as sessions:
        bulk_result = sessions.submit(admin_session, "history_bulk", bulk)
        try:
            wait_for_block("history_bulk", "history_barrier")
            rename_result = sessions.submit(admin_session, "history_rename", rename)
            # The rename must commit while A's version is still uncommitted.
            # A counter row locked by every writer would strand both operations.
            rename_result.result(timeout=6)
            before_commit = sql(f"SELECT revision FROM public.league_revision_counters WHERE organization_id='{org}'")
            highest_committed = sql(f"SELECT max(revision) FROM public.league_record_versions WHERE organization_id='{org}'")
        finally:
            controller.communicate(input=b"\\q\n", timeout=5)
        bulk_result.result()
    after_commit = sql(f"SELECT revision FROM public.league_revision_counters WHERE organization_id='{org}'")
    if int(after_commit) <= int(before_commit):
        raise AssertionError("The earlier-allocated event's later commit did not advance the review watermark")
    if int(sql(f"SELECT revision FROM public.league_record_versions WHERE record_id='{team_a}' AND kind='team'")) >= int(highest_committed):
        raise AssertionError("The test did not exercise out-of-order commits")
    result = sql(f"""SELECT name||'|'||notes FROM public.teams WHERE id='{team_b}';
        SELECT count(*) FROM public.league_record_versions WHERE organization_id='{org}' AND
          ((record_id='{team_a}' AND current_value->>'name'='Synthetic First') OR
           (record_id='{team_b}' AND current_value->>'name'='Reviewed Name'));""")
    if result.splitlines() != ["Reviewed Name|Reviewed roster", "2"]:
        raise AssertionError(f"Unexpected final team or history: {result}")
    print("Verified concurrent authenticated roster and rename, both original team IDs and both history entries.")
finally:
    if controller.poll() is None:
        controller.kill()
        controller.wait()
