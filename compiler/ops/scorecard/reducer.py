"""Compare #92 reducers with the original and fresh drivers. Guest timing is opt-in."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

import campaign
import final
import holdout
import score
from score import require

REVISIONS = {"base": "58eecaed7923ba6335d1d21519adb6a2d7a37020",
             "inline": "444cf7cd6871abd0d130dba819d98bc83f14f09f"}
# Alternate builds and keep the matching arms half a rotation apart.
ORDER = ("base_original", "inline_fresh", "base_profile",
         "inline_original", "base_fresh", "inline_profile")


def start_index(guest, run):
    # Five distinct starts per guest split opposite pairs 3:2 or 2:3.
    return guest - 1 + run


def bundles(data):
    return {key: data[key.split("_")[0]] for key in ORDER}


def expression(key, guest, run):
    require(key in ORDER, "unknown build or arm")
    return final.expression(key.split("_")[1], guest, run)


def unpack(key, output, guest, run):
    return final.unpack(key.split("_")[1], output, guest, run)


def read(directory):
    return {key: score.read(directory / (key + ".json")) for key in ORDER}


def verify(raw):
    require(set(raw) == set(ORDER), "missing build or arm")
    reference = score.read(score.DATA / "m20/final/original.json")["sessions"][0]
    groups = {}
    for key, report in raw.items():
        arm = key.split("_")[1]
        sessions = report["sessions"]
        require(len(sessions) == 15, "missing session")
        for i, row in enumerate(sessions):
            final.validate(arm, row, (i + i//3) % 3 + 1, i//3)
            require(row["setup"] == reference["setup"] and row["erts"] == reference["erts"],
                    "setup differs from #55")
        if arm != "profile":
            groups[key] = score.sessions(dict(sessions=[holdout.core(s) for s in sessions]),
                                         final.ARMS[arm])
    return groups


def build(revision, root):
    archive = subprocess.check_output(
        ["git", "archive", "--format=tar", revision, "compiler", "examples/durable"],
        cwd=campaign.BASE.parent, timeout=15)
    subprocess.run(["tar", "-xf", "-"], cwd=root, input=archive, check=True, timeout=15)
    subprocess.run([sys.executable, "-B", "-c",
                    "import sys; from pathlib import Path; sys.path.insert(0,'ops/scorecard'); "
                    "import campaign; campaign.build(Path.cwd().parent, holdout=True)"],
                   cwd=root / "compiler", check=True, timeout=150)
    out = root / "beam"
    subprocess.run(["erlc", "-Werror", "-o", out, campaign.HERE / "drift_driver.erl",
                    campaign.HERE / "final_driver.erl"], check=True, timeout=20)
    campaign.local(out, 1, "ok=drift_driver:check(),ok=final_driver:check()", False)
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--guests", type=Path, metavar="NEW_DIRECTORY")
    args = parser.parse_args()
    if args.guests:
        args.guests.mkdir(mode=0o700)
        deadline = time.monotonic() + 550
        signal.signal(signal.SIGALRM, campaign.expired)
        signal.alarm(550)
    for var in ("ERL_FLAGS", "ERL_AFLAGS", "ERL_ZFLAGS", "ERL_COMPILER_OPTIONS",
                "ELIXIR_ERL_OPTIONS", "MIX_BUILD_PATH", "MIX_ENV"):
        os.environ.pop(var, None)
    data, costs = {}, {}
    for name, revision in REVISIONS.items():
        if args.guests:
            campaign.admit(deadline)
        with tempfile.TemporaryDirectory() as tmp:
            out = build(revision, Path(tmp))
            data[name] = campaign.bundle(out)
            sizes = {f.name: f.stat().st_size for f in sorted(out.glob("*.beam"))}
            costs[name] = dict(revision=revision, sha256=hashlib.sha256(data[name]).hexdigest(),
                               beam_bytes=sizes)
            if not args.guests:
                samples = json.loads(campaign.local(out, 1, "score_driver:run(1,0,profile)", False))
                final.profile_check(samples)
                print(name, sizes["warehouse.stock.beam"], sizes["bench.sum.beam"],
                      [(s["workload"], s["reductions"]/s["operations"]) for s in samples
                       if s["language"] == "ternlo"])
    if args.guests:
        (args.guests / "costs.json").write_text(json.dumps(costs, indent=2) + "\n")
        campaign.compare(bundles(data), args.guests / "raw.json", deadline,
                         experiment=sys.modules[__name__], start_index=start_index)


if __name__ == "__main__":
    main()
