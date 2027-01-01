# M20 · Building with all three compilers resident

Ternlo missed the M20 target on both first builds and both repeats.
With every compiler resident, Ternlo took a median 12.51 ms to rebuild
sensor and 11.87 ms to rebuild route. It lost all ten repeat pairs to
Erlang and nine to Elixir. The paired median ratios to the faster
reference were 6.55 for sensor and 9.28 for route.

Keeping the Ternlo worker alive still avoids restarting it. The lead
over fresh CLIs in [#158](M20-WORKER.md) did not carry over when the
other compilers also stayed open. For first builds, time to ready
accounted for a median 91.5% of Ternlo sensor latency and 92.2% of
route latency, calculated within each round. Repeat latency needs
separate profiling. A useful next experiment would measure preparation
checks, frontend work, worker communication, OTP compilation and output
writes individually before selecting an optimization.

## Campaign record

One owner-approved macOS campaign ran on 1 January 2027 from 19:03:07
to 19:03:42 UTC with Elixir 1.20.4 and OTP 29 (ERTS 17.0.5). The Mac
passed two minutes of AC sampling, normal memory pressure and idle
samples of 86.59%, 83.60% and 82.55%. Admission cannot guarantee an
idle host throughout. All 180 outputs passed verification across 30
sessions. All sessions exited and Ternlo worker identity and exit checks
passed. No retry or discarded rounds. Large observations include
453.81 ms for Erlang's first sensor build and 618.69 ms for Elixir's
first route build. These five rounds cannot establish a tail bound.

## What the comparison measures

The [previous comparison](M20-WORKER.md) restarted each reference CLI.
Here, all three compilers stay open for six requests. Each compiler
rereads a frozen source file and emits a BEAM file on every request.
The same client writes `build` and reads `ok` through private pipes.
The first time includes process launch, readiness and the first build.
Repeat times cover request through acknowledgment. Shutdown, checking
the result and preparing the bootstrap toolchain are outside timing.

- [Ternlo](TOOLS.md#reuse-the-otp-code-generator) uses `worker-session`
  at `ce8d045`. It rechecks preparation, type checks the source and
  writes a manifest alongside the BEAM file. A separate OTP worker
  compiles the forms. Neither VM loads the generated application.
- The [Elixir driver](ops/scorecard/resident.exs) calls `Code.compile_file/1`
  and writes the returned binary. Elixir loads modules during compilation.
  The driver suppresses expected module conflicts and rejects any other
  captured diagnostics.
- The [Erlang driver](ops/scorecard/resident.escript) calls
  `compile:noenv_file/2` with deterministic binary output and warnings
  treated as errors. It writes the binary without loading it.

Each VM has two schedulers. Ternlo uses two VMs per session and each
reference uses one. Each session runs alone in the controller. These
are end-to-end workflows with different work and resource budgets.
The results do not isolate compiler internals, characterize parallel
builds or measure application runtime. Only use trusted fixtures.

## How to read the tables

The [controller](ops/scorecard/resident.py) uses the six source digests
from [#93](M20-BUILDS.md). Five rounds alternate case order and rotate
the languages with a one-position offset for route. Three positions
cannot be exactly balanced over five rounds. Each round starts one
session per language per fixture, with an empty output directory.
Before each repeat the client replaces previous outputs with invalid
bytes. An independent Erlang VM checks behavior after each build.
The full output inventory must stay byte-identical for the same
language and fixture. The controller checks the Ternlo child identity
after every build, waits for all sessions to exit and checks child exit.

Times are milliseconds. Ready is measured from launch and is already
included in first output. Repeat uses the median of five requests
within each session. Table cells report the median and range across
five sessions. Module bytes exclude manifests. Each ratio divides
Ternlo time by the corresponding reference time in the same round.
The [M20 verdict](M20-FINAL.md) uses all five ratios to the faster
reference per round. No individual repeat counts as a separate session.

## Reproduction

From `compiler/`, run `python3 -B ops/scorecard/resident.py --report`
to reproduce the tables from [raw data](measurements/m20/resident.json).
Check the tables with `python3 -B ops/scorecard/test_resident.py` and
the reference adapters with `python3 -B ops/scorecard/test_resident_drivers.py`.
CI has no timing threshold.

With the pinned commit available, `python3 -B ops/scorecard/resident.py`
checks 36 builds without collecting a scorecard. A new timing campaign
requires owner approval, two minutes of stable AC power, normal memory
pressure and three consecutive CPU idle samples above 70%. Only then
append `--measure _build/new-resident.json` with a fresh path and a
595-second external watchdog. The internal deadline is 550 seconds.
Stop on failure without retry.

| Case | Language | Ready | First output | Repeat | Module bytes |
|---|---|---:|---:|---:|---:|
| sensor | ternlo | 361.40 [354.93, 382.80] | 396.89 [388.79, 415.15] | 12.51 [12.23, 15.74] | 844 |
| sensor | elixir | 193.98 [183.71, 210.05] | 214.98 [201.98, 229.97] | 3.95 [3.77, 12.46] | 2664 |
| sensor | erlang | 123.57 [120.91, 438.30] | 125.91 [123.34, 453.81] | 2.14 [1.83, 9.27] | 872 |
| route | ternlo | 382.67 [358.28, 397.38] | 415.92 [388.28, 430.62] | 11.87 [10.77, 12.76] | 616 |
| route | elixir | 184.21 [179.14, 576.35] | 201.68 [195.30, 618.69] | 3.18 [3.06, 16.06] | 2004 |
| route | erlang | 122.42 [119.76, 345.67] | 123.69 [120.79, 351.44] | 1.27 [1.19, 1.36] | 648 |

| Case | Build | vs Elixir | vs Erlang | vs faster | Finding |
|---|---|---:|---:|---:|---|
| sensor | first | 1.92 [1.73, 1.93] | 3.11 [0.91, 3.22] | 3.11 [1.93, 3.22] | miss |
| sensor | repeat | 3.24 [1.00, 3.89] | 6.55 [1.35, 7.22] | 6.55 [1.35, 7.22] | miss |
| route | first | 1.98 [0.68, 2.13] | 3.23 [1.19, 3.48] | 3.23 [1.19, 3.48] | miss |
| route | repeat | 3.49 [0.74, 4.12] | 9.28 [9.04, 9.75] | 9.28 [9.04, 9.75] | miss |
