"""Rebuild the three pinned #52 variants. Guest timing needs a separate approved window."""

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

import campaign

REVISIONS = {
    "base": "c8f8c5438f2a0fa6a25110b69609e72d93054512",
    "loop": "34082f5282d268846310b70671f3762720a15314",
    "direct": "4b717677194885b707f05d5db65a1e2947be1d36",
}

# Use the archived build helper in its own process, including its own Mix output.
BUILD = """
import sys
from pathlib import Path
sys.path.insert(0, "ops/scorecard")
import campaign
campaign.build(Path.cwd().parent)
"""


def rebuild(revision, root):
    archive = subprocess.check_output(
        ["git", "archive", "--format=tar", revision, "compiler", "examples/durable"],
        cwd=campaign.BASE.parent, timeout=15)
    subprocess.run(["tar", "-xf", "-"], cwd=root, input=archive, check=True, timeout=15)
    subprocess.run([sys.executable, "-B", "-c", BUILD], cwd=root / "compiler",
                   check=True, timeout=150)
    return root / "beam"


def main(revisions=REVISIONS, extra_profile=None, description=__doc__):
    parser = argparse.ArgumentParser(description=description)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--profile", type=Path)
    action.add_argument("--guests", type=Path)
    args = parser.parse_args()
    if args.guests:
        deadline = time.monotonic() + 550
        signal.signal(signal.SIGALRM, campaign.expired)
        signal.alarm(550)
    target = args.guests or args.profile
    if target.exists():
        raise FileExistsError(target)
    for key in ("ERL_FLAGS", "ERL_AFLAGS", "ERL_ZFLAGS", "ERL_COMPILER_OPTIONS",
                "ELIXIR_ERL_OPTIONS", "MIX_BUILD_PATH", "MIX_ENV"):
        os.environ.pop(key, None)
    results = {}
    for name, revision in revisions.items():
        with tempfile.TemporaryDirectory() as tmp:
            if args.guests:
                start = time.monotonic()
            out = rebuild(revision, Path(tmp))
            if args.guests:
                print(f"{name} clean rebuild and check {time.monotonic()-start:.3f}s", flush=True)
                results[name] = campaign.bundle(out)
            else:
                modules = ("ternlo_persistent", "warehouse.stock", "bench.sum")
                results[name] = {
                    "revision": revision,
                    "bytes": {m: (out / (m + ".beam")).stat().st_size for m in modules},
                    "profile": json.loads(campaign.local(out, 1, "score_driver:run(1,0,profile)", False))
                }
                if extra_profile:
                    extra_profile(out, results[name])
    if args.guests:
        campaign.compare(results, target, deadline)
    else:
        with target.open("x") as fp:
            json.dump(results, fp, indent=2)
            fp.write("\n")


if __name__ == "__main__":
    main()
