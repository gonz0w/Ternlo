"""Lease a healthy identity, then reconcile the local load balancer against a linearizable read."""

import base64
import csv
import io
import json
import socket
import time
import urllib.request
from pathlib import Path


def call(path, **data):
    with urllib.request.urlopen(
        "http://127.0.0.1:2379/v3/" + path, json.dumps(data).encode(), timeout=1
    ) as response:
        return json.load(response)


def encode(s):
    return base64.b64encode(s.encode()).decode()


def cli(cmd):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(1)
        sock.connect("/run/router/control")
        sock.sendall((cmd + "\n").encode())
        return sock.makefile().read()


def limit(previous, ms, errors):
    if errors or ms > 80:
        return max(2, previous // 2)
    if ms < 35:
        return min(12, previous + 1)
    return previous


def reconcile(i, limits):
    stats = list(csv.DictReader(io.StringIO(cli("show stat").removeprefix("# "))))
    rows = {
        r["svname"]: r
        for r in stats
        if r["pxname"] == "ingress" and r["svname"] in ("h1", "h2", "h3")
    }
    mine = rows["h" + i]
    state = Path("/srv/run")
    if (state / "enabled").exists() and mine["status"].startswith(("UP", "DRAIN")):
        m = json.loads((state / ("members." + i)).read_text())
        if m["quorum"] and abs(time.time() - m["time_ms"] / 1000) < 1:
            lease = call("lease/grant", TTL=5)["ID"]
            call(
                "kv/put", key=encode("/api/h" + i), value=encode(str(m["generation"])), lease=lease
            )
    entries = call("kv/range", key=encode("/api/"), range_end=encode("/api0"))
    members = {
        base64.b64decode(e["key"]).decode()[5:]: int(base64.b64decode(e["value"]))
        for e in entries.get("kvs", [])
    }
    # Leaders approve a generation when the operator changes replica count.
    epoch = call("kv/range", key=encode("/epoch")).get("kvs", [])
    generation = int(base64.b64decode(epoch[0]["value"])) if epoch else None
    live = []
    for name, row in rows.items():
        ready = generation is not None and members.get(name) == generation
        if ready:
            live.append(name)
        prev, errors = limits.get(name, (8, 0))
        new_errors = int(row["econ"]) + int(row["eresp"])
        cap = limit(prev, int(row["ttime"] or 0), new_errors > errors)
        limits[name] = (cap, new_errors)
        for command in [
            f"set server ingress/{name} weight {100 if ready else 0}%",
            f"set maxconn server ingress/{name} {cap}",
        ]:
            result = cli(command).strip()
            if result:
                raise RuntimeError(result)
    Path("/run/discovered").write_text(
        json.dumps(dict(live=sorted(live), limits=limits, generation=generation))
    )


if __name__ == "__main__":
    i = Path("/seed/id").read_text().strip()
    limits = {}
    while True:
        try:
            reconcile(i, limits)
        except Exception as error:
            print(type(error).__name__, str(error)[:140], flush=True)
        time.sleep(0.3 if Path("/seed/edge.bundle").exists() else 1)
