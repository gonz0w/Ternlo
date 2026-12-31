"""Matched M20 recovery investigation. Only --guests collects timings."""
import argparse
import hashlib
from pathlib import Path
import signal
from statistics import median
import subprocess
import sys
import tempfile
import time

import campaign
import holdout
import score
from score import require

REPLAY = {"cold": 128, "snapshot": 16384}
ARMS = {"original": score.WIDTHS, "mixed": holdout.WIDTHS,
        "stream": holdout.WIDTHS, "fresh": REPLAY}


def expression(name, guest, run):
    require(name in ARMS, "unknown driver")
    return f"drift_driver:run({name},{guest},{run})"


def unpack(name, output, guest, run):
    require(isinstance(output, list) and len(output) == 2, "missing setup")
    meta, result = output
    require(set(meta) == {"arm", "setup"} and
            set(result) == {"guest", "run", "otp", "erts", "samples"}, "unexpected fields")
    report = {**meta, **result}
    validate(name, report, guest, run)
    return report


def validate(name, report, guest, run):
    require(report["arm"] == name and name in ARMS and report["guest"] == guest
            and report["run"] == run, "wrong arm or session")
    check_setup(report["setup"])
    suite = score if name == "original" else holdout
    return suite.summarize(report, guest, run, ARMS[name])


def check_setup(setup):
    require(type(setup["schedulers"]) is int and type(setup["online"]) is int
            and setup["schedulers"] == setup["online"] == 1, "scheduler mismatch")
    require(setup["emulator"] == "jit" and setup["warp"] == "multi_time_warp"
            and isinstance(setup["clock"], str) and setup["clock"] not in ("", "undefined")
            and type(setup["resolution"]) is int and setup["resolution"] > 0, "clock setup")


def verify(reports):
    require(set(reports) == set(ARMS), "incomplete arms")
    setup = None
    groups = {}
    for name, widths in ARMS.items():
        sessions = reports[name]["sessions"]
        require(len(sessions) == 15, "incomplete sessions")
        for i, report in enumerate(sessions):
            validate(name, report, (i + i//3) % 3 + 1, i//3)
            current = report["setup"], report["erts"]
            if setup is None:
                setup = current
            require(setup == current, "mixed runtime or clock")
        groups[name] = score.sessions({"sessions": [holdout.core(s) for s in sessions]}, widths)
    return groups


def collect(data, target, deadline):
    campaign.compare(dict.fromkeys(ARMS, data), target, deadline,
                     experiment=sys.modules[__name__])


def contrast(samples, column):
    require(len(samples) == 30, "expected 30 rounds")
    first = median(row[column] for row in samples[:5])
    require(first > 0, "empty early measurement")
    return median(row[column] for row in samples[-5:]) / first


def deltas(raw, guest, case, lang, column):
    values = [contrast([s for s in r["samples"] if s[:2] == [lang, case]], column)
              for r in raw["sessions"] if r["guest"] == guest]
    require(len(values) == 5, "expected five sessions per guest")
    return values


def history():
    old = score.read(score.DATA / "m20/baseline.json")
    new = score.read(score.DATA / "m20/services.json")
    score.sessions(old)
    holdout.sessions(new)
    print("VM case language baseline_time mixed_time reductions bytes VM_GCs")
    for i in (1, 2, 3):
        for case in REPLAY:
            for lang in score.LANGS:
                metrics = [deltas(old, i, case, lang, 2)]
                metrics.extend(deltas(new, i, case, lang, c) for c in (2, 4, 5, 6))
                print(i, case, lang, *(f"{median(v):.3f}" for v in metrics))


def summarize(reports):
    groups = verify(reports)
    print("VM case language original mixed stream fresh mixed/original stream/mixed")
    for i in (1, 2, 3):
        for case in REPLAY:
            for lang in score.LANGS:
                cells = [groups[a][i, case, lang] for a in ARMS]
                costs = ["%.2f/%.2f" % score.center(v) for v in cells]
                effects = []
                for a, b in ((1, 0), (2, 1)):
                    ratios = [x[0]/y[0] for x, y in zip(cells[a], cells[b], strict=True)]
                    effects.append(f"{median(ratios):.3f}[{min(ratios):.3f},{max(ratios):.3f}]")
                print(i, case, lang, *costs, *effects)


    print("\nVM case language late/early timing (original mixed stream fresh) "
          "bytes/GC/reductions (mixed stream fresh)")
    for i in (1, 2, 3):
        for case in REPLAY:
            for lang in score.LANGS:
                def ratio(arm, col):
                    return "%.3f" % median(deltas(reports[arm], i, case, lang, col))

                print(i, case, lang, *(ratio(a, 2) for a in ARMS),
                      *("/".join(ratio(a, c) for c in (5, 6, 4))
                        for a in ("mixed", "stream", "fresh")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--guests", type=Path)
    modes.add_argument("--report", type=Path)
    modes.add_argument("--history", action="store_true")
    args = parser.parse_args()
    if args.history:
        history()
        return
    if args.report:
        summarize({a: score.read(args.report / (a + ".json")) for a in ARMS})
        return
    if args.guests:
        deadline = time.monotonic() + 550
        signal.signal(signal.SIGALRM, campaign.expired)
        signal.alarm(550)
    with tempfile.TemporaryDirectory() as tmp:
        out = campaign.build(Path(tmp), holdout=True)
        subprocess.run(["erlc", "-Werror", "-o", out, campaign.HERE / "drift_driver.erl"],
                       check=True, timeout=20)
        campaign.local(out, 1, "ok=drift_driver:check()", False)
        if args.guests:
            data = campaign.bundle(out)
            print("single bundle SHA-256", hashlib.sha256(data).hexdigest(), flush=True)
            collect(data, args.guests, deadline)
        else:
            subprocess.run(["erlc", "-Werror", "-o", out, campaign.HERE / "mailbox_probe.erl"],
                           check=True, timeout=20)
            print(campaign.local(out, 1, "ok=mailbox_probe:check()", False).strip())
            print("All recovery comparison oracles passed")


if __name__ == "__main__":
    main()
