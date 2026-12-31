"""PID 1. Restart failed daemons with backoff and start the application only when enabled."""

import os
import subprocess
import time
from pathlib import Path

import maintenance


def command(name):
    if name == "etcd":
        return [
            "etcd",
            "--name",
            f"h{i}",
            "--data-dir",
            "/var/lib/etcd14",
            "--listen-client-urls",
            "http://127.0.0.1:2379",
            "--advertise-client-urls",
            "http://127.0.0.1:2379",
            "--listen-peer-urls",
            f"https://{ip}:2380",
            "--initial-advertise-peer-urls",
            f"https://{ip}:2380",
            "--initial-cluster",
            peers,
            "--peer-client-cert-auth",
            "--peer-cert-file",
            "/seed/raft.pem",
            "--peer-key-file",
            "/seed/raft.key",
            "--peer-trusted-ca-file",
            "/seed/raft-ca.pem",
        ]
    if name == "capacity":
        return ["python3", "/seed/capacity.py"]
    if name.startswith("read"):
        return [
            "erl",
            "+S",
            "2:2",
            "-noshell",
            "-noinput",
            "-pa",
            "/srv/app/ebin",
            "-eval",
            "ternlo_web:start().",
            "-extra",
            "deploy",
            "/srv/" + name,
            str(19800 + int(name[-1])),
        ]
    if name == "discover":
        return ["python3", "/seed/discover.py"]
    if name == "patroni":
        return ["patroni", "/seed/pg/patroni.json"]
    if name == "router":
        return ["haproxy", "-db", "-f", "/seed/router.cfg"]
    return [
        "erl",
        "+S",
        "3:3",
        "-noshell",
        "-noinput",
        "-pa",
        "/srv/app/ebin",
        "-eval",
        "ternlo_mesh:start().",
        "-extra",
        "deploy",
        "/srv/run",
        str(19553 + i),
    ]


def supervise(running, after, services, now):
    for name in services:
        if name == "read1" and not Path("/run/extra-reader").exists():
            if name in running:
                running[name][0].terminate()
            continue
        if name == "api" and not Path("/srv/run/enabled").exists():
            if name in running:
                running[name][0].terminate()
            continue
        if name not in running and now >= after.get(name, 0):
            user = {
                "read0": "service",
                "read1": "service",
                "patroni": "postgres",
                "api": "service",
                "etcd": "etcd",
            }.get(name, "root")
            if name == "etcd":
                import pwd

                Path("/var/lib/etcd14").mkdir(exist_ok=True)
                for f in ["/var/lib/etcd14", "raft.pem", "raft.key", "raft-ca.pem"]:
                    os.chown(f, pwd.getpwnam(user).pw_uid, -1)
            with open("/var/log/" + name + ".log", "ab") as log:
                p = subprocess.Popen(
                    command(name),
                    user=user,
                    group=user,
                    extra_groups=[],
                    env=dict(os.environ, HOME="/tmp", ERL_CRASH_DUMP="/dev/null"),
                    stdout=log,
                    stderr=log,
                    stdin=subprocess.DEVNULL,
                )
            running[name] = (p, now)
            Path("/run/" + name + ".pid").write_text(str(p.pid))


def reap(running, after, delay, now):
    while True:
        try:
            pid, ret = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            break
        if not pid:
            break
        for p, _ in running.values():
            if pid == p.pid:
                p.returncode = os.waitstatus_to_exitcode(ret)
    # A maintenance preflight poll can consume the exit before waitpid.
    for name, (p, born) in list(running.items()):
        if p.returncode is not None:
            del running[name]
            delay[name] = 0.3 if now - born > 10 else min(8, delay.get(name, 0.2) * 2)
            after[name] = now + delay[name]


def cycle(control, running, after, services, now):
    if not control.held:
        supervise(running, after, services, now)


def main():
    global i, ip, peers
    i = int(Path("id").read_text())
    ip = f"10.14.0.{i}"
    peers = ",".join(f"h{n}=https://10.14.0.{n}:2380" for n in (1, 2, 3))
    running = {}
    after = {}
    delay = {}
    last_trim = 0
    services = ["etcd", "patroni", "router", "discover", "api"]
    if Path("edge.bundle").exists():
        services.extend(["read0", "read1", "capacity"])
    server = maintenance.listener()
    control = maintenance.Maintenance(maintenance.Guest(running))
    while True:
        now = time.monotonic()
        if now - last_trim > 60:
            last_trim = now
            for name in running:
                log = Path("/var/log") / (name + ".log")
                if log.exists() and log.stat().st_size > 128 * 1024 * 1024:
                    with log.open("r+b") as f:
                        f.truncate(0)
        reap(running, after, delay, now)
        maintenance.poll(server, control)
        cycle(control, running, after, services, now)
        time.sleep(0.15)


if __name__ == "__main__":
    main()
