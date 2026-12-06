"""Run on an empty, disposable PostgreSQL database with 082d applied."""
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


if query("select count(*) from public.companies;") != "0":
    raise SystemExit("use an empty, disposable database")

fixture = Path(__file__).with_name("082a_screening_fixture.sql").read_text()
a = json.loads(query(fixture + "\nselect fixture from screening_fixtures where label='A';").splitlines()[-1])
company, branch, patient = a["company_id"], a["branch_id"], a["patient_id"]
staff, category = a["staff_id"], a["category_id"]
reviewer = query(f"""
insert into public.staff(company_id,display_name) values('{company}','Fictício') returning id;
""")
request = query(f"""
insert into public.staff_branches(company_id,branch_id,staff_id) values('{company}','{branch}','{reviewer}');
insert into lc_private.clinical_access_purposes(code,description) values('fixture_082d','Fictícia');
insert into lc_private.clinical_exception_requests
 (company_id,branch_id,patient_id,staff_id,purpose_code,reason,expires_at,documentation_action)
values('{company}','{branch}','{patient}','{staff}','fixture_082d','Fictícia',now()+interval '1 hour','late_entry')
returning id;
""")
query(f"""
update lc_private.clinical_exception_requests
set status='approved',reviewed_by_staff_id='{reviewer}',review_reference='Fictícia'
where id='{request}';
""")
first = writer(f"""
begin;
update lc_private.clinical_exception_requests
set status='cancelled',revoked_by_staff_id='{reviewer}',revocation_reference='Fictícia'
where id='{request}';
select 'ready';
""")
second = None
try:
    if first.stdout.readline().strip() != "ready":
        raise AssertionError(first.stderr.read())
    second = writer(f"""
\\set VERBOSITY verbose
set application_name='lc082d_competing_entry';
set lock_timeout='12s';
insert into lc_private.clinical_record_entries
 (company_id,branch_id,patient_id,record_id,author_staff_id,category_id,entry_type,clinical_at,body,
  late_entry_reason,documentation_exception_id)
select '{company}','{branch}','{patient}',id,'{staff}','{category}','progress',now()-interval '1 day',
 'Fictício','Fictícia','{request}'
from lc_private.clinical_records where patient_id='{patient}';
""")
    deadline = time.monotonic() + 8
    while query("select exists (select from pg_stat_activity where "
                "application_name='lc082d_competing_entry' and wait_event_type='Lock');") != "t":
        if time.monotonic() >= deadline:
            raise AssertionError("the entry did not wait for the concurrent revocation")
        time.sleep(0.1)
    first.stdin.write("commit;\n")
    first.stdin.close()
    second.stdin.close()
    if first.wait(timeout=8) != 0 or second.wait(timeout=12) == 0:
        raise AssertionError("unexpected writer outcome")
    failure = second.stderr.read()
    if "documentation exception is unavailable" not in failure:
        raise AssertionError(failure)
    if query(f"select count(*) from lc_private.clinical_record_entries where documentation_exception_id='{request}';") != "0":
        raise AssertionError("a clinical entry persisted against a revoked exception")
finally:
    for process in (first, second):
        if process is not None and process.poll() is None:
            process.kill()
            process.wait()

print("Concurrent revocation prevented the linked clinical entry.")
