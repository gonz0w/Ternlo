"""Live M9 checks. Only the disposable m9-test cluster is modified."""
import concurrent.futures
from contextlib import contextmanager
import http.client
import json
from pathlib import Path
import ssl
import subprocess
import sys
import time

if not __debug__:
    raise RuntimeError("run without -O")
state = Path("_build/m9-test").resolve()
launcher = Path(sys.argv[1]).resolve() / "bin/service"
port = "19444"
ca = ssl.create_default_context(cafile=str(state / "ca.pem"))
log = state / "events.log"
psql = ["psql", "-XAtq", "-v", "ON_ERROR_STOP=1", "-h", state,
        "-p", "55439", "-U", "ternlo_owner", "-d", "postgres"]
tokens = {k: (state / (k+".token")).read_text().strip() for k in ["writer", "reader", "other"]}
key = "/sensors/7/readings/42"
latest = "/sensors/7/latest"


def sql(statement):
    return subprocess.check_output(psql+["-c", statement], text=True).strip()


def until(check):
    for _ in range(100):
        if check():
            return
        time.sleep(.03)
    raise AssertionError("condition timed out")


@contextmanager
def service():
    with log.open("ab") as output:
        p = subprocess.Popen([launcher, "serve", state, port], stdout=output, stderr=output)
    try:
        until(lambda: any(r.get("pid") == p.pid for r in records()))
        assert request("/ready", identity=None)[0] == 200
        yield p
    finally:
        if p.poll() is None:
            p.kill()
            p.wait(5)


def records():
    return [json.loads(x) for x in log.read_text().splitlines()]


def begin(url, body=None, identity="writer", extra=None):
    c = http.client.HTTPSConnection("127.0.0.1", int(port), context=ca, timeout=6)
    h = {"Content-Type": "application/json"}
    if identity:
        h["Authorization"] = "Bearer "+tokens[identity]
    if extra:
        h.update(extra)
    data = json.dumps(body) if isinstance(body, dict) else body
    c.request("GET" if body is None else "PUT", url, data, h)
    return c


def request(*args, **kwargs):
    c = begin(*args, **kwargs)
    try:
        r = c.getresponse()
        data = r.read()
        assert r.getheader("Cache-Control") == "no-store"
        if r.status == 201:
            assert r.getheader("Location") == args[0]
        return r.status, json.loads(data) if data else None
    finally:
        c.close()


def probe():
    return json.loads(subprocess.check_output([launcher, "probe", state, port], timeout=6))


