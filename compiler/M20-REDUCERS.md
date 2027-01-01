# M20 · Removing the per-event callback from small replay loops
**Frozen warehouse replay reached practical parity with the faster
Elixir or Erlang reference for both cold and snapshot recovery on all
three guests.** With fresh processes, snapshots also reached parity
on all three. Cold recovery in fresh processes was inconclusive on
each guest. The paired median ratios were close to one, but each
guest had at least one session outside the 5% band.

## What the optimization bought

| Guest | Frozen cold median change | Isolated cold median change | Isolated snapshot median change |
|---|---:|---:|---:|
| 1 | −17.60% | −7.84% | +6.35% |
| 2 | −9.07% | −16.80% | −4.44% |
| 3 | −12.38% | −0.62% | +4.48% |

These changes compare Ternlo with its own concurrent base. The
candidate was faster in 15 of 15 frozen cold pairs and 14 of 15
isolated cold pairs. For snapshots those counts were 14 and nine.
The held-out history and independent counter each improved in all
15 pairs. Keep the change for the long replay gains. Short isolated
histories still have mixed evidence.

Cold recovery applies 602 events. Isolated reductions fell by
1,204 per recovery, exactly two per event in the session summaries.
Snapshot recovery applies two events and saved four reductions.
Process memory stayed at 88,464 bytes and 5,680 bytes respectively.
Frozen allocation stayed at 3,615 and 15 heap words per operation.
The warehouse module grew 72 bytes. The counter shrank 16 bytes.

## Campaign and limitations

