"""Local gateway checks and state-change alerts. No external delivery or payload logging."""

import fcntl
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from html import escape

from deploy import ctx, fleet
from renew import due
from vm import IDS, ROOT

OUT = ROOT.parent / "m15"


def sample(i):
    context = ctx()
    result = dict(host=i, read=False, write_ready=False)
    try:
        status, body = fleet.request(
            "/sensors/7/latest", 21000 + i, (ROOT / "reader.token").read_text().strip(), ctx=context
        )
        result["read"] = status == 200 and body["sensor"] == 7
        if result["read"]:
            result["sequence"] = body["sequence"]
    except Exception:
        pass
    try:
        result["write_ready"] = fleet.request("/ready", 21000 + i, ctx=context) == (
            200,
            {"ready": True},
        )
    except Exception:
        pass
    result["certificate_due"] = due(ROOT / f"seed{i}/state/secrets/server.pem", 7)
    return result


def inspect():
    with ThreadPoolExecutor(3) as pool:
        rows = list(pool.map(sample, IDS))
    alerts = []
    for r in rows:
        for prop, ok in [("read", True), ("write_ready", True), ("certificate_due", False)]:
            if r[prop] != ok:
                alerts.append(f"h{r['host']} {prop}")
    for name in ["observer", "renewal"]:
        try:
            os.kill(int((ROOT / (name + ".pid")).read_text()), 0)
        except (ValueError, OSError):
            alerts.append(name + " unavailable")
    return dict(
        utc=datetime.now(timezone.utc).isoformat(timespec="seconds"), hosts=rows, alerts=alerts
    )


def publish(data, previous):
    body = """<!doctype html><html lang="en"><meta charset="utf-8"><meta http-equiv="refresh" content="15">
<title>Ternlo · Local health</title><style>
body{font:17px/1.5 system-ui;background:#f4f6f5;color:#142d35;margin:6vw}td,th{padding:12px 22px;text-align:left}
table{border-collapse:collapse;background:white}td{border-top:1px solid #ddd}aside{color:#a64321}</style>
<h1>Sensor service · Local health</h1>"""
    body += f"<p>Sampled {escape(data['utc'])} · interval 15 seconds</p>"
    body += "<table><tr><th>Gateway</th><th>Sensor 7</th><th>Primary path</th><th>HTTPS renewal</th></tr>"
    for row in data["hosts"]:
        body += f"""<tr><td>h{row["host"]}</td><td>{int(row["sequence"]) if row["read"] else "Unavailable"}</td><td>{"Ready" if row["write_ready"] else "Unavailable"}</td><td>{"Due" if row["certificate_due"] else "Current"}</td></tr>"""
    body += (
        "</table><aside>"
        + escape(" · ".join(data["alerts"]) or "No active alerts")
        + "</aside></html>"
    )
    for name, content in [("health.html", body), ("health.json", json.dumps(data))]:
        temp = OUT / (name + ".tmp")
        temp.write_text(content)
        temp.replace(OUT / name)
    if data["alerts"] != previous:
        with (OUT / "changes.jsonl").open("a") as out:
            print(json.dumps(data), file=out)
    return data["alerts"]


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True, mode=0o700)
    with (ROOT / "monitor.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        previous = None
        while not (ROOT / "monitor.stop").exists():
            previous = publish(inspect(), previous)
            if sys.argv[1:] != ["watch"]:
                break
            for _ in range(15):
                if (ROOT / "monitor.stop").exists():
                    break
                time.sleep(1)
