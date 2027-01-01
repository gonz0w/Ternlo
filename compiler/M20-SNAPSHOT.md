# M20 · Repeat builds with an immutable compiler

**Route met the 3 ms goal. Sensor missed it.** Snapshot sessions won
all ten paired repeat comparisons. Median paired savings were 68.47%
for route and 57.73% for sensor. All five route session medians and
all 25 individual route repeats were under 3 ms. Only two sensor
session medians and seven of 25 individual sensor repeats were under
3 ms. The middle sensor median was 3,055,500 ns. The slowest session
median was 3,121,459 ns.

Readiness was slower on both fixtures. The additional work moves compiler
loading and verification ahead of the first request. First output showed
no consistent benefit across the two workloads. Prefer this mode when
repeated builds justify startup and a fixed compiler is acceptable.
Next, profile sensor checking, lowering, OTP generation and output within
the snapshot session. These measurements do not isolate the remaining
cost or establish a latency guarantee for other projects.

## Which session should I use?

Use [snapshot-session](TOOLS.md#pin-a-compiler-for-one-session) for a
trusted project when you can restart to adopt compiler changes. Before
readiness the session validates the preparation, starts the private
worker, loads all compiler modules, retains runtime artifact bytes,
rechecks the preparation and removes the prepared module path. Changes
to compiler sources, outputs or receipts after that point do not
invalidate the running session. Keep the checkout stable through startup.
The tradeoff is extra startup work, resident memory and explicit restarts.
Memory consumption was not measured.

Use [worker-session](TOOLS.md#reuse-the-otp-code-generator) when compiler
changes must reject the next request. Both modes check project inputs
again and generate new output on each request. Neither provides a sandbox.

## Method

Compare the [#172 compiler](https://github.com/gonz0w/Ternlo/commit/3b0c476)
in worker-session with the [snapshot candidate](https://github.com/gonz0w/Ternlo/pull/175/commits/7e7f9c2ed7bcc9400608f786de37914f6451cd66)
in snapshot-session. Each uses two schedulers per VM. Five rounds rotate
fixture order and which mode goes first within each fixture. Every session
builds once and repeats five times. Overwrite prior artifacts before each
repeat to require regeneration. Check artifact bytes, fixture behavior,
worker reuse and worker exit outside timed requests.

Ready and first output both start at process launch. Repeat timing starts
at request write and ends at acknowledgement. Each repeat observation in
the table is a session median. Times are milliseconds and show median
[minimum, maximum] across the five sessions. Savings use the median
of round-paired percentage reductions relative to worker-session. A
fixture meets the goal only if all five unrounded candidate session
medians are strictly below 3 ms. Timing is excluded from CI.

## Reproduce

From `compiler/`, run `python3 -B ops/scorecard/snapshot_cost.py --report`
to render the [archive](measurements/m20/snapshot.json). Check it offline
with `python3 -B ops/scorecard/test_snapshot_cost.py`. For a checkout
without the candidate commit, fetch it with
`git fetch origin refs/pull/175/head`. Run the driver without flags for
one untimed parity round.

A new measurement requires separate owner approval. Append
`--measure _build/new-snapshot.json` to the driver with an unused path.
Require 120 seconds on stable AC, normal memory pressure, three consecutive
CPU samples above 70% idle, 2 GiB of scratch and 10 GiB free after peak.
Use a 595-second outer watchdog with a 550-second internal deadline and
45-second operation limits. Stop on failure without retries.

## Measurements

One macOS run on 1 January 2027 from 21:40:09 to 21:40:36 UTC used
Elixir 1.20.4 and OTP 29 (ERTS 17.0.5). AC power was stable for two
minutes before admission, memory pressure was normal and the last three
CPU samples were 91.41%, 94.80% and 93.60% idle. Admission checks do
not guarantee isolation throughout a run. All 120 builds across 20
sessions passed parity and behavior checks. Worker reuse, exit and
scratch cleanup were verified. No retries.

Baseline is worker-session. Candidate is snapshot-session. The
[previous profile](M20-REPROFILE.md) ran under different host load.
Use the paired baseline below for the improvement estimates.

| Case | Compiler | Ready | First output | Repeat |
|---|---|---:|---:|---:|
| sensor | baseline | 347.512 [346.093, 387.375] | 373.390 [372.842, 414.991] | 7.047 [6.965, 7.658] |
| sensor | candidate | 378.821 [370.537, 387.367] | 387.275 [378.991, 395.774] | 3.055 [2.884, 3.121] |
| route | baseline | 348.620 [346.590, 352.752] | 374.245 [371.354, 378.932] | 6.244 [6.053, 6.385] |
| route | candidate | 367.789 [365.826, 373.373] | 374.963 [372.649, 380.513] | 1.950 [1.948, 1.989] |

| Case | First saving | Repeat saving | Repeat pair wins | Under 3 ms |
|---|---:|---:|---:|---|
| sensor | -2.52% | 57.73% | 5/5 | miss |
| route | -0.22% | 68.47% | 5/5 | met |
