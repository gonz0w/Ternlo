"""Per-host elastic reader. Keep one warm and drain the second before removal."""

import csv
import io
import json
import os
import time
from pathlib import Path

from discover import cli


def decision(rps, ram_kb, load, hot, cold):
    room = ram_kb >= 262144 and load < os.cpu_count() * 1.5
    hot = hot + 1 if rps >= 60 and room else 0
    cold = cold + 1 if rps < 20 or not room else 0
    return hot, cold


def main():
    flag = Path("/run/extra-reader")
    hot = cold = 0
    previous = None
    last = time.monotonic()
    while True:
        time.sleep(1)
        try:
            rows = {
                r["svname"]: r
                for r in csv.DictReader(io.StringIO(cli("show stat").removeprefix("# ")))
                if r["pxname"] == "readers"
            }
            now = time.monotonic()
            total = int(rows["BACKEND"]["stot"])
            rate = max(0, total - (previous if previous is not None else total)) / (now - last)
            last, previous = now, total
            ram = next(
                int(line.split()[1])
                for line in Path("/proc/meminfo").read_text().splitlines()
                if line.startswith("MemAvailable:")
            )
            hot, cold = decision(rate, ram, os.getloadavg()[0], hot, cold)
            if hot >= 2 and not flag.exists():
                flag.touch()
                print("expand", flush=True)
            if flag.exists():
                if cold >= 10:
                    cli("set server readers/read1 state drain")
                    if cold > 10 and rows["read1"]["scur"] == "0":
                        cli("set server readers/read1 state maint")
                        flag.unlink(missing_ok=True)
                        print("contract", flush=True)
                else:
                    cli("set server readers/read1 state ready")
            Path("/run/capacity").write_text(
                json.dumps(
                    dict(
                        rps=round(rate, 2),
                        ram_kb=ram,
                        extra=flag.exists(),
                        served=int(rows["read1"]["stot"]),
                    )
                )
            )
        except Exception as e:
            print(str(e)[:120], flush=True)


if __name__ == "__main__":
    main()
