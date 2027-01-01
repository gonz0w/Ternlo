"""Compare regular and prepared launchers. Timing requires separate authorization."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

import compile_cost as c
import score
from score import require

REVISIONS = {"regular": "d5077c3718cf3a6f8f0edcce143f09ba3d1169d3",
             "fast": "ff18240c84d48012e529b76b1b620c7d86ea68d2"}
NAMES = {"base": "regular", "single": "fast"}


def schedule():
    for i, case, name in c.schedule():
        yield i, case, NAMES.get(name, name)


def validate(rows):
    require([tuple(r[:3]) for r in rows] == list(schedule()), "missing or reordered builds")
    sizes = {}
    for _, case, lang, clean, repeat, size in rows:
        require(all(type(v) is int and v > 0 for v in (clean, repeat, size)), "bad cost")
        key = case, "ternlo" if lang in REVISIONS else lang
        require(sizes.setdefault(key, size) == size, "unexpected module size")


def checkout(root, lang, deadline):
    _, tar = c.run(["git", "archive", "--format=tar", REVISIONS[lang], "compiler/bin",
                    "compiler/mix.exs", "compiler/lib", "compiler/priv", "compiler/src"],
                   c.HERE.parents[2], deadline)
    root.mkdir()
    subprocess.run(["tar", "-xf", "-"], input=tar.stdout, cwd=root, timeout=10, check=True)
    return root / "compiler"


def campaign(tmp, timed):
    deadline = time.monotonic() + 550 if timed else None
    projects = {k: checkout(tmp / k, k, deadline) for k in REVISIONS}
    c.sources(tmp)
    inputs = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
              for root, case in [(c.HERE, "sensor"), (tmp, "route")]
              for p in root.glob(case + ".*") if p.suffix in (".ex", ".erl", ".ternlo")}
    require(inputs == score.read(score.DATA / "m20/builds.json")["inputs"], "fixture drift")
    c.run(["erlc", "-Werror", "-o", tmp, c.HERE / "holdout_inputs.erl"], tmp, deadline)
    fast = projects["fast"] / "bin/ternlo-fast"
    c.run([fast, "prepare"], projects["fast"], deadline)
    expected, rows = {}, []

    def pair(tag, case, lang, measure):
        out = tmp / f"{tag}-{case}-{lang}"
        out.mkdir()
        if lang in REVISIONS:
            launcher = fast if lang == "fast" else projects[lang] / "bin/ternlo"
            src = (c.HERE if case == "sensor" else tmp) / (case + ".ternlo")
            args = [launcher, "build", "--out", out, src]
        else:
            args = c.command({}, tmp, out, case, lang)
        times = []
        key = case, "ternlo" if lang in REVISIONS else lang
        for _ in range(2):
            elapsed, _ = c.run(args, projects.get(lang, tmp), deadline, timed=measure)
            size, files = c.check(out, case, "base" if lang in REVISIONS else lang, tmp, deadline)
            require(expected.setdefault(key, files) == files, "output mismatch")
            times.append(elapsed)
        if measure:
            rows.append([tag, case, lang, *times, size])

    for case in c.CASES:
        for lang in ("regular", "elixir", "fast", "erlang"):
            pair("warm", case, lang, False)
    if timed:
        for i, case, lang in schedule():
            pair(i, case, lang, True)
        require(b"AC Power" in subprocess.check_output(["pmset", "-g", "batt"], timeout=3),
                "AC power lost")
        validate(rows)
        return dict(revisions=REVISIONS, inputs=inputs, rows=rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--measure", type=Path)
    args = parser.parse_args()
    for key in ("ERL_FLAGS", "ERL_AFLAGS", "ERL_ZFLAGS", "ERL_COMPILER_OPTIONS",
                "ELIXIR_ERL_OPTIONS", "MIX_BUILD_PATH", "MIX_BUILD_ROOT", "MIX_ENV"):
        os.environ.pop(key, None)
    with tempfile.TemporaryDirectory() as directory:
        if args.measure:
            with args.measure.open("x") as fp:
                json.dump(campaign(Path(directory), True), fp, indent=2)
                fp.write("\n")
        else:
            campaign(Path(directory), False)
            print("Both launchers and reference oracles passed")
