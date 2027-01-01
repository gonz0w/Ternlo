"""#170 comparison. Both worker sessions run without probes."""
import argparse
import hashlib
import json
import os
from pathlib import Path
from statistics import median
import tempfile
import time

import compile_cost as c
import resident
import resident_profile as profile
import score
from score import require
from session_cost import checkout

REVISIONS = {"baseline": "45534d9389f6b2c8e0cfb1d510ecf764e11663a1",
             "candidate": "a086fa3a17c64eb7e6c067b8fd11a88c2af55e3f"}


def schedule():
    for i, case, arm in profile.schedule():
        yield i, case, {"stock": "baseline", "probe": "candidate"}[arm]


def render(rows):
    require([tuple(row[:3]) for row in rows] == list(schedule()), "invalid schedule")
    sizes, samples = {}, {}
    for _, case, arm, ready, first, repeats, size in rows:
        require(len(repeats) == 5 and all(type(v) is int and v > 0
                for v in [ready, first, size, *repeats]) and ready < first, "invalid times")
        require(sizes.setdefault(case, size) == size, "module size drift")
        samples.setdefault((case, arm), []).append((ready, first, median(repeats)))
    lines = ["| Case | Compiler | Ready | First output | Repeat |",
             "|---|---|---:|---:|---:|"]
    paired = ["| Case | First saving | Repeat saving | Repeat pair wins | Under 3 ms |",
              "|---|---:|---:|---:|---|"]
    for case in c.CASES:
        for arm in REVISIONS:
            costs = [profile.spread(v) for v in zip(*samples[case, arm], strict=True)]
            lines.append(f"| {case} | {arm} | " + " | ".join(costs) + " |")
        pairs = list(zip(samples[case, "baseline"], samples[case, "candidate"], strict=True))
        first, repeat = [median(100*(1-b[k]/a[k]) for a, b in pairs) for k in (1, 2)]
        wins = sum(b[2] < a[2] for a, b in pairs)
        verdict = "met" if max(b[2] for _, b in pairs) < 3_000_000 else "miss"
        paired.append(f"| {case} | {first:.2f}% | {repeat:.2f}% | {wins}/5 | {verdict} |")
    return "\n".join([*lines, "", *paired, ""])


def report(data, revisions=REVISIONS):
    require(data["revisions"] == revisions, "wrong revisions")
    require(data["inputs"] == score.read(score.DATA / "m20/builds.json")["inputs"],
            "wrong input identity")
    return render(data["rows"])


def compare(tmp, timed, revisions, command):
    deadline = time.monotonic()+550 if timed else None
    projects = {arm: checkout(tmp / arm, rev, deadline) for arm, rev in revisions.items()}
    c.sources(tmp)
    sources = {(case, lang): (c.HERE if case == "sensor" else tmp) / (case+"."+lang)
               for case in c.CASES for lang in ("ternlo", "erl", "ex")}
    inputs = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources.values()}
    require(inputs == score.read(score.DATA / "m20/builds.json")["inputs"], "fixture drift")
    c.run(["erlc", "-Werror", "-o", tmp, c.HERE / "holdout_inputs.erl"], tmp, deadline)
    for project in projects.values():
        c.run([project / "bin/ternlo-fast", "prepare"], project, deadline)
    expected, rows = {}, []
    for i, case, arm in schedule():
        if not timed and i > 0:
            break
        project = projects[arm]
        out = tmp / f"{i}-{case}-{arm}"
        out.mkdir()
        args = command(arm, project, sources[case, "ternlo"], out)
        costs = resident.session(args, case, "ternlo", tmp, out, expected, deadline, timed)
        rows.append([i, case, arm, *costs])
    if timed:
        resident.power()
        require(time.monotonic() < deadline, "expired campaign")
        data = dict(revisions=revisions, inputs=inputs, rows=rows)
        report(data, revisions)
        return data


def campaign(tmp, timed):
    def command(arm, project, source, out):
        return resident.command("ternlo", project, source, out)

    return compare(tmp, timed, REVISIONS, command)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--report", action="store_true")
    mode.add_argument("--measure", type=Path)
    args = parser.parse_args()
    if args.report:
        print(report(score.read(score.DATA / "m20/fresh.json")), end="")
        raise SystemExit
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
            print("Both uninstrumented compiler checks passed")
