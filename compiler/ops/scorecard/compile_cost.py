"""One authorized local compilation comparison. Default is an untimed smoke test."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

from score import require

HERE = Path(__file__).resolve().parent
BUILDS = {"base": "f5a1e5240a0393e6dfc7b362afd2c023c90e2c50",
          "single": "836f66b0689c607dbed59157b184cc309113d469"}
LANGS = ("base", "elixir", "single", "erlang")
CASES = ("sensor", "route")


def schedule():
    for i in range(5):
        for case in CASES[::1 if i % 2 == 0 else -1]:
            start = (i + CASES.index(case)*2) % len(LANGS)
            for lang in LANGS[start:] + LANGS[:start]:
                yield i, case, lang


def validate(rows, probes):
    require([tuple(r[:3]) for r in rows] == list(schedule()), "missing or reordered build")
    require([tuple(r[:2]) for r in probes] == [(c, b) for c in CASES for b in BUILDS],
            "missing probe")
    for records, n in ((rows, 3), (probes, 2)):
        for row in records:
            require(len(row) == 6 and all(type(v) is int and v > 0 for v in row[n:]), "invalid cost")
    for _, _, wall, checks, compiler, write in probes:
        require(wall > checks + compiler + write, "impossible phase total")


def run(args, cwd, deadline, *, timed=False):
    if timed:
        power = subprocess.check_output(["pmset", "-g", "batt"], timeout=3)
        require(b"AC Power" in power, "AC power required")
    timeout = 45 if deadline is None else min(45, deadline - time.monotonic())
    require(timeout > 0, "deadline expired")
    start = time.monotonic_ns() if timed else None
    result = subprocess.run(args, cwd=cwd, capture_output=True, timeout=timeout, check=True)
    return (time.monotonic_ns() - start if timed else None), result


def checkout(tmp, lang, deadline):
    project = tmp / lang
    project.mkdir()
    _, archive = run(["git", "archive", "--format=tar", BUILDS[lang], "compiler/bin",
                      "compiler/mix.exs", "compiler/lib", "compiler/priv", "compiler/src"],
                     HERE.parents[2], deadline)
    subprocess.run(["tar", "-xf", "-"], input=archive.stdout, cwd=project, check=True, timeout=10)
    return project / "compiler"


def sources(tmp):
    # Remove the unmatched fault example and profiler from the route benchmark.
    for ext, marker in (("ternlo", "pub pure fn checked"), ("erl", "profile() ->"), ("ex", None)):
        filename = "route." + ext
        text = (HERE / filename).read_text()
        if marker:
            require(text.count(marker) == 1, "route input changed")
            text = text.split(marker)[0].replace("choose/2, profile/0", "choose/2")
        (tmp / filename).write_text(text)


def command(projects, tmp, out, case, lang):
    root = HERE if case == "sensor" else tmp
    if lang in BUILDS:
        return [projects[lang] / "bin/ternlo", "build", "--out", out, root / (case + ".ternlo")]
    if lang == "erlang":
        return ["erlc", "-Werror", "-o", out, root / (case + ".erl")]
    return ["elixirc", "--warnings-as-errors", "-o", out, root / (case + ".ex")]


def check(out, case, lang, tmp, deadline):
    module = ("bench." + case if lang in BUILDS else
              "Elixir." + case.title() if lang == "elixir" else case)
    expr = ("ok=holdout_inputs:check(M)" if case == "sensor" else
            "[R=M:choose(C,L) || {C,L,R} <- [{1,49,{some,1}},{1,50,none},"
            "{1,89,none},{1,90,{some,2}},{2,0,{some,3}},{0,0,none}]]")
    run(["erl", "+S", "1:1", "-noshell", "-pa", out, tmp, "-eval",
         f"M='{module}',{expr},halt()."], tmp, deadline)
    beam = (out / (module + ".beam")).read_bytes()
    files = {p.name: p.read_bytes() for p in out.iterdir()}
    return len(beam), files


def replace(path, old, new):
    text = path.read_text()
    require(text.count(old) == 1, "probe target changed")
    path.write_text(text.replace(old, new))


def instrument(project, lang):
    # Only after all measured builds. Wrap the same compile task in the old
    # launcher's first VM and in the new launcher's single VM.
    mix = project / "mix.exs"
    call = 'Mix.Task.run("compile", ["--warnings-as-errors"])'
    probe = ('{check_us, result} = :timer.tc(fn -> ' + call + ' end)\n'
             '    IO.puts(:stderr, "check_us=#{check_us}")\n    result')
    if lang == "base":
        replace(mix, "deps: []", 'deps: [], aliases: ["probe.compile": &probe/1]')
        replace(mix, "  def project", "  defp probe(_) do\n    " + probe + "\n  end\n\n  def project")
        replace(project / "bin/ternlo", "mix compile --warnings-as-errors", "mix probe.compile")
    else:
        replace(mix, call, probe)
    task = project / "lib/mix/tasks/ternlo.build.ex"
    replace(task, "    File.mkdir_p!(dir)", """    IO.puts(:stderr, "compiler_us=#{us}")
    start = System.monotonic_time(:nanosecond)
    File.mkdir_p!(dir)""")
    replace(task, "    end\n  end\nend", """    end
    IO.puts(:stderr, "write_ns=#{System.monotonic_time(:nanosecond) - start}")
  end
