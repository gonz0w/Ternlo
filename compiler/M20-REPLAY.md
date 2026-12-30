# Checked replay after issue 52

**Keep both changes.** Against the baseline rebuilt in the same window, full stock replay took 17–20% less time and snapshot recovery took 15–17% less. The second reducer improved by about 13%. Against the faster standalone implementation Ternlo still took 13–17% longer on full replay and 7–8% longer on snapshot replay.

## What changed

The [runtime](src/ternlo_persistent.erl) now takes a dedicated tail-recursive path when tracing is off. That path carries five arguments and makes no per-event call to `mark/3`. It serves existing generic callers and actor startup. The opt-in trace retains the sequence and decision stream.

For ordinary generated recovery adapters the [compiler](lib/ternlo/forms.ex) emits a private four-argument tail loop. It calls the local reducer directly, dropping the callback argument. The module still uses the runtime for tracing and starting a process. A debugger-instrumented adapter keeps the runtime path. No new source syntax, storage authority, exports or required history format.

The [tests](test/persistent_test.exs) check the generated BEAM call, private visibility, exact sequence and head checks, snapshot intervals, owner isolation and agreement with trace results and arithmetic on two reducers through 20,000 rows. A malformed sequence must fail before the offending event is applied. Payload validation and trustworthy snapshots remain the host’s responsibility.

## Paired comparison

One authorized exclusive window on 2026-12-30 UTC ran 45 fresh single-scheduler VMs across three existing ARM Linux guests on one Mac. AC power, normal memory pressure, about 79% CPU idle at admission, original services running. The [frozen driver](ops/scorecard/README.md) used Elixir 1.20.4 and OTP 29.0.5 for the builds. All guest sessions reported OTP 29 and ERTS 17.1.4. No retries, database work or live deployment. Temporary processes and scratch were gone and the services passed readiness checks after the run.

Each visit ran all three builds, rotating the first by (guest shift + twice the zero-based session) modulo three. The first guest rotated each session. There were five sessions per build per guest, 30 measured batches per language and workload per visit, and **32,400 measured batches** overall. Results describe this shared host and window. The separate original #51 campaign gives a historical comparison.

Times below are Ternlo median ns per complete operation. A is the unchanged baseline, B adds the untraced runtime, C also generates local replay. Each saving is 100 × (1 − median of the five within-session elapsed ratios). Rounding and pairing mean the percentages need not equal ratios of displayed times or add together.

| Workload | Guest | Frozen #51 | A | B | C | B vs A | C vs B | C vs A |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| cold | 1 | 4576.18 | 4541.50 | 4006.67 | 3702.15 | 12.3% | 9.3% | 17.1% |
| cold | 2 | 4548.01 | 4550.29 | 4003.42 | 3666.83 | 12.2% | 8.5% | 19.6% |
| cold | 3 | 4507.81 | 4575.19 | 4004.23 | 3716.15 | 12.5% | 7.8% | 19.7% |
| snapshot | 1 | 25.83 | 26.01 | 23.39 | 21.32 | 9.6% | 8.9% | 17.3% |
| snapshot | 2 | 25.61 | 25.94 | 23.42 | 21.73 | 9.7% | 7.2% | 15.8% |
| snapshot | 3 | 25.49 | 26.00 | 23.67 | 21.99 | 8.4% | 7.6% | 15.3% |
| counter | 1 | 1114.66 | 1112.55 | 1054.12 | 974.85 | 5.4% | 7.6% | 12.9% |
| counter | 2 | 1110.03 | 1116.86 | 1050.05 | 971.68 | 5.3% | 7.7% | 13.0% |
| counter | 3 | 1114.83 | 1116.37 | 1060.06 | 968.67 | 4.7% | 8.0% | 12.7% |
| holdout | 1 | 1974.61 | 1983.07 | 1776.61 | 1592.04 | 10.5% | 10.1% | 19.7% |
| holdout | 2 | 1993.08 | 1961.51 | 1770.59 | 1601.97 | 9.8% | 9.5% | 18.2% |
| holdout | 3 | 1965.58 | 1979.33 | 1770.83 | 1647.22 | 10.8% | 7.5% | 16.0% |

