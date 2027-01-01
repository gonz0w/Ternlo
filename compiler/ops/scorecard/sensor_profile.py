"""Measure sensor snapshot builds and attribute repeat time in a scratch probe."""
from statistics import median

import compile_cost as c
import resident_profile as base
import score
from score import require

REVISION = "7259ac66340b95dd50cebc38bfcfb2414438f099"
MODE = "snapshot-session"
PARTS = ("check", "ir", "forms", "encode", "worker", "manifest", "metadata", "write")


def schedule():
    for i in range(5):
        for arm in base.ARMS[::1 if i % 2 == 0 else -1]:
            yield i, "sensor", arm


def decode(events):
    # The worker returns a duration only. Its VM has a different clock origin.
    width = len(PARTS)+1
    require(len(events) == 6*width, "incomplete traces")
    records = []
    previous = None
    for i in range(0, len(events), width):
        spans = events[i:i+width]
        name, zero, otp = spans.pop(PARTS.index("worker"))
        require(name == "otp" and zero == 0, "missing worker measurement")
        origin = spans[0][1]
        require(previous is None or previous <= origin, "reordered builds")
        previous = spans[-1][2]
        records.append([otp, [[k, a-origin, b-origin] for k, a, b in spans]])
    return records


def account(record, wall):
    otp, spans = record
    require(tuple(s[0] for s in spans) == PARTS and spans[0][1] == 0, "wrong phases")
    costs = {}
    last = 0
    for key, start, stop in spans:
        require(type(start) is int and type(stop) is int and last <= start < stop <= wall,
                "invalid span")
        costs[key] = stop-start
        last = stop
    worker = costs.pop("worker")
    require(type(otp) is int and 0 < otp <= worker, "invalid OTP time")
    costs["OTP compilation"] = otp
    costs["Other worker time"] = worker-otp
    costs["Unassigned"] = wall-sum(costs.values())
    return costs


def render(rows):
    require([tuple(row[:3]) for row in rows] == list(schedule()), "wrong schedule")
    samples = {arm: [] for arm in base.ARMS}
    profiles = []
    for _, _, arm, ready, first, repeats, size, records in rows:
        require(len(repeats) == 5 and ready < first and size == rows[0][6] and
                all(type(v) is int and v > 0 for v in [ready, first, size, *repeats]),
                "bad times or size drift")
        samples[arm].append(median(repeats))
        if arm == "stock":
            require(records == [], "instrumented stock")
            continue
        require(len(records) == 6, "missing traces")
        account(records[0], first-ready)
        costs = [account(r, w) for r, w in zip(records[1:], repeats, strict=True)]
        profiles.append({k: median(row[k] for row in costs) for k in costs[0]})
    stock, probe = samples["stock"], samples["probe"]
    shift = [b-a for a, b in zip(stock, probe, strict=True)]
    verdict = "met" if max(stock) < 3_000_000 else "miss"
    lines = ["| Stock | Probe | Paired shift | Below 3 ms |", "|---:|---:|---:|---|",
             f"| {base.spread(stock)} | {base.spread(probe)} | {base.spread(shift)} | {verdict} |",
             "", "| Probe interval | Repeat (ms) |", "|---|---:|"]
    for name in sorted(profiles[0], key=lambda k: -median(r[k] for r in profiles)):
        lines.append(f"| {name} | {base.spread([r[name] for r in profiles])} |")
    return "\n".join(lines)+"\n"


def report(data):
    require(data["revision"] == REVISION and data["mode"] == MODE, "wrong compiler")
    require(data["inputs"] == score.read(score.DATA / "m20/builds.json")["inputs"],
            "wrong fixture identity")
    return render(data["rows"])


def instrument(project):
    base.instrument(project, snapshot=True)
    script = project / "priv/compile.escript"
    c.replace(script, "{ok, _, Beam, _} = compile:noenv_forms(Forms,",
              """Start = erlang:monotonic_time(nanosecond),
                {ok, _, Beam, _} = compile:noenv_forms(Forms,""")
    c.replace(script, "Parent ! {self(), Beam}", """Elapsed = erlang:monotonic_time(nanosecond) - Start,
                Parent ! {self(), Beam, Elapsed}""")
    c.replace(script, "{Pid, Beam} when", "{Pid, Beam, Ns} when")
    c.replace(script, "port_command(Port, Beam)", "port_command(Port, [<<Ns:64>>, Beam])")
    worker = project / "lib/ternlo/codegen_worker.ex"
    c.replace(worker, '''<<"FOR1", _::32, "BEAM", _::binary>> = beam}} ->
        {:reply, {:ok, beam}, port}''', '''<<ns::64, beam::binary>>}} ->
        <<"FOR1", _::32, "BEAM", _::binary>> = beam
        :ets.insert(:phase_events, {System.unique_integer([:monotonic]), "otp", 0, ns})
        {:reply, {:ok, beam}, port}''')


def campaign(tmp, timed):
    def validate(data):
        data["mode"] = MODE
        report(data)

    return base.compare(tmp, timed, REVISION, instrument, decode, account, validate,
                        order=schedule, mode=MODE)


if __name__ == "__main__":
    base.main(campaign, report, "sensor-profile.json", __doc__)
