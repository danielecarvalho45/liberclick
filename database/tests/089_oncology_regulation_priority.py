"""Run structural and optional concurrent priority tests on a disposable PostgreSQL database."""
import json
import sys
import os
from pathlib import Path
import shlex
import subprocess
import time

PSQL = shlex.split(os.environ["LC_TEST_PSQL"]) + ["-XqAt", "-v", "ON_ERROR_STOP=1"]


def query(statement):
    result = subprocess.run(PSQL, input=statement, stdout=subprocess.PIPE, check=True, text=True)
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
        second = writer("\\set VERBOSITY verbose\nset application_name='lc089_competing_operation'; "
                        "set lock_timeout='12s'; begin isolation level read committed; " + competing + " rollback;")
        deadline = time.monotonic() + 8
        while query("select exists(select from pg_stat_activity where "
                    "application_name='lc089_competing_operation' and wait_event_type='Lock');") != "t":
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
suite = (here / "089_oncology_regulation_priority.sql").read_text()

if "--concurrency" not in sys.argv:
    query(helpers + "\n" + suite)
    print("Oncology priority SQL tests and rollback passed.")
    raise SystemExit(0)

setup = helpers + "\n" + suite.split("\ndo $$", 1)[0] + """
do $$
declare f jsonb:=pg_temp.priority_criteria(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A'))));
begin
 perform pg_temp.queue_event(f,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',f->'designated_request'));
 perform pg_temp.enroll_oncology(f,(f->>'item')::uuid,(f->>'suspicion')::uuid);
 update screening_fixtures set fixture=f where label='A';
end
$$;
select fixture from screening_fixtures where label='A';
commit;
"""
a = json.loads(query(setup).splitlines()[-1])
company, branch, patient = a["company_id"], a["sister"], a["patient_id"]
staff, category, case = a["staff_id"], a["category_id"], a["oncology_case_id"]


def classification(prior):
    return f"""
    insert into lc_private.municipal_regulation_classifications(company_id,request_id,assignment_id,version_id,criterion_id,
      classified_at,justification,supersedes_id,oncology_milestone_id)
    select company_id,request_id,assignment_id,version_id,'{a['priority_suspicion']}',
     clock_timestamp(),'Fictícia','{prior}','{a['suspicion']}'
    from lc_private.municipal_regulation_classifications where id='{a['classification']}';
    """


race(classification(a["classification"]), classification(a["classification"]), "23505")
current = query("select latest_classification_id from lc_private.municipal_oncology_prioritized_queue "
                f"where case_id='{case}';")
confirmation = f"""
insert into lc_private.municipal_oncology_case_events
 (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
  clinical_entry_id,related_event_id)
values('{company}','{case}','{branch}','{patient}','{staff}','{category}',gen_random_uuid(),
 'diagnosis_confirmed',clock_timestamp(),'Fictícia','{a['clinical_condition']}','{a['report']}');
"""
race(confirmation, classification(current), "23514")
if query(f"select priority_status from lc_private.municipal_oncology_prioritized_queue where case_id='{case}';") != "pending_human_classification":
    raise AssertionError("obsolete priority remained current")
print("Two concurrency races passed: duplicate assessment and suspicion priority versus concurrent confirmation.")
