"""Abrupt virtual power loss with no guest shutdown. No automatic request retries in timed data."""

import concurrent.futures as cf
import json
import subprocess as sp
import sys
import time

from bench import audit, clock, count, issue, report, save, snapshot
from deploy import healthy, primary, query
from vm import IDS, cut, ssh, start


def wait_for(test, timeout):
    end = clock() + timeout
    while clock() < end:
        try:
            if test():
                return
        except (OSError, sp.SubprocessError, ValueError, RuntimeError):
            pass
        time.sleep(0.4)
    raise RuntimeError("recovery deadline exceeded")


def restored(old):
    p = primary()
    return (
        ssh(old, "cat /proc/sys/kernel/random/boot_id")
        and query(p, "select count(*) from pg_stat_replication where state='streaming';") == "2"
        and all(healthy(i) for i in IDS)
        and all(len(m["live"]) == 3 for m in snapshot(3))
        and all(len(json.loads(ssh(i, "cat /run/discovered"))["live"]) == 3 for i in IDS)
    )


def trial(mode, rate=30):
    leader = primary()
    victim = (
        leader
        if mode == "primary"
        else int(
            query(
                leader,
                "select right(application_name,1) from pg_stat_replication where sync_state='async' limit 1;",
            )
        )
    )
    assert restored(victim)
    others = [i for i in IDS if i != victim]
    old = ssh(victim, "cat /proc/sys/kernel/random/boot_id")
    base = count(leader)
    futures = []
    duration = 48 if mode == "primary" else 10
    with cf.ThreadPoolExecutor(64) as pool:
        t0 = clock()
        for k in range(rate * duration):
            time.sleep(max(0, t0 + k / rate - clock()))
            if k == 2 * rate:
                crash = clock()
                cut(victim)
            # Endpoint list is updated after 500 ms by this test client.
            endpoints = others if k >= rate * 2.5 else IDS
            futures.append(pool.submit(issue, k, base, endpoints[k % len(endpoints)]))
        rows = [f.result() for f in futures]
    elapsed = clock() - t0
    data = report(rows, elapsed)
    data.update(killed=victim, old_primary=leader, rate=rate, old_boot=old)
    save("first-" + mode, data)
    now = primary(others)
    successes = [r for r in rows if r[2] in ("200", "201")]

    def first(code):
        return round(
            1000 * (min(r[1] for r in successes if r[0] >= crash and r[2] == code) - crash), 2
        )

    times = sorted(r[1] for r in successes)
    data.update(
        new_primary=now,
        first_read_ms=first("200"),
        first_write_ms=first("201"),
        longest_gap_ms=round(1000 * max(b - a for a, b in zip(times, times[1:])), 2),
    )
    assert (now != leader) == (mode == "primary")
    stored = {
        int(s)
        for s in query(now, f"select sequence from readings where sequence>={base}").splitlines()
    }
    writes = [r for r in rows if r[4] % 5 == 0]
    assert all(base + r[4] in stored for r in writes if r[2] == "201")
    failed = [r for r in writes if r[2] != "201"]
    data.update(
        replays=len(failed), committed_before_replay=sum(base + r[4] in stored for r in failed)
    )
    for r in failed:
        assert issue(r[4], base, others[0])[2] == ("204" if base + r[4] in stored else "201")
    data["audit"] = audit(now, base)
    assert data["audit"] == [len(writes), 0]
    save("outage-" + mode, data)
    begin = clock()
    start(victim)
    wait_for(lambda: restored(victim), 100)
    data["rejoin_seconds"] = round(clock() - begin, 3)
    data["new_boot"] = ssh(victim, "cat /proc/sys/kernel/random/boot_id")
    assert data["old_boot"] != data["new_boot"]
    save("failure-" + mode, data)


if __name__ == "__main__":
    if sys.argv[1] not in ("primary", "secondary"):
        raise ValueError()
    trial(sys.argv[1])
