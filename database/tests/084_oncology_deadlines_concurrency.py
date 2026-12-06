"""Verify concurrent deadline opening on a disposable PostgreSQL database with 084 applied."""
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


def race(statement):
    first = writer("begin; " + statement + " select 'ready';")
    second = None
    try:
        if first.stdout.readline().strip() != "ready":
            raise AssertionError(first.stderr.read())
        second = writer("\\set VERBOSITY verbose\nset application_name='lc084_competing_deadline'; "
                        "set lock_timeout='12s'; begin isolation level repeatable read; " + statement + " rollback;")
        deadline = time.monotonic() + 8
        while query("select exists(select from pg_stat_activity where "
                    "application_name='lc084_competing_deadline' and wait_event_type='Lock');") != "t":
            if time.monotonic() >= deadline:
                raise AssertionError("competing event did not wait for the case lock")
            time.sleep(0.1)
        first.stdin.write("commit;\n")
        first.stdin.close()
        second.stdin.close()
        if first.wait(timeout=8) != 0 or second.wait(timeout=12) == 0 or "23505" not in second.stderr.read():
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
company, branch, patient = a["company_id"], a["sister"], a["patient_id"]
staff, category, case = a["staff_id"], a["category_id"], a["oncology_case_id"]
note = query(f"""
insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,
 author_staff_id,category_id,entry_type,clinical_at,body)
select '{company}','{branch}','{patient}',id,'{staff}','{category}','progress',now()-interval '2 hours','Fictício'
from lc_private.clinical_records where patient_id='{patient}' returning id;
""")

event = f"""
insert into lc_private.municipal_oncology_case_events
 (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
  suspicion_origin,clinical_entry_id,deadline_rule_id,deadline_anchor_id)
values('{company}','{case}','{branch}','{patient}','{staff}','{category}',gen_random_uuid(),
 deadline_payload)
"""
anchor = query(event.replace("deadline_payload",
    f"'suspicion_recorded',now()-interval '90 min','Fictícia','clinical','{note}',null,null") + " returning id;")
rule = query(f"""
insert into lc_private.municipal_oncology_deadline_rules
 (company_id,milestone_kind,effective_from,calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
values('{company}','diagnostic_workup',current_date-10,2,'UTC','diagnosis_confirmed','Fictícia','Fictícia')
returning id;
""")
race(event.replace("deadline_payload",
    f"'deadline_opened',now()-interval '80 min','Fictícia',null,null,'{rule}','{anchor}'") + ";")
if query(f"select count(*) from lc_private.municipal_oncology_deadline_status where case_id='{case}';") != "1":
    raise AssertionError("duplicate deadline persisted")
print("Concurrent attempts left exactly one deadline for the milestone.")
