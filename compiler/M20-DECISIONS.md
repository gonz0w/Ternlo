# M20 · What does a guarded decision cost?

**Ternlo spent 10.52–12.75% less time per warehouse decision** than the pre-change compiler in the same window. Against the older #51 baseline, medians fell by 6.5–7.7%. The faster standalone reference still beat Ternlo on all three guests, with Ternlo taking about 14% longer. There is no parity or service-level claim.

The [warehouse planner](../examples/durable/workflow.ternlo) returns the same nested tuple on a successful decision as before. The compiler now emits **two fewer fallback functions** for this planner. In the [local profile](measurements/m20/decisions/profile.json) that saves about 0.625 BEAM reductions per decision. Heap allocation stays flat.

## Where the extra calls went

A failed pattern and a false guard both need to reach the next arm. Previously every guard put that suffix in a shared function. [The compiler](lib/ternlo/forms.ex) now handles two cases directly.

1. **B · Native comparisons.** Compare two locals or literals in the Erlang clause guard. This lets OTP combine dispatch across several arms. A call, field access or division still runs as an ordinary expression. Erlang would otherwise turn an exception into a mismatch.
2. **C · Terminal tags.** When the only remaining arm is an unguarded wildcard returning a variant without fields, both exits can return the same atom. Other suffixes keep one lazy continuation. The condition still runs exactly once after its pattern matches.

[Decision tests](test/decision_test.exs) cover repeated patterns, boundary values, invalid inputs, skipped and reached arithmetic failures and disassembled function names. [Backend tests](test/backend_test.exs) also cover bindings and a private helper that raises. No substitution of remote code, new exports, authority or ABI changes.

### Reading the generated code

With OTP 29, inspect `beam_disasm:file/1` on each module and include generated functions prefixed with `-plan/5-`. These counts describe static instruction sites. Each decision follows only one path.

* **A · Current compiler before #53.** The eight [decision inputs](ops/warehouse/recovery_bench.erl) exercise debit, credit, refund and unknown phases. The planner has four tail-call sites across two fallback functions. B leaves one site and one function. C removes both. OTP already lowered the closures to local calls, so there was no `make_fun3` allocation here.
* **C and the matched references.** All three have four `bs_match` sites, ten `put_tuple2` sites and three external call sites for `permitted/4`. Ternlo retains a private `valid/2` call. Standalone Erlang and Elixir express the checks directly. A broader helper-inlining policy would need separate evidence.
* **Independent [route selector](ops/scorecard/route.ternlo).** A has four tail-call sites in `choose/2` and its continuations. B and C use `select_val` like [Elixir](ops/scorecard/route.ex) and [Erlang](ops/scorecard/route.erl). All return literals without constructing tuples at runtime. The route module size also includes `checked/2`, which exercises faults separately.

### Untimed local diagnostics

| Metric | A | B | C |
|---|---:|---:|---:|
| Workflow BEAM bytes | 1,832 | 1,768 | 1,712 |
| Route BEAM bytes | 948 | 796 | 744 |
| Warehouse reductions per decision (`decision`) | 10.045 | 9.670 | 9.420 |
| Warehouse reductions per decision (`shared_decision`) | 10.025 | 9.654 | 9.407 |
| Route reductions per decision | 7.409 | 6.009 | 6.009 |

The standalone warehouse references used 5.636 reductions per decision in Elixir and 5.637 in Erlang. Both used 7.421 with the shared helper and 6.003 for route. Traced heap words per operation including the harness were 10.625 for warehouse and 0.600 for route in every language and build. Reductions include accounting overhead. The [measurement guide](ops/scorecard/README.md) explains why these counts cannot establish elapsed speed.

## Three-guest comparison

The exclusive run on 2026-12-30 used three existing ARM Linux guests on one Mac. The host ran on AC with normal memory pressure and about 80% CPU idle at admission. The filesystem events daemon occupied one core and a background file search was active. The live services stayed up. All three guests passed readiness and scratch checks before and after. No retries, writes to the database or deployments.

We rebuilt three pinned revisions with Elixir 1.20.4 and OTP 29.0.5. Each guest ran each build in five fresh single-scheduler BEAM processes (OTP 29, ERTS 17.1.4). The first guest rotated each session. Each visit rotated the first build by guest shift plus twice the session index modulo three. Three warmups preceded 30 measured rounds with rotated language order. We retained all 32,400 batches. Shared hardware, background activity and a single window limit generalization.

The clean local rebuild and check took 3.812 s for [A](measurements/m20/decisions/base.json), 3.540 s for [B](measurements/m20/decisions/guards.json) and 3.642 s for [C](measurements/m20/decisions/tags.json). Each is a single observation including archive extraction, compiler bootstrap, build, verification, references and local correctness check. Cache state and fixed build order limit any inference about compile speed.

