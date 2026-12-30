# M20 baseline · Where does replay time go?

Ternlo needed **39–42% more time for cold replay** than the faster standalone reference. When the Elixir and Erlang reducers used Ternlo’s replay runtime and event helper, the median gap was under 1% on each guest. The references slowed down in that control. Ternlo itself did not speed up.

The next experiment should measure the cost of the generic replay loop. Across the original decision, cold and snapshot workloads, all nine guest comparisons missed the target. Across all eight workloads there were **15 misses, nine practical ties, zero leads and zero inconclusive results**. All ties used shared runtime code. This is the starting point before optimization.

## Reproduce the report

From `compiler/` using Python 3.11+ run

```sh
python3 -B ops/scorecard/score.py
python3 -B ops/scorecard/score.py measurements/m20/baseline.json
python3 -B ops/scorecard/test_score.py
```

The first command rechecks all 27 [historical pairs](M19-RESULTS.md). The second derives the following table from the [new measurements](measurements/m20/baseline.json). The test checks the published table against the data. To examine a future run, use [the frozen protocol](ops/scorecard/README.md) and pass the new file followed by `--baseline measurements/m20/baseline.json`. A slowdown over 5% on either Ternlo statistic triggers investigation. CI checks the data and output oracles without measuring elapsed times.

## Measured results

Each language cell shows **median / p95 in ns per operation**. These are the medians of five session-level statistics across 30 batch averages per session. A replay operation covers the whole history or suffix. Each ratio divides Ternlo’s median by the faster reference median **within a session**, then reports the median ratio and observed range. The ratio can differ from dividing the displayed cells.

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | decision | 17.70/18.58 | 14.40/15.29 | 14.48/15.35 | 1.2282 [1.2197, 1.2406] | miss |
| 2 | decision | 17.83/19.05 | 14.44/15.45 | 14.38/15.59 | 1.2377 [1.2180, 1.2528] | miss |
| 3 | decision | 17.64/18.52 | 14.37/15.42 | 14.52/15.52 | 1.2297 [1.2185, 1.2564] | miss |
| 1 | cold | 4576.18/4951.17 | 3244.47/3519.85 | 3241.21/3546.23 | 1.4239 [1.4021, 1.4509] | miss |
| 2 | cold | 4548.01/5166.34 | 3258.79/3516.60 | 3371.91/3613.28 | 1.4194 [1.3270, 1.4431] | miss |
| 3 | cold | 4507.81/4918.30 | 3259.61/3630.53 | 3244.46/3606.45 | 1.3885 [1.3518, 1.4191] | miss |
| 1 | snapshot | 25.83/27.33 | 20.85/22.31 | 20.17/22.13 | 1.2998 [1.2505, 1.3326] | miss |
| 2 | snapshot | 25.61/27.61 | 20.68/22.42 | 20.18/21.87 | 1.2618 [1.2577, 1.2804] | miss |
| 3 | snapshot | 25.49/27.34 | 20.70/22.11 | 19.92/21.68 | 1.2862 [1.2534, 1.3250] | miss |
| 1 | shared_decision | 17.80/18.59 | 15.87/16.73 | 15.76/16.73 | 1.1293 [1.1235, 1.1336] | miss |
| 2 | shared_decision | 17.76/19.03 | 15.93/16.89 | 15.77/16.70 | 1.1356 [1.1223, 1.1433] | miss |
| 3 | shared_decision | 17.64/18.54 | 15.61/16.60 | 15.79/16.68 | 1.1295 [1.1147, 1.1380] | miss |
| 1 | shared_cold | 4562.34/5013.99 | 4594.24/5109.05 | 4533.85/4960.61 | 1.0063 [1.0053, 1.0082] | parity |
| 2 | shared_cold | 4574.87/5125.33 | 4632.33/5037.44 | 4534.51/4929.69 | 1.0089 [0.9760, 1.0144] | parity |
| 3 | shared_cold | 4543.62/5029.30 | 4614.42/5026.70 | 4553.06/4860.02 | 1.0056 [0.9860, 1.0132] | parity |
| 1 | shared_snapshot | 26.09/27.78 | 26.11/27.67 | 26.17/27.95 | 1.0028 [0.9869, 1.0110] | parity |
| 2 | shared_snapshot | 25.77/28.69 | 26.16/28.03 | 25.99/27.92 | 0.9866 [0.9760, 1.0140] | parity |
| 3 | shared_snapshot | 25.56/27.40 | 25.92/27.71 | 25.88/27.71 | 0.9868 [0.9838, 1.0078] | parity |
| 1 | holdout | 1974.61/2096.68 | 1423.58/1542.64 | 1419.52/1612.47 | 1.3990 [1.3716, 1.4373] | miss |
| 2 | holdout | 1993.08/2104.66 | 1409.91/1598.31 | 1483.40/1670.57 | 1.4124 [1.3632, 1.4475] | miss |
| 3 | holdout | 1965.58/2086.10 | 1427.57/1573.40 | 1407.14/1673.01 | 1.3990 [1.3458, 1.4318] | miss |
| 1 | counter | 1114.66/1200.36 | 1114.18/1180.83 | 1110.92/1201.66 | 1.0057 [1.0021, 1.0075] | parity |
| 2 | counter | 1110.03/1200.36 | 1112.55/1209.31 | 1118.00/1213.05 | 1.0039 [0.9977, 1.0071] | parity |
| 3 | counter | 1114.83/1220.05 | 1113.45/1172.36 | 1113.69/1165.69 | 1.0001 [0.9991, 1.0012] | parity |

