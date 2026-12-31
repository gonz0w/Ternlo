# M20 · Warehouse recovery within a session

**The large slowdown follows the mixed benchmark process across all three
languages.** With identical compiled code, the mixed driver took 5.82–6.12
times as long as the original driver for full replay, and 4.34–4.71 times
as long for snapshot replay. These are ranges of paired median ratios
across language and guest combinations. Recovery alone in fresh processes
removed most of the difference. Do not use the mixed control to estimate
a compiler regression or improvement.

## What changed between early and late rounds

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
The comparisons establish sensitivity to the harness without isolating
a particular garbage collector mechanism.

## What stayed in memory

Sending each round to a collector reduced median time in all 90 matched
comparisons. It also **increased** the five-session p95 summary in every
guest/language/workload cell. Process memory still grew by about 2.4–2.5
times from early to late rounds. Streaming results alone is insufficient.

The [request driver](ops/scorecard/sensor_service.erl) links one client
process per caller. The local Erlang evaluation process traps exits. It
receives a normal exit message after each linked client finishes, in
addition to the ready and result messages the benchmark consumes.
An [untimed diagnostic](ops/scorecard/mailbox_probe.erl) running the same
client fanout on the build host reproduced **4,182 normal exits** in a
dedicated trapping process. That is 34 rounds × 3 languages × (1 + 8 + 32)
clients. The process occupied 623,952 bytes after forced GC and 88,656
after draining exits and collecting again. The non-trapping control had
zero such messages. The probe consumes messages only inside its own
disposable process. Run the default drift check to inspect local counts.

This is direct evidence of mailbox retention in the local harness. The
timed guests did not count exit messages or vary trapping alone. The
collector and fresh workers change other process state too. The data
cannot assign a fraction of elapsed time to exit messages, heap scanning,
scheduler contention or host noise. In particular, stable collection
counts do not imply stable collection costs.

## Same-window comparison