The direct adapter saved another 8–9% on cold replay and about 8% on the counter, enough to justify its extra code in both examples. Holdout was reserved for checking the result. We made no changes to the decision functions.

## Full scorecard for C

Cells show median/p95 of batch averages in ns/op, each summarized by the median across sessions. Ratios compare each session’s median with the faster reference, followed by the range. See [the reporting rules](ops/scorecard/README.md). These statistics do not measure request latency.

**Read the controls carefully.** In C the `shared_cold`, `shared_snapshot` and `counter` comparisons now pit generated Ternlo loops against Elixir and Erlang reducers using B’s generic runtime. Those leads describe the specialization benefit. Use the standalone cold, snapshot and holdout rows to judge the gap to idiomatic reference code.

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | decision | 18.26/19.17 | 14.41/15.29 | 14.32/15.10 | 1.2719 [1.2608, 1.3008] | miss |
| 2 | decision | 18.17/19.27 | 14.33/15.21 | 14.34/15.53 | 1.2801 [1.2610, 1.2842] | miss |
| 3 | decision | 18.22/19.22 | 14.39/15.18 | 14.24/15.13 | 1.2739 [1.2246, 1.2962] | miss |
| 1 | cold | 3702.15/4361.65 | 3271.97/3503.91 | 3206.87/3540.69 | 1.1267 [1.0798, 1.2733] | miss |
| 2 | cold | 3666.83/4166.34 | 3270.83/3464.84 | 3259.44/3594.40 | 1.1469 [1.1084, 1.1754] | miss |
| 3 | cold | 3716.15/4369.47 | 3338.05/3650.72 | 3305.34/3599.61 | 1.1657 [1.0858, 1.2657] | miss |
| 1 | snapshot | 21.32/22.99 | 20.34/22.73 | 20.07/21.73 | 1.0694 [1.0392, 1.0819] | inconclusive |
| 2 | snapshot | 21.73/23.77 | 20.77/22.25 | 20.08/22.05 | 1.0702 [1.0622, 1.1184] | miss |
| 3 | snapshot | 21.99/23.23 | 20.91/22.26 | 20.35/22.36 | 1.0843 [1.0552, 1.1039] | miss |
| 1 | shared_decision | 18.22/19.25 | 15.68/16.67 | 15.73/16.71 | 1.1632 [1.1496, 1.1793] | miss |
| 2 | shared_decision | 18.17/19.54 | 15.58/16.48 | 15.61/16.46 | 1.1707 [1.1532, 1.1876] | miss |
| 3 | shared_decision | 18.15/18.96 | 15.42/16.55 | 15.48/16.62 | 1.1655 [1.1518, 1.1891] | miss |
| 1 | shared_cold | 3603.03/4222.00 | 4004.23/4374.68 | 3976.72/4452.15 | 0.9093 [0.8615, 0.9892] | lead |
| 2 | shared_cold | 3648.76/4271.16 | 4056.64/4407.88 | 4023.93/4507.81 | 0.8982 [0.8646, 0.9402] | lead |
| 3 | shared_cold | 3655.27/3988.61 | 3964.68/4240.88 | 3976.07/4411.13 | 0.9196 [0.9020, 1.0147] | inconclusive |
| 1 | shared_snapshot | 21.40/23.25 | 23.49/24.60 | 23.22/24.46 | 0.9258 [0.9095, 0.9293] | lead |
| 2 | shared_snapshot | 21.81/23.70 | 23.40/25.92 | 23.37/25.33 | 0.9210 [0.9028, 0.9437] | lead |
| 3 | shared_snapshot | 21.66/23.53 | 23.71/25.19 | 23.32/25.17 | 0.9322 [0.9189, 0.9465] | lead |
| 1 | holdout | 1592.04/1740.40 | 1406.57/1538.25 | 1407.39/1663.41 | 1.1179 [1.0937, 1.1950] | miss |
| 2 | holdout | 1601.97/1772.46 | 1417.97/1499.18 | 1472.09/1683.76 | 1.1776 [1.1128, 1.2080] | miss |
| 3 | holdout | 1647.22/1764.97 | 1450.44/1530.76 | 1430.34/1622.72 | 1.1577 [1.1296, 1.2133] | miss |
| 1 | counter | 974.85/1019.86 | 1051.43/1130.05 | 1053.38/1123.05 | 0.9308 [0.9213, 0.9357] | lead |
| 2 | counter | 971.68/1028.97 | 1050.13/1119.63 | 1048.10/1131.84 | 0.9293 [0.9212, 0.9348] | lead |
| 3 | counter | 968.67/1015.79 | 1055.26/1105.79 | 1053.14/1123.37 | 0.9246 [0.9108, 0.9329] | lead |

