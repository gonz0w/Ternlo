"""Inspect bounded recent spans and hot query plans without exporting tokens or payloads."""

import json

from deploy import primary, query
from resilience import save
from vm import BASE, IDS, ssh

TRACE = """
import json,collections
from collections import defaultdict
from pathlib import Path
by=defaultdict(list)
for name in ['api','read0','read1']:
    path=Path('/var/log/'+name+'.log')
    if not path.exists():continue
    with path.open('rb') as f:
        f.seek(max(0,path.stat().st_size-2000000))
        for line in f:
            try:r=json.loads(line)
            except ValueError:continue
            if r.get('event') not in ['actor','classify','query','http'] or r.get('route')=='ready':continue
            by[r['trace_id']].append({k:r[k] for k in ('event','operation','span_id','parent','duration_ms','duration_us','owner','node_id','result','status','time_ms') if k in r})
choose=set()
for e in ['classify','actor','http']:
    choose.update([t for t,items in by.items() if any(r['event']==e for r in items)][-80:])
print(json.dumps(dict(capacity=json.loads(Path('/run/capacity').read_text()),spans={t:by[t] for t in choose})))
"""


def probe():
    # Deliberately bypass key affinity and replay an existing key so we can
    # inspect a real cross-host classification without adding data.
    seq, tenths = map(
        int,
        query(
            primary(),
            "select sequence,tenths from readings where sensor_id=7 and tenant_id=1 order by sequence desc limit 1;",
        ).split("|"),
    )
    script = f"""
import http.client,ssl,json,pathlib
token=pathlib.Path('/srv/run/secrets/writer.token').read_text().strip()
ctx=ssl.create_default_context(cafile='/seed/server-ca.pem')
c=http.client.HTTPSConnection('127.0.0.1',19554,context=ctx,timeout=3)
c.request('PUT','/sensors/7/readings/{seq}',json.dumps(dict(sequence={seq},tenths={tenths})),
          dict(Authorization='Bearer '+token,**{{'Content-Type':'application/json'}}))
r=c.getresponse()
assert r.status==204,r.status
print(r.getheader("X-Trace-Id"))
"""
    return ssh(1, "python3 -", script.encode())


def capture():
    plans = {}
    traces = {}
    capacity = {}
    for i in IDS:
        reports = json.loads(ssh(i, "python3 -", TRACE.encode()))
        capacity[i] = reports["capacity"]
        for t, spans in reports["spans"].items():
            traces.setdefault(t, []).extend([dict(host=i, **s) for s in spans])
        plans[i] = {}
        for op in ["latest", "history", "events"]:
            sql = (
                (BASE.parent / "examples/rest-packages/sql/queries" / f"{op}.sql")
                .read_text()
                .replace("$1", "1")
                .replace("$2", "7")
            )
            plan = json.loads(query(i, "EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + sql))[0]
            scan = plan["Plan"]["Plans"][0]
            plans[i][op] = dict(
                scan=scan["Node Type"],
                index=scan.get("Index Name"),
                elapsed_ms=plan["Execution Time"],
                rows=plan["Plan"]["Actual Rows"],
            )
    sample = {}
    for t, spans in traces.items():
        events = {r["event"] for r in spans}
        if {"actor", "classify", "http", "query"} <= events and len({r["host"] for r in spans}) > 1:
            sample[t] = spans
            if len(sample) == 4:
                break
    save("diagnostics", dict(traces=sample, capacity=capacity, plans=plans))
    print(len(sample), "remote traces", plans[1])


if __name__ == "__main__":
    import time

    print("probe", probe())
    time.sleep(0.2)
    capture()
