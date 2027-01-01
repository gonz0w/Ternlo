"""Untimed local verification by default. Guest timing requires explicit approval."""
import argparse
import json
from pathlib import Path
import secrets
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time

import score

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "hosts"))
from vm import BASE, IDS, ssh
from deploy import healthy
from warehouse_check import BENCH, SQL, admit, bundle, command, expired, local


def build(tmp, *, holdout=False):
    source = tmp / "src"
    out = tmp / "beam"
    shutil.copytree(SQL.parent, source)
    shutil.copy(HERE / "counter.ternlo", source)
    if holdout:
        shutil.copy(HERE / "sensor.ternlo", source)
    for args in (["build", "--out", out, source], ["verify", source, out]):
        subprocess.run(["bin/ternlo", *args], cwd=BASE, check=True, timeout=45)
    subprocess.run(["erlc", "-Werror", "-o", out, BENCH / "recovery_bench.erl",
                    BENCH / "warehouse_erlang.erl", HERE / "boundary.erl",
                    HERE / "score_driver.erl"], check=True, timeout=20)
    subprocess.run(["elixirc", "--warnings-as-errors", "-pa", out, "-o", out,
                    BENCH / "warehouse_elixir.ex", HERE / "boundary.ex"], check=True, timeout=20)
    if holdout:
        subprocess.run(["erlc", "-Werror", "-o", out, HERE / "sensor.erl",
                        HERE / "sensor_service.erl", HERE / "holdout_inputs.erl",
                        HERE / "holdout_driver.erl"], check=True, timeout=20)
        subprocess.run(["elixirc", "--warnings-as-errors", "-o", out,
                        HERE / "sensor.ex"], check=True, timeout=20)
        local(out, 1, "ok=holdout_driver:run(1,0,check)", False)
    local(out, 1, "ok=score_driver:run(1,0,check)", False)
    return out


def schedule(builds, *, start_index=None):
    names = list(builds)
    for run in range(5):
        for shift in range(len(IDS)):
            guest = IDS[(shift + run) % len(IDS)]
            # Vary the first build even when the first guest rotates too.
            first = (start_index(guest, run) if start_index else shift + 2 * run) % len(names)
            for name in names[first:] + names[:first]:
                yield run, guest, builds[name], name


def collect(data, target, deadline):
    compare({"single": data}, target, deadline)


def compare(builds, target, deadline, *, suite=score, experiment=None,
            start_index=None):
    score.require(bool(builds), "empty campaign")
    directory = "/dev/shm/ternlo-score-" + secrets.token_hex(12)
    reports = {name: {"sessions": []} for name in builds}
    version = None
    with target.open("x") as fp:
        if not all(healthy(i) for i in IDS):
            raise RuntimeError("unhealthy guest before start")
        try:
            for run, guest, data, name in schedule(builds, start_index=start_index):
                admit(deadline)
                driver = "score_driver" if suite is score else "holdout_driver"
                expr = (experiment.expression(name, guest, run) if experiment
                        else f"{driver}:run({guest},{run},measure)")
                args = command(expr)
                cmd = f"""set -eu
umask 077
mkdir {directory}
trap 'rm -rf -- {directory}' EXIT
cd {directory}
tar xzmf -
chown service:service . *.beam
export ERL_CRASH_DUMP=/dev/null
timeout -k 2 30 runuser -u service -- {shlex.join(args)}
"""
                report = json.loads(ssh(guest, cmd, data, timeout=38))
                if experiment:
                    report = experiment.unpack(name, report, guest, run)
                else:
                    score.require(report["guest"] == guest and report["run"] == run, "identity")
                    suite.summarize(report, guest, run, suite.WIDTHS)
                if version is None:
                    version = report["erts"]
                score.require(report["erts"] == version, "mixed ERTS")
                reports[name]["sessions"].append(report)
                print(f"{name} session {run + 1} guest {guest} complete", flush=True)
        finally:
            failures = []
            for i in IDS:
                try:
                    ssh(i, f"test ! -e {directory}", timeout=4)
                except (OSError, subprocess.SubprocessError):
                    failures.append(f"scratch {i}")
                if not healthy(i):
                    failures.append(f"health {i}")
            if failures:
                raise RuntimeError("postflight failed " + ", ".join(failures))
        if experiment:
            experiment.verify(reports)
        else:
            for data in reports.values():
                suite.sessions(data)
        raw = reports["single"] if list(reports) == ["single"] else reports
        json.dump(raw, fp, separators=(",", ":"))
        fp.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--guests", type=Path)
    mode.add_argument("--profile", type=Path)
    args = parser.parse_args()
    if args.guests:
        deadline = time.monotonic() + 550
        signal.signal(signal.SIGALRM, expired)
        signal.alarm(550)
    with tempfile.TemporaryDirectory() as tmp:
        out = build(Path(tmp))
        if args.guests:
            collect(bundle(out), args.guests, deadline)
        elif args.profile:
            results = json.loads(local(out, 1, "score_driver:run(1,0,profile)", False))
            with args.profile.open("x") as fp:
                json.dump(results, fp, indent=2)
                fp.write("\n")
        else:
            print("All scorecard oracles passed")


if __name__ == "__main__":
    main()