end""")


def phases(stderr):
    values = []
    for label, factor in ((b"check_us", 1000), (b"compiler_us", 1000), (b"write_ns", 1)):
        found = re.findall(b"^" + label + b"=([0-9]+)$", stderr, re.M)
        require(len(found) == 1, "missing phase")
        values.append(int(found[0])*factor)
    return values


def campaign(tmp, timed):
    deadline = time.monotonic() + 550 if timed else None
    projects = {lang: checkout(tmp, lang, deadline) for lang in BUILDS}
    sources(tmp)
    run(["erlc", "-Werror", "-o", tmp, HERE / "holdout_inputs.erl"], tmp, deadline)
    expected, rows, probes = {}, [], []

    def build(tag, case, lang, measure, repeat):
        out = tmp / f"{tag}-{case}-{lang}"
        out.mkdir()
        args = command(projects, tmp, out, case, lang)
        elapsed, result = run(args, projects.get(lang, tmp), deadline, timed=measure)
        size, files = check(out, case, lang, tmp, deadline)
        key = case, "ternlo" if lang in BUILDS else lang
        require(expected.setdefault(key, files) == files, "inconsistent build")
        if repeat:
            again, _ = run(args, projects.get(lang, tmp), deadline, timed=measure)
            require((size, files) == check(out, case, lang, tmp, deadline), "repeat mismatch")
            rows.append([tag, case, lang, elapsed, again, size])
        return elapsed, result.stderr

    for case in CASES:
        for lang in LANGS:
            build("warm", case, lang, False, False)
    if timed:
        for i, case, lang in schedule():
            build(i, case, lang, True, True)
    for lang in BUILDS:
        instrument(projects[lang], lang)
        build("probe-warm", "sensor", lang, False, False)
    for case in CASES:
        for lang in BUILDS:
            wall, stderr = build("probe", case, lang, timed, False)
            probes.append([case, lang, wall, *phases(stderr)])
    if timed:
        require(b"AC Power" in subprocess.check_output(["pmset", "-g", "batt"], timeout=3),
                "AC power lost")
        validate(rows, probes)
        return dict(revisions=BUILDS, rows=rows, probes=probes,
                    inputs={p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                            for root, case in [(HERE, "sensor"), (tmp, "route")]
                            for p in sorted(root.glob(case + ".*")) if p.suffix in (".ex", ".erl", ".ternlo")})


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
            print("Build, output and phase probe checks passed")
