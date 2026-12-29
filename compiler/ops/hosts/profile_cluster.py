"""Summarize cross-host tracing without exporting individual traces or credentials."""

import json

from deploy import healthy, primary, query
from vm import IDS, ROOT, ssh

AGGREGATE = """
from collections import defaultdict
import json,math
groups=defaultdict(list)
for line in open('/var/log/api.log', errors='replace'):
    try: row=json.loads(line)
    except ValueError: continue
    if row.get('result')!='ok': continue
    if row.get('event')=='query':
        groups['sql_'+row['operation']+'_us'].append(row['duration_us'])
    if row.get('event')=='classify':
        route='local' if row['node_id']==row['owner'] else 'remote'
        groups[route+'_ms'].append(row['duration_ms'])
result={}
for group,values in groups.items():
    values.sort()
    result[group]=dict(n=len(values),mean=round(sum(values)/len(values),3),
                      p95=values[math.ceil(.95*len(values))-1],maximum=values[-1])
print(json.dumps(result))
"""
if __name__ == "__main__":
    p = primary()
    report = {}
    for i in IDS:
        profile = json.loads(ssh(i, "python3 -", AGGREGATE.encode()))
        rows = query(
            i,
            """select count(tenths),count(alert),count(*) filter(where tenths is null
           or alert is distinct from (tenths>=300)) from readings full join events using(tenant_id,sensor_id,sequence);""",
        )
        report[i] = dict(
            aggregates=profile,
            database=rows,
            discovery=json.loads(ssh(i, "cat /run/discovered")),
            ready=healthy(i),
        )
    report["primary"] = p
    report["replicas"] = query(
        p, "select application_name,state,sync_state from pg_stat_replication order by 1;"
    ).splitlines()
    (ROOT / "profile.json").write_text(json.dumps(report, indent=2) + "\n")
    assert len({report[i]["database"] for i in IDS}) == 1
    for i in IDS:
        a, b, c = report[i]["database"].split("|")
        assert (
            a == b and c == "0" and report[i]["ready"] and len(report[i]["discovery"]["live"]) == 3
        )
    print("primary", p, report["replicas"], report[p]["database"])
