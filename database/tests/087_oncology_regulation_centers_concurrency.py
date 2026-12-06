"""Verify concurrent oncology center controls in a disposable PostgreSQL database with 087 applied."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import time

PSQL = shlex.split(os.environ["LC_TEST_PSQL"]) + ["-XqAt", "-v", "ON_ERROR_STOP=1"]


def query(statement):
    result = subprocess.run(PSQL, input=statement, capture_output=True, check=True, text=True)
    return result.stdout.strip()


def writer(statement):
    process = subprocess.Popen(PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True)
    process.stdin.write(statement + "\n")
    process.stdin.flush()
    return process


def race(statement, competing, expected):
    first = writer("begin; " + statement + " select 'ready';")
    second = None
    try:
        if first.stdout.readline().strip() != "ready":
            raise AssertionError(first.stderr.read())
        second = writer("\\set VERBOSITY verbose\nset application_name='lc087_competing_operation'; "
                        "set lock_timeout='12s'; begin isolation level read committed; " + competing + " rollback;")
        deadline = time.monotonic() + 8
        while query("select exists(select from pg_stat_activity where "
                    "application_name='lc087_competing_operation' and wait_event_type='Lock');") != "t":
            if time.monotonic() >= deadline:
                raise AssertionError("competing event did not wait for the concurrent change")
            time.sleep(0.1)
        first.stdin.write("commit;\n")
        first.stdin.close()
        second.stdin.close()
        if first.wait(timeout=8) != 0 or second.wait(timeout=12) == 0 or expected not in second.stderr.read():
            raise AssertionError("expected the conflicting event to be rejected")
    finally:
        for process in (first, second):
            if process is not None and process.poll() is None:
                process.kill()
                process.wait()


if query("select count(*) from public.companies;") != "0":
    raise SystemExit("use an empty, disposable database")


fixture = Path(__file__).with_name("082a_screening_fixture.sql").read_text()
a = json.loads(query(fixture + "\nselect fixture from screening_fixtures where label='A';").splitlines()[-1])
company, branch, staff = a["company_id"], a["branch_id"], a["staff_id"]
legacy = a["regulation_id"]
center = query(f"select center_id from lc_private.municipal_regulation_requests where id='{legacy}';")
designation_sql = f"""
insert into lc_private.municipal_oncology_center_designations(company_id,center_id,branch_id,
 designated_by_staff_id,validity,approval_ref)
values('{company}','{center}','{branch}','{staff}',
 tstzrange(now()-interval '5 minutes',now()+interval '1 hour'),'Fictícia');
"""
race(designation_sql, designation_sql, "23P01")
designation = query(f"select id from lc_private.municipal_oncology_center_designations where company_id='{company}';")
revoke = f"""
update lc_private.municipal_oncology_center_designations
set revoked_by_staff_id='{staff}',revocation_ref='Fictícia' where id='{designation}';
"""
request = f"""
insert into lc_private.municipal_regulation_requests
 (company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,
  service_id,modality,request_key,requested_at,clinical_justification,oncology_designation_id)
select company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,
  service_id,'oncology',gen_random_uuid(),clock_timestamp(),'Fictícia','{designation}'
from lc_private.municipal_regulation_requests where id='{legacy}';
"""
race(revoke, request, "23514")
if query(f"select count(*) from lc_private.municipal_regulation_requests where oncology_designation_id='{designation}';") != "0":
    raise AssertionError("intake persisted after concurrent revocation")
print("Two concurrency races passed: overlapping designations and intake versus revocation.")
