"""Exercise the packaged client and server against the dedicated test cluster."""
import concurrent.futures
import http.client
import json
from pathlib import Path
import socket
import ssl
import struct
import subprocess
import sys
import time

if not __debug__:
    raise RuntimeError("run without -O")
state = Path("_build/m7-test").resolve()
launcher = Path(sys.argv[1]).resolve() / "bin/service"
port = 18444
ca = ssl.create_default_context(cafile=str(state / "ca.pem"))
token = (state / "api.token").read_text().strip()
auth = {"Authorization": "Bearer " + token, "Content-Type": "application/octet-stream"}
path = "/sensors/7/readings/"
events = state / "events.log"


def sql(statement):
    return subprocess.check_output(["psql", "-XAt", "-v", "ON_ERROR_STOP=1", "-h", state,
                                    "-p", "55437", "-U", "ternlo_owner", "-d", "postgres",
                                    "-c", statement], text=True).strip()


def conn():
    return http.client.HTTPSConnection("127.0.0.1", port, context=ca, timeout=5)


def exchange(method, url, body=None, headers=auth):
    c = conn()
    try:
        c.request(method, url, body, headers)
        r = c.getresponse()
        assert r.getheader("X-Ternlo-Version") == "1"
        return r.status, r.read(), r.getheader("Location")
    finally:
        c.close()


def start(log):
    p = subprocess.Popen([launcher, "serve", state, str(port)], stdout=log, stderr=log)
    try:
        for _ in range(100):
            assert p.poll() is None, "service exited"
            if f'"pid":{p.pid},' in events.read_text() and exchange("GET", "/ready")[0] == 200:
                return p
            time.sleep(.05)
        raise TimeoutError("service not ready")
    except BaseException:
        kill(p)
        raise


def kill(p):
    if p.poll() is None:
        p.kill()
        p.wait(5)


def client(mode, *args, target=port, code=0):
    result = subprocess.run([launcher, mode, state, str(target), *map(str, args)],
                            capture_output=True, timeout=8)
    assert result.returncode == code, result.stdout
    return json.loads(result.stdout)


def drop_reply(listener):
    # Trusted test peer forwards the write, then discards the committed reply.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(state / "server.pem", state / "server.key")
    listener.settimeout(6)
    with ctx.wrap_socket(listener.accept()[0], server_side=True) as tls:
        tls.settimeout(5)
        request = tls.makefile("rb")
        assert request.readline().split() == [b"PUT", (path + "42").encode(), b"HTTP/1.1"]
        h = http.client.parse_headers(request)
        assert h["Authorization"] == auth["Authorization"]
        assert int(h["Content-Length"]) == 7
        return exchange("PUT", path + "42", request.read(7))


def packet(seq, temp):
    return struct.pack(">BIh", 1, seq, temp)


def exercise(log):
    p = start(log)
    try:
        key = path + "42"
        frame = packet(42, 215)
        for verb, url, data, headers, expected in [
            ("GET", key, None, {}, 401),
            ("GET", key, None, {"Authorization": "Bearer " + "0"*64}, 401),
            ("PUT", "/sensors/8/readings/42", frame, auth, 403),
            ("GET", "/sensors/8/readings/42", None, auth, 403),
            ("GET", key, None, auth, 404),
            ("GET", key, None, dict(auth, **{"X-Ternlo-Version": "2"}), 400),
            ("PUT", key, frame, {"Authorization": auth["Authorization"]}, 415),
            ("PUT", key, b"private-canary", auth, 413),
            ("PUT", key, frame[:6], auth, 400),
            ("PUT", key, b"\x02" + frame[1:], auth, 400),
            ("PUT", key, packet(43, 215), auth, 400),
            ("PUT", path + "4294967296", frame, auth, 400),
        ]:
            assert exchange(verb, url, data, headers)[0] == expected, expected
        assert sql("SELECT count(*) FROM public.readings") == "0"
        with socket.socket() as listener, concurrent.futures.ThreadPoolExecutor() as pool:
            listener.bind(("127.0.0.1", 0))
            listener.listen(1)
            task = pool.submit(drop_reply, listener)
            lost = client("put", 42, 215, target=listener.getsockname()[1], code=1)
            status, _, location = task.result()
            assert (status, location) == (201, key)
            assert lost["reason"] == "OutcomeUnknown", lost
    finally:
        kill(p)

    p = start(log)
    try:
        assert client("get", 42)["tenths"] == 215
        assert client("put", 42, 215)["status"] == 204
        assert client("put", 42, -10)["status"] == 409
        assert sql("SELECT * FROM public.readings") == "1|7|42|215"
        assert json.loads(exchange("GET", "/sensors/7/latest")[1]) == {
            "sensor": 7, "sequence": 42, "tenths": 215, "alert": False}
        print("Lost reply → OutcomeUnknown → VM restart → GET 215, replay 204, conflict 409, one row")
        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            codes = list(pool.map(lambda _: exchange("PUT", path+"43", packet(43, 300))[0], range(6)))
        assert sorted(codes) == [201] + [204]*5, codes
        assert json.loads(exchange("GET", path+"43")[1])["alert"]
        assert client("put", 4294967295, -32768)["status"] == 201
        assert client("get", 4294967295)["tenths"] == -32768
        sql("REVOKE INSERT ON public.readings FROM ternlo_app")
        try:
            assert exchange("GET", "/ready")[0] == 503
            assert exchange("PUT", path+"44", packet(44, 12))[0] == 503
        finally:
            sql("GRANT INSERT ON public.readings TO ternlo_app")
        assert exchange("GET", "/ready")[0] == 200
        c = conn()
        c.request("PUT", path+"44", packet(44, -10)[:3], dict(auth, **{"Content-Length": "7"}))
        (state / f"drain.{p.pid}").touch()
        for _ in range(100):
            if '"draining"' in events.read_text():
                break
            time.sleep(.01)
        assert '"draining"' in events.read_text()
        c.send(packet(44, -10)[3:])
        assert c.getresponse().status == 201
        c.close()
        assert p.wait(8) == 0
    finally:
        kill(p)
    raw = events.read_text()
    assert all(x not in raw for x in [token, "private-canary", frame.hex(), "tenths", "Authorization", "INSERT"])
    records = [json.loads(line) for line in raw.splitlines()]
    assert records[-1]["event"] == "stopped"
    assert all(r["event"] != "drain_timeout" for r in records)
    traces = {r["trace_id"] for r in records if r["event"] == "http"}
    spans = [r for r in records if r["event"] == "operation"]
    assert spans and all(r["trace_id"] in traces for r in spans)
    print("Authorization, validation, concurrent writes, signed bounds, readiness, redacted traces and in-flight drain passed")


if __name__ == "__main__":
    assert (state / "pg/PG_VERSION").is_file()
    sql("TRUNCATE public.readings")
    with events.open("w") as log:
        exercise(log)
