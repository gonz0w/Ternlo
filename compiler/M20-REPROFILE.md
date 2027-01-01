# M20 · Where repeat builds spend their time after #170

Neither fixture met the goal. Sensor took 9.011 ms and route 8.069 ms.
Zero of ten stock session medians and zero of 50 individual stock repeats
fell below 3 ms. Both medians were over 5% above the earlier
[#170 candidate](M20-FRESHNESS.md) (8.091 and 6.667 ms). Flag that
variation for investigation. These are separate campaigns using the same
compiler implementation, so the difference cannot establish a code
regression. Both paired probe shifts span zero.

## What to try next

* Reduce filesystem calls. On the last task, metadata and reads each
  took roughly 1.6–1.7 ms against about 0.18 ms for hashing. Investigate
  whether a session can use one immutable compiler image with an explicit
  invalidation contract. Resolve how edits must be detected before
  adopting any change. Preserve rejection of backdated edits, substituted
  links, altered receipts and changed artifacts. Size and timestamp alone
  cannot establish freshness.
* Profile the rest of sensor in the same campaign as any proposed fix.
  Its other work alone took 4.121 ms in the probe. Route had just
  0.383 ms of headroom after its 2.617 ms of other work. Excluding the
  entire verifier is only an accounting exercise. It does not predict
  timings under a different implementation.

## Reading the profile

Only the unmodified compiler at `36ae4b1` counts toward the goal.
Each fixture needs all five session medians strictly below 3 ms before
rounding. Each session builds once, then handles five identical requests
using the same OTP worker. Repeat latency runs from sending a request
through receiving its acknowledgement. Startup, the first build, output
checks and shutdown are excluded. The driver overwrites the prior outputs
before each repeat to require regeneration.

Tables show milliseconds as the median [minimum, maximum] of five
session medians. The shift is probe minus stock within each round.
The two disposable copies use the same inputs and two schedulers per VM.
Round order alternates both fixtures and which copy runs first for each
fixture. The probe adds clocks, counters and result collection. Its
edited source and BEAM files also change the bytes being verified.
The shift includes those effects and host variation. It cannot calibrate
an exact stock breakdown.

The verifier checks directory entries before launching eight tasks.
Freshness includes setup and return, directories and the parallel window.
Other build work is the rest of the probe request, including protocol and
bookkeeping. Within the parallel window, follow the task that finishes
its checks last. Its pre-start time includes earlier task launches and
its own launch delay. Metadata, reads and hashing are elapsed times
inside that task and can include scheduling waits. The remainder covers
other task work including counter updates. Join tail includes packaging
and delivering results and waiting for all tasks to return.

Dispatch overlaps task execution. The three “All” rows sum work across
tasks and can exceed elapsed time. Never add them to the parallel window.
Individual intervals reconcile per request before taking medians.
Independently aggregated medians need not add up.

## Reproduce

From `compiler/`, run `python3 -B ops/scorecard/fresh_profile.py --report`
to render the [measurements](measurements/m20/fresh-profile.json).
Run `python3 -B ops/scorecard/test_fresh_profile.py` to verify the archive,
accounting and decision rule offline. Each row records round, case, arm,
ready and first output from launch in ns, repeat durations in ns, module
bytes and six verifier traces for the probe only. See the
[decoder](ops/scorecard/fresh_profile.py) for task fields.

Use a checkout with #170 in its history. Omitting flags runs one untimed
parity round. A fresh campaign requires owner approval. Use
`python3 -B ops/scorecard/fresh_profile.py --measure _build/new-profile.json`
with an unused path after 120 seconds on stable AC, normal memory
pressure and three consecutive CPU samples above 70% idle. Allow 2 GiB
scratch with 10 GiB free afterward. Use a 595-second watchdog, 550-second
internal deadline and 45-second operation limits. Stop on failure.

## Measurements

One local macOS campaign ran on 1 January 2027 from 20:36:10 to
20:36:43 UTC with Elixir 1.20.4 and OTP 29 (ERTS 17.0.5).
Idle samples were 78.18%, 79.34% and 78.31% after two minutes on AC.
Memory pressure was normal. Host load could vary after admission.
A separate idle observation during the run was 53.39%. No continuous
isolation is claimed. All 120 builds across 20 sessions passed artifact
and behavior checks. Worker reuse, exit and scratch cleanup were
verified. No retries. Setup and return includes the receipt, identity
and link checks. Inventory counts below cover the task files and parent
directories, excluding the separate receipt check.

| Case | Stock | Probe | Paired shift | Below 3 ms |
|---|---:|---:|---:|---|
| sensor | 9.011 [8.658, 9.205] | 9.051 [8.483, 9.313] | -0.104 [-0.528, 0.644] | miss |
| route | 8.069 [6.644, 8.774] | 7.453 [6.777, 8.670] | -0.049 [-1.063, 0.809] | miss |

Each probe checked 9 directories and 165 regular files containing 1,795,051 bytes.

| Interval | Sensor | Route |
|---|---:|---:|
| Freshness | 5.058 [4.702, 5.176] | 4.938 [4.530, 5.552] |
| Setup and return | 0.375 [0.350, 0.449] | 0.346 [0.259, 0.473] |
| Directories | 0.963 [0.798, 1.170] | 0.783 [0.720, 1.131] |
| Parallel window | 3.564 [3.492, 3.650] | 3.510 [3.394, 4.420] |
| Other build work | 4.121 [3.632, 4.261] | 2.617 [2.197, 2.884] |
| Dispatch interval | 0.016 [0.015, 0.021] | 0.018 [0.016, 0.020] |
| Last task pre-start | 0.041 [0.041, 0.056] | 0.041 [0.038, 0.046] |
| Last task launch delay | 0.035 [0.030, 0.043] | 0.033 [0.029, 0.036] |
| Last task metadata | 1.710 [1.606, 1.770] | 1.635 [1.577, 1.925] |
| Last task reads | 1.637 [1.515, 1.704] | 1.593 [1.468, 1.987] |
| Last task hashing | 0.181 [0.161, 0.208] | 0.176 [0.160, 0.237] |
| Last task remainder | 0.009 [0.008, 0.010] | 0.009 [0.008, 0.009] |
| Join tail | 0.012 [0.011, 0.020] | 0.014 [0.012, 0.015] |
| All metadata | 13.092 [12.279, 13.828] | 12.946 [12.253, 15.843] |
| All reads | 12.422 [11.717, 12.948] | 12.368 [11.481, 14.586] |
| All hashing | 1.202 [1.179, 1.225] | 1.189 [1.157, 1.227] |
