"""Single-machine operator for the packaged sensor service. Run from compiler/."""
import asyncio
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import ssl
import subprocess as sp
import sys
import time

BASE = Path(__file__).resolve().parents[1]
HOME = BASE / "_build/m12"
STATE = HOME / "state"
KEYS = STATE / "secrets"
ACTIVE = STATE / "active.json"
FRONT = 19453
PORTS = (19454, 19455)
SOURCES = {"blue": HOME / "baseline", "green": BASE.parent / "examples/rest-packages"}
PSQL = ["psql", "-XAtq", "-v", "ON_ERROR_STOP=1", "-h", str(STATE),
        "-p", "55439", "-U", "ternlo_owner", "-d", "postgres"]


def atomic(path, data):
    tmp = path.with_name("." + secrets.token_hex(12))
    with tmp.open("x") as f:
        f.write(data + "\n")
    tmp.chmod(0o600)
    tmp.replace(path)


def sql(query):
    return sp.check_output(PSQL, input=query, text=True, timeout=45).strip()


def pg(start):
    args = ["pg_ctl", "-D", STATE / "pg"]
    up = sp.run(args + ["status"], stdout=sp.DEVNULL).returncode == 0
    if start and not up:
        opts = (f"-c listen_addresses='' -c unix_socket_directories='{STATE}' "
                "-c unix_socket_permissions=0700 -p 55439")
        sp.run(args + ["-w", "-o", opts, "-l", STATE / "postgres.log", "start"], check=True)
    elif up and not start:
        sp.run(args + ["-m", "fast", "-w", "stop"], check=True)


def setup():
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    if STATE.is_symlink() or STATE.stat().st_mode & 0o077:
        raise RuntimeError("Use a private state directory")
    cluster = STATE / "pg"
    if not (cluster / "PG_VERSION").exists():
        sp.run(["initdb", "-D", cluster, "-U", "ternlo_owner", "--auth-host=reject",
                "--auth-local=peer", "--encoding=UTF8", "--locale=C"], check=True, stdout=sp.DEVNULL)
    user = pwd.getpwuid(os.getuid()).pw_name
    if not re.fullmatch(r"[\w.-]+", user):
        raise ValueError("Unsupported local owner name")
    atomic(cluster / "pg_ident.conf", f"admin {user} ternlo_owner")
    atomic(cluster / "pg_hba.conf", "local postgres ternlo_owner peer map=admin\n"
           "local postgres ternlo_app trust\nlocal all all reject")
    pg(True)
    if sql("SHOW data_directory;") != str(cluster):
        raise RuntimeError("Unexpected PostgreSQL cluster")
    if not sql("SELECT 1 FROM pg_roles WHERE rolname='ternlo_app';"):
        sql("CREATE ROLE ternlo_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;"
            "REVOKE CREATE ON SCHEMA public FROM PUBLIC; REVOKE TEMPORARY ON DATABASE postgres FROM PUBLIC;")
    KEYS.mkdir(mode=0o700, exist_ok=True)
    if not (STATE / "runtime.json").exists():
        atomic(STATE / "runtime.json", json.dumps(dict(pool_size=8, workers=16, request_ms=3000, max_body=4096)))
    if not (KEYS / "identities.json").exists():
        atomic(KEYS / "identities.json", json.dumps([
            dict(name="writer", tenant=1, resources=[7, 8, 9], permissions=["read", "write", "metrics"]),
            dict(name="reader", tenant=1, resources=[7], permissions=["read"])]))
    for n in ("reader", "writer"):
        if not (KEYS / (n + ".token")).exists():
            atomic(KEYS / (n + ".token"), secrets.token_hex(32))
    if not (KEYS / "server.pem").exists():
        sp.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                "-nodes", "-keyout", KEYS/"server.key", "-out", KEYS/"server.pem", "-days", "30",
                "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
                "-addext", "basicConstraints=critical,CA:FALSE", "-addext", "extendedKeyUsage=serverAuth",
                "-addext", "keyUsage=critical,digitalSignature"], check=True)


