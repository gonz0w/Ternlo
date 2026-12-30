"""Small, untimed M18 correctness exercise on the three existing guests."""

import concurrent.futures
import io
import json
import secrets
import sys
import re
import shlex
import shutil
import subprocess
import tarfile
import time
from vm import BASE, HERE, IDS, ssh
from deploy import primary, query, healthy

out = BASE / "_build/m18"
src = BASE.parent / "examples/durable"
schema = "wh18_" + secrets.token_hex(6)
active = {}
report = {"schema": schema, "commands": []}
paths = {1: src, 2: out / "m19-v2src"}


def sql(statement):
    return query(primary(), f"SET search_path TO {schema},pg_catalog;\n" + statement)


def migrate(version):
    ddl = (src / f"sql/{version:03d}.sql").read_text()
    if version == 1:
        ddl = f"""CREATE SCHEMA {schema};
        SET LOCAL search_path TO {schema},pg_catalog;
        {ddl}
        REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA {schema} FROM PUBLIC;
        GRANT USAGE ON SCHEMA {schema} TO ternlo_app;
        GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA {schema} TO ternlo_app;
        GRANT SELECT ON ALL TABLES IN SCHEMA {schema} TO ternlo_app;
        GRANT INSERT ON events,receipts,commands,outbox,nodes TO ternlo_app;
        GRANT UPDATE ON commands,nodes,streams,snapshots,outbox TO ternlo_app;"""
    sql("BEGIN; SET LOCAL lock_timeout='2s';\n" + ddl + "\nCOMMIT;")


def wait_for(fn, seconds=16):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        value = fn()
        if value:
            return value
        time.sleep(0.25)
    raise RuntimeError("condition did not become true")


def build():
    out.mkdir(parents=True, exist_ok=True)
    for file in src.rglob("*.ternlo"):
        target = paths[2] / file.relative_to(src)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, target)
    base = (src / "src/ledger.ternlo").read_text()
    signature = "fn revision() -> Int { 1 }"
    assert base.count(signature) == 1
    (paths[2] / "src/ledger.ternlo").write_text(base.replace(signature, "fn revision() -> Int { 2 }"))
    for v, path in paths.items():
        if not (out / f"m19-v{v}").exists():
            subprocess.run(
                ["bin/ternlo", "build", "--out", str(out / f"m19-v{v}"), str(path)],
                cwd=BASE,
                check=True,
            )
    for v, path in paths.items():
        subprocess.run(
            ["bin/ternlo", "verify", str(path), str(out / f"m19-v{v}")], cwd=BASE, check=True
        )
    subprocess.run(["bin/ternlo", "compat", str(out / "m19-v1"), str(out / "m19-v2")], cwd=BASE, check=True)
    subprocess.run(
        [
            "erlc",
            "-Werror",
            "-o",
            str(out),
            *[str(HERE / f"{n}.erl") for n in ("durable_http", "warehouse_store", "ternlo_peer")],
        ],
        check=True,
    )


def start(i, v, kill_key=None):
    assert i not in active and healthy(i)
    directory = f"/srv/{schema}_v{v}_{secrets.token_hex(4)}"
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        for f in [
            *sorted((out / f"m19-v{v}").iterdir()),
            *[out / f"{m}.beam" for m in ("warehouse_store", "durable_http", "ternlo_peer")],
        ]:
            tar.add(f, f.name)
    fault = "" if kill_key is None else f"printf %s {int(kill_key)} >fault.key"
    ssh(
        i,
        f"""set -e
mkdir {directory}
cd {directory}
tar xzmf -
{fault}
chmod -R a+rX .
touch ready staged
chown service ready staged
nohup runuser -u service -- erl +S 2:2 -noshell -noinput -pa . -pz /srv/app/ebin -eval 'durable_http:start().' -extra {i} {schema} </dev/null >startup.log 2>&1 &""",
        buf.getvalue(),
    )
    active[i] = directory
    pid = wait_for(lambda: ssh(i, f"cat {directory}/ready"), 10)
    assert pid.isdigit()
    print("started", i, v, pid, flush=True)


def stop(i, crashed=False):
    d = active[i]
    ssh(
        i,
        f"""set -eu
cd {d}
pid=$(cat ready)
case "$pid" in ''|*[!0-9]*) exit 1;; esac
if test "$(readlink /proc/$pid/cwd)" = "$PWD"; then
 grep -aq durable_http /proc/$pid/cmdline
 {"true" if crashed else 'kill -TERM "$pid"'}
fi
for n in $(seq 1 60); do
 test "$(readlink /proc/$pid/cwd)" = "$PWD" || exit 0
 sleep .1
done
exit 1""",
    )
    del active[i]


