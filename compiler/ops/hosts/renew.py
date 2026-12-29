"""Rolling renewal of the per-guest HTTPS identity used by the edge and Ternlo workers."""

import fcntl
import hashlib
import json
import shutil
import socket
import ssl
import subprocess as sp
import sys
import tempfile
import time
from pathlib import Path

from deploy import ctx
from failure import restored, wait_for
from provision import certificate, pack
from rotate import fingerprint, update
from vm import IDS, ROOT, ssh

# Install the already verified pair on both readers and the public gateway.
# Never send PEM contents in argv, logs, or the monitor output.
INSTALL = """set -eu
cd /srv/run/secrets
umask 077
cat server.pem server.key >/seed/edge.bundle.next
python3 - <<'PY'
import socket
def call(data):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(3)
        s.connect('/run/router/control')
        s.sendall(data)
        return s.makefile('rb').read()
bundle=open('/seed/edge.bundle.next','rb').read().strip()
if b'Transaction' not in call(b'set ssl cert /seed/edge.bundle <<\\n'+bundle+b'\\n\\n'):
    raise RuntimeError('certificate staging failed')
if b'Success' not in call(b'commit ssl cert /seed/edge.bundle\\n'):
    raise RuntimeError('certificate activation failed')
PY
mv /seed/edge.bundle.next /seed/edge.bundle
for dir in /srv/read0 /srv/read1 /seed/state; do
  cp server.pem server.key "$dir/secrets/"
done
for n in 0 1; do
  if [ "$n" = 0 ] || [ -f /run/extra-reader ]; then
    p=$(cat /run/read$n.pid)
    if grep -aq "/srv/read$n" "/proc/$p/cmdline"; then kill -TERM "$p"; fi
  fi
done"""


def edge(i):
    with ctx().wrap_socket(
        socket.create_connection(("127.0.0.1", 21000 + i), timeout=2), server_hostname=f"h{i}"
    ) as s:
        return hashlib.sha256(s.getpeercert(binary_form=True)).hexdigest()


def install(i, folder, expected):
    update(i, folder)
    ssh(i, INSTALL)
    wait_for(lambda: restored(i) and fingerprint(i) == expected and edge(i) == expected, 40)


def due(path, days):
    return (
        sp.run(
            ["openssl", "x509", "-checkend", str(days * 86400), "-noout", "-in", path],
            stdout=sp.DEVNULL,
            check=False,
        ).returncode
        != 0
    )


def renew(days):
    with (ROOT / "renew.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if due(ROOT / "server.pem", 31):
            raise RuntimeError("CA rotation required")
        for i in IDS:
            seed = ROOT / f"seed{i}"
            sec = seed / "state/secrets"
            if not due(sec / "server.pem", days):
                continue
            if not restored(i):
                raise RuntimeError("postponing renewal until recovery")
            old = edge(i)
            if old != fingerprint(i):
                raise RuntimeError("inconsistent identity")
            with tempfile.TemporaryDirectory(dir=ROOT) as temp:
                folder = Path(temp)
                pem, key = certificate(folder, "server", i)
                digest = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem.read_text())).hexdigest()
                try:
                    install(i, folder, digest)
                except Exception:
                    install(i, sec, old)
                    raise
                for path in [pem, key]:
                    shutil.copyfile(path, sec / path.name)
                (seed / "edge.bundle").write_bytes(pem.read_bytes() + key.read_bytes())
                pack(i)
                print(
                    json.dumps(dict(guest=i, renewed=int(time.time()), changed=old != digest)),
                    flush=True,
                )


if __name__ == "__main__":
    if sys.argv[1:] == ["watch"]:
        while not (ROOT / "renew.stop").exists():
            try:
                renew(7)
            except Exception as e:
                print("renewal alert", type(e).__name__, flush=True)
            for _ in range(2160):
                if (ROOT / "renew.stop").exists():
                    break
                time.sleep(10)
    else:
        renew(int(sys.argv[1]) if len(sys.argv) > 1 else 7)
