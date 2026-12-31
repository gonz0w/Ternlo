# M20 · Warehouse recovery within a session

The [#54 service measurements](M20-SERVICES.md) show a timing shift within
each VM start. Across the 90 combinations of guest, session, language and
recovery workload, the last five rounds always took more than twice as long
as the first five. The corresponding [#51 baseline](M20-BASELINE.md) ratios
were all below 1.10. The underlying work per batch is still 128 complete
recoveries or 16,384 snapshot recoveries.

## Historical evidence

For each session, divide the median of rounds 26–30 by the median of
rounds 1–5. Each entry below is the median of those five session ratios
on one guest. Only the first numeric column uses #51. The remaining
columns are from #54. Reproduce the table with
`python3 -B ops/scorecard/drift.py --history` from `compiler/`.

```text
VM case language baseline_time mixed_time reductions bytes VM_GCs
1 cold ternlo 1.039 2.905 1.002 3.368 0.373
1 cold elixir 0.986 2.820 1.004 3.368 0.373
1 cold erlang 0.961 3.066 1.005 3.313 0.373
1 snapshot ternlo 0.986 3.986 1.004 3.368 0.371
1 snapshot elixir 1.003 4.401 1.005 2.920 0.622
1 snapshot erlang 1.018 4.144 1.005 3.506 0.622
2 cold ternlo 0.994 2.884 1.002 3.368 0.622
2 cold elixir 0.987 3.320 1.004 3.368 0.373
2 cold erlang 0.985 2.806 1.004 3.313 0.373
2 snapshot ternlo 0.981 3.332 1.004 3.506 0.371
2 snapshot elixir 0.971 4.193 1.005 2.920 0.622
2 snapshot erlang 0.981 4.088 1.005 2.920 0.629
3 cold ternlo 1.017 2.850 1.002 3.313 0.373
3 cold elixir 1.051 3.572 1.004 3.368 0.622
3 cold erlang 0.996 3.059 1.004 3.313 0.373
3 snapshot ternlo 1.007 3.408 1.004 3.448 0.371
3 snapshot elixir 0.985 4.481 1.005 2.920 0.629
3 snapshot erlang 0.993 4.365 1.005 2.920 0.622
```

Process memory after the batch grew by more than 2.7 times in every
session comparison. Reductions rose by less than 1%. VM-wide collection
counts often fell. Neither count measures the time spent scanning or
copying live data. The original driver did not record these counters.
The same direction of change across three languages makes a Ternlo-only
explanation unlikely.

## How to distinguish the drivers

The [matched experiment](ops/scorecard/README.md#warehouse-slowdown-investigation)
holds the compiled warehouse code fixed. The closest comparison is mixed
versus stream. Both run the same sensor work, but only mixed keeps prior
rounds in the process doing the replay. A collector on the same scheduler
still adds message traffic and can contribute to global GC counts.
Fresh workers also change closure copying and initial heap conditions.
A lower time in either control would establish sensitivity to the harness
without isolating a particular garbage collector mechanism.
