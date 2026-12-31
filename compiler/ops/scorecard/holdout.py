"""Verify locally by default. Only an authorized guest run collects timings."""
import argparse
from collections import defaultdict
from pathlib import Path
import signal
from statistics import median
import sys
import tempfile
import time

import campaign
import score
from score import require

WIDTHS = dict(alerts=256, decode=16384, rpc1=256, rpc8=256, rpc32=256,
              cold=128, snapshot=16384)


def core(report):
    return dict(report, samples=[row[:4] for row in report["samples"]])


def summarize(report, guest, run, widths):
    stats = score.summarize(core(report), guest, run, widths)
    for _, case, _, _, *metrics in report["samples"]:
        rpc = case.startswith("rpc")
        require(len(metrics) == (7 if rpc else 3), "wrong metric count")
        require(all(type(n) is int and 0 <= n < 2**63 for n in metrics)
                and min(metrics[:2]) > 0, "invalid resource metrics")
        if rpc:
            p50, p95, p99, queue95 = metrics[3:]
            require(0 < p50 <= p95 <= p99 and queue95 <= p95, "invalid request distribution")
    return stats


def sessions(raw):
    groups = score.sessions(dict(sessions=[core(r) for r in raw["sessions"]]), WIDTHS)
    for report in raw["sessions"]:
        summarize(report, report["guest"], report["run"], WIDTHS)
    return groups


def table(raw):
    groups = sessions(raw)
    print("guest workload finding ratio range language ops/s reductions/op bytes GC/batch "
          "p50_us p95_us p99_us dispatch95_us")
    for guest in (1, 2, 3):
        metrics = defaultdict(list)
        for r in raw["sessions"]:
            if r["guest"] != guest:
                continue
            batches = defaultdict(list)
            for lang, case, _, count, red, mem, gc, *tails in r["samples"]:
                batches[case, lang].append((red/count, mem, gc, *(t/1000 for t in tails)))
            for key, values in batches.items():
                metrics[key].append(tuple(map(median, zip(*values))))
        for case in WIDTHS:
            costs = [[p[0] for p in groups[guest, case, lang]] for lang in score.LANGS]
            ratios = score.ratios(*costs)
            for lang, cost in zip(score.LANGS, costs):
                print(guest, case, score.verdict(ratios), f"{median(ratios):.4f}",
                      f"{min(ratios):.4f}-{max(ratios):.4f}", lang, round(1e9/median(cost)),
                      *(round(median(col), 3) for col in zip(*metrics[case, lang])))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--guests", type=Path)
    mode.add_argument("--report", type=Path)
    args = parser.parse_args()
    if args.report:
        table(score.read(args.report))
        return
    if args.guests:
        deadline = time.monotonic() + 550
        signal.signal(signal.SIGALRM, campaign.expired)
        signal.alarm(550)
    with tempfile.TemporaryDirectory() as tmp:
        out = campaign.build(Path(tmp), holdout=True)
        if args.guests:
            campaign.compare({"single": campaign.bundle(out)}, args.guests, deadline,
                             suite=sys.modules[__name__])
        else:
            print("All holdout oracles passed")


if __name__ == "__main__":
    main()
