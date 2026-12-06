"""Verify concurrent oncology navigation on a disposable PostgreSQL database with 086 applied."""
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


def race(statement, competing=None):
    first = writer("begin; " + statement + " select 'ready';")
    second = None
    try:
        if first.stdout.readline().strip() != "ready":
            raise AssertionError(first.stderr.read())
        second = writer("\\set VERBOSITY verbose\nset application_name='lc086_competing_event'; "
                        "set lock_timeout='12s'; begin isolation level repeatable read; " + (competing or statement) + " rollback;")
        deadline = time.monotonic() + 8
        while query("select exists(select from pg_stat_activity where "
                    "application_name='lc086_competing_event' and wait_event_type='Lock');") != "t":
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


here = Path(__file__).resolve().parent
fixture = (here / "082a_screening_fixture.sql").read_text()
helpers = (here / "086_oncology_navigation.sql").read_text().split("\ndo $$", 1)[0]
helpers = helpers.replace(r"\ir 082a_screening_fixture.sql", fixture, 1)
setup = helpers + """
do $$
declare f jsonb:=(select fixture from screening_fixtures where label='A'); note uuid;
begin
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,
  category_id,entry_type,clinical_at,body)
 select r.company_id,(f->>'sister')::uuid,r.patient_id,r.id,(f->>'staff_id')::uuid,(f->>'category_id')::uuid,
  'progress',(f->>'t')::timestamptz,'Fictício'
 from lc_private.clinical_records r where r.patient_id=(f->>'patient_id')::uuid returning id into note;
 perform pg_temp.navigation_event(f,'suspicion_recorded',12,jsonb_build_object(
  'clinical_entry_id',note,'suspicion_origin','clinical'));
end
$$;
select fixture from screening_fixtures where label='A';
commit;
"""
a = json.loads(query(setup).splitlines()[-1])
company, branch, patient = a["company_id"], a["sister"], a["patient_id"]
staff, category, case = a["staff_id"], a["category_id"], a["oncology_case_id"]
event = f"""
insert into lc_private.municipal_oncology_case_events
 (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
  navigator_staff_id,navigation_assignment_id,navigation_task_id,navigation_task_label)
values('{company}','{case}','{branch}','{patient}','{staff}','{category}',gen_random_uuid(),
 nav_payload)
"""
race(event.replace("nav_payload",f"'navigation_assignment','{a['t']}'::timestamptz+interval '14 min','Fictícia',"
    f"'{staff}',null,null,null") + ";")
assignment = query("select id from lc_private.municipal_oncology_case_events "
                   f"where case_id='{case}' and event_kind='navigation_assignment';")
task = query(event.replace("nav_payload",f"'navigation_task_opened','{a['t']}'::timestamptz+interval '15 min','Fictícia',"
    f"null,'{assignment}',null,'Fictícia'") + " returning id;")
terminal = event.replace("nav_payload",f"'TERMINAL','{a['t']}'::timestamptz+interval '16 min','Fictícia',"
    f"null,'{assignment}','{task}',null") + ";"
race(terminal.replace("TERMINAL","navigation_task_resolved"),terminal.replace("TERMINAL","navigation_task_cancelled"))
if query(f"select status from lc_private.municipal_oncology_navigation_tasks where id='{task}';") != "resolved":
    raise AssertionError("the competing terminal state persisted")
print("Two concurrency races passed: duplicate assignment and resolve versus cancel.")
