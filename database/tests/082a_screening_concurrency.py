"""Run on a disposable database with 082a already installed.

Set LC_TEST_PSQL to a psql command targeting that database.
Fixtures are committed to allow separate sessions to see them. Discard the database after use.
"""
import json
import os
from pathlib import Path
import shlex
import subprocess
import time


COMMAND = shlex.split(os.environ["LC_TEST_PSQL"]) + ["-XqAt", "-v", "ON_ERROR_STOP=1"]
FIXTURE = Path(__file__).with_name("082a_screening_fixture.sql").read_text()


def query(sql):
    return subprocess.run(COMMAND, input=sql, capture_output=True, check=True, text=True).stdout.strip()


def start(sql):
    process = subprocess.Popen(COMMAND, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True)
    send(process, sql)
    return process


def send(process, sql):
    process.stdin.write(sql + "\n")
    process.stdin.flush()


def wait_until_blocked():
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        active = query("""
            select exists (
              select from pg_stat_activity
              where application_name='lc082a_competing_writer' and wait_event_type='Lock'
            );
        """)
        if active == "t":
            return
        time.sleep(0.1)
    raise AssertionError("the competing transaction did not wait on a lock")


def race(winner_sql, loser_sql, expected_state, isolation="read committed"):
    winner = start("begin; " + winner_sql + " select 'ready';")
    loser = None
    try:
        if winner.stdout.readline().strip() != "ready":
            raise AssertionError(winner.stderr.read())
        loser = start(
            "\\set VERBOSITY verbose\n"
            "set application_name='lc082a_competing_writer'; "
            "set lock_timeout='12s'; "
            f"begin isolation level {isolation}; {loser_sql} rollback;"
        )
        wait_until_blocked()
        send(winner, "commit;")
        winner.stdin.close()
        loser.stdin.close()
        winner.wait(timeout=12)
        loser.wait(timeout=13)
        failure = loser.stderr.read()
        if winner.returncode != 0 or loser.returncode == 0 or expected_state not in failure:
            raise AssertionError(f"unexpected race outcome: {failure}")
    finally:
        for process in (winner, loser):
            if process is not None and process.poll() is None:
                process.kill()
                process.wait()


if query("select count(*) from public.companies;") != "0":
    raise SystemExit("a dedicated empty test database is required")
fixtures = query(FIXTURE + "\nselect fixture from screening_fixtures order by label;").splitlines()
a, b = map(json.loads, fixtures)


def event(fixture, kind, age_minutes=60):
    return f"""
        insert into lc_private.municipal_oncology_screening_events
          (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,external_exam_ref)
        values ('{fixture["company_id"]}','{fixture["case_id"]}','{fixture["branch_id"]}',
          '{fixture["patient_id"]}','{fixture["staff_id"]}','{fixture["category_id"]}',
          gen_random_uuid(),'{kind}',now()-make_interval(mins=>{age_minutes}),'Ficticio',
          case when '{kind}'='exam_requested' then gen_random_uuid() end);
    """


race(event(a, "closed"), event(a, "outreach"), "23514")
race(event(b, "closed"), event(b, "outreach"), "23505", "repeatable read")

successor = f"""
    insert into lc_private.municipal_oncology_screening_cases
      (company_id,protocol_id,citizen_id,patient_id,branch_id,staff_id,category_id,event_key,
       assessed_at,eligibility,assessment_notes,previous_case_id)
    select company_id,protocol_id,citizen_id,patient_id,branch_id,staff_id,category_id,
      gen_random_uuid(),now()-interval '30 min','eligible','Ficticia',id
    from lc_private.municipal_oncology_screening_cases where id='{a["case_id"]}';
"""
race(successor, successor, "23505")
a["case_id"] = query(f"""
    select id from lc_private.municipal_oncology_screening_cases
    where previous_case_id='{a["case_id"]}';
""")
query(event(a, "invited", 25) + event(a, "accepted", 24))
race(event(a, "exam_requested", 23), event(a, "exam_requested", 23), "23514")
if query("""
    select concat((select count(*) from lc_private.municipal_oncology_screening_cases), ':',
      (select count(*) from lc_private.municipal_oncology_screening_events));
""") != "3:5":
    raise AssertionError("the conflicting changes should not have persisted")
print("4 races passed: close vs outreach (RC and RR), competing episode successors and competing exam requests.")