def batch(i, *commands):
    payload = shlex.quote(json.dumps(commands))
    return json.loads(ssh(i, f"python3 - {payload}", (HERE / "durable_probe.py").read_bytes()))


def done(i, k, expected="done"):
    def check():
        r = batch(i, ["status", k])[0]
        return r if r.get("phase") == expected else None

    r = wait_for(check)
    report["commands"].append(dict(key=k, **r))
    print(k, r, flush=True)
    return r


def audit():
    wait_for(lambda: sql("select count(*) from receipts") == "10")
    balances = sql("select depot,available,held,checkpoint,tail from recovered order by depot")
    assert (
        sql("""select count(*) from recovered r join streams s on s.id=r.depot where
        r.held<>0 or s.version<>r.checkpoint+r.tail or
        r.available<>100+(select coalesce(sum(delta),0) from events where depot=r.depot)""")
        == "0"
    )
    assert (
        sql("""select count(*) from commands c left join receipts r using(key)
      left join outbox o using(key) where r.outcome is distinct from c.phase
      or o.delivered is not true""")
        == "0"
    )
    assert sql("select count(*) from events where key=5") == "1"
    assert sql("select count(*) from events where key=7 and phase='refund'") == "1"
    assert sql("select count(distinct format) from events") == "2"
    assert sql("select count(*) from events where key=8 and format=2") == "1"
    assert sql("select count(*) from events where key=9 and format=1") == "1"
    assert (
        sql("select string_agg(available::text,',' order by depot) from recovered") == "57,106,98"
    ), balances
    check = f"""select count(*),sum(delta),count(distinct key) from {schema}.events"""
    summary = query(primary(), check)
    for i in IDS:
        wait_for(lambda: query(i, check) == summary)
    report.update(
        recovered=balances.splitlines(),
        replicas=3,
        events=summary,
        receipts=10,
        formats=sql(
            "select format,count(*) from events group by format order by format"
        ).splitlines(),
    )


def exercise():
    migrate(1)
    for i in IDS:
        start(i, 1, 5 if i == 1 else None)
    for i in IDS:
        assert batch(i, ["preview", 11]) == [{"approved": True, "stock": 89}]
    report["composite_peers"] = 3
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        results = list(pool.map(lambda i: batch(i, [1, 1, 0, 10])[0], IDS))
    assert all(r["phase"] in ("debit", "done") for r in results)
    assert done(2, 1)["result"] == 90
    assert batch(3, [1, 1, 0, 11]) == [{"phase": "conflict"}]
    for k in (2, 3, 4):
        batch(3, [k, 1, 0, 5])
        assert done(2, k)["worker"] == 1
    report["before"] = batch(2, ["stock", 1])[0]
    assert report["before"] == dict(available=75, held=0, snapshot=3, tail=1, owner=1)
    batch(2, [5, 1, 0, 5])
    d = active[1]
    report["staged"] = json.loads(wait_for(lambda: ssh(1, f"cat {d}/staged")))
    assert report["staged"] == dict(key=5, version=4, balance=70)
    stop(1, True)
    print("verified pre-commit crash", flush=True)
    assert done(3, 5)["worker"] == 2
    report["relocated"] = batch(2, ["stock", 1])[0]
    assert report["relocated"]["available"] == 70 and report["relocated"]["owner"] == 2
    assert batch(3, [5, 1, 0, 5]) == [{"phase": "done"}]
    batch(3, [6, 1, 2, 10])
    done(2, 6)
    batch(2, [7, 1, 2, 20])
    done(3, 7, "compensated")
    migrate(2)
    start(1, 2)
    assert batch(1, ["preview", 10]) == [{"approved": True, "stock": 90}]
    report["rejoined"] = batch(1, ["stock", 1])[0]
    assert report["rejoined"]["owner"] == 1 and report["rejoined"]["available"] == 60
    batch(2, [8, 1, 0, 3], [9, 2, 0, 4])
    assert done(3, 8)["worker"] == 1
    assert done(1, 9)["worker"] == 2
    for i in (2, 3):
        stop(i)
        start(i, 2)
        assert batch(i, ["preview", 10]) == [{"approved": True, "stock": 90}]
    batch(1, [10, 3, 0, 2])
    done(1, 10)
    report["final"] = batch(1, ["stock", 1], ["stock", 2], ["stock", 3])
    assert [r["available"] for r in report["final"]] == [57, 106, 98]
    audit()


