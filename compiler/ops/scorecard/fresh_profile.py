"""Reprofile the bounded parallel verifier in a disposable archive only."""
from statistics import median

import compile_cost as c
import resident_profile as base
import score
from score import require

REVISION = "36ae4b1b46ea2643381ca3d69c05ff5b7c135239"


def account(trace, wall):
    dirs, files, dispatched, joined, end, count, tasks = trace
    require(all(type(v) is int for v in trace[:-1]) and
            0 < dirs < files <= dispatched <= joined <= end <= wall and count > 0,
            "invalid serial boundaries")
    require(len(tasks) == 8, "incomplete task set")
    previous = files
    for task in tasks:
        launch, start, stop, stat, read, digest, n, size = task
        require(all(type(v) is int for v in task) and
                previous <= launch <= dispatched and launch <= start < stop <= joined and
                min(stat, read, digest, n, size) > 0 and stat+read+digest <= stop-start,
                "invalid task intervals")
        previous = launch
    last = max(tasks, key=lambda t: t[2])
    launch, start, stop, stat, read, digest, _, _ = last
    return {
        "Freshness": end,
        "Setup and return": dirs+end-joined,
        "Directories": files-dirs,
        "Parallel window": joined-files,
        "Other build work": wall-end,
        "Dispatch interval": dispatched-files,
        "Last task pre-start": start-files,
        "Last task launch delay": start-launch,
        "Last task metadata": stat,
        "Last task reads": read,
        "Last task hashing": digest,
        "Last task remainder": stop-start-stat-read-digest,
        "Join tail": joined-stop,
        "All metadata": sum(t[3] for t in tasks),
        "All reads": sum(t[4] for t in tasks),
        "All hashing": sum(t[5] for t in tasks),
    }


def render(rows):
    require([tuple(row[:3]) for row in rows] == list(base.schedule()), "wrong schedule")
    sizes, samples, profiles = {}, {}, {}
    inventory = None
    for _, case, arm, ready, first, repeats, size, traces in rows:
        require(len(repeats) == 5 and all(type(v) is int and v > 0
                for v in [ready, first, size, *repeats]) and ready < first, "bad times")
        require(sizes.setdefault(case, size) == size, "size drift")
        samples.setdefault((case, arm), []).append(median(repeats))
        if arm == "stock":
            require(traces == [], "instrumented stock")
            continue
        require(len(traces) == 6, "missing build traces")
        totals = []
        for trace, elapsed in zip(traces, [first-ready, *repeats], strict=True):
            totals.append(account(trace, elapsed))
            current = (trace[5], [(t[6], t[7]) for t in trace[-1]])
            if inventory is None:
                inventory = current
            require(inventory == current, "file coverage drift")
        profiles.setdefault(case, []).append({
            k: median(row[k] for row in totals[1:]) for k in totals[0]})
    lines = ["| Case | Stock | Probe | Paired shift | Below 3 ms |", "|---|---:|---:|---:|---|"]
    for case in c.CASES:
        stock, probe = (samples[case, k] for k in base.ARMS)
        shift = [b-a for a, b in zip(stock, probe, strict=True)]
        verdict = "met" if max(stock) < 3_000_000 else "miss"
        lines.append(f"| {case} | {base.spread(stock)} | {base.spread(probe)} | "
                     f"{base.spread(shift)} | {verdict} |")
    count, batches = inventory
    lines += ["", f"Each probe checked {count} directories and {sum(n for n, _ in batches)} "
              f"regular files containing {sum(b for _, b in batches):,} bytes.", "",
              "| Interval | Sensor | Route |", "|---|---:|---:|"]
    for name in profiles["sensor"][0]:
        a, b = [base.spread([v[name] for v in profiles[case]]) for case in c.CASES]
        lines.append(f"| {name} | {a} | {b} |")
    return "\n".join(lines)+"\n"


def report(data):
    require(data["revision"] == REVISION, "wrong revision")
    require(data["inputs"] == score.read(score.DATA / "m20/builds.json")["inputs"],
            "wrong fixtures")
    return render(data["rows"])


def instrument(project):
    session = project / "lib/ternlo/build_session.ex"
    path = project / "lib/ternlo/freshness.ex"
    loop = '    loop(["--out", out, project], verify, worker, 100)'
    c.replace(session, loop, loop+'''
    rows = Enum.reverse(Process.get(:profiles))
    File.write!("_build/phases.json", JSON.encode!(rows), [:exclusive])''')
    c.replace(session, "        verify.()", '''        origin = System.monotonic_time(:nanosecond)
        Process.put(:origin, origin)
        verify.()
        finish = System.monotonic_time(:nanosecond) - origin
        [dirs, files, dispatched, joined, count, tasks] = Process.delete(:profile)
        row = [dirs, files, dispatched, joined, finish, count, tasks]
        Process.put(:profiles, [row | Process.get(:profiles, [])])''')
    c.replace(path, "fn -> Enum.all?(dirs, &same?/1) and check_files(batches) end", '''fn ->
      origin = Process.get(:origin)
      d = now() - origin
      ok = Enum.all?(dirs, &same?/1)
      f = now() - origin
      ok and check_files(batches, origin, d, f, length(dirs))
    end''')
    c.replace(path, '''  defp check_files(batches) do
    tasks =
      Enum.map(batches, fn entries -> Task.async(fn -> Enum.all?(entries, &same?/1) end) end)

    tasks |> Task.await_many(:infinity) |> Enum.all?()
  end''', '''  defp now, do: System.monotonic_time(:nanosecond)

  defp check_files(batches, origin, d, f, count) do
    tasks = Enum.map(batches, fn entries ->
      launch = now() - origin
      Task.async(fn ->
        start = now() - origin
        ok = Enum.all?(entries, &same?/1)
        stop = now() - origin
        {ok, [launch, start, stop, Process.get(:stat), Process.get(:read),
              Process.get(:hash), length(entries), Process.get(:bytes)]}
      end)
    end)
    dispatched = now() - origin
    results = Task.await_many(tasks, :infinity)
    joined = now() - origin
    {checks, records} = Enum.unzip(results)
    Process.put(:profile, [d, f, dispatched, joined, count, records])
    Enum.all?(checks)
  end

  defp measure(key, run) do
    a = now()
    value = run.()
    elapsed = now() - a
    Process.put(key, Process.get(key, 0) + elapsed)
    value
  end''')
    for key, expr in (("stat", ":file.read_link_info(path, [:raw, time: :posix])"),
                      ("read", ":file.read_file(path, [:raw])"),
                      ("hash", ":crypto.hash(:sha256, data) == expected")):
        c.replace(path, expr, f"measure(:{key}, fn -> {expr} end)")
    c.replace(path, "{:ok, data} -> measure", '''{:ok, data} ->
        Process.put(:bytes, Process.get(:bytes, 0) + byte_size(data))
        measure''')


def decode(rows):
    require(len(rows) == 6, "incomplete session")
    return rows


def campaign(tmp, timed):
    return base.compare(tmp, timed, REVISION, instrument, decode, account, report)


if __name__ == "__main__":
    base.main(campaign, report, "fresh-profile.json", __doc__)
