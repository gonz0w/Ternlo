# M20 · Building without Mix startup

The prepared launcher reduced wall time in all 20 paired Ternlo
comparisons. Median paired savings ranged from 14.83% to 15.23%.
Both launchers produced byte-identical outputs. An 832.12 ms regular
route build remains in the sample and accounts for the largest saving.

Prepared medians were 341–347 ms, compared with 208–212 ms for Elixir
and 111–115 ms for Erlang. All four comparisons missed the M20 target.
These two small programs measure CLI turnaround. They tell us little
about large projects or application runtime. The separate
[#126 startup investigation](https://github.com/gonz0w/Ternlo/issues/126)
suggests measuring the remaining VM startup cost before changing the
compiler pipeline again.

## How it works

The [prepared build command](TOOLS.md#build-without-starting-mix)
uses Mix once to compile the bootstrap toolchain. On each subsequent
build, the [entry script](bin/fast.exs) checks compiler inputs, toolchain
identity, the private resource link and compiled output contents before
adding the prepared directory to the code path. It loads the application
metadata and calls the same build task as the regular CLI. The task and
diagnostic renderer can write directly to standard streams when the
Mix shell is absent. There is no resident process or new dependency.

The [launcher test](test/tools/fast_launcher.py) blocks the Mix executable
and checks for the Mix application inside the build. It compares ordinary
and prepared artifacts, package builds and type error output, exercises
cache hits and edits, and verifies rejection after lock drift, stale inputs
and damaged compiler output. Trust the checkout, toolchain and prepared
directory together. The stamp checks freshness, not publisher identity.

## Method

One local macOS campaign on AC power used Elixir 1.20.4 and OTP 29
(ERTS 17.0.5). Memory pressure was normal and the three admission samples
were 92.10%, 89.23% and 93.24% idle. The campaign ran for 7 minutes
38 seconds with no retries. Admission cannot guarantee a quiet host
throughout the run.

The [controller](ops/scorecard/fast_build.py) builds from archives of
the [ordinary CLI](https://github.com/gonz0w/Ternlo/commit/d5077c3718cf3a6f8f0edcce143f09ba3d1169d3)
and [prepared CLI](https://github.com/gonz0w/Ternlo/commit/ff18240c84d48012e529b76b1b620c7d86ea68d2).
The [#93 sensor and route inputs](M20-BUILDS.md) have matching digests.
Use fresh processes with warmed toolchains. Preparation and warmups
are outside the measured intervals. Each empty application build is
followed by another invocation with its output present. Neither Ternlo
build uses the optional code generation cache. The harness checks every
result in a separate VM outside timing, including both language references.
It compares the complete Ternlo output inventories byte for byte.

Rotate regular Ternlo, Elixir, prepared Ternlo and Erlang by one starting
position in each of five rounds. Offset route by two positions and alternate
case order. Each Ternlo launcher goes first in five of the ten case-rounds.
Use `elixirc --warnings-as-errors` and `erlc -Werror`. The prepared launcher
uses two schedulers. The other launchers use defaults. The comparison
includes the entire launch path and cannot isolate the effect of Mix alone.
Module sizes exclude shared code, manifests and the prepared compiler.

The first table gives median wall time and observed extremes. The second
uses the median of five within-round observations for each output mode.
Savings are 100 × (1 − fast/regular). Divide fast time by the faster of
Elixir and Erlang for that round, then apply the [M20 rules](M20-FINAL.md).
Five rounds cannot characterize the tail reliably.

## Reproduction

From `compiler/`, run `python3 -B ops/scorecard/fast_report.py` to reproduce
the tables from [raw measurements](measurements/m20/fast.json).
`python3 -B ops/scorecard/test_fast_build.py` checks consistency offline.
CI uses no performance threshold.

In a fresh clone, fetch the PR history with
`git fetch origin refs/pull/128/head` to make the pre-squash revisions
available. With the pinned revisions available, `python3 -B ops/scorecard/fast_build.py`
checks matching builds without collecting timings. A new timing run requires
owner approval, an idle Mac on AC, a fresh output path and a ten-minute
outer timeout. Only then append `--measure _build/new-launcher.json`.
Preserve failures and stop without retry.

## CLI wall time in milliseconds

| Case | Launcher | Empty [range] | Repeat [range] | Module bytes |
|---|---|---:|---:|---:|
| sensor | regular | 403.64 [401.79, 407.39] | 404.54 [402.57, 410.01] | 844 |
| sensor | fast | 346.24 [343.16, 369.60] | 342.18 [341.64, 344.06] | 844 |
| sensor | elixir | 209.39 [208.37, 211.23] | 211.78 [209.55, 216.85] | 2656 |
| sensor | erlang | 113.56 [112.98, 115.22] | 114.15 [112.41, 115.64] | 1084 |
| route | regular | 403.42 [398.53, 832.12] | 402.99 [402.09, 407.95] | 616 |
| route | fast | 341.47 [338.64, 344.02] | 343.82 [340.16, 346.17] | 616 |
| route | elixir | 211.99 [207.39, 217.18] | 208.04 [203.85, 214.60] | 2004 |
| route | erlang | 112.17 [111.91, 113.47] | 111.78 [111.46, 113.52] | 876 |

## Paired observations

| Case | Output | Time saved (%) [range] | Ratio to faster reference [range] | Finding |
|---|---|---:|---:|---|
| sensor | empty | 14.83 [8.01, 15.76] | 3.05 [2.98, 3.27] | miss |
| sensor | repeat | 15.23 [15.00, 16.67] | 3.01 [2.95, 3.05] | miss |
| route | empty | 15.03 [14.72, 58.76] | 3.04 [3.01, 3.07] | miss |
| route | repeat | 15.14 [14.13, 15.51] | 3.06 [3.03, 3.09] | miss |
