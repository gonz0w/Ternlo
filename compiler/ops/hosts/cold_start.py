"""Explicit recovery after a clean three-node shutdown. Never run on boot."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import time

NODES = (1, 2, 3)


class Refused(RuntimeError):
    pass


def require(condition):
    if not condition:
        raise Refused("cold-start gate failed; retain the fence and inspect all members")


def validate(writer, rows, paused=True):
    require(type(writer) is int and writer in NODES and len(rows) == 3)
    first = rows[0]
    members = sorted(row["member"] for row in rows)
    require(len(set(members)) == 3 and min(members) > 0 and first["cluster"] > 0)
    require(len({row["boot"] for row in rows}) == 3)
    for n, row in enumerate(rows, 1):
        require(row["node"] == n and row["boot"] and row["members"] == members)
        require(row["standby"] is (n != writer))
        require(row["paused"] is paused and row["fenced"] is True and row["pending"] is False)
        for key in ("system", "timeline", "cluster"):
            require(row[key] == first[key] and int(row[key]) > 0)


def clean_record(writer, rows):
    validate(writer, rows)
    for row in rows:
        require(row["controller"] == "stopped" and row["clean"] and row["stopped"])
        require(re.fullmatch("[a-f0-9]{64}", row["options"]))
        require(re.fullmatch("[0-9A-F]+/[0-9A-F]+", row["checkpoint"]))
        require(row["checkpoint"] == rows[0]["checkpoint"])
        require(row["leader"] in ("", f"h{writer}"))


def capture(writer, call):
    rows = [call(n, "inspect") for n in NODES]
    clean_record(writer, rows)
    return dict(writer=writer, rows=rows)


def recover(record, call, wait=45):
    writer, old = record["writer"], record["rows"]
    clean_record(writer, old)
    boots = set(row["boot"] for row in old)
    current = {}
    started = set()
    order = [writer] + [n for n in NODES if n != writer]
    for target in order + ["resume", "confirm"]:
        deadline = time.monotonic() + wait
        while True:
            rows = [call(n, "inspect") for n in NODES]
            validate(writer, rows, paused=target != "confirm")
            ready = True
            for n, (row, before) in enumerate(zip(rows, old), 1):
                require(row["controller"] == "running" and row["boot"] not in boots)
                require(row["boot"] == current.setdefault(n, row["boot"]))
                for key in ("cluster", "member", "system", "timeline"):
                    require(row[key] == before[key])
                require(row["leader"] in ("", f"h{writer}") if started else row["leader"] == "")
                if n in started:
                    require(row["stopped"] is False)
                    ready &= row["patroni"] == "running"
                else:
                    require(row["stopped"] and row["clean"] and row["patroni"] == "stopped")
                    for key in ("checkpoint", "options"):
                        require(row[key] == before[key])
                if started:
                    ready &= row["leader"] == f"h{writer}"
            if ready and (target in NODES or rows[writer - 1]["streaming"] is True):
                break
            require(time.monotonic() < deadline)
            time.sleep(1)
        if target == "confirm":
            return
        if target == "resume":
            require(call(writer, "resume", rows[writer - 1]) is True)
        else:
            require(call(target, "start", rows[target - 1]) is True)
            started.add(target)


# The same fixed guest operations run over the pinned operator channel or
# inside a disconnected serial harness. No cluster data becomes a command.
DATA = Path("/data/pg")
PG = ("runuser", "-u", "postgres", "--")


def run(*cmd):
    return subprocess.run(cmd, check=True, text=True, timeout=55, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env=dict(os.environ, LC_ALL="C", ETCDCTL_API="3")).stdout.strip()


def dcs(key):
    return run("etcdctl", "get", "/service/ternlo/" + key, "--print-value-only")


def query(sql):
    return run(*PG, "psql", "-XAtq", "-v", "ON_ERROR_STOP=1", "-c", sql)


def inspect():
    n = int(Path("/seed/id").read_text())
    run("etcdctl", "endpoint", "health")
    hdr = json.loads(run("etcdctl", "endpoint", "status", "-w", "json"))[0]["Status"]["header"]
    members = json.loads(run("etcdctl", "member", "list", "-w", "json"))["members"]
    config = json.loads(dcs("config"))
    member = json.loads(dcs(f"members/h{n}") or "{}")
    controller = run("python3", "/seed/maintenance.py", "status")
    state = dict(line.split(":", 1) for line in
                 run(*PG, "pg_controldata", DATA).splitlines() if ":" in line)
    system = state["Database system identifier"].strip()
    require(system == dcs("initialize") and config.get("synchronous_mode_strict") is True
            and config.get("synchronous_mode") is True)
    require(not (DATA / "recovery.signal").exists())
    stopped = not (DATA / "postmaster.pid").exists()
    standby = (DATA / "standby.signal").exists()
    streaming = False
    if not stopped:
        require(query("SELECT pg_is_in_recovery()") == ("t" if standby else "f"))
        if not standby:
            streaming = query("""
                SELECT count(*)=2 AND count(*) FILTER (WHERE sync_state='sync')=1
                  AND bool_and(state='streaming' AND replay_lsn IS NOT NULL
                               AND replay_lsn >= pg_current_wal_flush_lsn())
                  AND array_agg(application_name ORDER BY application_name) =
                      ARRAY(SELECT 'h'||i FROM generate_series(1,3) i WHERE i<>%d)
                FROM pg_stat_replication""" % n) == "t"
    pause = config.get("pause", False)
    if controller != "stopped":
        require(member.get("pause", False) is pause)
    return dict(node=n, boot=Path("/proc/sys/kernel/random/boot_id").read_text().strip(),
                cluster=hdr["cluster_id"], member=hdr["member_id"],
                members=sorted(m["ID"] for m in members), system=system,
                timeline=state["Latest checkpoint's TimeLineID"].strip(),
                checkpoint=state["Latest checkpoint location"].strip(), standby=standby,
                options=hashlib.sha256((DATA / "postmaster.opts").read_bytes()).hexdigest(),
                stopped=stopped, paused=pause,
                fenced=not Path("/srv/run/enabled").exists(), leader=dcs("leader"),
                clean=state["Database cluster state"].strip() ==
                ("shut down in recovery" if standby else "shut down"),
                pending=bool(dcs("failover") or member.get("scheduled_restart")),
                controller=controller, patroni=member.get("state"), streaming=streaming)


def options(raw, digest):
    require(hashlib.sha256(raw).hexdigest() == digest)
    args = shlex.split(raw.decode())
    require(args and Path(args[0]).name == "postgres")
    args = args[1:]
    if args[:2] == ["-D", str(DATA)]:
        args = args[2:]
    require(all(not arg.startswith(("-D", "--data-directory", "--data_directory"))
                for arg in args))
    require(run(*PG, "postgres", "-D", DATA, *args, "-C", "data_directory") == str(DATA))
    return shlex.join(args)


def guest(action, expected=None):
    if action == "inspect":
        return inspect()
    require(expected is not None and inspect() == expected)
    if action == "start":
        # Reuse Patroni's command-line settings (including replication limits).
        # Use start only. Never stop an unexpected running postmaster.
        opts = options((DATA / "postmaster.opts").read_bytes(), expected["options"])
        require(not (DATA / "postmaster.pid").exists() and
                not (DATA / "recovery.signal").exists() and
                (DATA / "standby.signal").exists() is expected["standby"])
        run(*PG, "pg_ctl", "-D", DATA, "-l", "/data/cold-start.log",
            "-o", opts, "-w", "-t", "45", "start")
    elif action == "resume":
        run("patronictl", "-c", "/seed/pg/patroni.json", "resume", "ternlo", "--wait")
    else:
        raise Refused("unknown action")
    return True


def remote(n, action, expected=None):
    from vm import ssh
    require(n in NODES and action in ("inspect", "start", "resume"))
    cmd = "export PATH=/usr/lib/postgresql/17/bin:$PATH; python3 -B - guest " + action
    cmd += " " + shlex.quote(json.dumps(expected))
    return json.loads(ssh(n, cmd, Path(__file__).read_bytes(), timeout=65))


if __name__ == "__main__":
    import sys
    if sys.argv[1:2] == ["guest"] and not sys.stdin.isatty() and __file__ == "<stdin>":
        print(json.dumps(guest(sys.argv[2], json.loads(sys.argv[3]))))
    else:
        parser = argparse.ArgumentParser(description=__doc__)
        sub = parser.add_subparsers(required=True, dest="action")
        save = sub.add_parser("record")
        save.add_argument("writer", type=int, choices=NODES)
        save.add_argument("file", type=Path)
        start = sub.add_parser("recover")
        start.add_argument("file", type=Path)
        args = parser.parse_args()
        if args.action == "record":
            receipt = capture(args.writer, remote)
            with args.file.open("x") as out:
                json.dump(receipt, out)
        else:
            recover(json.loads(args.file.read_text()), remote)
