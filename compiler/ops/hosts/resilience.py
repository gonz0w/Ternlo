"""M15 paced load. Requests use all gateways and receive no fault notifications."""

import collections
import concurrent.futures as cf
import json
import math
import sys
import time

from bench import audit, clock, context, count, issue, token
from deploy import primary, query
from failure import restored, wait_for
from session import Session
from vm import IDS, ROOT, cut, ssh, start

OUT = ROOT.parent / "m15"
OUT.mkdir(exist_ok=True, mode=0o700)


def save(name, report):
    (OUT / (name + ".json")).write_text(json.dumps(report, indent=2) + "\n")


class Client(Session):
    def __init__(self):
        super().__init__(token, context)

    def call(self, k, base):
        begin = clock()
        sensor = 7 + k % 3
        seq = k + base
        if k % 5 == 0:
            code, row, errors = self.put(sensor, seq, seq % 500, start=k)
        else:
            code, row, errors = self.latest(sensor, start=k)
        if row is not None and row["tenths"] != row["sequence"] % 500:
            code = "invalid"
            errors.append(code)
        return begin, clock(), code, k, errors


def summarize(rows, elapsed):
    data = dict(seconds=round(elapsed, 3), requests=len(rows))
    for mode, kind in [(False, "reads"), (True, "writes")]:
        values = [r for r in rows if (r[3] % 5 == 0) == mode]
        ok = [r for r in values if r[2] == ("201" if mode else "200")]
        latency = sorted((r[1] - r[0]) * 1000 for r in ok)
        times = sorted(r[1] for r in ok)
        data[kind] = dict(
            n=len(values),
            failed=len(values) - len(ok),
            attempt_errors=dict(collections.Counter(x for r in values for x in r[4])),
            max_gap_ms=round(max((b - a for a, b in zip(times, times[1:])), default=0) * 1000, 2),
            ms={
                str(q): round(latency[math.ceil(len(latency) * q / 100) - 1], 3)
                for q in (50, 95, 99, 100)
            }
            if ok
            else {},
        )
    return data


def reconcile(p, base, rows, live):
    stored = {
        int(v)
        for v in query(p, f"select sequence from readings where sequence>={base}").splitlines()
    }
    writes = [r for r in rows if r[3] % 5 == 0]
    failed = [r for r in writes if r[2] != "201"]
    lost = sum(base + r[3] not in stored for r in writes if r[2] == "201")
    if lost:
        raise RuntimeError(f"{lost} acknowledged writes absent")
    for r in failed:
        k = r[3]
        if issue(k, base, live)[2] != ("204" if base + k in stored else "201"):
            raise RuntimeError("replay failed")
    result = audit(p, base)
    if result != [len(writes), 0]:
        raise RuntimeError(result)
    return dict(
        replayed=len(failed),
        committed_before_replay=sum(base + r[3] in stored for r in failed),
        lost=lost,
        audit=result,
    )


def trial(label, role, rate=30, duration=15, offset=2):
    p = primary()
    victim = (
        p
        if role == "primary"
        else int(
            query(
                p,
                "select right(application_name,1) from pg_stat_replication where sync_state='"
                + {"sync": "sync", "async": "async"}[role]
                + "';",
            )
        )
    )
    if not restored(victim):
        raise RuntimeError("not ready")
    if role not in ("primary", "async", "sync"):
        raise ValueError("unknown fault role")
    others = [i for i in IDS if i != victim]
    old = ssh(victim, "cat /proc/sys/kernel/random/boot_id")
    base = count(p)
    client = Client()
    work = []
    data = {}
    crashed = False
    try:
        with cf.ThreadPoolExecutor(48) as pool:
            t0 = clock()
            for k in range(rate * duration):
                time.sleep(max(0, t0 + k / rate - clock()))
                if k == offset * rate:
                    fault = clock()
                    cut(victim)
                    crashed = True
                work.append(pool.submit(client.call, k, base))
            rows = [f.result() for f in work]
        data = summarize(rows, clock() - t0)
        data.update(
            role=role, victim=victim, initial_primary=p, rate=rate, offset=offset, old_boot=old
        )
        for status, field in [("201", "write"), ("200", "read")]:
            post = [r[1] - fault for r in rows if r[0] >= fault and r[2] == status]
            data["first_" + field + "_ms"] = round(min(post) * 1000, 2) if post else None
        save(label, data)
        print(label, data, flush=True)
        wait_for(lambda: primary(others) in others, 45)
        new = primary(others)
        if (p == new) == (role == "primary"):
            raise RuntimeError("wrong leader")
        data["final_primary"] = new
        from deploy import healthy

        wait_for(lambda: all(healthy(i) for i in others), 20)
        data.update(reconcile(new, base, rows, new))
    finally:
        if crashed:
            when = clock()
            start(victim)
            wait_for(lambda: restored(victim), 100)
            data.update(
                rejoin_s=round(clock() - when, 3),
                new_boot=ssh(victim, "cat /proc/sys/kernel/random/boot_id"),
            )
            save(label, data)
            if data["new_boot"] == old:
                raise RuntimeError("guest did not restart")
    return data


if __name__ == "__main__":
    trial(sys.argv[1], sys.argv[2])
