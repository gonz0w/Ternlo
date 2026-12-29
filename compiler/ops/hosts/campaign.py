"""Repeatable randomized virtual power-loss and continuous steady-state soak."""

import json
import random
import sys
import time
from concurrent.futures import ThreadPoolExecutor

from resilience import Client, clock, count, primary, reconcile, save, summarize, trial
from vm import IDS, ssh


def faults(seed, prefix="fault"):
    roles = ["primary", "sync", "primary", "async", "primary"]
    rng = random.Random(seed)
    rng.shuffle(roles)
    for i, role in enumerate(roles):
        trial(f"{prefix}-{i}", role, rate=30, duration=16, offset=rng.randint(2, 5))


def soak(seconds=300, rate=240):
    p = primary()
    base = count(p)
    client = Client()
    samples = []
    pending = []
    with ThreadPoolExecutor(20) as pool:
        t = clock()
        for k in range(seconds * rate):
            time.sleep(max(0, t + k / rate - clock()))
            pending.append(pool.submit(client.call, k, base))
            if k % (10 * rate) == 5 * rate:
                samples.append([pool.submit(ssh, i, "cat /run/capacity") for i in IDS])
        rows = [f.result() for f in pending]
        result = summarize(rows, clock() - t)
        result.update(reconcile(p, base, rows, p))
        result["samples"] = [[json.loads(f.result()) for f in group] for group in samples]
        result["rate"] = rate
        save("soak", result)
        print(result["reads"], result["writes"])


if __name__ == "__main__":
    if sys.argv[1] == "faults":
        faults(1501)
    elif sys.argv[1] == "tuned":
        faults(1515, "tuned")
    elif sys.argv[1] == "final":
        faults(1515, "final")
    elif sys.argv[1] == "soak":
        soak(*map(int, sys.argv[2:]))
    else:
        raise ValueError("faults or soak [seconds rate]")
