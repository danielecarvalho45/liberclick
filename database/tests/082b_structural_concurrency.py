"""Run against an empty, disposable database with the 082b migration installed."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import time

COMMAND = shlex.split(os.environ["LC_TEST_PSQL"]) + ["-XqAt", "-v", "ON_ERROR_STOP=1"]
HERE = Path(__file__).resolve().parent


def query(sql):
    return subprocess.run(COMMAND, input=sql, capture_output=True, check=True, text=True).stdout.strip()


def writer(sql):
    process = subprocess.Popen(COMMAND, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True)
    process.stdin.write(sql + "\n")
    process.stdin.flush()
    return process


def race(first, second, state):
    winner = writer("begin; " + first + " select 'ready';")
    loser = None
    try:
        if winner.stdout.readline().strip() != "ready":
            raise AssertionError(winner.stderr.read())
        loser = writer("\\set VERBOSITY verbose\nset application_name='lc082b_waiter'; "
                       "set lock_timeout='12s'; begin; " + second + " rollback;")
        deadline = time.monotonic() + 8
        while query("select exists (select from pg_stat_activity "
                    "where application_name='lc082b_waiter' and wait_event_type='Lock');") != "t":
            if time.monotonic() >= deadline:
                raise AssertionError("second writer did not wait")
            time.sleep(0.1)
        winner.stdin.write("commit;\n")
        winner.stdin.close()
        loser.stdin.close()
        winner.wait(timeout=12)
        loser.wait(timeout=13)
        failure = loser.stderr.read()
        if winner.returncode or not loser.returncode or state not in failure:
            raise AssertionError(f"unexpected race outcome: {failure}")
    finally:
        for process in (winner, loser):
            if process is not None and process.poll() is None:
                process.kill()
                process.wait()


if query("select count(*) from public.companies;") != "0":
    raise SystemExit("use a disposable empty test database")
fixture = (HERE / "082a_screening_fixture.sql").read_text()
setup = (HERE / "082b_structural_followup.sql").read_text().split("\ndo $$", 1)[0]
setup = setup.replace(r"\ir 082a_screening_fixture.sql", fixture, 1)
a = json.loads(query(setup + "\nselect fixture from screening_fixtures where label='A'; commit;"))

service_key = f"('{a['company_id']}','{a['branch_id']}','{a['service']}')"
deactivate = f"""
update public.branch_services set active=false
where (company_id,branch_id,service_id)={service_key};
"""
offer = f"""
insert into lc_private.municipal_specialty_offerings
  (company_id,branch_id,service_id,category_id,specialty_id,validity,act_ref)
values ('{a['company_id']}','{a['branch_id']}','{a['service']}','{a['category_id']}',
  '{a['specialty']}',daterange(current_date-2,current_date+2),'ficticia');
"""
race(deactivate, offer, "23514")

execution = f"""
insert into lc_private.municipal_school_actions
  (company_id,school_id,school_link_id,branch_id,staff_id,category_id,event_key,action_kind,planned_on,
   performed_on,participants_count,planned_action_id)
select company_id,school_id,school_link_id,branch_id,staff_id,category_id,gen_random_uuid(),
  action_kind,planned_on,planned_on,1,id
from lc_private.municipal_school_actions where id='{a['plan']}';
"""
race(execution, execution, "23505")
if query("select count(*) from lc_private.municipal_specialty_offerings;") != "0":
    raise AssertionError("the disabled service acquired an offer")
if query(f"select count(*) from lc_private.municipal_school_actions where planned_action_id='{a['plan']}';") != "1":
    raise AssertionError("the school plan must have exactly one linked execution")
print("2 races passed: service deactivation vs new offer, and competing linked school executions.")