One authorized window on 2026-12-31 used [b8e6de7](https://github.com/gonz0w/Ternlo/commit/b8e6de7)
with Elixir 1.20.4 and OTP 29.0.5 on the build host. Admission samples
showed 74.78–75.50% CPU idle, normal memory pressure, AC power and a
filesystem events daemon using a core. Three ARM Linux guests shared one
Mac. The original services stayed active. All 60 fresh VMs reported OTP
29, ERTS 17.1.4, JIT, one configured and online scheduler, multi-time-warp
mode and CLOCK_MONOTONIC with reported resolution 1,000,000,000 units/s.
These checks establish consistent settings, not constant CPU frequency.

One bundle served every arm. Its recorded archive SHA-256 was
`7fcee98dcd3df7cf01e3fb4cf029ffe1c6775f8751a7bb832d88332f11fb7733`.
All [32,400 measured rows](measurements/m20/drift) are retained. No retries
or database changes. Temporary directories were removed and guest
readiness passed. The [procedure](ops/scorecard/README.md#warehouse-slowdown-investigation)
reproduces the following tables from the four files.

```sh
python3 -B ops/scorecard/drift.py --report measurements/m20/drift
```

The first table shows median/p95 of batch means in ns per recovery,
summarized across five sessions. Each effect is the median paired time ratio
with its five-session range in brackets. The second table shows late/early
ratios using the same method as the historical table. The three resource
columns each give process bytes, VM collection count and reductions as
ratios, in that order. The original driver does not record these counters.

```text
VM case language original mixed stream fresh mixed/original stream/mixed
1 cold ternlo 4017.91/4462.57 23048.34/37073.89 18940.75/57596.03 3995.44/4765.62 5.970[5.322,6.458] 0.822[0.763,0.863]
1 cold elixir 3802.74/4305.02 22433.92/35605.14 17639.81/49926.43 3379.55/4379.23 6.032[5.411,6.466] 0.776[0.759,0.850]
1 cold erlang 3841.30/4111.00 22368.65/37081.38 17910.81/51498.05 3255.70/4089.20 6.124[5.527,6.617] 0.818[0.785,0.824]
1 snapshot ternlo 25.13/26.70 107.95/160.06 83.83/237.79 29.39/39.11 4.465[3.999,4.553] 0.792[0.755,0.803]
1 snapshot elixir 23.94/25.99 103.69/156.36 79.97/231.43 28.70/34.00 4.335[3.825,4.877] 0.826[0.750,0.873]
1 snapshot erlang 23.23/26.29 102.68/154.37 80.87/224.83 27.75/35.06 4.438[3.963,4.917] 0.807[0.763,0.833]
2 cold ternlo 4195.31/5033.86 22342.45/32894.86 17633.79/56414.38 3979.17/5581.70 5.818[4.849,7.520] 0.787[0.559,0.866]
2 cold elixir 3595.54/4189.78 22110.35/35388.67 17962.89/54769.85 3592.29/3800.45 5.996[5.746,8.636] 0.814[0.581,0.842]
2 cold erlang 3924.97/4836.26 22072.59/36498.70 18267.09/51444.99 3341.15/4304.03 6.016[5.389,7.317] 0.772[0.643,0.852]
2 snapshot ternlo 24.49/30.03 106.67/158.20 82.67/231.49 29.80/35.65 4.356[3.944,5.808] 0.770[0.613,0.825]
2 snapshot elixir 23.26/26.65 103.22/152.82 80.00/241.93 29.24/34.98 4.407[3.923,5.905] 0.745[0.584,0.864]
2 snapshot erlang 22.95/26.32 102.44/159.33 80.22/232.20 28.13/32.98 4.414[4.040,6.130] 0.795[0.583,0.801]
3 cold ternlo 3914.23/4789.06 23759.93/36225.27 17606.93/58132.16 3918.95/5237.63 5.886[5.223,6.586] 0.776[0.661,0.786]
3 cold elixir 3802.90/4303.06 22627.77/36864.59 17284.02/53546.88 3417.64/4769.21 5.926[5.697,6.880] 0.759[0.691,0.803]
3 cold erlang 3732.09/4239.59 22708.82/35811.20 17620.77/55593.10 3441.08/4068.36 6.043[5.620,7.036] 0.767[0.705,0.815]
3 snapshot ternlo 24.72/27.89 107.97/159.77 83.00/234.85 29.83/39.45 4.382[3.995,5.041] 0.754[0.736,0.868]
3 snapshot elixir 23.69/25.95 104.68/158.24 79.60/227.20 28.72/37.94 4.418[4.320,4.908] 0.759[0.748,0.769]
3 snapshot erlang 23.17/25.73 109.10/154.17 79.87/226.21 28.12/33.31 4.709[4.436,5.047] 0.746[0.710,0.769]

VM case language late/early timing (original mixed stream fresh) bytes/GC/reductions (mixed stream fresh)
1 cold ternlo 1.054 3.163 3.448 0.985 3.257/0.373/1.002 2.380/1.000/1.000 1.000/1.000/1.000
1 cold elixir 0.926 3.038 3.925 1.012 3.313/0.373/1.005 2.440/1.000/1.000 1.000/1.000/1.000
1 cold erlang 1.013 2.999 3.699 1.047 3.313/0.373/1.004 2.498/1.000/1.000 1.000/1.000/1.000
1 snapshot ternlo 1.053 3.610 3.225 1.047 2.814/0.622/1.004 2.440/1.000/1.000 1.000/1.000/1.000
1 snapshot elixir 0.938 3.179 3.307 1.051 3.257/0.621/1.005 2.440/1.000/1.000 1.000/1.000/1.000
1 snapshot erlang 0.955 3.769 3.321 1.031 2.814/0.622/1.005 2.440/1.000/1.000 1.000/1.000/1.000
2 cold ternlo 1.019 2.891 4.187 1.071 3.257/0.373/1.002 2.380/1.000/1.000 1.000/1.000/1.000
2 cold elixir 1.011 3.461 3.906 1.004 3.368/0.378/1.004 2.522/1.000/1.000 1.000/1.000/1.000
2 cold erlang 0.990 2.887 4.020 0.967 3.368/0.373/1.004 2.522/1.000/1.000 1.000/1.000/1.000
2 snapshot ternlo 1.010 3.287 3.642 1.033 3.257/0.367/1.004 2.440/1.000/1.000 1.000/1.000/1.000
2 snapshot elixir 1.011 3.610 3.305 1.035 3.257/0.621/1.005 2.440/1.000/1.000 1.000/1.000/1.000
2 snapshot erlang 1.028 2.934 3.594 1.003 3.257/0.371/1.005 2.440/1.000/1.000 1.000/1.000/1.000
3 cold ternlo 1.023 3.259 3.691 1.064 3.257/0.373/1.002 2.498/1.000/1.000 1.000/1.000/1.000
3 cold elixir 1.005 3.011 4.129 0.975 3.260/0.373/1.004 2.522/1.000/1.000 1.000/1.000/1.000
3 cold erlang 0.955 3.086 4.007 0.970 3.313/0.373/1.004 2.440/1.000/1.000 1.000/1.000/1.000
3 snapshot ternlo 0.985 3.553 3.516 1.018 3.257/0.367/1.004 2.440/1.000/1.000 1.000/1.000/1.000
3 snapshot elixir 1.004 3.158 3.685 0.959 3.257/0.371/1.005 2.440/1.000/1.000 1.000/1.000/1.000
3 snapshot erlang 0.986 3.632 3.529 1.054 3.257/0.371/1.005 2.440/1.000/1.000 1.000/1.000/1.000
```

## Implications for the final scorecard

Keep #51 frozen. The original arm with current code showed Ternlo full
replay median times 7.8–13.2% below #51 and snapshot medians 2.7–4.4%
below. **Guest 2 snapshot p95 remains flagged**, 30.03 ns versus about
27.61 ns, up 8.8%. The other five controls did not cross the 5% threshold
under the original driver. This cross-window observation does not establish
a cause. A fresh process is not a neutral replacement either. Its snapshot
p95 exceeded the original arm on all three guests for all three languages.

For [#55](https://github.com/gonz0w/Ternlo/issues/55), compare like with
like using the original scorecard for historical replay comparisons. Keep
the mixed application trial visible separately. Isolate the request
harness from the replay process and check its mailbox before interpreting
new timings. Report guest 2's tail even if it remains an outlier. No
language-wide parity conclusion follows from this investigation.
