"""Phase attribution in two disposable, revision-pinned compiler checkouts."""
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
import score
from score import require
from session_cost import checkout

REVISION = "577c0a1d1ac2a16c868f593c552a09aabe66cd6b"
GROUPS = {
    "Freshness": ("inputs", "stamp"),
    "Frontend": ("check",),
    "IR and forms": ("ir", "forms"),
    "Worker and OTP": ("encode", "worker"),
    "Manifest and output": ("manifest", "metadata", "write"),
}
PARTS = sum(GROUPS.values(), ())
ARMS = ("stock", "probe")


def schedule():
    for i in range(5):
        for case in c.CASES[::1 if i % 2 == 0 else -1]:
            for arm in ARMS[::1 if (i + c.CASES.index(case)) % 2 == 0 else -1]:
                yield i, case, arm


def phases(spans, wall):
    require(tuple(s[0] for s in spans) == PARTS, "missing or reordered spans")
    last = 0
    costs = {}
    for key, start, end in spans:
        require(type(start) is int and type(end) is int and last <= start < end <= wall,
                "overlap or invalid timestamps")
        costs[key] = end-start
        last = end
    totals = [sum(costs[k] for k in group) for group in GROUPS.values()]
    return totals + [wall-sum(totals)]


def spread(ns):
    return f"{median(ns)/1e6:.3f} [{min(ns)/1e6:.3f}, {max(ns)/1e6:.3f}]"


def render(rows):
    require([tuple(row[:3]) for row in rows] == list(schedule()), "invalid schedule")
    sizes, samples, parts, details = {}, {}, {}, {}
    for _, case, arm, ready, first, repeats, size, records in rows:
        require(len(repeats) == 5 and all(type(v) is int and v > 0
                for v in [ready, first, size, *repeats]) and ready < first, "invalid times")
        require(sizes.setdefault(case, size) == size, "module size drift")
        samples.setdefault((case, arm), []).append(median(repeats))
        if arm == "stock":
            require(records == [], "instrumented stock")
            continue
        require(len(records) == 6, "need six profiles")
        phases(records[0], first-ready)
        costs = [phases(s, w) for s, w in zip(records[1:], repeats, strict=True)]
        details.setdefault(case, []).append([
            median(end-start for _, start, end in spans)
            for spans in zip(*records[1:], strict=True)])
        parts.setdefault(case, []).append([median(v) for v in zip(*costs, strict=True)])
    lines = ["| Case | Stock | Probe | Paired shift | Below 3 ms |",
             "|---|---:|---:|---:|---|"]
    for case in c.CASES:
        stock, probe = (samples[case, k] for k in ARMS)
        shift = [b-a for a, b in zip(stock, probe, strict=True)]
        verdict = "met" if max(stock) < 3_000_000 else "miss"
        lines.append(f"| {case} | {spread(stock)} | {spread(probe)} | {spread(shift)} | {verdict} |")
    lines.extend(["", "| Phase | Sensor | Route |", "|---|---:|---:|"])
    for j, name in enumerate([*GROUPS, "Unassigned"]):
        values = [spread([s[j] for s in parts[case]]) for case in c.CASES]
        lines.append(f"| {name} | {values[0]} | {values[1]} |")
    lines.extend(["", "| Span | Sensor | Route |", "|---|---:|---:|"])
    for j, name in enumerate(PARTS):
        values = [spread([s[j] for s in details[case]]) for case in c.CASES]
        lines.append(f"| {name} | {values[0]} | {values[1]} |")
    return "\n".join(lines)+"\n"


def normalize(events):
    n = len(PARTS)
    require(len(events) == 6*n, "incomplete session")
    require(all(b[1] >= a[2] for a, b in zip(events, events[1:])), "reordered events")
    return [[[key, start-events[i][1], end-events[i][1]]
             for key, start, end in events[i:i+n]] for i in range(0, len(events), n)]


