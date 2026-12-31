"""M20 closeout. Only --guests authorizes the timing paths in this CLI."""
import argparse
import hashlib
import json
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

import campaign
import drift
import holdout
import score
from score import require

SENSORS = {k: n for k, n in holdout.WIDTHS.items() if k not in drift.REPLAY}
ARMS = dict(original=score.WIDTHS, fresh=drift.REPLAY, sensors=SENSORS, profile=None)
MODULES = dict(ternlo="bench.sensor", elixir="Elixir.Sensor", erlang="sensor")


def expression(name, guest, run):
    require(name in ARMS, "unknown arm")
    if name in ("original", "fresh"):
        return drift.expression(name, guest, run)
    return f"final_driver:run({name},{guest},{run})"


def profile_check(samples):
    keys = [(k, lang, n) for k, n in score.WIDTHS.items() for lang in score.LANGS]
    require(len(samples) == len(keys), "missing profile")
    for row, expected in zip(samples, keys):
        require((row["workload"], row["language"], row["operations"]) == expected,
                "wrong profile order or operations")
        for key in ("allocated_words", "reductions", "vm_collections"):
            require(type(row[key]) is int and 0 <= row[key] < 2**63, "invalid counter")


def validate(name, r, guest, run):
    require(r["arm"] == name and type(r["run"]) is int and type(r["guest"]) is int
            and (r["guest"], r["run"]) == (guest, run) and r["otp"] == "29",
            "arm, runtime or session mismatch")
    drift.check_setup(r["setup"])
    if name == "profile":
        profile_check(r["samples"])
    elif name == "sensors":
        holdout.summarize(r, guest, run, SENSORS)
    else:
        drift.validate(name, r, guest, run)


def unpack(name, output, guest, run):
    if name in ("original", "fresh"):
        return drift.unpack(name, output, guest, run)
    meta, samples = output
    require(set(meta) == {"arm", "guest", "run", "setup", "erts", "otp"}, "unexpected metadata")
    result = dict(meta, samples=samples)
    validate(name, result, guest, run)
    return result


def verify(reports):
    require(set(reports) == set(ARMS), "incomplete campaign")
    reference = score.read(score.DATA / "m20/baseline.json")["sessions"][0]["erts"]
    groups = {}
    setup = None
    for name, widths in ARMS.items():
        sessions = reports[name]["sessions"]
        require(len(sessions) == 15, "missing sessions")
        for i, report in enumerate(sessions):
            validate(name, report, (i+i//3) % 3 + 1, i//3)
            if setup is None:
                setup = report["setup"]
            require(report["setup"] == setup and report["erts"] == reference,
                    "clock, scheduler or ERTS drift")
        if widths:
            groups[name] = score.sessions(dict(sessions=[holdout.core(r) for r in sessions]), widths)
    return groups


def collect(data, path, deadline):
    campaign.compare(dict.fromkeys(ARMS, data), path, deadline, experiment=sys.modules[__name__])


def order(i):
    offset = i % 3
    return score.LANGS[offset:] + score.LANGS[:offset]


def build_check(rows):
    require(len(rows) == 15, "missing build")
    for (lang, ns, size), expected in zip(rows, (k for i in range(5) for k in order(i))):
        require(lang == expected and type(ns) is int and ns > 0 and
                type(size) is int and size > 0, "invalid build record")


def builds(tmp, deadline):
    rows = []
    for i in range(5):
        for lang in order(i):
            campaign.admit(deadline)
            out = tmp / f"{lang}{i}"
            out.mkdir()
            args = {
                "ternlo": ["bin/ternlo", "build", "--out", out, campaign.HERE / "sensor.ternlo"],
                "erlang": ["erlc", "-Werror", "-o", out, campaign.HERE / "sensor.erl"],
                "elixir": ["elixirc", "--warnings-as-errors", "-o", out, campaign.HERE / "sensor.ex"],
            }[lang]
            start = time.monotonic_ns()
            subprocess.run(args, cwd=campaign.BASE, timeout=30, check=True, stdout=subprocess.DEVNULL)
            elapsed = time.monotonic_ns() - start
            module = MODULES[lang]
            size = (out / (module + ".beam")).stat().st_size
            (out / "holdout_inputs.beam").write_bytes((tmp / "beam/holdout_inputs.beam").read_bytes())
            campaign.local(out, 1, f"ok=holdout_inputs:check('{module}')", False)
            rows.append([lang, elapsed, size])
    build_check(rows)
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--guests", type=Path, metavar="NEW_DIRECTORY")
    args = parser.parse_args()
    if args.guests:
        args.guests.mkdir(mode=0o700)
        deadline = time.monotonic() + 550
        signal.signal(signal.SIGALRM, campaign.expired)
        signal.alarm(550)
    with tempfile.TemporaryDirectory() as scratch:
        tmp = Path(scratch)
        out = campaign.build(tmp, holdout=True)
        subprocess.run(["erlc", "-Werror", "-o", out, campaign.HERE / "drift_driver.erl",
                        campaign.HERE / "final_driver.erl"], check=True, timeout=20)
        campaign.local(out, 1, "ok=drift_driver:check(),ok=final_driver:check()", False)
        if not args.guests:
            print("All final comparison oracles passed")
            return
        data = campaign.bundle(out)
        costs = dict(bundle_sha256=hashlib.sha256(data).hexdigest(), builds=builds(tmp, deadline),
                     beam_bytes={p.name: p.stat().st_size for p in sorted(out.glob("*.beam"))})
        (args.guests / "costs.json").write_text(json.dumps(costs, indent=2) + "\n")
        collect(data, args.guests / "raw.json", deadline)


if __name__ == "__main__":
    main()
