"""Run only with the 082c fixture loaded in a disposable PostgreSQL/PostgREST setup.

LC_TEST_PSQL and LC_TEST_CURL select the local clients. LC_TEST_JWT_SECRET must be
the disposable server's JWT secret. No real Supabase Auth or hosted API is used.
"""
from concurrent.futures import ThreadPoolExecutor
import base64
import hashlib
import hmac
import json
import os
import shlex
import subprocess
import time
from uuid import uuid4


PSQL = shlex.split(os.environ["LC_TEST_PSQL"]) + ["-XqAt", "-v", "ON_ERROR_STOP=1"]
CURL = shlex.split(os.environ["LC_TEST_CURL"])
URL = os.environ.get("LC_TEST_HTTP_URL", "http://127.0.0.1:3000")
SECRET = os.environ["LC_TEST_JWT_SECRET"].encode()


def sql(command):
    result = subprocess.run(PSQL, input=command, capture_output=True, text=True)
    if result.returncode:
        raise AssertionError(result.stderr)
    return result.stdout.strip()


def base64url(value):
    return base64.urlsafe_b64encode(value).rstrip(b"=")


def claims(label):
    return {"sub": fixture[label + "_user"], "session_id": fixture[label + "_session"], "aal": "aal2"}


def token(payload):
    key = base64url(b'{"alg":"HS256","typ":"JWT"}') + b"." + base64url(json.dumps(
        {"role": "authenticated", "exp": int(time.time()) + 300, **payload}).encode())
    return (key + b"." + base64url(hmac.new(SECRET, key, hashlib.sha256).digest())).decode()


def request(path, identity=None, payload=None):
    command = CURL + ["-sS", "--max-time", "15", "-w", "\n%{http_code}", URL + path]
    if identity:
        command += ["-H", "Authorization: Bearer " + identity]
    if payload is not None:
        command += ["-H", "Content-Type: application/json", "-d", json.dumps(payload)]
    response = subprocess.run(command, capture_output=True, text=True, check=True).stdout
    body, status = response.rsplit("\n", 1)
    return int(status), json.loads(body) if body else None


fixture = json.loads(sql("select json_object_agg(key,id) from public.lic_test_fixture;"))
a = token(claims("a"))
b = token(claims("b"))
owner = json.dumps(claims("owner"))
company, branch = fixture["a_company"], fixture["a_branch"]
customer, booking = fixture["a_customer"], fixture["a_booking"]
today = sql("select (now() at time zone 'UTC')::date;")
scope = json.dumps([{"module_code": "scheduling", "branch_id": branch}])
contract = sql(
    f"select set_config('request.jwt.claims','{owner}',false); set role authenticated;"
    f"select lc_private.register_active_contract('{company}','fixture-http',null,'{today}',null,"
    f"1,null,'fixture', '{scope}');"
).splitlines()[-1]
rev = sql(f"select id from lc_private.contract_license_revisions where contract_id='{contract}';")

registration = {"p_company": company, "p_branch": branch, "p_id": customer, "p_name": "Ficticio"}
calendar = fixture["a_calendar"]
assert request("/calendars", a)[0] == 200
assert request("/calendars", "invalid")[0] == 401
service_key = token({"role": "service_role"})
assert request("/calendars", service_key)[0] == 403
assert request("/rpc/scheduling_register_customer", service_key, registration)[0] in (403, 404)
assert request("/rpc/scheduling_register_customer", None, registration)[0] in (401, 403, 404)
assert request("/customers", a, {"company_id": company, "display_name": "Ficticio"})[0] == 403
with ThreadPoolExecutor(2) as pool:
    attempts = list(pool.map(lambda _: request("/rpc/scheduling_register_customer", a, registration), range(2)))
assert attempts == [(200, customer), (200, customer)], attempts
assert sql(f"select count(*) from public.customers where id='{customer}';") == "1"
assert request("/rpc/scheduling_register_customer", b, registration)[0] == 403
assert request("/rpc/scheduling_register_customer", a, {**registration, "p_branch": fixture["a_sister"]})[0] == 403

slots = sql("select json_build_array(now()+interval '1 hour',now()+interval '2 hours');")
start, end = json.loads(slots)
reservation = {"p_company": company, "p_branch": branch, "p_id": booking, "p_customer": customer,
               "p_calendar": calendar, "p_service": fixture["a_service"], "p_start": start, "p_end": end}
assert request("/rpc/scheduling_book", a, reservation) == (200, booking)
assert request("/appointments?select=id", a) == (200, [{"id": booking}])
assert request("/appointments?select=id", b) == (200, [])
assert request("/rpc/publish_contract_license", a, {})[0] == 404

# Hold a revision uncommitted while a scheduling RPC tries the old entitlement.
with ThreadPoolExecutor(1) as pool:
    writer = subprocess.Popen(PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        writer.stdin.write(
            f"begin; select set_config('request.jwt.claims','{owner}',false); set role authenticated;"
            f"select lc_private.publish_contract_license('{company}','{contract}','{today}',"
            f"'fixture-reduction','[]','{rev}'); select 'ready';\n")
        writer.stdin.flush()
        assert writer.stdout.readline().strip().startswith("{")
        reduced = writer.stdout.readline().strip()
        assert writer.stdout.readline().strip() == "ready"
        pending = pool.submit(request, "/rpc/scheduling_register_customer", a,
                              {**registration, "p_id": str(uuid4())})
        deadline = time.monotonic() + 8
        while sql("select exists(select from pg_stat_activity where pid<>pg_backend_pid() "
                  "and wait_event_type='Lock' and query like '%scheduling_register_customer%');") != "t":
            if time.monotonic() > deadline:
                raise AssertionError("RPC did not wait for the commercial revision")
            time.sleep(0.1)
        writer.stdin.write("commit;\n")
        writer.stdin.close()
        assert writer.wait(timeout=5) == 0
        assert pending.result(timeout=12)[0] == 403
    finally:
        if writer.poll() is None:
            writer.kill()
            writer.wait()

assert request("/appointments?select=id", a) == (200, [])
assert request("/rpc/scheduling_book", a, reservation)[0] == 403
assert sql(f"select count(*) from public.appointments where id='{booking}';") == "1"
sql(
    f"select set_config('request.jwt.claims','{owner}',false); set role authenticated;"
    f"select lc_private.publish_contract_license('{company}','{contract}','{today}',"
    f"'fixture-reactivation','{scope}','{reduced}');"
)
assert request("/appointments?select=id", a) == (200, [{"id": booking}])
assert request("/rpc/scheduling_book", a, reservation) == (200, booking)
print("HTTP/PostgREST: signed JWT, anonymous denial, RLS, DML/RPC, tenant/unit, idempotency and concurrent reduction passed.")
