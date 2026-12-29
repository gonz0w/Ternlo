"""Local development launcher. Run from compiler/."""
import json
from pathlib import Path
import ssl
import subprocess
import sys
import time
import urllib.request

state = Path("_build/m7").resolve()
pidfile = state / "service.pid"
log = state / "live.log"
port = "18443"


def ready():
    context = ssl.create_default_context(cafile=str(state / "ca.pem"))
    with urllib.request.urlopen("https://127.0.0.1:" + port + "/ready",
                                context=context, timeout=4) as response:
        return json.load(response)["ready"]


def start(release):
    subprocess.run(["mix", "ternlo.release", "--verify", "../examples/service", release], check=True)
    with log.open("ab") as out:
        offset = out.tell()
        child = subprocess.Popen([Path(release).resolve() / "bin/service", "serve", state, port],
                                 stdin=subprocess.DEVNULL, stdout=out, stderr=out,
                                 start_new_session=True)
    for _ in range(100):
        if child.poll() is not None:
            raise SystemExit("Startup failed. Check _build/m7/live.log")
        if b'"ready"' in log.read_bytes()[offset:] and ready():
            pidfile.write_text(str(child.pid))
            print("Ready on https://127.0.0.1:" + port)
            return
        time.sleep(.05)
    (state / f"drain.{child.pid}").touch()
    raise SystemExit("Startup timed out")


def stop():
    pid = int(pidfile.read_text())
    request = state / f"drain.{pid}"
    request.touch()
    for _ in range(180):
        if not request.exists():
            pidfile.unlink()
            print("Drained")
            return
        time.sleep(.05)
    raise SystemExit("No drain acknowledgement. Check _build/m7/live.log")


if sys.argv[1:] == ["stop"]:
    stop()
elif sys.argv[1:2] == ["start"] and len(sys.argv) == 3:
    start(sys.argv[2])
else:
    raise SystemExit("Use control.py start RELEASE or control.py stop")
