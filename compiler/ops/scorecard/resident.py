"""Matched foreground build requests for #163. Default to untimed checks."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import select
from statistics import median
import subprocess
import tempfile
import time

import compile_cost as c
from compile_report import spread
import score
from score import require
from session_cost import checkout

REVISION = "ce8d045f232101ada3be8daa48153e86014d25a1"
LANGS = ("ternlo", "elixir", "erlang")
MODES = ("first", "repeat")


def schedule():
    for i in range(5):
        for case in c.CASES[::1 if i % 2 == 0 else -1]:
            start = (i + c.CASES.index(case)) % 3
            for lang in LANGS[start:] + LANGS[:start]:
                yield i, case, lang


def render(rows):
    require([tuple(r[:3]) for r in rows] == list(schedule()), "invalid order")
    sizes = {}
    for _, case, lang, ready, first, repeats, size in rows:
        require(isinstance(repeats, list) and len(repeats) == 5, "need five repeats")
        require(all(type(v) is int and v > 0 for v in (ready, first, size, *repeats))
                and ready < first, "bad measurement")
        require(sizes.setdefault((case, lang), size) == size, "module size drift")
    lines = ["| Case | Language | Ready | First output | Repeat | Module bytes |",
             "|---|---|---:|---:|---:|---:|"]
    ratios = ["| Case | Build | vs Elixir | vs Erlang | vs faster | Finding |",
              "|---|---|---:|---:|---:|---|"]
    for case in c.CASES:
        groups = {}
        for lang in LANGS:
            group = [r for r in rows if r[1:3] == [case, lang]]
            ready = [r[3]/1e6 for r in group]
            first = [r[4]/1e6 for r in group]
            repeat = [median(r[5])/1e6 for r in group]
            groups[lang] = first, repeat
            lines.append(f"| {case} | {lang} | {spread(ready)} | {spread(first)} | "
                         f"{spread(repeat)} | {group[0][6]} |")
        for index, mode in enumerate(MODES):
            t, x, e = [groups[k][index] for k in LANGS]
            values = score.ratios(t, x, e)
            ratios.append(f"| {case} | {mode} | {spread(score.ratios(t,x,x))} | "
                          f"{spread(score.ratios(t,e,e))} | {spread(values)} | "
                          f"{score.verdict(values)} |")
    return "\n".join([*lines, "", *ratios, ""])


def command(lang, project, source, out):
    if lang == "ternlo":
        return [project / "bin/ternlo-fast", "worker-session", "--out", out, source]
    if lang == "elixir":
        return ["elixir", "--erl", "+S 2:2", c.HERE / "resident.exs", source, out]
    return ["escript", c.HERE / "resident.escript", source, out]


def expect(p, reply, deadline):
    limit = min(deadline or float("inf"), time.monotonic()+45)
    for byte in reply:
        require(select.select([p.stdout], [], [], max(0, limit-time.monotonic()))[0],
                "reply timeout")
        require(p.stdout.read(1) == bytes([byte]), "unexpected reply")


def child(parent):
    text = subprocess.check_output(["ps", "-axww", "-o", "ppid=,pid=,args="],
                                   text=True, errors="replace", timeout=3)
    rows = [fields for line in text.splitlines() if len(fields := line.split(None, 2)) == 3]
    owners = {parent}
    owners.update(int(pid) for ppid, pid, cmd in rows
                  if int(ppid) == parent and "erl_child_setup" in cmd)
    pid, = [int(pid) for ppid, pid, cmd in rows if int(ppid) in owners and "compile.escript" in cmd]
    return pid


def power():
    require(b"AC Power" in subprocess.check_output(["pmset", "-g", "batt"], timeout=3),
            "AC power lost")


def session(args, case, lang, tmp, out, expected, deadline, timed):
    def begin():
        if timed:
            power()
        return time.monotonic_ns()

    start = begin()
    with subprocess.Popen(args, cwd=tmp, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          bufsize=0) as p:
        try:
            expect(p, b"ready\n", deadline)
            ready = time.monotonic_ns()-start
            durations = []
            pid = None
            for index in range(6):
                if index:
                    # Demand regeneration even when the input is unchanged.
                    for name in expected[case, lang]:
                        (out / name).write_bytes(b"replace me")
                    start = begin()
                require(p.stdin.write(b"build\n") == 6, "short request")
                expect(p, b"ok\n", deadline)
                durations.append(time.monotonic_ns()-start)
                require(durations[-1] < 45_000_000_000, "slow operation")
                size, files = c.check(out, case, "base" if lang == "ternlo" else lang,
                                      tmp, deadline)
                require(expected.setdefault((case, lang), files) == files, "output drift")
                if lang == "ternlo":
                    current = child(p.pid)
                    require(pid is None or pid == current, "worker changed")
                    pid = current
            p.stdin.write(b"quit\n")
            require(p.wait(timeout=min(45, (deadline or float("inf"))-time.monotonic())) == 0,
                    "shutdown failed")
            if pid:
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    pass
                else:
                    raise ValueError("worker still present")
            return ready, durations[0], durations[1:], size
        finally:
            if p.poll() is None:
                p.kill()


def campaign(tmp, timed):
    deadline = time.monotonic()+550 if timed else None
    project = checkout(tmp / "project", REVISION, deadline)
    c.sources(tmp)
    sources = {(case, lang): (c.HERE if case == "sensor" else tmp) / (case+"."+ext)
               for case in c.CASES for lang, ext in zip(LANGS, ("ternlo", "ex", "erl"), strict=True)}
    inputs = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources.values()}
    require(inputs == score.read(score.DATA / "m20/builds.json")["inputs"], "fixture drift")
    c.run(["erlc", "-Werror", "-o", tmp, c.HERE / "holdout_inputs.erl"], tmp, deadline)
    c.run([project / "bin/ternlo-fast", "prepare"], project, deadline)
    expected = {}
    rows = []
    for i, case, lang in schedule():
        if i > 0 and not timed:
            break
        out = tmp / f"{i}-{case}-{lang}"
        out.mkdir()
        args = command(lang, project, sources[case, lang], out)
        costs = session(args, case, lang, tmp, out, expected, deadline, timed)
        if timed:
            rows.append([i, case, lang, *costs])
    if timed:
        power()
        require(time.monotonic() < deadline, "campaign deadline")
        data = dict(revision=REVISION, inputs=inputs, rows=rows)
        report(data)
        return data


def report(data):
    require(data["revision"] == REVISION, "wrong revision")
    require(data["inputs"] == score.read(score.DATA / "m20/builds.json")["inputs"],
            "wrong fixtures")
    return render(data["rows"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--measure", type=Path)
    mode.add_argument("--report", action="store_true")
    args = parser.parse_args()
    if args.report:
        print(report(score.read(score.DATA / "m20/resident.json")), end="")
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
            print("Resident compiler checks passed")
