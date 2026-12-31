# M20 · Private predicates on BEAM

**Standalone decisions took 1.53–5.98% less median time per guest**
than the #55 compiler rebuilt in the same window. The inlined build
was quicker in 12 of 15 paired sessions. Each guest had one reversal,
so the five-session rule gives no consistent lead over the prior build.
The remaining median ratio to the faster standalone reference was
1.0834–1.1025. All three guests still miss. When Elixir and Erlang call
the same Ternlo permission helper, all three guests reach practical
parity. That suggests examining the permission boundary next.

Keep the narrow optimization for the smaller module, lower work per
decision and improved medians. The measurements do not establish a
general speedup. The [previous scorecard](M20-FINAL.md) remains frozen.

## One comparison on three guests

On 2026-12-31 both builds used the unchanged #51 suite on three ARM
Linux guests sharing one Mac, ERTS 17.1.4, one online scheduler.
Preflight passed on AC with normal memory pressure, three successive
CPU samples at least 70% idle and no other active x86 QEMU observed.
A natural opening preceded the requested quiet gap. Other projects
were active that day, including a nearby host diagnostic. Continuous
host isolation was not measured. Guest collection ran from 15:33:14
through 15:33:30 UTC. All 30 fresh BEAM runs passed with no retries.
The controller verified service health and scratch cleanup.

Each build has five rotated sessions per guest, with 30 timed batches
per language and case per session. The following comparison uses
Ternlo ns/op. Each build column shows the median of session medians
and median of session p95s. Change compares those medians. Paired
change summarizes the five individual median ratios minus one.

| Guest | Case | Base | Inline | Median change | Paired change [range] |
|---|---|---:|---:|---:|---:|
| 1 | decision | 17.15/20.45 | 16.13/18.74 | -5.98% | -3.37% [-7.96%, +0.64%] |
| 2 | decision | 16.96/20.55 | 16.70/19.08 | -1.53% | -3.38% [-9.20%, +0.52%] |
| 3 | decision | 17.08/20.61 | 16.37/19.25 | -4.19% | -2.14% [-5.15%, +0.54%] |
| 1 | shared_decision | 16.97/20.20 | 16.20/18.51 | -4.54% | -3.76% [-7.59%, -2.62%] |
| 2 | shared_decision | 17.23/20.08 | 16.52/19.28 | -4.13% | -4.13% [-8.06%, -1.24%] |
| 3 | shared_decision | 17.12/20.00 | 16.53/20.98 | -3.49% | -3.27% [-5.17%, +3.34%] |

## What changed

The [warehouse planner](../examples/durable/workflow.ternlo) checks the
request and then calls a private function to check the stock bounds.
The standalone references already express those checks directly.
After [the guard work](M20-DECISIONS.md), the extra call remained.

[Code generation](lib/ternlo/forms.ex) now asks OTP to inline a private
pure Boolean function with at most four parameters and a small expression
over integer and Boolean locals or literals. Each comparison, Boolean
operator, addition, subtraction or generated temporary costs one of four
levels on its path. Single-expression blocks are transparent. Calls,
division, user bindings, callbacks, tests and public functions stay
outside the hint. A breakpoint suppresses hints across the module.
OTP handles eager arguments and binding hygiene. Inlining can remove
a private stack frame and duplicate code at multiple call sites.

The separate [admission example](test/predicate_test.exs) checks the
resulting BEAM, boundary values, large integers, a skipped arithmetic
fault and a required fault in an argument. The route selector from #53
has no eligible helper and serves as a negative control.

## Untimed local profile

The warehouse module shrank from 1,712 to 1,652 bytes. Decision reductions
fell from 9.420 to 7.420 per operation. Allocation stayed at 10.625 heap
words per operation, including the harness. The route module stayed at
744 bytes and 6.009 reductions per operation. These are local diagnostics.
See the [profile and raw records](measurements/m20/predicates).

## Reproduction