def cold_recovery():
    assert sql("select count(*) from commands") == "10"
    assert (
        sql("select count(*) from nodes where seen>clock_timestamp()-interval '3 seconds'") == "0"
    )
    for i in IDS:
        start(i, 2, 11 if i == 3 else None)
    reads = [["stock", d] for d in IDS]
    restored = batch(3, *reads)
    assert [r["available"] for r in restored] == [57, 106, 98]
    report["cold_restore"] = restored
    assert batch(1, [5, 1, 0, 5]) == [{"phase": "done"}]
    # Replay an already consumed notification to verify durable inbox deduplication.
    sql("update outbox set delivered=false where key=5;")
    wait_for(lambda: sql("select delivered from outbox where key=5") == "t")
    assert sql("select count(*) from receipts where key=5") == "1"
    report["redelivery_receipts"] = 1
    batch(1, [11, 2, 3, 7])
    directory = active[3]
    staged = json.loads(wait_for(lambda: ssh(3, f"cat {directory}/staged")))
    assert staged == dict(key=11, version=1, balance=105)
    report["interrupted_credit"] = staged
    stop(3, True)
    assert done(2, 11)["worker"] == 1
    phases = sql("select phase,worker from events where key=11 order by phase").splitlines()
    assert phases == ["credit|1", "debit|2", "release|1"], phases
    report["transfer"] = phases
    assert batch(1, [11, 2, 3, 7]) == [{"phase": "done"}]
    start(3, 2)
    assert batch(2, ["preview", 10]) == [dict(approved=True, stock=90)]
    batch(2, [12, 1, 3, 20])
    assert done(3, 12, "compensated")["worker"] == 1
    assert sql("select count(*) from events where key=12 and phase='refund'") == "1"
    assert batch(3, [12, 1, 3, 20]) == [{"phase": "compensated"}]
    wait_for(lambda: sql("select count(*) from receipts") == "12")
    report["final"] = batch(2, *reads)
    assert [r["available"] for r in report["final"]] == [57, 99, 105]
    assert all(r["held"] == 0 for r in report["final"])
    audit_sql = f"""SET search_path TO {schema},pg_catalog;
    select json_build_object(
       'events',(select json_agg(e order by depot,seq) from events e),
       'commands',(select json_agg(json_build_array(key,phase,result,worker) order by key) from commands),
       'receipts',(select json_agg(r order by key) from receipts r),
       'snapshots',(select json_agg(s order by depot) from snapshots s),
       'pending',(select count(*) from outbox where not delivered));"""
    baseline = json.loads(query(primary(), audit_sql))
    for i in IDS:
        wait_for(lambda: json.loads(query(i, audit_sql)) == baseline)
    assert len(baseline["events"]) == 18 and baseline["pending"] == 0
    assert {r["key"]: r["outcome"] for r in baseline["receipts"]} == {
        c[0]: c[1] for c in baseline["commands"]
    }
    for d in IDS:
        events = [r for r in baseline["events"] if r["depot"] == d]
        assert [e["seq"] for e in events] == list(range(1, len(events) + 1))
        assert 100 + sum(e["delta"] for e in events) == report["final"][d - 1]["available"]
        assert sum(e["hold_delta"] for e in events) == 0
    report["replicas"] = 3
    report["audit"] = baseline


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Validation requires Python assertions")
    recovery = len(sys.argv) == 3 and sys.argv[1] == "recover"
    if recovery:
        schema = sys.argv[2]
        if not re.fullmatch("wh18_[a-f0-9]{12}", schema):
            raise SystemExit("Invalid run schema")
        assert json.loads((out / f"{schema}.json").read_text())["teardown"]
        report = {"schema": schema, "commands": []}
    elif len(sys.argv) != 1:
        raise SystemExit("Expected no arguments or recover RUN_SCHEMA")
    build()
    print(schema, flush=True)
    try:
        cold_recovery() if recovery else exercise()
    except Exception:
        for i, d in active.items():
            print(i, ssh(i, f"tail -c 350 {d}/startup.log"))
        raise
    finally:
        errors = []
        for i in list(active):
            try:
                stop(i)
            except Exception as e:
                errors.append(str(e))
        assert not errors, errors
        assert all(healthy(i) for i in IDS)
    report["teardown"] = True
    name = schema + ("_recovery" if recovery else "")
    (out / f"{name}.json").write_text(json.dumps(report, indent=2) + "\n")
    print("verified", schema, flush=True)