On 2026-12-31 the [reviewed controller](https://github.com/gonz0w/Ternlo/commit/016de6f875ba383d8c6701c0391890790b7ac7ba)
ran once on three existing ARM Linux guests sharing one Mac.
Admission required AC, normal memory pressure, no competing x86
QEMU observed and three CPU samples at least 70% idle. The earlier
requested gap was busy. A later natural opening passed the checks.
Continuous host isolation was not measured. The local toolchain was
Elixir 1.20.4 and OTP 29.0.5. All guest runs used OTP 29, ERTS 17.1.4
and one online scheduler. Collection ran from 17:50:36 to 17:51:02 UTC.
All 90 runs completed with 27,000 timed batches and 720 separate
profiles. No retries. Scratch cleanup and all service readiness
checks passed. These observations apply to one host and window.

## Regression investigation

No frozen Ternlo row crossed the 5% threshold against either the
concurrent base or #51. None of the seven [#91 control flags](M20-PREDICATES.md)
recurred in that comparison. This does not explain their original cause.
Two isolated snapshot rows flagged against the concurrent base.

* Guest 1 median rose 6.35%. Elixir and Erlang medians rose 10.34%
  and 8.11% in the same comparison.
* Guest 3 p95 rose 9.83%. Reference p95s rose 18.31% and 19.88%.

These shifts were shared across languages despite unchanged reference
code. Both Ternlo rows had fewer reductions and unchanged memory and
collection counts. The data cannot establish a cause or rule out
intermittent regressions.

Against historical #55, eight frozen rows flagged. In each, at least
one reference tail also rose more than 5%. All three isolated snapshot
rows flagged against #55. Both reference medians rose over 7% on
every guest. Guest 2 Ternlo p95 rose 12.25% while both reference
tails rose less than 2%. Keep that tail and the two concurrent flags
visible in future comparisons. Standalone decisions remain misses.

## What changed

[The original replay optimization](M20-REPLAY.md) removed trace
bookkeeping and replaced an indirect callback with a direct local call.
That still meant one call and return per event. [The compiler](lib/ternlo/forms.ex)
now supplies an explicit OTP inline hint for generated pure reducer
callbacks with two parameters when the emitted body fits in 4,096 bytes
of Erlang external term format. This bounds the input to the hint.
Compiled size can still grow because the original callback stays exported.

The loop checks the next sequence and head before using an event.
Neither guard moved. OTP can now execute the reducer in that loop.
Live actors and recovery traces retain their callback. An instrumented
module suppresses hints. Large reducers keep the original call path.
An inlined exception can lose a private call frame.

[Persistent actor tests](test/persistent_test.exs) inspect the compiled
loop and exported callback, exercise reached and skipped faults, compare
against traced recovery and check long histories and checkpoint rejection.
A separate disposable PostgreSQL crash audit passed, including takeover
by workers 2 and 3. The audit found 290 available, 10 reserved, zero held,
10 events and eight receipts. Database time is outside the measurements.

## Reproducing the comparison

The [controller](ops/scorecard/reducer.py) pins the
[base](https://github.com/gonz0w/Ternlo/commit/58eecaed7923ba6335d1d21519adb6a2d7a37020)
and [candidate](https://github.com/gonz0w/Ternlo/commit/444cf7cd6871abd0d130dba819d98bc83f14f09f).
It builds each compiler and its inputs from a clean Git archive.
From `compiler/`, run `python3 -B ops/scorecard/reducer.py` for local
correctness checks and untimed profiles. Both commits must be available.
Only with new owner approval for timing and pinned guest access under
the [frozen procedure](ops/scorecard/README.md#frozen-procedure-for-issue-51)
may an operator add `--guests _build/new-reducer-run` with a fresh path.
Preserve the costs file and split the raw object by top-level key,
without altering any session. [Public data](measurements/m20/reducers)
contains the two bundle digests, module sizes and six session files.

The three arms use the same inputs as [#55](M20-FINAL.md). The original
driver retains its measurement process. The isolated driver creates
a process per batch outside timing. Separate profiling measures allocated
heap words and reductions. A guest visit runs six fresh VMs. Start with
base original, inline fresh, base profile, inline original, base fresh,
inline profile. Rotate left by the zero-based guest number plus session
number modulo six. Every guest sees each build first for two or three
of the five paired sessions in each arm. The first guest also rotates.

For every guest and workload, take 30 elapsed times divided by operations
per batch. Use their median and 29th sorted value as session median and
p95. Take the median of each statistic over five sessions. Ratios compare
session medians against the faster reference in that session. The range
shows the five observed ratios' extremes. A lead requires all five below
one. Otherwise parity requires all five within 0.95–1.05, a miss requires
all five above 1.05 and other findings are inconclusive. The change
threshold for investigation is over 5% in median or p95.

Run `python3 -B ops/scorecard/reducer_report.py` from `compiler/` to
regenerate the following tables without starting BEAM.
`python3 -B ops/scorecard/test_reducer.py` checks the archive, clock
agreement, build order and report. CI checks consistency only.

## Reading the tables

Language columns show inline-build median/p95 in ns per operation.
An investigation marker compares Ternlo with the current base build.
The paired ratio divides inline by base within each session.
The three change columns report median/p95 changes against the
concurrent base, historical #55 and original #51 respectively.
Only the frozen suite has a #51 baseline. Rate is the reciprocal of
median time converted to operations per second.

Resource columns use medians within and then across sessions.
Isolated process bytes are measured after a batch and exclude other
processes. Frozen allocation profiles trace heap words per operation
in a separate VM once per session. VM collection counts include
background activity. Reductions are scheduler accounting units.
## Module sizes in bytes

| Module | Base | Inline |
|---|---:|---:|
| warehouse.stock.beam | 1464 | 1536 |
| bench.sum.beam | 1308 | 1292 |

## Isolated recovery

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | cold | 3564.45/4492.52 | 3576.98/4300.78 | 3599.29/4315.10 | 0.9917 [0.9726, 1.0693] | inconclusive |
| 2 | cold | 3332.03/3866.54 | 3380.70/4164.06 | 3439.29/3945.97 | 0.9836 [0.9409, 1.0548] | inconclusive |
| 3 | cold | 3569.34/4039.06 | 3515.79/4457.03 | 3405.11/3990.88 | 1.0062 [0.9452, 1.0482] | inconclusive |
| 1 | snapshot | 30.26/35.24 | 29.65/35.16 | 29.73/33.04 | 1.0166 [0.9801, 1.0228] | parity / investigate |
| 2 | snapshot | 28.76/33.33 | 28.42/31.53 | 27.97/29.02 | 1.0249 [0.9907, 1.0425] | parity |
| 3 | snapshot | 29.15/34.67 | 30.19/34.96 | 28.69/34.69 | 1.0161 [1.0139, 1.0317] | parity / investigate |

```text
VM case base_ns inline_ns paired_ratio[min,max] vs_base vs_55 vs_51
1 cold 3867.84/4850.59 3564.45/4492.52 0.8870[0.7421,0.9804] -7.84%/-7.38% +0.22%/+3.16% -
2 cold 4005.05/4767.91 3332.03/3866.54 0.8320[0.7805,0.9053] -16.80%/-18.90% -4.70%/-12.78% -
3 cold 3591.63/4347.98 3569.34/4039.06 0.9623[0.7256,1.0171] -0.62%/-7.10% +3.20%/-7.33% -
1 snapshot 28.45/35.38 30.26/35.24 0.9948[0.8922,1.0887] +6.35%/-0.42% +11.29%/+13.41% -
2 snapshot 30.09/34.37 28.76/33.33 0.9424[0.9065,1.0229] -4.44%/-3.04% +4.99%/+12.25% -
3 snapshot 27.90/31.57 29.15/34.67 1.0108[0.9420,1.0914] +4.48%/+9.83% +6.08%/+0.38% -
```

```text
VM case build language ops/s reductions/op VM_GC/batch process_bytes
1 cold base ternlo 258542 3021.2891 112.0 88464.0
1 cold base elixir 318557 1815.2891 112.0 88464.0
1 cold base erlang 294450 1815.2891 112.0 88464.0
2 cold base ternlo 249685 3021.2891 112.0 88464.0
2 cold base elixir 298209 1815.2891 112.0 88464.0
2 cold base erlang 288749 1815.2891 112.0 88464.0
3 cold base ternlo 278425 3021.2891 112.0 88464.0
3 cold base elixir 307739 1815.2891 112.0 88464.0
3 cold base erlang 312529 1815.2891 112.0 88464.0
1 snapshot base ternlo 35146241 16.0746 1213.0 5680.0
1 snapshot base elixir 37217036 12.0746 1213.0 5680.0
1 snapshot base erlang 36368479 12.0746 1213.0 5680.0
2 snapshot base ternlo 33230468 16.0746 1213.0 5680.0
2 snapshot base elixir 35332542 12.0746 1213.0 5680.0
2 snapshot base erlang 35281868 12.0746 1213.0 5680.0
3 snapshot base ternlo 35839754 16.0746 1213.0 5680.0
3 snapshot base elixir 36706291 12.0746 1213.0 5680.0
3 snapshot base erlang 36687428 12.0746 1213.0 5680.0
1 cold inline ternlo 280548 1817.2891 112.0 88464.0
1 cold inline elixir 279565 1815.2891 112.0 88464.0
1 cold inline erlang 277833 1815.2891 112.0 88464.0
2 cold inline ternlo 300117 1817.2891 112.0 88464.0
2 cold inline elixir 295797 1815.2891 112.0 88464.0
2 cold inline erlang 290758 1815.2891 112.0 88464.0
3 cold inline ternlo 280164 1817.2891 112.0 88464.0
3 cold inline elixir 284431 1815.2891 112.0 88464.0
3 cold inline erlang 293676 1815.2891 112.0 88464.0
1 snapshot inline ternlo 33048882 12.0746 1213.0 5680.0
1 snapshot inline elixir 33729285 12.0746 1213.0 5680.0
1 snapshot inline erlang 33641294 12.0746 1213.0 5680.0
2 snapshot inline ternlo 34774783 12.0746 1213.0 5680.0
2 snapshot inline elixir 35183940 12.0746 1213.0 5680.0
2 snapshot inline erlang 35758287 12.0746 1213.0 5680.0
3 snapshot inline ternlo 34304570 12.0746 1213.0 5680.0
3 snapshot inline elixir 33126897 12.0746 1213.0 5680.0
3 snapshot inline erlang 34856460 12.0746 1213.0 5680.0
```

## Frozen suite

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | decision | 15.93/19.16 | 14.78/17.67 | 14.57/16.87 | 1.0939 [1.0851, 1.1101] | miss |
| 2 | decision | 16.75/18.18 | 15.54/17.14 | 15.52/17.68 | 1.0877 [1.0796, 1.0927] | miss |
| 3 | decision | 16.74/19.13 | 15.65/18.08 | 15.55/17.26 | 1.0767 [1.0508, 1.0982] | miss |
| 1 | cold | 3407.06/4416.34 | 3431.80/3987.30 | 3355.79/3905.93 | 1.0198 [1.0153, 1.0240] | parity |
| 2 | cold | 3590.49/4445.31 | 3673.83/4039.71 | 3654.95/4200.52 | 1.0083 [0.9816, 1.0378] | parity |
| 3 | cold | 3643.07/4348.63 | 3701.33/4494.79 | 3577.31/4082.36 | 0.9844 [0.9763, 1.0205] | parity |
| 1 | snapshot | 21.08/27.83 | 21.49/23.93 | 20.87/25.07 | 1.0103 [1.0091, 1.0263] | parity |
| 2 | snapshot | 22.01/25.19 | 22.42/26.71 | 21.31/26.64 | 1.0237 [0.9936, 1.0469] | parity |
| 3 | snapshot | 22.31/25.09 | 22.59/26.23 | 22.27/26.08 | 1.0016 [0.9888, 1.0218] | parity |
| 1 | shared_decision | 15.73/17.60 | 16.29/20.34 | 15.88/20.47 | 0.9975 [0.9816, 1.0003] | parity |
| 2 | shared_decision | 16.94/18.87 | 16.90/19.94 | 17.28/19.10 | 0.9865 [0.9777, 1.0210] | parity |
| 3 | shared_decision | 16.66/19.03 | 17.07/20.17 | 17.02/19.17 | 0.9964 [0.9792, 1.0304] | parity |
| 1 | shared_cold | 3421.06/4334.96 | 4324.22/5049.80 | 4266.76/5482.09 | 0.8018 [0.7799, 0.8214] | lead |
| 2 | shared_cold | 3594.40/4179.69 | 4556.80/5326.17 | 4452.15/5255.86 | 0.8079 [0.7999, 0.8231] | lead |
| 3 | shared_cold | 3719.73/4416.34 | 4612.47/5936.52 | 4437.34/5549.48 | 0.8148 [0.8059, 0.8523] | lead |
| 1 | shared_snapshot | 21.10/25.02 | 24.31/29.24 | 24.57/30.16 | 0.8698 [0.8660, 0.8950] | lead |
| 2 | shared_snapshot | 22.30/25.67 | 25.63/28.73 | 25.43/28.35 | 0.8704 [0.8503, 0.8768] | lead |
| 3 | shared_snapshot | 22.41/26.78 | 26.66/29.56 | 25.92/29.65 | 0.8684 [0.8617, 0.8827] | lead |
| 1 | holdout | 1451.42/1887.70 | 1504.07/1978.84 | 1575.85/1873.21 | 0.9832 [0.9227, 1.0079] | inconclusive |
| 2 | holdout | 1545.74/1870.44 | 1582.36/1879.88 | 1536.05/2044.76 | 0.9927 [0.9836, 1.0096] | parity |
| 3 | holdout | 1561.12/1847.66 | 1603.11/1819.50 | 1610.52/1932.94 | 0.9738 [0.9353, 0.9924] | lead |
| 1 | counter | 385.58/576.82 | 1119.06/1332.52 | 1111.98/1282.55 | 0.3513 [0.3468, 0.3585] | lead |
| 2 | counter | 410.24/491.54 | 1166.34/1334.31 | 1134.12/1304.04 | 0.3495 [0.3479, 0.3617] | lead |
| 3 | counter | 403.89/458.82 | 1169.27/1277.18 | 1155.19/1292.64 | 0.3508 [0.3483, 0.3554] | lead |

```text
VM case base_ns inline_ns paired_ratio[min,max] vs_base vs_55 vs_51
1 decision 16.78/20.23 15.93/19.16 0.9711[0.9498,1.0170] -5.02%/-5.30% -2.50%/+8.82% -9.98%/+3.11%
2 decision 16.67/19.30 16.75/18.18 1.0060[0.9571,1.0491] +0.48%/-5.77% +3.92%/+3.48% -6.02%/-4.53%
3 decision 17.93/20.09 16.74/19.13 0.9733[0.9198,1.0185] -6.62%/-4.80% +3.02%/+7.52% -5.10%/+3.30%
1 cold 4134.93/4909.84 3407.06/4416.34 0.8240[0.7631,0.8575] -17.60%/-10.05% -2.94%/+2.35% -25.55%/-10.80%
2 cold 3948.57/5430.99 3590.49/4445.31 0.9024[0.8251,0.9404] -9.07%/-18.15% +1.01%/+8.32% -21.05%/-13.96%
3 cold 4157.88/5008.14 3643.07/4348.63 0.8994[0.8335,0.9169] -12.38%/-13.17% +0.95%/-0.08% -19.18%/-11.58%
1 snapshot 23.78/31.79 21.08/27.83 0.9157[0.8568,0.9621] -11.34%/-12.46% -3.14%/+0.03% -18.39%/+1.82%
2 snapshot 22.57/25.91 22.01/25.19 0.9477[0.9053,1.0099] -2.50%/-2.78% +1.12%/+4.25% -14.06%/-8.76%
3 snapshot 24.49/28.35 22.31/25.09 0.9441[0.8821,0.9642] -8.91%/-11.52% +1.33%/+2.05% -12.50%/-8.24%
1 shared_decision 16.39/19.42 15.73/17.60 0.9615[0.9499,1.0077] -4.01%/-9.38% -3.64%/-6.44% -11.63%/-5.32%
2 shared_decision 16.57/19.48 16.94/18.87 0.9847[0.9719,1.0479] +2.21%/-3.13% +5.92%/+9.11% -4.60%/-0.84%
3 shared_decision 17.66/19.51 16.66/19.03 0.9965[0.9437,1.0175] -5.63%/-2.44% +2.12%/+9.36% -5.57%/+2.66%
1 shared_cold 4243.49/5643.88 3421.06/4334.96 0.8191[0.7652,0.8663] -19.38%/-23.19% -3.67%/+3.88% -25.02%/-13.54%
2 shared_cold 3970.38/5075.85 3594.40/4179.69 0.9033[0.8004,0.9385] -9.47%/-17.66% +1.86%/+1.41% -21.43%/-18.45%
3 shared_cold 4020.18/5388.67 3719.73/4416.34 0.8598[0.7692,0.9253] -7.47%/-18.04% +1.36%/+0.57% -18.13%/-12.19%
1 shared_snapshot 23.88/29.03 21.10/25.02 0.9141[0.8711,0.9772] -11.62%/-13.80% -3.04%/+2.71% -19.11%/-9.92%
2 shared_snapshot 22.91/30.51 22.30/25.67 0.9460[0.9030,0.9920] -2.66%/-15.88% +2.49%/+6.61% -13.47%/-10.55%
3 shared_snapshot 24.72/28.79 22.41/26.78 0.9170[0.8611,0.9668] -9.32%/-6.99% +1.77%/-2.70% -12.34%/-2.26%
1 holdout 1855.30/2347.98 1451.42/1887.70 0.8025[0.7666,0.8725] -21.77%/-19.60% -9.15%/+7.00% -26.50%/-9.97%
2 holdout 1753.26/2136.23 1545.74/1870.44 0.8639[0.8040,0.9294] -11.84%/-12.44% -3.06%/+5.01% -22.44%/-11.13%
3 holdout 1814.62/2409.83 1561.12/1847.66 0.8641[0.7833,0.8665] -13.97%/-23.33% -1.63%/+0.13% -20.58%/-11.43%
1 counter 1053.47/1233.56 385.58/576.82 0.3660[0.3592,0.3844] -63.40%/-53.24% -61.02%/-48.12% -65.41%/-51.95%
2 counter 1052.25/1195.96 410.24/491.54 0.3857[0.3651,0.3914] -61.01%/-58.90% -58.29%/-52.15% -63.04%/-59.05%
3 counter 1107.26/1230.31 403.89/458.82 0.3700[0.3641,0.3832] -63.52%/-62.71% -59.05%/-56.44% -63.77%/-62.39%
```

```text
VM case build language ops/s reductions/op VM_GC/batch allocated_words/op
1 decision base ternlo 59609775 7.4198 50 10.625
1 decision base elixir 65476024 5.6357 50 10.625
1 decision base erlang 65719489 5.636 50 10.625
2 decision base ternlo 59971211 7.4198 50 10.625
2 decision base elixir 64466945 5.6357 50 10.625
2 decision base erlang 65854274 5.636 50 10.625
3 decision base ternlo 55771380 7.4198 50 10.625
3 decision base elixir 59888951 5.6357 50 10.625
3 decision base erlang 60555269 5.636 50 10.625
1 cold base ternlo 241842 3029.6328 67 3615.0
1 cold base elixir 287425 1818.2031 67 3615.0
1 cold base erlang 287910 1818.25 67 3615.0
2 cold base ternlo 253256 3029.6328 67 3615.0
2 cold base elixir 289634 1818.2031 67 3615.0
2 cold base erlang 286861 1818.25 67 3615.0
3 cold base ternlo 240507 3029.6328 67 3615.0
3 cold base elixir 263861 1818.2031 67 3615.0
3 cold base erlang 268814 1818.25 67 3615.0
1 snapshot base ternlo 42055223 16.0181 59 15.0
1 snapshot base elixir 45085802 12.076 59 15.0
1 snapshot base erlang 47176439 12.0767 59 15.0
2 snapshot base ternlo 44301076 16.0181 59 15.0
2 snapshot base elixir 45516358 12.076 59 15.0
2 snapshot base erlang 47329825 12.0767 59 15.0
3 snapshot base ternlo 40834536 16.0181 59 15.0
3 snapshot base elixir 43281855 12.076 59 15.0
3 snapshot base erlang 44421188 12.0767 59 15.0
1 shared_decision base ternlo 61018098 7.4201 50 10.625
1 shared_decision base elixir 57785517 7.4212 85 10.625
1 shared_decision base erlang 58765719 7.4212 85 10.625
2 shared_decision base ternlo 60334669 7.4201 50 10.625
2 shared_decision base elixir 59337649 7.4212 85 10.625
2 shared_decision base erlang 59542078 7.4212 85 10.625
3 shared_decision base ternlo 56640986 7.4201 50 10.625
3 shared_decision base elixir 55601794 7.4212 85 10.625
3 shared_decision base erlang 56201783 7.4212 85 10.625
1 shared_cold base ternlo 235655 3027.5859 113 3615.0
1 shared_cold base elixir 222770 3028.6562 113 3615.0
1 shared_cold base erlang 220144 3028.7031 113 3615.0
2 shared_cold base ternlo 251865 3027.5859 113 3615.0
2 shared_cold base elixir 226925 3028.6562 113 3615.0
2 shared_cold base erlang 227598 3028.7031 113 3615.0
3 shared_cold base ternlo 248745 3027.5859 113 3615.0
3 shared_cold base elixir 212338 3028.6562 113 3615.0
3 shared_cold base erlang 212038 3028.7031 113 3615.0
1 shared_snapshot base ternlo 41878286 16.0247 60 15.0
1 shared_snapshot base elixir 38706141 17.0117 60 15.0
1 shared_snapshot base erlang 39660667 17.012 60 15.0
2 shared_snapshot base ternlo 43656731 16.0247 60 15.0
2 shared_snapshot base elixir 40044385 17.0117 60 15.0
2 shared_snapshot base erlang 39453802 17.012 60 15.0
3 shared_snapshot base ternlo 40460565 16.0247 60 15.0
3 shared_snapshot base elixir 37818336 17.0117 60 15.0
3 shared_snapshot base erlang 37525996 17.012 60 15.0
1 holdout base ternlo 538995 1297.9023 97 1545.0
1 holdout base elixir 660644 780.3008 58 1545.0
1 holdout base erlang 631579 782.9922 97 1545.0
2 holdout base ternlo 570367 1297.9023 97 1545.0
2 holdout base elixir 661819 780.3008 58 1545.0
2 holdout base erlang 654941 782.9922 97 1545.0
3 holdout base ternlo 551080 1297.9023 97 1545.0
3 holdout base elixir 609433 780.3008 58 1545.0
3 holdout base erlang 616713 782.9922 97 1545.0
1 counter base ternlo 949247 779.0547 0 3.0
1 counter base elixir 873781 780.0547 0 3.0
1 counter base erlang 882061 780.0547 0 3.0
2 counter base ternlo 950346 779.0547 0 3.0
2 counter base elixir 878781 780.0547 0 3.0
2 counter base erlang 871613 780.0547 0 3.0
3 counter base ternlo 903130 779.0547 0 3.0
3 counter base elixir 847273 780.0547 0 3.0
3 counter base erlang 840031 780.0547 0 3.0
1 decision inline ternlo 62758918 7.4198 50 10.625
1 decision inline elixir 67673327 5.6357 50 10.625
1 decision inline erlang 68650969 5.636 50 10.625
2 decision inline ternlo 59686703 7.4198 50 10.625
2 decision inline elixir 64361404 5.6357 50 10.625
2 decision inline erlang 64440511 5.636 50 10.625
3 decision inline ternlo 59722983 7.4198 50 10.625
3 decision inline elixir 63877796 5.6357 50 10.625
3 decision inline erlang 64300845 5.636 50 10.625
1 cold inline ternlo 293508 1820.0781 67 3615.0
1 cold inline elixir 291392 1818.2031 67 3615.0
1 cold inline erlang 297992 1818.25 67 3615.0
2 cold inline ternlo 278513 1820.0781 67 3615.0
2 cold inline elixir 272196 1818.2031 67 3615.0
2 cold inline erlang 273602 1818.25 67 3615.0
3 cold inline ternlo 274494 1820.0781 67 3615.0
3 cold inline elixir 270173 1818.2031 67 3615.0
3 cold inline erlang 279540 1818.25 67 3615.0
1 snapshot inline ternlo 47435476 12.0755 59 15.0
1 snapshot inline elixir 46526157 12.076 59 15.0
1 snapshot inline erlang 47923949 12.0767 59 15.0
2 snapshot inline ternlo 45437465 12.0755 59 15.0
2 snapshot inline elixir 44610111 12.076 59 15.0
2 snapshot inline erlang 46928750 12.0767 59 15.0
3 snapshot inline ternlo 44828841 12.0755 59 15.0
3 snapshot inline elixir 44263615 12.076 59 15.0
3 snapshot inline erlang 44900465 12.0767 59 15.0
1 shared_decision inline ternlo 63568060 7.4201 50 10.625
1 shared_decision inline elixir 61372893 7.4212 85 10.625
1 shared_decision inline erlang 62954851 7.4212 85 10.625
2 shared_decision inline ternlo 59030380 7.4201 50 10.625
2 shared_decision inline elixir 59170283 7.4212 85 10.625
2 shared_decision inline erlang 57864141 7.4212 85 10.625
3 shared_decision inline ternlo 60019269 7.4201 50 10.625
3 shared_decision inline elixir 58590610 7.4212 85 10.625
3 shared_decision inline erlang 58767932 7.4212 85 10.625
1 shared_cold inline ternlo 292307 1826.0547 113 3615.0
1 shared_cold inline elixir 231256 3028.6562 113 3615.0
1 shared_cold inline erlang 234370 3028.7031 113 3615.0
2 shared_cold inline ternlo 278211 1826.0547 113 3615.0
2 shared_cold inline elixir 219452 3028.6562 113 3615.0
2 shared_cold inline erlang 224611 3028.7031 113 3615.0
3 shared_cold inline ternlo 268837 1826.0547 113 3615.0
3 shared_cold inline elixir 216804 3028.6562 113 3615.0
3 shared_cold inline erlang 225360 3028.7031 113 3615.0
1 shared_snapshot inline ternlo 47384031 12.0805 60 15.0
1 shared_snapshot inline elixir 41142157 17.0117 60 15.0
1 shared_snapshot inline erlang 40697198 17.012 60 15.0
2 shared_snapshot inline ternlo 44851851 12.0805 60 15.0
2 shared_snapshot inline elixir 39023089 17.0117 60 15.0
2 shared_snapshot inline erlang 39321616 17.012 60 15.0
3 shared_snapshot inline ternlo 44620316 12.0805 60 15.0
3 shared_snapshot inline elixir 37506281 17.0117 60 15.0
3 shared_snapshot inline erlang 38584634 17.012 60 15.0
1 holdout inline ternlo 688982 784.9766 96 1545.0
1 holdout inline elixir 664863 780.3008 58 1545.0
1 holdout inline erlang 634579 782.9922 97 1545.0
2 holdout inline ternlo 646941 784.9766 96 1545.0
2 holdout inline elixir 631968 780.3008 58 1545.0
2 holdout inline erlang 651019 782.9922 97 1545.0
3 holdout inline ternlo 640568 784.9766 96 1545.0
3 holdout inline elixir 623788 780.3008 58 1545.0
3 holdout inline erlang 620919 782.9922 97 1545.0
1 counter inline ternlo 2593495 265.0547 0 3.0
1 counter inline elixir 893607 780.0547 0 3.0
1 counter inline erlang 899298 780.0547 0 3.0
2 counter inline ternlo 2437608 265.0547 0 3.0
2 counter inline elixir 857383 780.0547 0 3.0
2 counter inline erlang 881745 780.0547 0 3.0
3 counter inline ternlo 2475930 265.0547 0 3.0
3 counter inline elixir 855233 780.0547 0 3.0
3 counter inline erlang 865657 780.0547 0 3.0
```