def verify(slot):
    sp.run([BASE/"bin/ternlo", "release", "--verify", SOURCES[slot], HOME/slot], check=True)


def migrate(folder, apply):
    # The lock is transaction scoped. Recheck each entry after taking it.
    files = []
    for index, path in enumerate(sorted(folder.glob("*.sql")), 1):
        if not re.fullmatch(fr"{index:03d}_[a-z0-9_]+\.sql", path.name):
            raise ValueError("Expected sequential migrations")
        raw = path.read_bytes()
        files.append((path.name, hashlib.sha256(raw).hexdigest(), raw.decode()))
    if not files:
        raise ValueError("Missing migration set")
    statements = ["BEGIN;", "SET LOCAL lock_timeout='4s'; SET LOCAL statement_timeout='20s';",
                  "SELECT pg_advisory_xact_lock(241012);",
                  "CREATE TABLE IF NOT EXISTS public.ternlo_migrations(name text PRIMARY KEY,digest text NOT NULL);"]
    for name, digest, body in files:
        statements.append(f"""SELECT EXISTS(SELECT 1 FROM public.ternlo_migrations WHERE name='{name}'
          AND digest='{digest}') AS applied \\gset
\\if :applied
\\echo applied {name}
\\else
\\echo pending {name}
\\endif""")
    if apply:
        statements.append("LOCK TABLE public.ternlo_migrations IN EXCLUSIVE MODE;")
    names = ",".join(f"('{n}','{h}')" for n,h,_ in files)
    statements.append(f"""DO $guard$ BEGIN
      IF EXISTS (SELECT name,digest FROM public.ternlo_migrations EXCEPT VALUES {names})
      OR EXISTS (SELECT name FROM (VALUES {names}) AS v(name,digest)
                 WHERE name < (SELECT max(name) FROM public.ternlo_migrations)
                 EXCEPT SELECT name FROM public.ternlo_migrations)
      THEN RAISE EXCEPTION 'migration list drift'; END IF; END $guard$;""")
    if apply:
        for name,digest,body in files:
            statements.append(f"""SELECT NOT EXISTS(SELECT 1 FROM public.ternlo_migrations WHERE name='{name}') AS pending \\gset
\\if :pending
{body}
INSERT INTO public.ternlo_migrations VALUES ('{name}','{digest}');
\\endif""")
    print(sql("\n".join(statements + ["COMMIT;" if apply else "ROLLBACK;"])))


def context():
    ctx = ssl.create_default_context(cafile=str(KEYS/"server.pem"))
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    return ctx


def request(path, port=FRONT, token=None, body=None, ctx=None, extra=None):
    c = http.client.HTTPSConnection("127.0.0.1", port, context=ctx or context(), timeout=6)
    headers = dict(extra or {})
    if token:
        headers["Authorization"] = "Bearer " + token
    if body is not None:
        headers["Content-Type"] = "application/json"
    try:
        c.request("PUT" if body is not None else "GET", path,
                  None if body is None else json.dumps(body), headers)
        r = c.getresponse()
        data = r.read()
        return r.status, json.loads(data) if data else None
    finally:
        c.close()


def ready(port):
    try:
        return request("/ready",port) == (200, {"ready": True})
    except (OSError, http.client.HTTPException):
        return False


def active():
    return json.loads(ACTIVE.read_text()) if ACTIVE.exists() else None


def drain(old):
    marker = STATE / f"drain.{old['pid']}"
    marker.touch()
    for _ in range(200):
        if not marker.exists():
            return
        time.sleep(.05)
    raise RuntimeError("Drain timeout")