### Scope and controls

One exclusive campaign on 2026-12-30 UTC used [reviewed candidate f913594](https://github.com/gonz0w/Ternlo/commit/f913594c29945e73892d550100d5b27ea1dc833a). The build used Elixir 1.20.4 and OTP 29.0.5. The three existing ARM Linux guests each reported OTP 29, ERTS 17.1.4. They shared one Mac on AC power. The original sensor services stayed up. No database operations were part of the workload. The host was 78–82% idle at admission with normal memory pressure. Cleanup and all three service readiness checks passed.

Five rotated sessions launched 15 fresh single-scheduler BEAM processes serially. All 10,800 timed batches were retained. Each guest contributed five observations per workload and language. The range captures variation within one campaign. Shared hardware, a fixed workload order and a single time window limit generalization. The p95 of batch averages cannot predict request tails.

The standalone decision gap was 23–24%. With a common permission helper it was 13–14%. The holdout stock history also missed by 40–41%. The integer counter reached parity using a common replay runtime. The controls change multiple factors together. They cannot tell us which instruction caused the gap.

## Ranked hypotheses

1. **Generic replay dispatch and trace bookkeeping.** In the [runtime](src/ternlo_persistent.erl), replay calls a function argument and marks every event even when tracing is disabled. The generated stock reducer also calls the event module. In a separate [local diagnostic run](measurements/m20/profile.json), a 602-event replay used about 4,239 reductions in Ternlo versus 1,818 for each standalone reference. With shared dispatch, all three used about 4,239. In [#52](https://github.com/gonz0w/Ternlo/issues/52) test an untraced loop and direct reducer calls separately. Keep rejection and trace behavior identical.
2. **Additional calls in decision logic.** The generated plan calls a local validity function and crosses a module boundary for permission checks. Standalone references use guards. Sharing the helper narrowed the gap but left a measurable difference. In [#53](https://github.com/gonz0w/Ternlo/issues/53) isolate local call and branch costs with the same valid and rejected inputs.
3. **Heap allocation is a lower priority here.** The separate run counted 3,615 allocated words per cold replay and 15 per snapshot replay for each language. Each original cold batch recorded 67 VM-wide collections. Similar allocation counts weaken the case for starting with tuple elimination. Collection counts depend on heap history, and VM reductions are scheduling units. Neither is an elapsed-time measurement.

See [the sampling and profiling instructions](ops/scorecard/README.md) for workload definitions, reporting limits and how to check the BEAM calls. These results cover only the listed functions and controls.
