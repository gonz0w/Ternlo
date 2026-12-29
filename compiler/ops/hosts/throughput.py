"""Eight closed-loop clients, persistent HTTPS, four reads per PUT."""

import itertools
import threading
import time

from bench import issue, snapshot
from campaign import ThreadPoolExecutor
from resilience import Client, clock, count, primary, reconcile, save, summarize


def compare(seconds=30):
    p = primary()
    seed = count(p)
    for k in range(75):
        assert issue(k * 5, seed, 1 + k % 3)[2] == "201"
    base = count(p)
    client = Client()
    before = snapshot(3)
    barrier = threading.Barrier(9)
    sequence = itertools.count()

    def run():
        results = []
        barrier.wait()
        while clock() < end:
            results.append(client.call(next(sequence), base))
        return results

    with ThreadPoolExecutor(8) as pool:
        work = [pool.submit(run) for _ in range(8)]
        t = clock()
        end = t + seconds
        barrier.wait()
        results = sum([f.result() for f in work], [])
        duration = clock() - t
    data = summarize(results, duration)
    data["successful_per_second"] = round(
        (len(results) - data["reads"]["failed"] - data["writes"]["failed"]) / duration, 2
    )
    time.sleep(0.3)
    data["actors"] = [
        {key: b[key] - a[key] for key in ("remote", "received", "local")}
        for a, b in zip(before, snapshot(3))
    ]
    save("throughput", data)
    data.update(reconcile(p, base, results, p))
    save("throughput", data)
    print(data)


if __name__ == "__main__":
    compare()