def launch(slot, port):
    with (STATE / f"{slot}.jsonl").open("ab") as out:
        child = sp.Popen([HOME/slot/"bin/service", "deploy", STATE, str(port)],
                         stdin=sp.DEVNULL, stdout=out, stderr=out, start_new_session=True)
    for _ in range(100):
        if child.poll() is not None:
            raise RuntimeError("Candidate failed to start")
        if ready(port) and child.poll() is None:
            return dict(slot=slot, port=port, pid=child.pid)
        time.sleep(.05)
    child.terminate()
    child.wait(8)
    raise RuntimeError("Candidate readiness timeout")


def switch(slot, rotate=False):
    verify(slot)
    old = active()
    port = PORTS[1] if old and old["port"] == PORTS[0] else PORTS[0]
    path = KEYS / "reader.token"
    previous = path.read_text().strip()
    if rotate:
        atomic(path, secrets.token_hex(32))
    candidate = None
    try:
        candidate = launch(slot,port)
        if request("/sensors/7/latest",port,path.read_text().strip())[0] not in (200,404):
            raise RuntimeError("Candidate authentication failed")
        atomic(ACTIVE,json.dumps(candidate))
    except BaseException:
        if rotate:
            atomic(path,previous)
        if candidate:
            drain(candidate)
        raise
    if old:
        drain(old)
    print(json.dumps(candidate))


async def forward(reader,writer,port=None):
    async def copy(src,dst):
        while chunk := await asyncio.wait_for(src.read(65536),10):
            dst.write(chunk)
            await dst.drain()
    tasks = []
    upstream = None
    try:
        server,upstream = await asyncio.open_connection("127.0.0.1",port or active()["port"])
        tasks = [asyncio.create_task(copy(reader,upstream)),asyncio.create_task(copy(server,writer))]
        await asyncio.wait(tasks,return_when=asyncio.FIRST_COMPLETED)
    except (OSError,TypeError):
        pass
    finally:
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks,return_exceptions=True)
        writer.close()
        if upstream:
            upstream.close()


async def gateway():
    async with await asyncio.start_server(forward,"127.0.0.1",FRONT) as server:
        while not (STATE/"stop-gateway").exists():
            await asyncio.sleep(.2)
        (STATE/"stop-gateway").unlink()


def start_gateway():
    if not active() or not ready(active()["port"]):
        raise RuntimeError("Switch to a ready release first")
    if ready(FRONT):
        print("Gateway already ready")
        return
    (STATE/"stop-gateway").unlink(missing_ok=True)
    with (STATE/"gateway.log").open("ab") as out:
        child=sp.Popen([sys.executable,__file__,"gateway"],stdin=sp.DEVNULL,
                       stdout=out,stderr=out,start_new_session=True)
    for _ in range(100):
        if child.poll() is not None:
            raise RuntimeError("Gateway failed to start")
        if ready(FRONT):
            print(f"Ready on https://127.0.0.1:{FRONT}")
            return
        time.sleep(.05)
    child.terminate()
    raise RuntimeError("Gateway did not become ready")


def main(args):
    os.umask(0o077)
    if args == ["gateway"]:
        return asyncio.run(gateway())
    HOME.mkdir(parents=True,exist_ok=True)
    with (HOME / "operator.lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        if not args:
            raise SystemExit("setup | plan SLOT | migrate SLOT | switch SLOT | start | rotate | stop")
        if args == ["setup"]:
            setup()
        elif args[0] in ("plan","migrate"):
            verify(args[1])
            migrate(HOME/args[1]/"sql/migrations",args[0]=="migrate")
        elif args[0]=="switch":
            switch(args[1])
        elif args==["rotate"]:
            switch(active()["slot"],True)
        elif args==["start"]:
            start_gateway()
        elif args==["stop"]:
            if active():
                drain(active())
                ACTIVE.unlink()
            (STATE/"stop-gateway").touch()
            pg(False)
        else:
            raise SystemExit("setup | plan SLOT | migrate SLOT | switch SLOT | start | rotate | stop")


if __name__ == "__main__":
    main(sys.argv[1:])
