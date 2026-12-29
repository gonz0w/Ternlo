"""Correctness locally, or one explicitly authorized three-guest measurement."""

import argparse
from collections import defaultdict
from contextlib import contextmanager
import io
import json
from pathlib import Path
import secrets
import shlex
import signal
from statistics import median
import subprocess
import sys
import tarfile
import tempfile
import time

from vm import BASE, HERE, IDS, ssh

BENCH = HERE.parent / "warehouse"
sys.path.insert(0, str(BENCH))
from journal import SQL, audit, journal, local_database


def build(out):
    source = SQL.parent
    for args in (["build", "--out", out, source], ["verify", source, out]):
        subprocess.run(["bin/ternlo", *args], cwd=BASE, check=True, timeout=45)
    subprocess.run(["erlc", "-Werror", "-o", out, HERE / "warehouse_store.erl",
                    *sorted(BENCH.glob("*.erl"))], check=True, timeout=20)
    subprocess.run(["elixirc", "--warnings-as-errors", "-o", out, BENCH / "warehouse_elixir.ex"],
                   check=True, timeout=20)


def command(expr):
    return ["erl", "+S", "1:1", "-noshell", "-noinput", "-eval", expr + ",halt()."]


def local(out, i, expr, fault):
    with tempfile.TemporaryDirectory(dir=out) as cwd:
        args = command(expr)
        proc = subprocess.run([args[0], "-pa", out, *args[1:]], cwd=cwd,
                              stdout=subprocess.PIPE, text=True, timeout=20)
        if proc.returncode != (137 if fault else 0):
            raise RuntimeError(f"warehouse stage failed on {i}: {proc.stdout[:300]}")
        return (Path(cwd) / "staged").read_text() if fault else proc.stdout


def bundle(out):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as archive:
        for path in sorted(out.glob("*.beam")):
            archive.add(path, path.name)
    return buf.getvalue()


def admit(deadline):
    # Allow for a final stage (38s), DROP and verification (60s),
    # scratch and readiness checks (30s), and external release.
    if deadline - time.monotonic() < 180:
        raise TimeoutError("campaign cleanup reserve")


def expired(signum, frame):
    raise TimeoutError("campaign deadline")


@contextmanager
def guests(out, deadline=float("inf")):
    from deploy import healthy, primary, query

    data = bundle(out)
    directory = "/dev/shm/ternlo-recovery-" + secrets.token_hex(12)
    if not all(healthy(i) for i in IDS):
        raise RuntimeError("unhealthy service before start")
    admit(deadline)
    owner = primary()

    def stage(i, expr, fault):
        admit(deadline)
        check = 'test "$rc" = 137 && test -s staged || exit 1; cat staged' if fault else 'exit "$rc"'
        cmd = f"""set -eu
umask 077
mkdir {directory}
trap 'rm -rf -- {directory}' EXIT
cd {directory}
tar xzmf -
chown service:service . *.beam
export ERL_CRASH_DUMP=/dev/null
rc=0
timeout -k 2 30 runuser -u service -- {shlex.join(command(expr))} || rc=$?
{check}
"""
        return ssh(i, cmd, data, timeout=38)

    try:
        yield stage, lambda sql: query(owner, sql), "/srv/run/.s.PGSQL.55439"
    finally:
        failures = []
        for i in IDS:
            try:
                ssh(i, f"test ! -e {directory}", timeout=4)
            except (OSError, subprocess.SubprocessError):
                failures.append(f"scratch {i}")
            if not healthy(i):
                failures.append(f"readiness {i}")
        if failures:
            raise RuntimeError("postflight failed for " + ", ".join(failures))


def exercise(stage, query, socket, corruption_check=False, receipt=None, deadline=float("inf")):
    timings = {}
    with journal(query, receipt, lambda: admit(deadline)) as (schema, sql):
        def run(i, name, expected=None):
            expr = f'warehouse_probe:run({i},{name},"{schema}","{socket}")'
            response = stage(i, "ok=" + expr, expected is not None)
            if expected is not None and json.loads(response) != expected:
                raise ValueError("missing expected precommit evidence")

        run(1, "reserve", {"key": 5, "version": 4, "balance": 90})
        start = time.monotonic_ns()
        run(2, "takeover")
        timings["reservation_ms"] = (time.monotonic_ns() - start) / 1e6
        sql((SQL / "002.sql").read_text())
        run(2, "transfer", {"key": 6, "version": 0, "balance": 107})
        start = time.monotonic_ns()
        run(3, "complete")
        timings["credit_ms"] = (time.monotonic_ns() - start) / 1e6
        run(3, "refund")
        result = {"takeover": timings, "audit": audit(sql)}
        if corruption_check:
            # Disposable local cluster only. Poison the tail after the final audit.
            sql("UPDATE events SET phase='unknown' WHERE depot=3 AND seq=1")
            run(3, "corrupt")
            if sql("SELECT phase FROM commands WHERE key=9") != "debit":
                raise ValueError("corrupt tail advanced a command")
        return result


def summarize(samples):
    groups = defaultdict(list)
    widths = {"decision": 32768, "cold": 128, "snapshot": 16384}
    for name, case, elapsed, width in samples:
        if width != widths[case] or not isinstance(elapsed, int) or elapsed <= 0:
            raise ValueError("invalid measurement")
        groups[name, case].append(elapsed / width)
    expected = {(name, case) for name in ("ternlo", "elixir", "erlang") for case in widths}
    if set(groups) != expected or any(len(values) != 30 for values in groups.values()):
        raise ValueError("incomplete measurement")
    return {name + "_" + case: [median(values), sorted(values)[28]]
            for (name, case), values in sorted(groups.items())}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--guests", type=Path, metavar="NEW_REPORT")
    args = parser.parse_args()
    if args.guests is not None:
        deadline = time.monotonic() + 550
        signal.signal(signal.SIGALRM, expired)
        signal.alarm(550)
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "beam"
        build(out)
        if args.guests is None:
            local(out, 1, "ok=recovery_bench:run(1,check)", False)
            with local_database() as (query, socket):
                result = exercise(lambda *a: local(out, *a), query, socket, corruption_check=True)
                print("Local rollback and recovery passed", result["audit"])
            return
        if args.guests.exists():
            raise FileExistsError("choose a new report")
        admit(deadline)
        with guests(out, deadline) as (stage, query, socket):
            report = {"guests": []}
            for i in IDS:
                data = json.loads(stage(i, f"recovery_bench:run({i},measure)", False))
                data["ns_per_op_median_p95"] = summarize(data["samples"])
                report["guests"].append(data)
            receipt = args.guests.with_name(args.guests.name + ".schema")
            report.update(exercise(stage, query, socket, receipt=receipt, deadline=deadline))
        with args.guests.open("x") as fp:
            json.dump(report, fp, separators=(",", ":"))
            fp.write("\n")
        print("Three guests and schema cleanup verified", report["audit"])


if __name__ == "__main__":
    main()