@contextmanager
def locked():
    with subprocess.Popen(psql, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as p:
        p.stdin.write("BEGIN; LOCK TABLE public.readings IN ACCESS EXCLUSIVE MODE; SELECT 'held';\n")
        p.stdin.flush()
        assert p.stdout.readline().strip() == "held"
        try:
            yield
        finally:
            p.stdin.write("ROLLBACK;\n")
            p.stdin.close()
            p.wait(3)


def waiting():
    return int(sql("SELECT count(*) FROM pg_stat_activity WHERE application_name='ternlo_web' "
                   "AND wait_event_type='Lock'"))


def exercise():
    sample = {"sequence": 42, "tenths": 310}
    assert sql("SELECT current_setting('data_directory')") == str(state / "pg")
    sql("TRUNCATE public.events, public.readings")
    log.write_text("")
    with service():
        assert request(key, identity=None)[0] == 401
        assert request(key, sample, "reader")[0] == 403
        assert request("/sensors/8/latest", identity="reader")[0] == 403
        assert request("/metrics", identity="reader")[0] == 403
        assert request(key)[0] == 404
        assert request(key, sample, extra={"Content-Type": "text/plain"})[0] == 415
        assert request(key, b"x"*4097)[0] == 413
        assert request(key, b'{"sequence":42,"tenths":5,"tenths":1}')[0] == 400
        for bad in [dict(sample, sequence=2), dict(sample, tenths=True), {}, dict(sample, tenths=-32769),
                    dict(sample, note="private-canary")]:
            assert request(key, bad)[0] == 422, bad
        assert sql("SELECT count(*) FROM public.readings") == "0"
        sql("REVOKE INSERT ON public.events FROM ternlo_app")
        try:
            assert request("/ready")[0] == 503
            assert request(key, sample)[0] == 503
            assert sql("SELECT count(*) FROM public.readings") == "0"
        finally:
            sql("GRANT INSERT ON public.events TO ternlo_app")
        print("Authorization, strict JSON, validation, readiness and transaction rollback passed")
        # Abandon the reply once the database confirms both writes. Kill the full VM.
        c = begin(key, sample)
        until(lambda: sql("SELECT count(*) FROM public.events") == "1")
        c.close()
    with service() as server:
        assert request(key, sample)[0] == 204
        assert request(key, dict(sample, tenths=309))[0] == 409
        assert probe()["body"] == dict(sample, sensor=7, alert=True)
        assert request(key, identity="other")[0] == 404
        assert request(key, dict(sample, tenths=-10), "other")[0] == 201
        assert request(key, identity="other")[1]["tenths"] == -10
        assert request(key, identity="reader")[1]["tenths"] == 310
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            results = list(pool.map(lambda _: request("/sensors/8/readings/42",
                                                       dict(sample, tenths=215))[0], range(4)))
            assert sorted(results) == [201,204,204,204], results
        assert request("/sensors/8/events")[1] == [{"sequence":42,"label":None,"alert":False}]
        assert request("/sensors/7/events")[1] == [{"sequence":42,"label":"high","alert":True}]
        trace = "a"*32
        parent = "b"*16
        assert request("/sensors/7/readings/5", dict(sample,sequence=5),
                       extra={"traceparent": f"00-{trace}-{parent}-01"})[0] == 201
        assert [x["sequence"] for x in request("/sensors/7/readings")[1]] == [42,5]
        assert request(latest)[1]["sequence"] == 42
        assert sql("SELECT count(*) FROM public.readings") == sql("SELECT count(*) FROM public.events") == "4"
        print("Restart, reconciliation, two tenants, concurrent writes, event types and history passed")
        with locked():
            assert request(latest, extra={"X-Timeout-Ms":"100"})[0] == 504
            c = begin(latest)
            until(lambda: waiting() == 1)
            c.close()
            until(lambda: request("/metrics")[1].get("cancelled",0) > 0)
        with concurrent.futures.ThreadPoolExecutor(5) as pool:
            with locked():
                blocked = [pool.submit(request,latest) for _ in range(4)]
                until(lambda: waiting() >= 4)
                assert request(latest)[0] == 503
                before = request("/metrics")[1]["status_503"]
                retry = pool.submit(probe)
                until(lambda: request("/metrics")[1].get("status_503",0) > before)
            assert all(f.result()[0]==200 for f in blocked)
            assert retry.result()["status"]==200
        stats = request("/metrics")[1]
        assert stats["queries"]>0 and stats["status_504"]>=1
        assert sql("SELECT count(*) FROM pg_stat_activity WHERE application_name='ternlo_web'") in ["1","2","3","4"]
        c = begin("/sensors/9/readings/42", b'{"se', extra={"Content-Length":str(len(json.dumps(sample)))})
        (state / f"drain.{server.pid}").touch()
        until(lambda: any(r["event"]=="draining" for r in records()))
        c.send(json.dumps(sample).encode()[4:])
        assert c.getresponse().status == 201
        c.close()
        assert server.wait(8)==0
    text = log.read_text()
    assert all(t not in text for t in [*tokens.values(), "private-canary", "tenths", "Authorization", "INSERT INTO"])
    spans = [r for r in records() if r.get("trace_id")==trace]
    http = next(r for r in spans if r["event"]=="http")
    assert http["parent"]==parent
    assert [r["operation"] for r in spans if r["parent"]==http["span_id"]]==["store","record_event"]
    assert records()[-1]["event"]=="stopped" and "drain_timeout" not in text
    print("Deadline, cancellation, pool saturation, GET retry, trace propagation, redaction and drain passed")


if __name__ == "__main__":
    exercise()
