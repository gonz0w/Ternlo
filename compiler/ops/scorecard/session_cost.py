"""#129 frozen build pairs. Default to untimed verification."""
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
import select

REVISIONS = {"fast": "cbed20aeaaa6086ebc8d2c77bf421f9ae34f58d4",
             "session": "10eafd8ba4a931b298c74d97425dd7feddec5d59"}


def schedule():
    for i, case, name in c.schedule():
        yield i, case, {"base": "fast", "single": "session"}.get(name, name)


def validate(rows):
    require([tuple(r[:3]) for r in rows] == list(schedule()), "wrong build order")
    sizes = {}
    for _, case, lang, first, repeat, size, startup in rows:
        require(all(type(x) is int and x > 0 for x in (first, repeat, size)), "bad cost")
        require(type(startup) is int and
                (0 < startup < first if lang == "session" else startup == 0), "bad startup")
        key = case, "fast" if lang == "session" else lang
        require(sizes.setdefault(key, size) == size, "module size drift")


def render(rows):
    from compile_report import spread

    validate(rows)
    lines = ["| Case | Compiler | First (ms) | Repeat (ms) | Module bytes |",
             "|---|---|---:|---:|---:|"]
    results = ["| Case | Build | Saved vs #127 (%) | Ratio to faster CLI | Finding |",
               "|---|---|---:|---:|---|"]
    startup = []
    for case in c.CASES:
        samples = {}
        for lang in ("fast", "session", "elixir", "erlang"):
            group = [r for r in rows if r[1:3] == [case, lang]]
            samples[lang] = [[r[col]/1e6 for r in group] for col in (3, 4)]
            first, repeat = map(spread, samples[lang])
            lines.append(f"| {case} | {lang} | {first} | {repeat} | {group[0][5]} |")
            if lang == "session":
                ready = spread([r[6]/1e6 for r in group])
                build = spread([(r[3]-r[6])/1e6 for r in group])
                startup.append(f"- {case} took {ready} ms to ready and {build} ms more to first output.")
        for i, mode in enumerate(("first", "repeat")):
            session = samples["session"][i]
            saved = [100*(1-x/y) for x, y in zip(session, samples["fast"][i], strict=True)]
            ratios = score.ratios(session, samples["elixir"][i], samples["erlang"][i])
            results.append(f"| {case} | {mode} | {spread(saved)} | {spread(ratios)} | "
                           f"{score.verdict(ratios)} |")
    return "\n".join([*lines, "", *startup, "", *results, ""])


def checkout(root, lang, deadline):
    _, tar = c.run(["git", "archive", "--format=tar", REVISIONS[lang], "compiler/bin",
                    "compiler/mix.exs", "compiler/lib", "compiler/priv", "compiler/src"],
                   c.HERE.parents[2], deadline)
    root.mkdir()
    subprocess.run(["tar", "-xf", "-"], input=tar.stdout, cwd=root, timeout=10, check=True)
    return root / "compiler"


def report(data):
    require(data["inputs"] == score.read(score.DATA / "m20/builds.json")["inputs"],
            "wrong fixtures")
    require(data["revisions"] == REVISIONS, "wrong compiler revisions")
    return render(data["rows"])


def session_pair(args, cwd, deadline, measure, verify):
    def start():
        if measure:
            power = subprocess.check_output(["pmset", "-g", "batt"], timeout=3)
            require(b"AC Power" in power, "AC required")
        return time.monotonic_ns()

    def remaining():
        limit = min(deadline or float("inf"), begin/1e9 + 45)
        seconds = limit - time.monotonic()
        require(seconds > 0, "session deadline")
        return seconds

    def expect(line):
        for byte in line:
            require(select.select([p.stdout], [], [], remaining())[0], "session timeout")
            require(p.stdout.read(1) == bytes([byte]), "bad session reply")
        return time.monotonic_ns() - begin

    begin = start()
    with subprocess.Popen(args, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          bufsize=0) as p:
        try:
            startup = expect(b"ready\n")
            p.stdin.write(b"build\n")
            first = expect(b"ok\n")
            verify()
            begin = start()
            p.stdin.write(b"build\n")
            repeat = expect(b"ok\n")
            size = verify()
            p.stdin.write(b"quit\n")
            require(p.wait(remaining()) == 0, "session failed to exit")
            return first, repeat, size, startup
        finally:
            if p.poll() is None:
                p.kill()


def campaign(tmp, timed):
    deadline = time.monotonic() + 550 if timed else None
    projects = {k: checkout(tmp / k, k, deadline) for k in REVISIONS}
    c.sources(tmp)
    inputs = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
              for root, case in [(c.HERE, "sensor"), (tmp, "route")]
              for p in root.glob(case + ".*") if p.suffix in (".ex", ".erl", ".ternlo")}
    require(inputs == score.read(score.DATA / "m20/builds.json")["inputs"], "fixture drift")
    c.run(["erlc", "-Werror", "-o", tmp, c.HERE / "holdout_inputs.erl"], tmp, deadline)

    for project in projects.values():
        c.run([project / "bin/ternlo-fast", "prepare"], project, deadline)
    expected, rows = {}, []

    def pair(tag, case, lang, measure):
        out = tmp / f"{tag}-{case}-{lang}"
        out.mkdir()
        key = case, "fast" if lang in REVISIONS else lang
        cwd = projects.get(lang, tmp)

        def verify():
            size, files = c.check(out, case, "base" if lang in REVISIONS else lang, tmp, deadline)
            require(expected.setdefault(key, files) == files, "output mismatch")
            return size

        if lang in REVISIONS:
            source = (c.HERE if case == "sensor" else tmp) / (case + ".ternlo")
            action = "session" if lang == "session" else "build"
            args = [cwd / "bin/ternlo-fast", action, "--out", out, source]
        else:
            args = c.command({}, tmp, out, case, lang)
        if lang == "session":
            costs = session_pair(args, cwd, deadline, measure, verify)
        else:
            first, _ = c.run(args, cwd, deadline, timed=measure)
            verify()
            repeat, _ = c.run(args, cwd, deadline, timed=measure)
            costs = first, repeat, verify(), 0
        if measure:
            rows.append([tag, case, lang, *costs])

    for case in c.CASES:
        for lang in ("fast", "elixir", "session", "erlang"):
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
    parser.add_argument("--report", action="store_true")
    args = parser.parse_args()
    if args.report:
        print(report(score.read(score.DATA / "m20/session.json")), end="")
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
            print("Both launchers and reference oracles passed")
