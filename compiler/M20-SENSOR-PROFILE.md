# M20 · Sensor compilation inside a snapshot session

**Sensor missed the 3 ms goal in all five stock sessions.** The middle
session median was 3.129 ms. Only one of 25 individual stock repeats was
under 3 ms. The slowest session median was 3,417,792 ns, so matching
that session would require saving more than 0.417792 ms to pass.
The earlier #174 run passed two sessions. These separate runs used the
same implementation under different conditions and cannot establish a
regression.

## Where to optimize

The OTP compiler call was the largest measured interval at 1.544 ms,
followed by output at 0.655 ms and the frontend at 0.448 ms. The rest
of the worker call took 0.106 ms. Eliminating communication alone looks
unlikely to close the gap. The paired probe shifts span zero, so treat
these measurements as guidance for the next experiment.

Test a bounded, session-local cache of the last successful code generation
result keyed by exact serialized forms inside the fixed compiler session.
Keep checking the project and regenerating outputs. Require changed forms
to miss, preserve worker limits and failure behavior, and compare identical
builds with edits that require fresh compilation. Report hits and misses
separately so a cache hit cannot be mistaken for faster OTP compilation.
This profile introduces no cache or compiler changes.

## What the clocks measure

The [snapshot comparison](M20-SNAPSHOT.md) found a remaining sensor
miss. This run measures only that fixture at the same compiler revision
(`7259ac6`). Both copies use [snapshot-session](TOOLS.md#pin-a-compiler-for-one-session)
and two schedulers per VM. Five rounds alternate which copy runs first.
Each session makes a first build and five repeat requests. The driver
overwrites previous output before each repeat and verifies regenerated
bytes and behavior afterward. It checks worker reuse and successful
exit. Request timing starts before writing the command and ends at the
acknowledgement. Startup, the first build and external validation are
excluded from repeat measurements.

Only stock decides the goal. All five unrounded session medians must
be strictly below 3 ms. Tables report milliseconds as median [minimum,
maximum] across those session medians. Paired shift is probe minus stock
within each round. It includes run variation as well as instrumentation.
Do not subtract the shift from individual phases.

## Interpret the probe intervals

* **check** covers input discovery and reading, parsing, resolution and
  checking through the checked build plan.
* **ir**, **forms** and **encode** cover lowering, Erlang abstract forms
  and serialization of the worker request respectively.
* **OTP compilation** times the call to `compile:noenv_forms/2` inside the
  private worker. The disposable worker prefixes the BEAM reply with a
  64-bit elapsed duration. The receiver removes it before using the BEAM.
  No absolute clocks are compared between VMs.
* **Other worker time** is the enclosing worker call minus OTP compilation.
  It includes transport, scheduling, request decoding, symbol conversion
  and probe overhead.
* **manifest**, **metadata** and **write** cover manifest construction,
  metadata encoding and output directory and file operations including
  diagnostics.
* **Unassigned** is remaining request time, including command handling,
  task scheduling outside the worker call, gaps and recording overhead.

Intervals account for each request once. Their independent medians need
not sum to the median total. The probe changes only a disposable copy.
Its elapsed intervals include waiting and cannot establish CPU usage.

## Reproduce

From `compiler/`, run `python3 -B ops/scorecard/sensor_profile.py --report`
to regenerate the tables from the [archive](measurements/m20/sensor-profile.json).
Run `python3 -B ops/scorecard/test_sensor_profile.py` for offline validation.
With the pinned commit available locally, omit flags for one untimed
parity round. Shared fixture preparation checks the frozen input set.
Only sensor is built in measured sessions.

New timing requires separate owner approval. Use the driver with
`--measure _build/new-sensor-profile.json` and an unused path. Require
120 seconds of stable AC, normal memory pressure and three consecutive
samples above 70% CPU idle. Allow 2 GiB scratch with 10 GiB free after
peak, a 595-second watchdog, 550 seconds internally and 45 seconds per
operation. Stop on failure without retries. CI checks the archived
result offline.

## Results

One local macOS campaign with Elixir 1.20.4 and OTP 29 (ERTS 17.0.5)
ran on 1 January 2027 from 23:27:15 to 23:27:30 UTC. Two earlier
admission windows ended before launch. Passive monitoring recorded
1,279 seconds of AC power before admission, normal memory pressure and
CPU idle readings of 83.43%, 73.35% and 70.47%. The host was shared.
Admission does not guarantee continuous isolation. All 60 builds in ten
sessions passed output and behavior checks. Worker reuse, exit and
scratch cleanup were verified. There was no timed retry.

| Stock | Probe | Paired shift | Below 3 ms |
|---:|---:|---:|---|
| 3.129 [3.061, 3.418] | 3.202 [3.123, 3.509] | 0.022 [-0.216, 0.398] | miss |

| Probe interval | Repeat (ms) |
|---|---:|
| OTP compilation | 1.544 [1.532, 1.902] |
| write | 0.655 [0.606, 0.716] |
| check | 0.448 [0.433, 0.455] |
| Unassigned | 0.310 [0.308, 0.327] |
| Other worker time | 0.106 [0.105, 0.108] |
| ir | 0.036 [0.035, 0.036] |
| manifest | 0.022 [0.021, 0.024] |
| metadata | 0.019 [0.019, 0.030] |
| forms | 0.016 [0.016, 0.017] |
| encode | 0.010 [0.010, 0.011] |
