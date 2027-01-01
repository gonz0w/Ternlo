# M20 · Where persistent build time goes

Neither example reached the goal. Unmodified repeat builds took a
median 11.301 ms for sensor and 10.521 ms for route. None of the 50
individual stock repeats was below 3 ms. Both results are lower than
the historical #163 medians, but these were separate campaigns with
the same compiler. This experiment made no performance change.

**Check freshness first.** It accounted for 75.6% of instrumented
sensor time and 81.7% of route time. Checking source inputs and
checking the prepared compiler each took several milliseconds.
The instrumented sensor runs also showed a positive paired shift of
1.732 ms. Treat these shares as estimates for the probe arm.

Subtracting freshness leaves 3.044 ms on sensor and 1.897 ms on route.
For these figures, divide freshness by wall time for the share or
subtract it from wall time for the remainder, request by request.
Then take the median within each session and across sessions. The
remainder is a diagnostic calculation. It is not a measured speedup
or a proposal to skip verification.

## Recommended next experiments

1. Profile filesystem traversal, reads and hashing inside both halves of
   freshness verification. Prototype a smaller verified compiler input
   set or a session-owned immutable snapshot only after defining how
   edits invalidate a session. Preserve detection of backdated changes,
   missing files, changed links and damaged compiler outputs.
2. For sensor, separate OTP compilation from worker transport before
   changing the worker protocol. At 1.618 ms combined, they form the
   second-largest phase. Keep process isolation and byte parity.
3. Recheck the same stock target after each reviewed change. Optimizing
   IR generation first would address less than 0.05 ms on each fixture.

## Campaign record

One local macOS campaign ran from 19:36:05 to 19:36:33 UTC on 1 January
2027 using Elixir 1.20.4 and OTP 29 (ERTS 17.0.5). The host passed two
minutes of AC sampling, normal memory pressure and CPU idle samples of
90.30%, 93.37% and 93.39%. Those checks cannot guarantee continuous
host isolation. All 120 builds across 20 sessions passed output checks.
All worker identity and exit checks passed. No rounds were retried or
discarded.

## How the five phases are measured

The [controller](ops/scorecard/resident_profile.py) prepares two disposable
archives of the same [#163 revision](M20-RESIDENT.md), `577c0a1`.
Only one archive receives probes. The compiler in the repository is
unchanged. Each probe reads the same host VM monotonic clock before
and after the operation. An in-memory table collects the events from
the serial tasks. It is written after the last build, on quit.
The controller rejects missing, reordered or overlapping spans.

| Phase | Recorded spans | Included work |
|---|---|---|
| Freshness | inputs, stamp | Read the receipt and inspect compiler sources and toolchain, then check the resource link, hash prepared output and compare the stamp. |
| Frontend | check | Discover and read sources, parse and semantically check the project. |
| IR and forms | ir, forms | Lower checked code to typed IR and construct Erlang abstract forms. |
| Worker and OTP | encode, worker | Serialize forms and wait for the isolated worker to return a compiled BEAM. |
| Manifest and output | manifest, metadata, write | Construct and encode metadata, check the destination, write files and report progress. |

Worker elapsed time includes transport and OTP compilation. The probes
cannot separate those two costs. Unassigned time is the client wall time
minus the five disjoint phase totals for each request. It includes the
client pipes, scheduling, instrumentation bookkeeping and other unmeasured
work. It is not an estimate of probe overhead.

## How to read the results

The [#163 driver](ops/scorecard/resident.py) uses the frozen sensor and
route inputs. Each session launches a new `worker-session` and does one
first build followed by five requests in the same session. Before each
repeat the driver replaces the previous artifacts with invalid bytes.
After every build it checks the complete output inventory byte for byte
across both arms, exercises behavior in a separate VM and checks worker
identity. It verifies session and worker exit. These checks are outside
the request interval.

Five rounds alternate case order and which arm goes first within each
case. Each arm leads five of the ten pairs. The first build is preserved
in the [raw data](measurements/m20/resident-profile.json) and excluded
from repeat results. Each table cell reports the median and range across
five session medians in milliseconds. Phase totals are computed per
request before taking medians. Independently calculated medians need
not sum to the median wall time. Paired shift is the instrumented median
minus the stock median within each round. It includes run-to-run variation
and any instrumentation cost. Only unmodified sessions determine the goal.
All five unrounded session medians must be strictly below 3 ms per fixture.

Raw rows contain the round, case, arm, readiness, first output, five repeat
durations, module size in bytes and six span lists for the probe arm.
Times are nanoseconds. Span start and end offsets are relative to the
first probe in each request. No time threshold runs in CI.

## Reproduction

From `compiler/`, render the archived tables with
`python3 -B ops/scorecard/resident_profile.py --report` and check them
with `python3 -B ops/scorecard/test_resident_profile.py`. With the pinned
revision available, `python3 -B ops/scorecard/resident_profile.py` checks
24 outputs without collecting a scorecard. For trusted fixtures only.

New timing needs owner approval, two minutes of stable AC, three
consecutive samples above 70% idle and normal memory pressure. Only then
append `--measure _build/new-profile.json` using a fresh path with a
595-second external watchdog, 550-second internal deadline and 45-second
operation limits. Stop on failure without retries.

| Case | Stock | Probe | Paired shift | Below 3 ms |
|---|---:|---:|---:|---|
| sensor | 11.301 [11.117, 13.353] | 13.514 [11.261, 13.893] | 1.732 [0.053, 2.529] | miss |
| route | 10.521 [10.227, 12.944] | 10.445 [10.199, 10.793] | -0.123 [-2.533, 0.389] | miss |

| Phase | Sensor | Route |
|---|---:|---:|
| Freshness | 10.245 [8.398, 10.917] | 8.579 [8.293, 8.904] |
| Frontend | 0.424 [0.380, 0.476] | 0.333 [0.323, 0.348] |
| IR and forms | 0.049 [0.048, 0.051] | 0.040 [0.040, 0.040] |
| Worker and OTP | 1.618 [1.596, 2.035] | 0.686 [0.683, 0.689] |
| Manifest and output | 0.649 [0.573, 0.688] | 0.516 [0.508, 0.571] |
| Unassigned | 0.318 [0.301, 0.337] | 0.301 [0.294, 0.307] |

| Span | Sensor | Route |
|---|---:|---:|
| inputs | 5.295 [4.119, 5.451] | 4.171 [4.029, 4.309] |
| stamp | 4.982 [4.278, 5.482] | 4.421 [4.265, 4.627] |
| check | 0.424 [0.380, 0.476] | 0.333 [0.323, 0.348] |
| ir | 0.034 [0.034, 0.035] | 0.026 [0.026, 0.026] |
| forms | 0.014 [0.014, 0.017] | 0.014 [0.013, 0.014] |
| encode | 0.009 [0.008, 0.009] | 0.006 [0.006, 0.006] |
| worker | 1.609 [1.586, 2.026] | 0.680 [0.677, 0.683] |
| manifest | 0.015 [0.014, 0.016] | 0.013 [0.013, 0.014] |
| metadata | 0.026 [0.026, 0.027] | 0.016 [0.016, 0.016] |
| write | 0.609 [0.534, 0.650] | 0.490 [0.481, 0.541] |
