"""Render local, self-contained fault and trace dashboards from aggregate reports."""

import json
import sys
from html import escape
from pathlib import Path

from vm import ROOT


def alerts(row):
    out = []
    if row["reads"]["failed"]:
        out.append("read failed")
    if row["role"] == "primary" and (
        row["first_write_ms"] is None or row["first_write_ms"] >= 5000
    ):
        out.append("writer recovery exceeded target")
    if row.get("lost") != 0 or row.get("audit") != [row["writes"]["n"], 0]:
        out.append("audit incomplete")
    if not row.get("new_boot") or row["new_boot"] == row.get("old_boot"):
        out.append("guest replacement unverified")
    if row["role"] == "primary" and row.get("final_primary") in (None, row.get("initial_primary")):
        out.append("promotion unverified")
    if not row.get("first_write_ms"):
        out.append("no new write observed")
    return out


def render(folder):
    def read(p):
        return json.loads(p.read_text())

    soak = read(folder / "soak.json")
    diag = read(folder / "diagnostics.json")
    body = """<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Ternlo · Recovery trials</title>
<style>
body{background:#f4f6f5;color:#142d35;font:16px/1.55 system-ui;margin:0 auto;padding:5vw;max-width:1010px}
header{background:#0e3540;color:white;border-radius:18px;padding:30px}
h1{font-size:clamp(25px,4vw,40px);margin:10px 0}h2{margin:34px 0 6px}p{margin:5px 0 16px}
section{padding:16px 20px;background:white;border-radius:14px;margin:18px 0;overflow:auto}
table{width:100%;text-align:left;border-collapse:collapse;font-variant-numeric:tabular-nums}
td,th{padding:10px;border-bottom:1px solid #e4ece8;white-space:nowrap}
th{font-weight:500;font-size:13px}strong{color:#a64321}small{letter-spacing:.12em}
b{color:#067362}summary{cursor:pointer;padding:8px}
i{height:10px;background:#179583;display:block;border-radius:4px}
.band{min-width:130px;background:#edf2ef;border-right:2px solid #cd6b33}
code{font-size:13px}
</style><header><small>TERNLO / M15 &nbsp; • &nbsp; THREE VIRTUAL HOSTS</small><h1>Recovery under load</h1>
One Mac · PostgreSQL 17 · OTP 29 · TLS · synchronous replication</header>"""
    triggered = []
    if (
        soak["reads"]["failed"]
        or soak.get("lost") != 0
        or soak.get("audit") != [soak["writes"]["n"], 0]
    ):
        triggered.append(dict(series="Soak", alerts=["Unavailable reads or incomplete audit"]))
    for title, glob in [
        ("Final trials", "final-*.json"),
        ("Before fresh-connection retry", "pooled-*.json"),
        ("Process exit detection", "exit-*.json"),
        ("Replication tuning", "tuned-*.json"),
        ("Initial trials", "fault-*.json"),
    ]:
        rows = [read(p) for p in sorted(folder.glob(glob))]
        if title == "Final trials" and (
            len(rows) != 5 or sum(r["role"] == "primary" for r in rows) != 3
        ):
            triggered.append(dict(series=title, alerts=["Incomplete five-trial campaign"]))
        if not rows:
            continue
        body += f"<h2>{title}</h2><p>Power cut to first confirmed new write. The orange line marks five seconds.</p><section><table><tr><th>Lost host</th><th>Role</th><th>Elapsed</th><th>0 → 5 s</th><th>Failed reads</th><th>PUT replays</th><th>Checks</th></tr>"
        for row in rows:
            a = alerts(row)
            ms = row["first_write_ms"]
            text = f"{ms / 1000:.3f} s" if ms else "Outside run"
            width = min(100, (ms or 5000) / 50)
            status = "<strong>" + escape(", ".join(a)) + "</strong>" if a else "<b>Passed</b>"
            if a:
                triggered.append(dict(series=title, host=row["victim"], alerts=a))
            body += f"""<tr><td>h{row["victim"]}</td><td>{escape(row["role"])}</td><td>{text}</td>
            <td><div class="band"><i style="width:{width}%;background:{"#bf5b30" if a else "#179583"}"></i></div></td>
            <td>{row["reads"]["failed"]} / {row["reads"]["n"]}</td><td>{row.get("replayed", "—")}</td><td>{status}</td></tr>"""
        body += "</table></section>"
    body += "<p>Reads include transparent retries within one second. PUTs are reconciled separately. The five-second objective applies to primary failure.</p>"
    body += f"""<h2>Continuous traffic</h2><section>{soak["requests"]:,} requests over {soak["seconds"]:.0f} seconds at {soak["rate"]} requests/s.
    <table><tr><th>Request</th><th>Failures</th><th>Attempt errors</th><th>p50 ms</th><th>p95 ms</th><th>p99 ms</th></tr>"""
    for k in ("reads", "writes"):
        row = soak[k]
        body += (
            f"<tr><td>{k}</td><td>{row['failed']} / {row['n']:,}</td><td>{sum(row['attempt_errors'].values())}</td>"
            + "".join(f"<td>{row['ms'][q]}</td>" for q in ["50", "95", "99"])
            + "</tr>"
        )
    body += "</table></section><h2>Cross-host trace</h2><p>Parent spans establish order across independent guest clocks. Times are local durations.</p>"
    for trace, rows in diag["traces"].items():
        body += f"<section><details open><summary>Idempotent replay · <code>{escape(trace)}</code></summary><table><tr><th>Host</th><th>Operation</th><th>Span</th><th>Parent</th><th>Duration</th></tr>"
        for r in sorted(
            rows, key=lambda s: ["http", "classify", "actor", "query"].index(s["event"])
        ):
            duration = r.get("duration_ms", r.get("duration_us", 0) / 1000)
            body += f"""<tr><td>h{r["host"]}</td><td>{escape(r.get("operation", r["event"]))}</td><td><code>{escape(r["span_id"])}</code></td><td><code>{escape(r.get("parent") or "—")}</code></td><td>{duration} ms</td></tr>"""
        body += "</table></details></section>"
    (folder / "alerts.json").write_text(json.dumps(triggered, indent=2))
    (folder / "dashboard.html").write_text(body + "</html>")
    return triggered


if __name__ == "__main__":
    failures = render(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT.parent / "m15")
    if any(a["series"] in ("Final trials", "Soak") for a in failures):
        sys.exit(1)