def instrument(project, *, snapshot=False):
    # Only the pinned scratch archive is edited. The real compiler never sees a flag.
    build = project / "lib/ternlo/build_session.ex"
    c.replace(build, '    IO.puts("ready")', '''    :ets.new(:phase_events, [:named_table, :public, :ordered_set])
    IO.puts("ready")''')
    loop = '    loop(["--out", out, project], verify, worker, 100)'
    c.replace(build, loop, loop + '''
    rows = for {_, name, a, b} <- :ets.tab2list(:phase_events), do: [name, a, b]
    File.write!("_build/phases.json", JSON.encode!(rows), [:exclusive])
  end

  def measure(name, fun) do
    a = System.monotonic_time(:nanosecond)
    value = fun.()
    b = System.monotonic_time(:nanosecond)
    if name == "verify" do
      split = Process.delete(:phase_split)
      record("inputs", a, split)
      record("stamp", split, b)
    else
      record(name, a, b)
    end
    value
  end

  defp record(name, a, b) do
    :ets.insert(:phase_events, {System.unique_integer([:monotonic]), name, a, b})''')
    if not snapshot:
        c.replace(project / "bin/fast.exs", "if current != stamp.(sources.()), do: fail.()",
                  """inputs = sources.()
      Process.put(:phase_split, System.monotonic_time(:nanosecond))
      if current != stamp.(inputs), do: fail.()""")

    def wrap(path, key, expr):
        c.replace(path, expr, f'Ternlo.BuildSession.measure("{key}", fn -> {expr} end)')

    lib = project / "lib/ternlo"
    if not snapshot:
        wrap(build, "verify", "verify.()")
    c.replace(lib / "cli.ex", "{entries, plan} = checked_plan(path, queries)",
              '{entries, plan} = Ternlo.BuildSession.measure("check", fn -> checked_plan(path, queries) end)')
    wrap(lib / "project.ex", "ir", "IR.lower(checked, source)")
    wrap(lib / "backend.ex", "forms", "Forms.module(ir)")
    wrap(lib / "backend.ex", "encode", ":erlang.term_to_binary(forms)")
    wrap(lib / "backend.ex", "worker", "Ternlo.CodegenWorker.compile(pid, data)")
    wrap(project / "lib/ternlo.ex", "manifest", "Ternlo.Manifest.build(source, ir, beam)")
    wrap(lib / "artifacts.ex", "metadata", "Ternlo.Metadata.encode(a.manifest)")
    task = project / "lib/mix/tasks/ternlo.build.ex"
    write = task.read_text().split("    File.mkdir_p!(dir)")
    require(len(write) == 2 and write[1].endswith("  end\nend\n"), "output boundary drift")
    wrap(task, "write", "File.mkdir_p!(dir)"+write[1].removesuffix("  end\nend\n"))


def report(data):
    require(data["revision"] == REVISION, "wrong revision")
    require(data["inputs"] == score.read(score.DATA / "m20/builds.json")["inputs"],
            "wrong input identity")
    return render(data["rows"])


def compare(tmp, timed, revision, inject, decode, validate, summary, *,
            order=schedule, mode="worker-session"):
    deadline = time.monotonic()+550 if timed else None
    projects = {arm: checkout(tmp / arm, revision, deadline) for arm in ARMS}
    inject(projects["probe"])
    c.sources(tmp)
    sources = {(case, lang): (c.HERE if case == "sensor" else tmp) / (case+"."+lang)
               for case in c.CASES for lang in ("ternlo", "erl", "ex")}
    inputs = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources.values()}
    require(inputs == score.read(score.DATA / "m20/builds.json")["inputs"], "fixture drift")
    c.run(["erlc", "-Werror", "-o", tmp, c.HERE / "holdout_inputs.erl"], tmp, deadline)
    for project in projects.values():
        c.run([project / "bin/ternlo-fast", "prepare"], project, deadline)
    expected, rows = {}, []
    for i, case, arm in order():
        if not timed and i > 0:
            break
        project = projects[arm]
        out = tmp / f"{i}-{case}-{arm}"
        out.mkdir()
        args = resident.command("ternlo", project, sources[case, "ternlo"], out)
        args[1] = mode
        costs = resident.session(args, case, "ternlo", tmp, out, expected, deadline, timed)
        spans = []
        trace = project / "_build/phases.json"
        if arm == "probe":
            saved = tmp / f"{i}-{case}.json"
            trace.rename(saved)
            spans = decode(score.read(saved))
            for record, elapsed in zip(spans, [costs[1]-costs[0], *costs[2]], strict=True):
                validate(record, elapsed)
        else:
            require(not trace.exists(), "unexpected instrumentation")
        rows.append([i, case, arm, *costs, spans])
    if timed:
        resident.power()
        require(time.monotonic() < deadline, "expired campaign")
        data = dict(revision=revision, inputs=inputs, rows=rows)
        summary(data)
        return data


def campaign(tmp, timed):
    return compare(tmp, timed, REVISION, instrument, normalize, phases, report)


def main(run, summary, filename, description):
    parser = argparse.ArgumentParser(description=description)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--report", action="store_true")
    mode.add_argument("--measure", type=Path)
    args = parser.parse_args()
    if args.report:
        print(summary(score.read(score.DATA / "m20" / filename)), end="")
        raise SystemExit
    for key in ("ERL_FLAGS", "ERL_AFLAGS", "ERL_ZFLAGS", "ERL_COMPILER_OPTIONS",
                "ELIXIR_ERL_OPTIONS", "MIX_BUILD_PATH", "MIX_BUILD_ROOT", "MIX_ENV"):
        os.environ.pop(key, None)
    with tempfile.TemporaryDirectory() as directory:
        if args.measure:
            with args.measure.open("x") as fp:
                json.dump(run(Path(directory), True), fp)
                fp.write("\n")
        else:
            run(Path(directory), False)
            print("Stock and profiled compiler checks passed")


if __name__ == "__main__":
    main(campaign, report, "resident-profile.json", __doc__)
