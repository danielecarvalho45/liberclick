"""Verify concurrent classification and staging on a disposable PostgreSQL database with 085 applied."""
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
        second = writer("\\set VERBOSITY verbose\nset application_name='lc085_competing_assessment'; "
                        "set lock_timeout='12s'; begin isolation level repeatable read; " + statement + " rollback;")
        deadline = time.monotonic() + 8
        while query("select exists(select from pg_stat_activity where "
                    "application_name='lc085_competing_assessment' and wait_event_type='Lock');") != "t":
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
helpers = (here / "085_oncology_diagnosis_staging.sql").read_text().split("\ndo $$", 1)[0]
helpers = helpers.replace(r"\ir 082a_screening_fixture.sql", fixture, 1)
setup = helpers + """
do $$
declare f jsonb:=(select fixture from screening_fixtures where label='A');
 progress uuid; clinical_condition uuid; stage_note uuid; exam uuid; report uuid; confirmed uuid;
begin
 insert into lc_private.health_diagnosis_codes values('fixture-085','FICTICIO','Fictícia');
 progress:=pg_temp.assessment_entry(f,'progress',19);
 clinical_condition:=pg_temp.assessment_entry(f,'condition',26);
 stage_note:=pg_temp.assessment_entry(f,'progress',29);
 perform pg_temp.assessment_event(f,'suspicion_recorded',20,jsonb_build_object(
  'clinical_entry_id',progress,'suspicion_origin','clinical'));
 exam:=pg_temp.assessment_event(f,'diagnostic_exam_requested',23,jsonb_build_object('imaging_item_id',f->'imaging_item_id'));
 report:=pg_temp.assessment_event(f,'diagnostic_report_recorded',26,jsonb_build_object(
  'related_event_id',exam,'imaging_validated_report_id',f->'imaging_report_id'));
 confirmed:=pg_temp.assessment_event(f,'diagnosis_confirmed',27,jsonb_build_object(
  'clinical_entry_id',clinical_condition,'related_event_id',report));
 update screening_fixtures set fixture=f||jsonb_build_object(
  'confirmed',confirmed,'clinical_condition',clinical_condition,'stage_note',stage_note) where label='A';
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
  clinical_entry_id,assessment_anchor_id,diagnosis_version,diagnosis_code,staging_system,staging_edition,stage_group)
values('{company}','{case}','{branch}','{patient}','{staff}','{category}',gen_random_uuid(),
 assessment_payload);
"""
race(event.replace("assessment_payload",
    f"'diagnostic_classification_recorded','{a['t']}'::timestamptz+interval '28 min','Fictícia',"
    f"'{a['clinical_condition']}','{a['confirmed']}','fixture-085','FICTICIO',null,null,null"))
diagnosis = query("select id from lc_private.municipal_oncology_case_events "
                  f"where case_id='{case}' and event_kind='diagnostic_classification_recorded';")
race(event.replace("assessment_payload",
    f"'clinical_stage_recorded','{a['t']}'::timestamptz+interval '29 min','Fictícia',"
    f"'{a['stage_note']}','{diagnosis}',null,null,'FICTICIO','1','FICTICIO'"))
if query(f"select count(*) from lc_private.municipal_oncology_current_assessments where case_id='{case}';") != "2":
    raise AssertionError("competing classification or staging persisted")
print("Two concurrency races passed: duplicate diagnosis and duplicate clinical staging.")
