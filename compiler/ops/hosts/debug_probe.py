"""Exercise DAP against the package without a graphical editor."""

from pathlib import Path
import subprocess
import json

root = Path("../examples/mature").resolve()
path = root / "packages/sensor_validation/src/validation.ternlo"
line = next(i for i, s in enumerate(path.read_text().splitlines(), 1) if "fn reading(" in s)
commands = [
    ("initialize", {}),
    ("launch", {}),
    ("setBreakpoints", dict(source=dict(path=str(path)), breakpoints=[dict(line=line)])),
    ("configurationDone", {}),
    ("threads", {}),
    ("stackTrace", {}),
    ("scopes", {}),
    ("variables", {}),
    ("next", {}),
    ("next", {}),
    ("variables", {}),
] + [("continue", {})] * 20
data = b""
for seq, (cmd, args) in enumerate(commands, 1):
    msg = json.dumps(dict(type="request", seq=seq, command=cmd, arguments=args)).encode()
    data += f"Content-Length: {len(msg)}\r\n\r\n".encode() + msg
out = subprocess.check_output(["bin/ternlo", "debug", str(root)], input=data, timeout=45)
messages = []
while out:
    header, out = out.split(b"\r\n\r\n", 1)
    n = int(header.split(b": ")[1])
    messages.append(json.loads(out[:n]))
    out = out[n:]
assert any(
    m.get("command") == "variables" and [v["name"] for v in m["body"]["variables"]] == ["sequence"]
    for m in messages
), messages[:9]
assert any(m.get("event") == "exited" and m["body"]["exitCode"] == 0 for m in messages), messages[
    -3:
]
assert any(
    m.get("command") == "variables"
    and any(v["name"] == "size" and v["value"] == "2" for v in m["body"]["variables"])
    for m in messages
), messages[:16]
print("DAP passed", sum(m.get("event") == "stopped" for m in messages), "stops")
