"""Public HTTPS traffic. Preserve first-attempt errors and reconcile ambiguous writes separately."""

import collections
import concurrent.futures as cf
import itertools
import json
import math
import threading
import time

from deploy import ctx, enable, fleet, primary, query
from vm import IDS, ROOT, ssh

token = (ROOT / "writer.token").read_text()
context = ctx()
clock = time.monotonic


def issue(k, base, host):
    sensor = 7 + k % 3
    seq = base + k
    write = k % 5 == 0
    path = f"/sensors/{sensor}/" + (f"readings/{seq}" if write else "latest")
    begin = clock()
    try:
        code, row = fleet.request(
            path,
            21000 + host,
            token,
            dict(sequence=seq, tenths=seq % 500) if write else None,
            context,
        )
        if code in (200, 201):
            if not (
                code == (201 if write else 200)
                and row["sensor"] == sensor
                and (not write or row["sequence"] == seq)
                and row["tenths"] == row["sequence"] % 500
                and row["alert"] == (row["tenths"] >= 300)
            ):
                code = "bad_body"
    except Exception as e:
        code = type(e).__name__ + str(getattr(e, "errno", ""))
    return (begin, clock(), str(code), host, k)


def snapshot(n):
    return [json.loads(ssh(i, f"cat /srv/run/members.{i}")) for i in range(1, n + 1)]


def count(p):
    return int(query(p, "select coalesce(max(sequence),0) from readings;")) + 1


def audit(p, base):
    sql = f"""select count(*),count(*) filter(where tenths is null or alert is distinct from (tenths>=300)
       or tenths<>sequence%500) from readings full join events using(tenant_id,sensor_id,sequence)
       where sequence>={base};"""
    return list(map(int, query(p, sql).split("|")))


def report(rows, duration):
    good = sorted(1000 * (end - start) for start, end, code, _, _ in rows if code in ("200", "201"))
    return dict(
        requests=len(rows),
        seconds=round(duration, 3),
        success_per_second=round(len(good) / duration, 2),
        failed=len(rows) - len(good),
        statuses=dict(collections.Counter(r[2] for r in rows)),
        latency_ms={
            str(q): round(good[math.ceil(len(good) * q / 100) - 1], 3) for q in (50, 95, 99)
        }
        if good
        else {},
    )


def save(name, data):
    print(json.dumps(data), flush=True)
    (ROOT / (name + ".json")).write_text(json.dumps(data, indent=2) + "\n")


def scale(n, clients=8, seconds=30):
    p = primary()
    base = count(p)
    for k in range(75):
        assert issue(k * 5, base, 1 + k % 3)[2] == "201"
    base = count(p)
    time.sleep(0.25)
    before = snapshot(n)
    counter = itertools.count()
    barrier = threading.Barrier(clients + 1)

    def worker():
        rows = []
        barrier.wait()
        while clock() < end:
            k = next(counter)
            rows.append(issue(k, base, 1 + k % 3))
        return rows

    with cf.ThreadPoolExecutor(clients) as pool:
        work = [pool.submit(worker) for _ in range(clients)]
        start = clock()
        end = start + seconds
        barrier.wait()
        rows = sum([w.result() for w in work], [])
        elapsed = clock() - start
    time.sleep(0.3)
    after = snapshot(n)
    nodes = [
        {key: b[key] - a[key] for key in ("local", "remote", "received")}
        for a, b in zip(before, after)
    ]
    result = report(rows, elapsed)
    result.update(hosts=n, clients=clients, primary=p, actors=nodes, audit=audit(p, base))
    if result["failed"]:
        stored = set(
            map(
                int, query(p, f"select sequence from readings where sequence>={base};").splitlines()
            )
        )
        result["lost_acknowledged"] = sum(
            base + k not in stored for _, _, status, _, k in rows if status == "201"
        )
        result["failed_writes"] = sum(k % 5 == 0 and status != "201" for _, _, status, _, k in rows)
    save(f"scale-{n}-{clients}", result)
    assert (
        result["audit"][1] == 0
        and result.get("lost_acknowledged", 0) == 0
        and "bad_body" not in result["statuses"]
    )
    assert sum(r["remote"] - r["received"] for r in nodes) == 0


if __name__ == "__main__":
    for n in IDS:
        enable(n)
        scale(n)
