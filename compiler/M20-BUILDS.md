# M20 · Faster builds from the command line

**One Mix launch saved 35.67–36.64% of elapsed time** by median paired
saving across the four cases. The new launcher finished sooner in all
20 Ternlo pairs. A clean sensor build took 418 ms at the median,
compared with 648 ms for the previous launcher, 226 ms for Elixir
and 118 ms for Erlang. All four faster-reference comparisons still
miss the M20 target.

The [launcher](bin/ternlo) used to start one VM to check and compile
the toolchain, then a second to run the command. For `build`, a
[Mix alias](mix.exs) now runs those steps in one VM. Compiler warnings
still fail the build. The launcher still starts from the compiler
checkout, sends bootstrap messages to stderr and restores the caller's
working directory before handling the command. The same project checks,
package validation and isolated OTP code generator run afterward.
Other commands keep the previous launch sequence. No daemon or new
cache is required. Existing [build options](TOOLS.md) still work.

## Where the time went

The separate sensor probes measured 146 ms preparing the artifacts
with either launcher, about 43–44 ms checking the toolchain and
roughly 2 ms creating and writing output and reporting file sizes.
The remaining time fell from 476 to 241 ms. This residual combines
VM startup, Mix setup outside the compile task, CLI dispatch, shutdown,
process and probe overhead. It cannot isolate startup alone.

The probes instrument temporary checkouts **after** collecting the
headline timings. They wrap the same Mix compile task with a timer,
use the build task's existing timer around `Ternlo.Artifacts.files`
and time output from directory creation through the last log message.
The base probe uses a temporary alias for its first Mix invocation.
Each probe build follows a warmup. One observation per build and
case is diagnostic only.

## What was measured

