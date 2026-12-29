"""Build and check locally. --guests requires an authorized three-host window."""

import argparse
import io
import os
import secrets
import subprocess
import tarfile
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from pathlib import Path

from vm import BASE, HERE, IDS, ssh, ssh_argv


def build(out):
    audit = BASE.parent / "examples/durable/audit"
    subprocess.run(["bin/ternlo", "build", "--out", out, audit], cwd=BASE, check=True)
    subprocess.run(["bin/ternlo", "verify", audit, out], cwd=BASE, check=True)
    subprocess.run(["erlc", "-Werror", "-o", out, HERE / "discovery_probe.erl"], check=True)
    subprocess.run(
        ["erl", "+S", "1", "-noshell", "-pa", out, "-eval", "ok=discovery_probe:local(),halt()."],
        cwd=out,
        timeout=20,
        check=True,
    )
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:gz") as archive:
        for beam in sorted(out.glob("*.beam")):
            archive.add(beam, beam.name)
    return data.getvalue()


def guests(bundle):
    from deploy import healthy

    directory = "/dev/shm/ternlo-discovery-" + secrets.token_hex(12)

    def run(i, output=None):
        # Each SSH command owns one directory and waits for its own bounded VM.
        command = f"""set -eu
umask 077
mkdir {directory}
trap 'rm -rf -- {directory}' EXIT
cd {directory}
tar xzmf -
chown service:service . *.beam
export ERL_CRASH_DUMP=/dev/null
timeout -k 3 40 runuser -u service -- erl +S 1 -noshell -noinput -pa . \\
    -eval 'try discovery_probe:run({i}) of ok -> halt(0) catch _:_ -> halt(1) end.'
"""
        if output is None:
            ssh(i, command, bundle, timeout=50)
        else:
            subprocess.run(
                ssh_argv(i, command), input=bundle, stdout=output, timeout=50, check=True
            )

    if not all(healthy(i) for i in IDS):
        raise RuntimeError("unhealthy before probe")
    try:
        with ExitStack() as stack, ThreadPoolExecutor(max_workers=2) as pool:
            # Read a fixed marker from the same authenticated SSH session.
            # pread leaves the child's output offset untouched.
            outputs = {i: stack.enter_context(tempfile.TemporaryFile()) for i in (2, 3)}
            servers = {i: pool.submit(run, i, out) for i, out in outputs.items()}
            end = time.monotonic() + 8
            for i, worker in servers.items():
                while True:
                    done = worker.done()
                    if os.pread(outputs[i].fileno(), 6, 0) == b"READY\n":
                        break
                    if done:
                        worker.result()
                        raise RuntimeError("early listener exit")
                    if time.monotonic() >= end:
                        raise TimeoutError("listener startup")
                    time.sleep(0.1)
            run(1)
            for worker in servers.values():
                worker.result()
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
        payload = build(Path(tmp) / "beam")
    if args.guests:
        guests(payload)
        print("Three guests passed discovery, reconnect, replacement and replay. Clean and ready.")
