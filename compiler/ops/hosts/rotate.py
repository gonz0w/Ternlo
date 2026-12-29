"""Replace HTTPS leaf key pairs one member at a time. Keep the same deployment CA."""

import hashlib
import io
import shutil
import ssl
import tarfile
import tempfile

from bench import save
from failure import restored, wait_for
from provision import certificate, pack
from vm import IDS, ROOT, Path, ssh


def fingerprint(i):
    cmd = f"""python3 - <<'PY'
import socket,ssl,hashlib
c=ssl.create_default_context(cafile='/seed/server-ca.pem')
with c.wrap_socket(socket.create_connection(('127.0.0.1',{19553 + i}),timeout=2),server_hostname='h{i}') as s:
 print(hashlib.sha256(s.getpeercert(binary_form=True)).hexdigest())
PY"""
    return ssh(i, cmd)


def update(i, folder):
    # Private transfer over the pinned management connection. Avoid key data in argv.
    payload = io.BytesIO()
    with tarfile.open(fileobj=payload, mode="w") as tar:
        for name in ("server.key", "server.pem"):
            tar.add(folder / name, arcname=name)
    ssh(
        i,
        """set -e
cd /srv/run
touch withdraw.$(cat /seed/id)
sleep 1
rm -f enabled
sleep 1
tar -C secrets -xf -
chown service:service secrets/server.*
chmod 600 secrets/server.*
rm -f withdraw.$(cat /seed/id)
touch enabled""",
        payload.getvalue(),
    )


def rotate():
    assert restored(1)
    result = {}
    for i in IDS:
        current = ROOT / f"seed{i}/state/secrets"
        old = fingerprint(i)
        with tempfile.TemporaryDirectory(dir=ROOT) as tmp:
            new = Path(tmp)
            pem, key = certificate(new, "server", i)
            expected = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem.read_text())).hexdigest()
            assert expected != old
            try:
                update(i, new)
                wait_for(lambda: restored(i) and fingerprint(i) == expected, 30)
            except Exception:
                update(i, current)
                wait_for(lambda: restored(i) and fingerprint(i) == old, 30)
                raise
            for f in (pem, key):
                shutil.copyfile(f, current / f.name)
            pack(i)
            result[i] = dict(before=old, after=expected)
    save("rotation", result)


if __name__ == "__main__":
    rotate()
