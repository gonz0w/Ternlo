# M20 · Reusing isolated OTP code generation

Use `worker-session` for repeated builds of small trusted projects.
The second build took a median 18.04 ms for sensor and 15.91 ms for
route. It beat #129 and both fresh reference CLIs in all ten repeat
pairs. Median paired time savings against #129 were 90.18% and 90.69%.
Both repeat cases qualify as directional leads under M20.

The worker moves OTP startup ahead of the ready signal. First builds
lost to #129 in seven of ten pairs and to both references in all ten.
Both first-build cases missed the M20 target. A resident worker versus
a fresh CLI is a workflow comparison. It does not show that Ternlo
compiles faster than resident Elixir or Erlang.

## Campaign record

The original attempt exited without a scorecard during a switch to
battery power. Its wrapper did not preserve the underlying error.
No data from that attempt is included. The owner approved one replacement
on macOS with Elixir 1.20.4 and OTP 29 (ERTS 17.0.5). AC power was
sampled for two minutes before admission. CPU idle samples were 71.83%,
72.80% and 74.18% with normal memory pressure. The replacement ran
from 18:39:28 to 18:40:08 UTC on 1 January 2027. All 80 output checks
and all worker identity and exit checks passed. Admission samples
cannot establish continuous host isolation.

## What the worker retains

The [worker-session command](TOOLS.md#reuse-the-otp-code-generator)
retains two VMs. The first checks the project in a new task per build
and verifies compiler freshness. The second turns compiler-supplied
forms into deterministic BEAM files, using a new monitored Erlang process
for each module. Neither VM loads the generated application code.
The [port owner](lib/ternlo/codegen_worker.ex) sends length-prefixed
binary messages to the [private worker](priv/compile.escript). No
listener, cross-project pool or explicit artifact cache is involved.

This trades parallel emission and recovery in place for reuse within a
single trusted project. The worker accumulates atoms until it exits.
Its 65,536-atom guard is a post-compilation check. Its 100-module limit
can end a session before 100 builds. The client must check responses
and exit status. [Lifecycle tests](test/tools/worker_session.py) inspect
the actual child, check reuse after edits, verify exit and lower limits
in disposable copies to exercise rejection. They do not establish OS
containment or cleanup after arbitrary host failure.

## Reading the comparison

The [controller](ops/scorecard/session_cost.py) pairs the original
[session](M20-SESSION.md) at `74b700b` with worker-session at `be9993f`
and fresh `elixirc` and `erlc` commands. It verifies the six frozen #93
input digests. Each of five rounds rotates command order and alternates
the two fixtures, with route offset by two positions. Preparation,
warmups and independent BEAM behavior checks are outside timing.
File inventories must match across builds of each implementation and
byte for byte between Ternlo modes. After both worker builds, the
controller checks that the same child is present and verifies its
absence after shutdown. These process checks are outside timing.

Each Ternlo pair starts with a new session and empty output directory.
First time includes launch through the first `ok`. Repeat measures the
second request through `ok` with existing output. Both exclude shutdown.
Both reference commands include launch and exit for each invocation.
This measures the cost of these workflows on small single-module
projects. It does not compare resident reference compilers, large
parallel builds, sustained throughput or application execution.

Tables give medians and observed ranges. Startup and first-request
medians are computed separately. Savings and faster-reference ratios
pair within each round before calculating the median. The [M20 rules](M20-FINAL.md)
classify all five ratios. Module bytes exclude shared code and manifests.

## Reproduction

From `compiler/`, use `python3 -B ops/scorecard/session_cost.py --workers --report`
to render the [raw observations](measurements/m20/worker.json).
Run `python3 -B ops/scorecard/test_worker_cost.py` for offline checks.
CI sets no timing threshold.

Fetch pre-squash revisions with `git fetch origin refs/pull/160/head`.
Run `python3 -B ops/scorecard/session_cost.py --workers` for untimed
verification. Only with separate owner approval, append
`--measure _build/new-worker.json` with a fresh path on AC power after
normal memory pressure and three consecutive samples above 70% idle.
Use a 595-second external timeout around the 550-second campaign and
45-second operation limits. Stop on failure without retries.

| Case | Compiler | First (ms) | Repeat (ms) | Module bytes |
|---|---|---:|---:|---:|
| sensor | session | 455.64 [434.18, 472.09] | 176.11 [167.78, 186.35] | 844 |
| sensor | worker-session | 471.43 [454.48, 501.85] | 18.04 [15.73, 18.29] | 844 |
| sensor | elixir | 271.75 [269.01, 298.23] | 278.28 [266.16, 306.67] | 2660 |
| sensor | erlang | 148.26 [137.70, 159.43] | 152.94 [144.71, 166.36] | 1088 |
| route | session | 479.02 [440.93, 489.03] | 175.86 [170.95, 185.64] | 616 |
| route | worker-session | 461.30 [446.57, 487.08] | 15.91 [14.65, 17.41] | 616 |
| route | elixir | 268.86 [265.60, 290.86] | 273.06 [264.12, 313.02] | 2004 |
| route | erlang | 147.08 [142.51, 166.45] | 152.89 [139.23, 166.58] | 876 |

- sensor session took 248.04 [241.88, 262.32] ms to ready and 202.39 [192.31, 209.77] ms more to first output.
- sensor worker-session took 432.69 [414.71, 461.49] ms to ready and 39.78 [38.74, 40.53] ms more to first output.
- route session took 273.48 [247.00, 284.19] ms to ready and 204.84 [193.93, 208.57] ms more to first output.
- route worker-session took 421.25 [408.86, 446.65] ms to ready and 40.04 [35.22, 44.09] ms more to first output.

| Case | Build | Saved vs #129 (%) | Ratio to faster CLI | Finding |
|---|---|---:|---:|---|
| sensor | first | -5.89 [-6.75, 0.25] | 3.16 [3.14, 3.34] | miss |
| sensor | repeat | 90.18 [89.25, 91.07] | 0.11 [0.10, 0.12] | lead |
| route | first | -0.68 [-3.03, 6.77] | 3.14 [2.68, 3.30] | miss |
| route | repeat | 90.69 [90.54, 91.48] | 0.11 [0.10, 0.11] | lead |
