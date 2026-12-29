"""Run inside one guest. Minimal HTTP/2 client for two read streams over one TLS session."""

import json
import socket
import ssl
import sys
from pathlib import Path

secrets = Path("/srv/run/secrets")
ctx = ssl.create_default_context(cafile=str(secrets / "server-ca.pem"))
ctx.set_alpn_protocols(["h2"])
token = (secrets / "reader.token").read_bytes().strip()


def frame(kind, flags, stream, data=b""):
    return len(data).to_bytes(3, "big") + bytes([kind, flags]) + stream.to_bytes(4, "big") + data


def literal(data):
    assert len(data) < 127
    return bytes([len(data)]) + data


def read(n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return data


with ctx.wrap_socket(
    socket.create_connection(("127.0.0.1", int(sys.argv[1])), 3), server_hostname="127.0.0.1"
) as sock:
    assert sock.selected_alpn_protocol() == "h2"
    sock.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + frame(4, 0, 0))
    data = {1: b"", 3: b""}
    for stream, path in [(1, b"summary"), (3, b"readings")]:
        headers = b"\x82\x87\x01" + literal(b"127.0.0.1") + b"\x04" + literal(b"/sensors/7/" + path)
        headers += b"\x1f\x08" + literal(b"Bearer " + token)
        if stream == 3:
            headers += b"\x0f\x04" + literal(b"application/x-ndjson")
        sock.sendall(frame(1, 5, stream, headers))
    done = set()
    while len(done) < 2:
        h = read(9)
        kind, flags = h[3:5]
        stream = int.from_bytes(h[5:], "big")
        payload = read(int.from_bytes(h[:3], "big"))
        if kind == 4 and not flags:
            sock.sendall(frame(4, 1, 0))
        if kind in (3, 7):
            raise RuntimeError("stream rejected")
        if kind == 0:
            data[stream] += payload
        if kind in (0, 1) and flags & 1:
            done.add(stream)
    rows = [json.loads(line) for line in data[3].splitlines()]
    assert rows and all(r["sensor"] == 7 and r["alert"] == (r["tenths"] >= 300) for r in rows)
    summary = json.loads(data[1])
    alerts = sum(r["alert"] for r in rows[:16])
    assert summary == dict(alerts=alerts, normal=len(rows[:16]) - alerts), summary
    print(json.dumps(dict(protocol="h2", rows=len(rows), summary=summary)))