On 2026-12-31, 18:42:11–18:42:57 UTC, the
[reviewed harness](https://github.com/gonz0w/Ternlo/commit/939475f4406df239a51a228fbb403e798f15622e)
ran once locally on an Apple silicon Mac with Elixir 1.20.4 and OTP
29.0.5. The host was on AC with normal memory pressure and three CPU
samples above 70% idle at admission. Background services remained
active. No guest access, retries or discarded observations.

* **Base** and **single** use clean archives of the
  [previous](https://github.com/gonz0w/Ternlo/commit/f5a1e5240a0393e6dfc7b362afd2c023c90e2c50)
  and [optimized](https://github.com/gonz0w/Ternlo/commit/836f66b0689c607dbed59157b184cc309113d469)
  compiler. Both build with `bin/ternlo build --out DIR FILE` and no
  optional artifact cache. Elixir uses `elixirc --warnings-as-errors`
  and Erlang uses `erlc -Werror`. All toolchains are warmed before timing.
* The [sensor](ops/scorecard/sensor.ternlo) uses the unchanged #55
  alert and binary decoding workload. The [route](ops/scorecard/route.ternlo)
  case measures only the ordered selector. The harness removes the extra
  Ternlo fault example and Erlang profiling helper. Checks run outside
  timing using the [sensor oracle](ops/scorecard/holdout_inputs.erl)
  and six route cases. The Ternlo BEAM and manifest bytes matched
  between versions and across repetitions. The [launcher test](test/tools/launcher.py)
  separately checks cold bootstrap, a cache hit, edited input, type
  rejection, paths with spaces and a compiler warning.
* Clean means an empty application output directory. Repeat means a
  second invocation with identical inputs and the prior output present.
  Each call starts fresh OS processes. These timings exclude first-time
  toolchain compilation. Sizes count one BEAM module, excluding manifests
  and shared dependencies. Ternlo timing includes manifest production.
* Five rounds alternate the case order. Rotate base, Elixir, single,
  Erlang one position per round, offset by two for route. Each Ternlo
  launcher ran first in five of ten case-rounds. The 80 measured commands
  include 40 clean and 40 repeat builds. Report medians with observed
  minima and maxima. Five observations do not support a stable tail
  estimate. The 456 ms Erlang route repeat remains in the data.
* For each pair compute 100 × (1 − single/base). Compare single with
  the faster reference in the same round. Use the [frozen rules](M20-FINAL.md)
  for the five ratios. Every ratio here exceeded 1.05.

## Historical comparison

The [#55 sensor medians](M20-FINAL.md#host-builds-and-module-sizes)
were 718.85 ms for Ternlo, 239.10 ms for Elixir and 128.22 ms for
Erlang. The new clean sensor median was 41.87% lower than historical
Ternlo. Even the previous launcher measured 9.86% lower in this
window. Elixir and Erlang fell 5.47% and 7.98%. Use same-round pairs
to assess the change. The sensor module remained 844 bytes in Ternlo.
The references moved from 2,636 to 2,620 bytes and 1,020 to 1,060 bytes
respectively. Build paths and metadata can affect reference module size.
There is no #55 route or repeat measurement.

## Reproduction

From `compiler/`, run `python3 -B ops/scorecard/compile_report.py`
to reproduce the tables from [sanitized records](measurements/m20/builds.json).
The archive includes revisions, source digests, nanosecond observations
and module sizes. Run `python3 -B ops/scorecard/test_compile_cost.py` for
offline checks. CI has no elapsed-time thresholds.

With both pinned commits available, `python3 -B ops/scorecard/compile_cost.py`
checks the builds and phase instrumentation in temporary directories
without collecting comparison results. A new timing campaign requires
separate owner approval, a quiet Mac on AC and a fresh output file.
Only then add `--measure _build/new-build-costs.json` with a ten-minute
outer limit. Stop on failure and retain diagnostics.

## CLI wall time in milliseconds

| Case | CLI | Clean [range] | Repeat [range] | Module bytes |
|---|---|---:|---:|---:|
| sensor | base | 647.94 [644.85, 679.34] | 654.76 [652.23, 685.13] | 844 |
| sensor | elixir | 226.02 [215.16, 233.38] | 223.10 [218.84, 225.69] | 2620 |
| sensor | single | 417.88 [412.56, 430.25] | 415.55 [410.86, 453.31] | 844 |
| sensor | erlang | 117.99 [117.41, 130.26] | 117.72 [117.18, 123.90] | 1060 |
| route | base | 655.30 [649.55, 746.23] | 655.13 [643.47, 659.59] | 616 |
| route | elixir | 214.94 [211.98, 223.27] | 217.33 [215.74, 222.88] | 2000 |
| route | single | 413.21 [411.86, 436.89] | 420.92 [409.99, 483.73] | 616 |
| route | erlang | 118.23 [116.42, 132.16] | 117.58 [115.16, 456.35] | 872 |

## Paired results

| Case | Output | Time saved (%) [range] | Faster-reference ratio [range] | Finding |
|---|---|---:|---:|---|
| sensor | clean | 36.02 [34.55, 37.73] | 3.51 [3.30, 3.61] | miss |
| sensor | repeat | 36.40 [33.84, 37.25] | 3.55 [3.50, 3.66] | miss |
| route | clean | 36.64 [33.81, 41.45] | 3.50 [3.31, 3.54] | miss |
| route | repeat | 35.67 [26.49, 37.42] | 3.59 [2.17, 3.66] | miss |

## Separate phase probes in milliseconds

| Case | CLI | Total | Mix checks | Artifacts | Write and log | Other overhead |
|---|---|---:|---:|---:|---:|---:|
| sensor | base | 668.475 | 43.885 | 146.453 | 2.211 | 475.926 |
| sensor | single | 432.115 | 42.928 | 146.168 | 1.934 | 241.085 |
| route | base | 661.446 | 42.142 | 147.828 | 1.817 | 469.659 |
| route | single | 435.897 | 47.004 | 147.484 | 1.933 | 239.477 |
