import json
import secrets
import ssl
import subprocess as sp
import sys
import time

from vm import HERE, IDS, ROOT, ssh

sys.path.insert(0, str(HERE.parent))
import fleet


def query(i, sql):
    return ssh(i, "runuser -u postgres -- psql -XAtq -v ON_ERROR_STOP=1", sql.encode(), timeout=30)


def primary(ids=IDS):
    for i in ids:
        if query(i, "select pg_is_in_recovery();") == "f":
            return i
    raise RuntimeError("no primary")


def migrate():
    for _ in range(45):
        try:
            i = primary()
            if query(i, "select count(*) from pg_stat_replication where sync_state='sync';") == "1":
                break
        except (sp.SubprocessError, RuntimeError):
            pass
        time.sleep(1)
    else:
        raise RuntimeError("no synchronous primary")
    sql = "BEGIN; CREATE ROLE ternlo_app LOGIN CONNECTION LIMIT 24; REVOKE CREATE ON SCHEMA public FROM PUBLIC; REVOKE TEMPORARY ON DATABASE postgres FROM PUBLIC;"
    for f in sorted((ROOT / "seed1/app/sql/migrations").glob("*.sql")):
        sql += "\n" + f.read_text()
    query(i, sql + "\nCOMMIT;")


def ctx():
    c = ssl.create_default_context(cafile=str(ROOT / "server.pem"))
    c.minimum_version = ssl.TLSVersion.TLSv1_3
    return c


def healthy(i):
    try:
        return fleet.request("/ready", 21000 + i, ctx=ctx()) == (200, {"ready": True})
    except Exception:
        return False


def enable(n):
    if n not in IDS:
        raise ValueError("invalid count")
    generation = secrets.randbits(62) + 1
    pins = json.loads((ROOT / "pins.json").read_text())
    for i in IDS:
        ssh(i, "rm -f /srv/run/enabled")
    time.sleep(1)
    ssh(1, f"etcdctl put /epoch {generation}")
    config = json.dumps(dict(nodes=n, generation=generation, pins=pins)).encode()
    for i in range(1, n + 1):
        ssh(
            i,
            "cd /srv/run && cat >mesh.json && chown service:service mesh.json && touch enabled",
            config,
        )
    for _ in range(30):
        if all(healthy(i) for i in IDS) and all(
            json.loads(ssh(i, "cat /run/discovered"))["live"] == [f"h{j}" for j in range(1, n + 1)]
            for i in IDS
        ):
            members = [json.loads(ssh(i, f"cat /srv/run/members.{i}")) for i in range(1, n + 1)]
            if all(m["generation"] == generation and len(m["live"]) == n for m in members):
                print("ready", n, flush=True)
                return
        time.sleep(0.5)
    raise RuntimeError("application did not converge")


if __name__ == "__main__":
    if sys.argv[1] == "migrate":
        migrate()
    else:
        enable(int(sys.argv[1]))