### Which change helped?

Native comparisons explain most of the saving. The extra gain for terminal tags was small and could reflect noise. We kept the tag path because it removes the remaining tail call and another 56 bytes of workflow code. The standalone cold and snapshot results vary in both directions across individual steps. The larger historical replay improvement includes the earlier [#52 changes](M20-REPLAY.md). No final Ternlo median or p95 exceeded either the frozen or fresh control by more than 5%.

The first four time columns show Ternlo ns per operation, using the median of five session medians. Each saving is 100 × (1 − median of five paired session ratios). Positive means less time. Percentages need not add or match ratios of the displayed medians.

| Guest | Workload | #51 | A | B | C | A→B | B→C | A→C |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | decision | 17.70 | 18.27 | 16.44 | 16.55 | +10.28% | +0.11% | +10.52% |
| 2 | decision | 17.83 | 18.51 | 16.48 | 16.51 | +10.98% | +1.14% | +11.77% |
| 3 | decision | 17.64 | 18.82 | 16.53 | 16.28 | +12.16% | +1.83% | +12.75% |
| 1 | cold | 4576.18 | 3599.77 | 3802.57 | 3675.30 | -1.35% | +3.35% | -3.40% |
| 2 | cold | 4548.01 | 3652.67 | 3652.02 | 3653.16 | +0.74% | +0.24% | +1.59% |
| 3 | cold | 4507.81 | 3903.00 | 3666.67 | 3727.21 | +4.43% | -1.80% | +0.72% |
| 1 | snapshot | 25.83 | 21.93 | 22.28 | 21.53 | -1.12% | +1.72% | +2.05% |
| 2 | snapshot | 25.61 | 21.56 | 21.93 | 21.71 | -1.25% | +0.44% | +0.58% |
| 3 | snapshot | 25.49 | 22.04 | 22.17 | 21.89 | +0.39% | +1.19% | +0.60% |
| 1 | shared_decision | 17.80 | 18.51 | 16.67 | 16.62 | +10.84% | +0.23% | +11.35% |
| 2 | shared_decision | 17.76 | 18.73 | 16.52 | 16.47 | +11.18% | +0.73% | +11.29% |
| 3 | shared_decision | 17.64 | 18.64 | 16.78 | 16.34 | +10.03% | +0.65% | +12.87% |
| 1 | shared_cold | 4562.34 | 3708.82 | 3694.98 | 3703.94 | -3.13% | -1.30% | -1.67% |
| 2 | shared_cold | 4574.87 | 3633.95 | 3658.37 | 3669.59 | -0.80% | +1.75% | +2.53% |
| 3 | shared_cold | 4543.62 | 3778.32 | 3695.32 | 3613.28 | +2.20% | +0.87% | +1.72% |
| 1 | shared_snapshot | 26.09 | 21.83 | 22.13 | 21.80 | -1.18% | +1.16% | +0.54% |
| 2 | shared_snapshot | 25.77 | 21.73 | 22.16 | 21.59 | -1.97% | +2.34% | +0.42% |
| 3 | shared_snapshot | 25.56 | 22.17 | 21.96 | 21.53 | +0.66% | +2.17% | +2.88% |
| 1 | holdout | 1974.61 | 1634.85 | 1626.06 | 1658.12 | -3.36% | -2.00% | -1.42% |
| 2 | holdout | 1993.08 | 1627.44 | 1639.73 | 1641.03 | -0.65% | +1.00% | +1.79% |
| 3 | holdout | 1965.58 | 1657.47 | 1678.14 | 1613.53 | -1.82% | +4.36% | +2.62% |
| 1 | counter | 1114.66 | 990.64 | 995.20 | 994.79 | +0.06% | +0.02% | -0.32% |
| 2 | counter | 1110.03 | 994.14 | 993.24 | 993.98 | +0.12% | -0.18% | +0.42% |
| 3 | counter | 1114.83 | 996.42 | 996.01 | 994.96 | +0.79% | -0.22% | +0.42% |

### Final build against the faster reference

Cells show median / p95 in ns per operation across batch averages, each summarized by its median across sessions. Ratio is Ternlo divided by the faster reference within each session, with median and full range. The shared decision control narrowed the gap to about 4–5%, but each guest had at least one ratio above 1.05. All three shared decision outcomes are inconclusive under the [frozen rules](ops/scorecard/README.md). The next useful test is whether real services benefit from the cheaper dispatch.

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | decision | 16.55/17.39 | 14.58/15.22 | 14.69/15.27 | 1.1373 [1.1240, 1.1426] | miss |
| 2 | decision | 16.51/17.63 | 14.53/15.55 | 14.54/15.28 | 1.1369 [1.1264, 1.1493] | miss |
| 3 | decision | 16.28/17.15 | 14.49/15.44 | 14.54/15.40 | 1.1361 [1.1104, 1.1468] | miss |
| 1 | cold | 3675.30/4311.52 | 3315.59/3533.85 | 3288.25/3623.37 | 1.1324 [1.1200, 1.1584] | miss |
| 2 | cold | 3653.16/4263.35 | 3309.41/3624.67 | 3369.30/3670.24 | 1.1211 [1.0668, 1.1337] | miss |
| 3 | cold | 3727.21/4434.90 | 3327.80/3550.46 | 3326.66/3734.05 | 1.1204 [1.0703, 1.2318] | miss |
| 1 | snapshot | 21.53/23.44 | 20.95/21.98 | 20.32/21.67 | 1.0634 [1.0378, 1.0857] | inconclusive |
| 2 | snapshot | 21.71/23.84 | 20.68/22.50 | 20.52/22.74 | 1.0512 [1.0312, 1.0812] | inconclusive |
| 3 | snapshot | 21.89/25.53 | 20.74/22.47 | 20.41/22.47 | 1.0621 [1.0351, 1.0826] | inconclusive |
| 1 | shared_decision | 16.62/17.74 | 15.77/16.61 | 15.95/16.68 | 1.0479 [1.0227, 1.0552] | inconclusive |
| 2 | shared_decision | 16.47/17.54 | 15.83/16.77 | 15.84/16.98 | 1.0421 [1.0299, 1.0543] | inconclusive |
| 3 | shared_decision | 16.34/17.09 | 15.82/17.10 | 15.92/16.96 | 1.0386 [1.0218, 1.0557] | inconclusive |
| 1 | shared_cold | 3703.94/4295.57 | 4059.73/4457.03 | 4069.17/4586.26 | 0.9169 [0.8916, 0.9612] | lead |
| 2 | shared_cold | 3669.59/4327.80 | 4092.61/4527.02 | 4081.38/4397.78 | 0.8975 [0.8596, 0.9265] | lead |
| 3 | shared_cold | 3613.28/4064.45 | 4110.35/4614.59 | 4111.49/4556.64 | 0.8792 [0.8640, 1.0118] | inconclusive |
| 1 | shared_snapshot | 21.80/24.46 | 23.75/25.70 | 23.64/26.54 | 0.9185 [0.9080, 0.9385] | lead |
| 2 | shared_snapshot | 21.59/23.51 | 23.72/25.22 | 23.70/26.24 | 0.9171 [0.8983, 0.9218] | lead |
| 3 | shared_snapshot | 21.53/24.75 | 23.80/25.67 | 23.80/25.90 | 0.9132 [0.9002, 0.9296] | lead |
| 1 | holdout | 1658.12/1802.25 | 1445.80/1585.29 | 1435.06/1725.43 | 1.1844 [1.1002, 1.1999] | miss |
| 2 | holdout | 1641.03/1890.14 | 1448.98/1569.01 | 1482.26/1681.64 | 1.1451 [1.0641, 1.1950] | miss |
| 3 | holdout | 1613.53/1771.16 | 1458.42/1601.73 | 1455.00/1675.29 | 1.1175 [1.0611, 1.1702] | miss |
| 1 | counter | 994.79/1034.50 | 1072.92/1154.79 | 1071.70/1120.44 | 0.9314 [0.9261, 0.9388] | lead |
| 2 | counter | 993.98/1070.80 | 1076.66/1136.72 | 1072.59/1160.48 | 0.9262 [0.9238, 0.9348] | lead |
| 3 | counter | 994.96/1044.76 | 1070.31/1149.25 | 1070.47/1174.97 | 0.9286 [0.9260, 0.9307] | lead |

## Reproduction

The [comparison controller](ops/scorecard/decision_comparison.py) pins all three revisions. Run `git fetch origin refs/pull/64/head` to retain the intermediate commits after squash merge. From a clean checkout under `compiler/` with the documented toolchain, run

```sh
python3 -B ops/scorecard/test_score.py
python3 -B ops/scorecard/score.py measurements/m20/decisions/tags.json --baseline measurements/m20/baseline.json
mix test test/decision_test.exs test/backend_test.exs
python3 -B ops/scorecard/test_campaign.py
python3 -B ops/scorecard/decision_comparison.py --profile _build/decision-profile.json
```

Use a new output path. The extra route program runs only in the local diagnostic. The guest command requires separate owner approval and exclusive admission to the existing lab. It uses the [frozen #51 workloads](M20-BASELINE.md) unchanged.
