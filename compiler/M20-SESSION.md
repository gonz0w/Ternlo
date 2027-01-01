# M20 · Persistent compiler sessions

Use a session for repeated builds. It won all ten repeat pairs against
the prepared launcher with median paired savings of 60.36% on sensor and
53.58% on route. It beat the Elixir CLI in four sensor repeats and all
five route repeats. It beat Erlang in three route repeats and no sensor
repeats. The route repeat result is inconclusive against Erlang. A
median paired ratio below one does not mean all rounds were faster.

Keep the one-shot command for a single build. Sessions lost seven of ten
first-build pairs against #127 and all first builds against both references.
Both first-build comparisons and the sensor repeat missed the M20 target.
Paired savings and ratios use individual rounds, so their signs can
differ from comparisons of the displayed medians.

This single local macOS campaign used Elixir 1.20.4 and OTP 29 (ERTS
17.0.5) on AC power after the admission checks below. All 80 builds passed
output checks without retries. The observed ranges were wide and even
the control commands ran more slowly than in the earlier #127 campaign.
Admission checks do not establish continuous host isolation. Use only the
same campaign's paired observations for the reported savings.

## What stays alive

The [session command](TOOLS.md#keep-the-compiler-open) keeps the prepared
Elixir VM and compiler modules loaded. It checks the original preparation
receipt against current inputs and outputs again before every request.
Each build uses a fresh task so process-local checker entries are discarded.
It rereads the project and invokes the existing isolated OTP worker for
code generation. No generated application module is loaded into the host.
The fixed project and output directory are chosen at launch. Keep the
checkout, inputs, output directory and pipes under the same trusted owner.

## How to read the comparison

The [controller](ops/scorecard/session_cost.py) uses the [#127 launcher](M20-LAUNCHER.md)
at `cbed20a` and session code at `10eafd8`. It checks the six #93 source
digests, prepares both toolchains and warms each case outside timing.
Five rounds alternate fixture order, rotate the four commands and offset
route by two positions. Every pair starts with an empty output directory.
An independent Erlang VM checks behavior after each build. The controller
also compares complete file inventories and bytes across repetitions and
between the two Ternlo launchers. There is no explicit build cache.

Each pair uses a new session. The first measurement runs from launch
through the first `ok`, including readiness and the request. The second
measures only the next request through `ok` in that same VM. Both
exclude session shutdown. The prepared one-shot command, `elixirc` and
`erlc` each start and exit a fresh process for both measurements.
This compares developer workflows. It cannot establish parity with
resident Elixir or Erlang tools, sustained throughput or runtime speed.

Values are medians with observed minima and maxima. Savings are paired
within rounds against the #127 launcher. The [M20 rules](M20-FINAL.md)
use all five ratios to the faster reference CLI in each round. Module
size excludes manifests and shared code.

## Reproduction

From `compiler/`, run `python3 -B ops/scorecard/session_cost.py --report`
to render the [raw observations](measurements/m20/session.json). Run
`python3 -B ops/scorecard/test_session.py` for offline consistency checks.
CI has no timing threshold.

Fetch the pre-squash revisions with `git fetch origin refs/pull/131/head`.
Run `python3 -B ops/scorecard/session_cost.py` for untimed verification.
Only with separate owner approval, append `--measure _build/new-session.json`
using a new path, AC power, normal memory pressure, three consecutive
samples above 70% idle and an external 595-second timeout. The controller
uses a 550-second deadline and 45-second operation limits. Stop on
failure without retrying.

| Case | Compiler | First (ms) | Repeat (ms) | Module bytes |
|---|---|---:|---:|---:|
| sensor | fast | 589.86 [390.23, 698.80] | 534.56 [454.63, 679.71] | 844 |
| sensor | session | 565.56 [418.90, 649.22] | 236.42 [159.12, 291.13] | 844 |
| sensor | elixir | 303.03 [267.00, 383.36] | 296.26 [251.98, 376.54] | 2660 |
| sensor | erlang | 181.93 [135.77, 256.79] | 169.92 [144.36, 230.36] | 1092 |
| route | fast | 520.25 [415.57, 752.84] | 488.25 [436.74, 634.73] | 616 |
| route | session | 575.13 [455.81, 631.57] | 229.21 [176.04, 240.97] | 616 |
| route | elixir | 324.37 [290.82, 394.74] | 304.68 [289.40, 369.49] | 2004 |
| route | erlang | 202.27 [152.83, 241.01] | 206.00 [157.49, 258.11] | 876 |

- sensor took 298.81 [240.26, 368.86] ms to ready and 266.75 [178.64, 285.15] ms more to first output.
- route took 338.60 [258.60, 353.83] ms to ready and 226.66 [197.21, 292.97] ms more to first output.

| Case | Build | Saved vs #127 (%) | Ratio to faster CLI | Finding |
|---|---|---:|---:|---|
| sensor | first | -3.59 [-10.45, 17.27] | 3.09 [2.53, 3.11] | miss |
| sensor | repeat | 60.36 [49.96, 65.00] | 1.26 [1.10, 1.39] | miss |
| route | first | -10.72 [-49.79, 39.45] | 2.81 [2.58, 3.12] | miss |
| route | repeat | 53.58 [50.35, 72.26] | 0.98 [0.78, 1.46] | inconclusive |
