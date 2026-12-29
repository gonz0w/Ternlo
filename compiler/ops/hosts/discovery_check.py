"""Build and check locally. --guests requires an authorized three-host window."""

import argparse
import io
import secrets
import subprocess
import tarfile
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from vm import BASE, HERE, IDS, ssh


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

    def run(i):
        # Each SSH command owns one directory and waits for its own bounded VM.
        command = f"""set -eu
umask 077
mkdir {directory}
trap 'rm -rf -- {directory}' EXIT
cd {directory}
tar xzf -
chown service:service . *.beam
export ERL_CRASH_DUMP=/dev/null
timeout -k 3 40 runuser -u service -- erl +S 1 -noshell -noinput -pa . \\
    -eval 'try discovery_probe:run({i}) of ok -> halt(0) catch _:_ -> halt(1) end.'
"""
        ssh(i, command, bundle, timeout=50)

    if not all(healthy(i) for i in IDS):
        raise RuntimeError("unhealthy before probe")
    try:
        with ThreadPoolExecutor(max_workers=3) as pool:
            servers = {i: pool.submit(run, i) for i in (2, 3)}
            end = time.monotonic() + 8
            for i, worker in servers.items():
                while ssh(i, f"test ! -f {directory}/ready || echo ready", timeout=4) != "ready":
                    if worker.done():
                        worker.result()
                        raise RuntimeError("early server exit")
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
    print("Three guests passed discovery, reconnect, replacement and replay. Clean and ready.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--guests", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        payload = build(Path(tmp) / "beam")
    if args.guests:
        guests(payload)
