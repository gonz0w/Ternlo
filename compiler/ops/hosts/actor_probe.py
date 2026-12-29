"""Guest-local test. Enter through a known writer VM and verify its remote actor trace."""

import http.client
import json
import secrets
import ssl
import sys
from pathlib import Path

host, sensor, sequence = map(int, sys.argv[1:])
root = Path("/srv/run/secrets")
ctx = ssl.create_default_context(cafile=str(root / "server-ca.pem"))
token = (root / "writer.token").read_text().strip()
results = []
for offset in [0, 0, 1]:
    client = http.client.HTTPSConnection("127.0.0.1", 19553 + host, context=ctx, timeout=5)
    trace = secrets.token_hex(16)
    body = dict(sequence=sequence, tenths=sequence % 500 + offset)
    headers = {
        "Authorization": "Bearer " + token,
        "Content-Type": "application/json",
        "traceparent": f"00-{trace}-{secrets.token_hex(8)}-01",
    }
    client.request("PUT", f"/sensors/{sensor}/readings/{sequence}", json.dumps(body), headers)
    reply = client.getresponse()
    value = reply.read()
    client.close()
    if reply.status == 201:
        row = json.loads(value)
        assert row["sequence"] == sequence and row["alert"] == (sequence % 500 >= 300)
    results.append(reply.status)
    if len(results) == 1:
        original = trace
assert results == [201, 204, 409], results
with open("/var/log/api.log", "rb") as log:
    log.seek(max(0, log.seek(0, 2) - 262144))
    event = next(
        json.loads(line) for line in log if original.encode() in line and b'"classify"' in line
    )
assert event["result"] == "ok" and event["node_id"] == host and event["owner"] != host, event
print(
    json.dumps(
        dict(host=host, owner=event["owner"], sensor=sensor, sequence=sequence, statuses=results)
    )
)
