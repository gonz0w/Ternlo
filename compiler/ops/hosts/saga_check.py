"""Run the warehouse saga in three fresh VMs. --guests requires a lab window."""

import argparse
import io
import json
import os
from pathlib import Path
import secrets
import shlex
import subprocess
import tarfile
import tempfile

from vm import BASE, HERE, IDS, ssh

# An independent oracle for committed rows, including rejected decisions.
ROWS = [
    [1, 1, 1, 2, 7, 1],
    [2, 2, 1, 3, 21, 1],
    [3, 3, 1, 2, 73, 1],
    [4, 1, 1, 2, 7, 2],
    [5, 2, 1, 3, 21, 2],
    [6, 2, 1, 3, 21, 3],
]


def build(out):
    source = BASE.parent / "examples/durable/saga"
    subprocess.run(["bin/ternlo", "build", "--out", out, source], cwd=BASE, check=True)
    subprocess.run(["bin/ternlo", "verify", source, out], cwd=BASE, check=True)
    subprocess.run(["erlc", "-Werror", "-o", out, HERE / "saga_probe.erl"], check=True)


def run_stage(i, out, directory):
    args = f"+S 1 -noshell -noinput -pa . -eval 'ok=saga_probe:run({i}),halt().'"
    if directory is None:
        return subprocess.check_output(
            ["erl", *shlex.split(args)],
            cwd=out,
            timeout=15,
        )

    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:gz") as archive:
        for path in [*sorted(out.glob("*.beam")), out / "journal.json"]:
            archive.add(path, path.name)
    cmd = f"""set -eu
umask 077
mkdir {directory}
trap 'rm -rf -- {directory}' EXIT
cd {directory}
tar xzmf -
chown service:service . *.beam journal.json
export ERL_CRASH_DUMP=/dev/null
timeout -k 2 14 runuser -u service -- erl {args}
"""
    return ssh(i, cmd, data.getvalue(), timeout=20)


def exercise(out, directory=None):
    journal = out / "journal.json"
    journal.write_text("[0,[]]")
    for i, head in enumerate((3, 5, 6), 1):
        committed = json.loads(run_stage(i, out, directory))
        if committed != [head, ROWS[:head]]:
            raise RuntimeError(f"unexpected journal at stage {i}")
        # Only the validated prefix is available to the next process.
        with (out / "handoff").open("w") as stream:
            json.dump(committed, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(out / "handoff", journal)
        print(f"Stage {i} passed at committed position {head}")


def guests(out):
    from deploy import healthy

    directory = "/dev/shm/ternlo-saga-" + secrets.token_hex(12)
    if not all(healthy(i) for i in IDS):
        raise RuntimeError("unhealthy before probe")
    try:
        exercise(out, directory)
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--guests", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        output = Path(tmp) / "beam"
        build(output)
        if args.guests:
            guests(output)
        else:
            exercise(output)
        print("Recovered six decisions. Stock 93 + 107 + 100, no outstanding holds.")
