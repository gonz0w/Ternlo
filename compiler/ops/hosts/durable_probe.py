"""Run inside one guest. Submit one batch to the private warehouse listener."""

import json
import socket
import ssl
import sys
from pathlib import Path

secrets = Path("/srv/run/secrets")
ctx = ssl.create_default_context(cafile=str(secrets / "server-ca.pem"))
ctx.set_alpn_protocols(["h2"])
token = (secrets / "writer.token").read_bytes().strip()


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
    socket.create_connection(("127.0.0.1", 19917), 5), server_hostname="127.0.0.1"
) as sock:
    assert sock.selected_alpn_protocol() == "h2"
    sock.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + frame(4, 0, 0))
    headers = b"\x83\x87\x01" + literal(b"127.0.0.1") + b"\x04" + literal(b"/orders")
    headers += (
        b"\x1f\x08" + literal(b"Bearer " + token) + b"\x0f\x10" + literal(b"application/x-ndjson")
    )
    sock.sendall(frame(1, 4, 1, headers))

    def response(final):
        data = b""
        while True:
            h = read(9)
            payload = read(int.from_bytes(h[:3], "big"))
            kind, flags = h[3:5]
            if kind == 4 and not flags:
                sock.sendall(frame(4, 1, 0))
            assert kind not in (3, 7), (kind, payload)
            if kind == 0:
                data += payload
            if kind in (0, 1) and flags & 1:
                assert final
                break
            if not final and b"\n" in data:
                break
        return [json.loads(s) for s in data.splitlines()]

    commands = json.loads(sys.argv[1])
    sock.sendall(
        frame(
            0,
            1,
            1,
            b"".join(json.dumps(c, separators=(",", ":")).encode() + b"\n" for c in commands),
        )
    )
    result = response(True)
    assert len(result) == len(commands), result
    print(json.dumps(result))