No C median or p95 triggered the 5% investigation rule against [the frozen baseline](M20-BASELINE.md). Guest 3’s shared decision p95 did trigger it in A (19.81 ns) and B (19.88 ns) versus 18.54 ns historically. The unchanged A build showed the same increase. The shared decision workload never calls replay. These observations cannot establish a cause. C measured 18.96 ns there. C’s cold p95 on guest 1 rose relative to B despite the median gain, remaining below both baselines.

## Cost of the change

The [untimed local profile](measurements/m20/replay/profile.json) uses a separate process from elapsed measurements. Each entry below lists A / B / C. Collections are VM-wide per batch and depend on heap history. Reductions and allocated words are per operation.

| Workload | Reductions | Allocated words | Collections |
|---|---:|---:|---:|
| Cold | 4,239 / 3,031 / 3,030 | 3,615 / 3,615 / 3,615 | 67 / 67 / 67 |
| Snapshot | 25 / 17 / 16 | 15 / 15 / 15 | 59 / 59 / 59 |
| Counter | 1,298 / 780 / 779 | 3 / 3 / 3 | 0 / 0 / 0 |

The runtime grew from 6,372 to 6,952 BEAM bytes in B and stayed there in C. The stock module grew from 1,160 to 1,464 bytes and the counter from 1,012 to 1,308 in C. Removing indirect calls saved elapsed time even though C changed reductions little. Reductions count scheduler work rather than processor cycles.

## Check the evidence

From `compiler/` with Python 3.11+, read the [A](measurements/m20/replay/base.json), [B](measurements/m20/replay/loop.json) and [C](measurements/m20/replay/direct.json) reports independently.

```sh
for build in base loop direct; do
  python3 -B ops/scorecard/score.py "measurements/m20/replay/$build.json" --baseline measurements/m20/baseline.json
done
python3 -B ops/scorecard/test_score.py
mix test test/persistent_test.exs test/discovery_test.exs test/warehouse_test.exs --warnings-as-errors
```

The [comparison controller](ops/scorecard/replay_comparison.py) pins the exact three source revisions. In a trusted full checkout, fetch the head of the [issue 52](https://github.com/gonz0w/Ternlo/issues/52) PR with `git fetch origin refs/pull/NUMBER/head` if the intermediate objects are absent after squash. Use `python3 -B ops/scorecard/replay_comparison.py --profile _build/unused-profile.json` for local rebuilds, verification and profiling. This requires Git, tar and the pinned toolchain.

For a separately approved exclusive window only, replace `--profile` with `--guests` and choose a new private output file. Follow the [handoff and safety procedure](ops/scorecard/README.md). The same 550-second controller limit covers all three builds and the entire run. Split the resulting JSON object by build name before using the single-campaign scorecard.