Start from a checkout containing both measured commits. From
`compiler/ops/scorecard`, use the existing #53 profile and #52 controller.
The profile requires an unused output path. Only with separate timing,
exclusive access and pinned guest authorization under the
[frozen procedure](README.md#frozen-procedure-for-issue-51) may the
operator substitute `--guests` and a new output path.

```sh
python3 -B -c '
import decision_comparison, replay_comparison
replay_comparison.main({
    "base": "fee3a774c436d7c2d7f7567c030588f55d52e983",
    "inline": "f4975357d59cb457ba21d6c062f49d60e69e3d64"
}, decision_comparison.profile)
' --profile ../../_build/new-predicate-profile.json
```

Split the guest result by build key, preserving all sessions. To verify
the candidate table offline, run the following in the same directory.

```sh
data=../../measurements/m20/predicates
python3 -B score.py "$data/inline.json" --baseline "$data/base.json"
```

## Investigation of changes above 5%

Seven in-window rows crossed the investigation threshold. All concern
controls outside the changed planner.

* Guest 1 cold median and p95 rose 5.22% and 6.80%. All five cold
  pairs slowed. Shared cold and alternate history medians rose 7.45%
  and 7.39%. The standalone references moved less than 3% in median
  time on these rows. This guest-specific effect remains unexplained.
* Guest 2 alternate history and counter p95 rose 6.55% and 13.78%.
  Erlang counter p95 also rose 14.34%. Both reference tails fell for
  alternate history.
* Guest 3 cold and shared snapshot p95 rose 6.68% and 6.62%.
  Both cold reference tails rose over 10%. Both shared snapshot
  reference tails fell.

The [driver](ops/scorecard/score_driver.erl) calls the stock or counter
reducer directly in these controls. Separate untimed rebuilds produced
[matching OTP module checksums](measurements/m20/predicates/code.json)
for 24 of 25 modules using `beam_lib:md5/1`. Only the workflow changed.
These identify executable differences across rebuilds, excluding build
metadata. They are not hashes of the original timed archives. Changes
in heap history, scheduling or other host activity remain possible.
Carry the recovery concerns into [#92](https://github.com/gonz0w/Ternlo/issues/92)
with fresh processes.

Historical comparisons also show drift. Against #55, 21 of 24 Ternlo
rows crossed the threshold with inlining and 23 with the unchanged
compiler. Both reference languages flagged 22 rows each in the inline
run. Against #51, the counts were eight for inlined Ternlo, 15 for
rebuilt base Ternlo and 24 each for the inline run's references.
The broad shift across unchanged code limits historical attribution.
No measurements were discarded.

The table gives signed percentage changes in median/p95 for inlined
Ternlo against each baseline. The last two columns compare the
references in the two current builds. Each cell uses the ratio of
the corresponding session summaries before rounding.

| Guest | Case | vs base | vs #55 | vs #51 | Elixir | Erlang |
|---|---|---:|---:|---:|---:|---:|
| 1 | decision | -5.98/-8.37 | -1.31/+6.44 | -8.89/+0.86 | -0.94/+3.88 | -0.14/-6.81 |
| 2 | decision | -1.53/-7.15 | +3.59/+8.59 | -6.32/+0.18 | +0.17/+7.29 | +0.26/+2.91 |
| 3 | decision | -4.19/-6.61 | +0.70/+8.18 | -7.23/+3.94 | -2.03/-6.14 | -1.46/-3.34 |
| 1 | cold | +5.22/+6.80 | +14.03/+11.21 | -12.54/-3.08 | +2.77/+0.22 | -0.87/+0.08 |
| 2 | cold | -2.03/-0.66 | +7.38/+23.58 | -16.07/-1.83 | -0.52/-2.87 | -0.60/-9.07 |
| 3 | cold | -2.09/+6.68 | +8.68/+17.12 | -12.99/+3.64 | -2.71/+10.64 | -0.27/+11.85 |
| 1 | snapshot | +1.31/-0.16 | +4.53/+4.67 | -11.93/+6.55 | +0.26/-0.28 | +2.12/+2.78 |
| 2 | snapshot | -3.26/+4.65 | +3.36/+26.82 | -12.16/+11.00 | -0.84/+1.98 | -0.62/+4.07 |
| 3 | snapshot | -1.88/+3.46 | +2.76/+12.97 | -11.27/+1.58 | -2.48/+12.28 | -1.60/+7.86 |
| 1 | shared_decision | -4.54/-8.36 | -0.78/-1.61 | -9.00/-0.43 | -3.28/+1.10 | +0.11/+8.05 |
| 2 | shared_decision | -4.13/-3.98 | +3.28/+11.51 | -6.99/+1.34 | -0.75/-5.92 | -1.34/-2.01 |
| 3 | shared_decision | -3.49/+4.90 | +1.29/+20.52 | -6.33/+13.14 | -2.18/+9.64 | +0.05/+1.59 |
| 1 | shared_cold | +7.45/-2.56 | +16.62/+23.98 | -9.22/+3.18 | +1.08/-2.44 | +1.07/+0.76 |
| 2 | shared_cold | -6.48/-14.80 | +7.02/+25.92 | -17.45/+1.26 | +2.36/-7.96 | -0.84/+3.97 |
| 3 | shared_cold | -1.93/+2.28 | +6.43/+28.88 | -14.03/+12.53 | -2.20/-5.08 | -4.18/+8.54 |
| 1 | shared_snapshot | +1.30/-9.52 | +4.26/+8.84 | -13.02/-4.55 | -0.40/-10.48 | +0.99/+1.88 |
| 2 | shared_snapshot | -1.12/-2.08 | +3.97/+22.25 | -12.22/+2.57 | -3.02/-0.96 | +0.77/-12.03 |
| 3 | shared_snapshot | -0.72/+6.62 | +4.94/+13.15 | -9.61/+13.65 | -2.29/-3.77 | -3.61/-7.26 |
| 1 | holdout | +7.39/-2.51 | +10.33/+18.83 | -10.74/-0.02 | -0.25/+5.88 | -1.34/+8.47 |
| 2 | holdout | -1.64/+6.55 | +4.70/+31.65 | -16.24/+11.42 | -2.06/-5.20 | +4.92/-7.06 |
| 3 | holdout | -2.74/+1.99 | +8.61/+27.28 | -12.31/+12.58 | -3.21/+2.06 | +3.78/-2.84 |
| 1 | counter | -0.34/-10.48 | +3.54/-2.23 | -8.13/-9.44 | +2.33/-2.16 | +0.64/+0.95 |
| 2 | counter | +1.62/+13.78 | +6.19/+34.64 | -5.91/+15.21 | +0.68/-1.00 | +0.64/+14.34 |
| 3 | counter | -1.73/-10.80 | +4.27/+9.47 | -7.74/-5.48 | -0.73/-4.60 | -0.84/+6.31 |

## Inlined build against both references

Times are median/p95 ns per operation. Ratios compare each session
with its faster reference. Brackets show the observed range. The
investigation marker compares Ternlo with the current base build.

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | decision | 16.13/18.74 | 14.97/17.45 | 14.89/17.37 | 1.0834 [1.0738, 1.1332] | miss |
| 2 | decision | 16.70/19.08 | 15.16/18.06 | 15.19/17.84 | 1.0934 [1.0899, 1.1076] | miss |
| 3 | decision | 16.37/19.25 | 15.06/17.75 | 15.15/18.17 | 1.1025 [1.0857, 1.1327] | miss |
| 1 | cold | 4002.44/4798.83 | 3475.42/4319.98 | 3483.24/4219.40 | 1.1392 [1.1166, 1.2502] | miss / investigate |
| 2 | cold | 3817.05/5071.61 | 3493.16/4420.90 | 3485.19/4067.38 | 1.0970 [1.0745, 1.1805] | miss |
| 3 | cold | 3922.04/5097.33 | 3514.00/4773.77 | 3557.45/4797.85 | 1.1316 [1.0836, 1.2185] | miss / investigate |
| 1 | snapshot | 22.75/29.12 | 21.72/26.02 | 21.30/27.61 | 1.0761 [1.0484, 1.0958] | inconclusive |
| 2 | snapshot | 22.50/30.65 | 21.90/27.14 | 21.21/27.78 | 1.0596 [1.0399, 1.0729] | inconclusive |
| 3 | snapshot | 22.62/27.77 | 21.89/28.73 | 21.45/27.49 | 1.0493 [1.0160, 1.1241] | inconclusive |
| 1 | shared_decision | 16.20/18.51 | 16.14/19.10 | 16.36/20.59 | 0.9909 [0.9829, 1.0109] | parity |
| 2 | shared_decision | 16.52/19.28 | 16.48/20.03 | 16.79/19.15 | 0.9976 [0.9913, 1.0076] | parity |
| 3 | shared_decision | 16.53/20.98 | 16.51/20.17 | 16.71/20.20 | 1.0037 [0.9871, 1.0291] | parity |
| 1 | shared_cold | 4141.60/5173.50 | 4271.32/5390.95 | 4327.31/5576.17 | 0.9680 [0.9107, 0.9967] | lead / investigate |
| 2 | shared_cold | 3776.53/5189.78 | 4360.03/5558.92 | 4270.35/5861.00 | 0.9161 [0.8704, 0.9866] | lead |
| 3 | shared_cold | 3905.93/5659.51 | 4404.13/6135.09 | 4331.21/5948.24 | 0.9155 [0.8838, 0.9421] | lead |
| 1 | shared_snapshot | 22.69/26.51 | 24.39/29.08 | 24.55/30.53 | 0.9403 [0.8836, 0.9435] | lead |
| 2 | shared_snapshot | 22.62/29.43 | 24.77/31.03 | 25.38/30.76 | 0.9205 [0.9132, 0.9377] | lead |
| 3 | shared_snapshot | 23.11/31.14 | 25.22/30.38 | 25.05/31.65 | 0.9129 [0.8636, 0.9302] | lead / investigate |
| 1 | holdout | 1762.53/2096.36 | 1485.19/1950.20 | 1508.54/1993.32 | 1.1469 [1.1182, 1.2181] | miss / investigate |
| 2 | holdout | 1669.35/2345.05 | 1509.85/1913.41 | 1571.86/1927.08 | 1.1120 [1.0795, 1.1741] | miss / investigate |
| 3 | holdout | 1723.55/2348.63 | 1518.64/2019.04 | 1557.78/1985.02 | 1.1460 [1.0887, 1.2821] | miss |
| 1 | counter | 1024.09/1087.08 | 1125.16/1291.83 | 1108.56/1329.27 | 0.9238 [0.8714, 0.9331] | lead |
| 2 | counter | 1044.44/1382.98 | 1126.95/1365.88 | 1127.44/1426.11 | 0.9282 [0.9261, 0.9297] | lead / investigate |
| 3 | counter | 1028.56/1153.16 | 1117.43/1344.40 | 1113.36/1334.96 | 0.9303 [0.9205, 0.9743] | lead |
