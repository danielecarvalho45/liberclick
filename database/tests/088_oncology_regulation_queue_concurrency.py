"""Verify concurrent queue enrollment in a disposable PostgreSQL database with 088 applied."""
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
        second = writer("\\set VERBOSITY verbose\nset application_name='lc088_competing_operation'; "
                        "set lock_timeout='12s'; begin isolation level read committed; " + competing + " rollback;")
        deadline = time.monotonic() + 8
        while query("select exists(select from pg_stat_activity where "
                    "application_name='lc088_competing_operation' and wait_event_type='Lock');") != "t":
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



here = Path(__file__).resolve().parent
fixture = (here / "082a_screening_fixture.sql").read_text()
helpers = (here / "088_oncology_regulation_queue.sql").read_text().split("\ndo $$", 1)[0]
helpers = helpers.replace(r"\ir 082a_screening_fixture.sql", fixture, 1)
setup = helpers + """
do $$
declare f jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
begin
 perform pg_temp.queue_event(f,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',f->'designated_request'));
 update screening_fixtures set fixture=f where label='A';
end
$$;
select fixture from screening_fixtures where label='A';
commit;
"""
a = json.loads(query(setup).splitlines()[-1])
company, branch, patient = a["company_id"], a["sister"], a["patient_id"]
staff, category, case = a["staff_id"], a["category_id"], a["oncology_case_id"]


def enrollment(item):
    return f"""
    insert into lc_private.municipal_regulation_queue_entries
      (company_id,demand_id,request_id,classification_id,enrolled_at,enrolled_by,oncology_milestone_id)
    values('{company}','{item}','{a['designated_request']}','{a['classification']}',
      clock_timestamp(),'{staff}','{a['suspicion']}');
    """


race(enrollment(a["item"]), enrollment(a["item"]), "23505")
confirmation = f"""
insert into lc_private.municipal_oncology_case_events
 (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
  clinical_entry_id,related_event_id)
values('{company}','{case}','{branch}','{patient}','{staff}','{category}',gen_random_uuid(),
 'diagnosis_confirmed',clock_timestamp(),'Fictícia','{a['clinical_condition']}','{a['report']}');
"""
race(confirmation, enrollment(a["spare"]), "23514")
if query(f"select concat(count(*),':',min(current_phase)) from lc_private.municipal_oncology_regulation_queue where case_id='{case}';") != "1:confirmed_diagnosis":
    raise AssertionError("duplicate entry or obsolete clinical phase persisted")
print("Two concurrency races passed: duplicate enrollment and suspicion versus concurrent confirmation.")
