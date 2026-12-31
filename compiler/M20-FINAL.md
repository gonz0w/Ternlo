# M20 · Performance on the Erlang VM

## Where Ternlo stands

**Ternlo improved on its own baseline. The faster-reference target remains
open.** Across three guests, standalone decision medians fell 7.68–9.57%,
cold replay 19.95–23.30% and snapshot recovery 13.65–15.75% from #51. None
of the 24 paired baseline rows crossed the 5% median or p95 investigation
threshold. The [previous guest 2 snapshot flag](M20-DRIFT.md) did not
recur. Its p95 was 24.17 ns here, down from 30.03 in #83 and 27.61 at
baseline. This single campaign cannot rule out intermittent tail changes.

| Comparison | Directional leads | Practical ties | Misses | Inconclusive |
|---|---:|---:|---:|---:|
| Standalone warehouse and alternate history | 0 | 0 | 10 | 2 |
| Shared helper and runtime controls | 9 | 1 | 0 | 2 |
| Fresh-process warehouse recovery | 0 | 0 | 4 | 2 |
| Sensor workloads | 0 | 13 | 0 | 2 |

* **Start with decisions and replay.** Decisions took 13–14% longer
  than the faster matched reference by median session ratio. Isolated
  cold replay took 13–17% longer. All three languages used 88,464
  post-batch process bytes on guest 1 for isolated cold replay, but
  Ternlo used about 3,021 reductions per operation against 1,815.
  The frozen cold profiles also matched at 3,615 allocated words per
  operation. Inspect generated calls and checks before tuning allocation.
  Reductions measure VM work and do not establish the cause.
* **Keep isolated results separate.** Guest 1 snapshot time moved from
  21.77 to 27.19 ns with a fresh process. Both references also slowed.
  Only guest 1 met the isolated snapshot miss rule. The nine leads all
  involve shared helpers or runtime code.
* **Sensor calls levelled off at eight clients.** Ternlo delivered
  about 1.43–1.45 million calls/s at both eight and 32 clients, while
  p99 rose from about 9.3 to 24.5 µs. Guest 3 at both loads escaped
  the parity band in one or more sessions. Keep those comparisons open.
* **Build cost matters.** The 844-byte Ternlo sensor module was the
  smallest. Its median CLI build took 719 ms versus 239 ms for Elixir
  and 128 ms for Erlang. This includes frontend startup.

## Evidence and reproduction

One exclusive campaign on 2026-12-31 ran the
[reviewed candidate](https://github.com/gonz0w/Ternlo/commit/d2f82ac97f585c27daf29110825fd790d5f8a1f3)
on AC power with no retries. Three Linux ARM guests (four vCPUs and
3 GiB each) shared one Mac. Each BEAM used one online scheduler,
OTP 29, ERTS 17.1.4 and JIT. Host builds used OTP 29.0.5 and Elixir
1.20.4. Background services remained live. Treat these as repeated
observations on one host. The ranges are descriptive, with no claim
of independent physical replication or statistical significance.

The [records](measurements/m20/final) contain 20,250 timed batches,
360 allocation profiles and 15 host builds. All 60 guest BEAM runs
used one bundle with SHA-256
`6b2ca12aca660083ddd748f4776a8014a40af2f2a0842aaa590eb5ab02feab07`.
Temporary workers exited, scratch cleanup passed and all three guests
reported read and write readiness. From `compiler/`, reproduce the
tables offline with `python3 -B ops/scorecard/final_report.py`.
Run `python3 -B ops/scorecard/test_final_report.py` to check the archive.

## How to read this comparison

The [original scorecard](ops/scorecard/README.md#frozen-procedure-for-issue-51)
uses the unchanged workload driver, standalone references, boundary helpers
and counter inputs from [#51](https://github.com/gonz0w/Ternlo/commit/f913594c29945e73892d550100d5b27ea1dc833a).
The original decision, cold and snapshot cases are the standalone M19
comparison. The alternate stock history tests a held-out event mix.
The shared decision, shared recovery and counter rows use Ternlo helpers
or its runtime in the references. Treat those as diagnostic controls.

The [final procedure](ops/scorecard/README.md#m20-final-comparison) adds
two independent checks. Fresh recovery starts a new process per batch,
outside timing. The sensor suite uses a separate VM, a non-trapping
driver and a shared OTP server design. This avoids the client exit backlog
seen in [#83](M20-DRIFT.md). It also changes the measurement conditions
from [#54](M20-SERVICES.md). Neither arm replaces the frozen baseline.

Each language column gives **median/p95 in ns per operation**. Divide
elapsed time by operations for each of 30 batches. Within a session take
the median and 29th sorted value, then the median of each statistic over
five sessions per guest. Ratios pair Ternlo with the faster standalone
or shared reference as applicable in each session. The bracket is the
observed minimum and maximum. No pooling across guests.

* Lead means all five ratios below 1, a directional result.
* Otherwise parity requires all five within 0.95–1.05.
* A miss requires all five above 1.05.
* Remaining results are inconclusive.

The throughput column is the reciprocal of median ns/op converted to
operations per second. Resource summaries take medians within sessions
and across five sessions. The original suite has separate untimed
allocation profiles, in heap words per operation. Elsewhere memory is
process bytes after a batch, not peak or allocated bytes. RPC memory and
reductions cover the server. GC counts cover the VM. Only RPC rows have
the last four latency columns, in µs. These summarize nearest-rank
percentiles of 256 individual calls per batch. Dispatch ends at handler
entry and includes message transport, scheduling and mailbox waiting.
No HTTP or database latency is measured.

## Correctness and limits

The separate local [warehouse check](ops/hosts/warehouse_check.py) used
disposable PostgreSQL. Workers 2 and 3 took over after two precommit
interruptions. Duplicate requests returned the committed outcomes,
conflicting reuse failed, a rejected transfer was compensated and a corrupt
tail failed closed. The final audit accounted for 290 available units,
10 reserved, zero held, 10 events and eight receipts. These checks cover
correctness separately from VM timing.

Compilation cost is host CLI wall time for the same single sensor module
after toolchain warmup, including process startup and Mix checks for
Ternlo. Each round uses a new output directory. The three CLIs do
different setup work. Module bytes exclude shared runtime code, dependency
BEAM files and manifests. The bundle column gives the corresponding
module's size inside the benchmark build.

## Host builds and module sizes

```text
Language CLI_ms_median[min,max] standalone_BEAM_bytes[min,max] bundle_module_bytes
ternlo 718.85[674.56,720.60] 844[844,844] 844
elixir 239.10[232.94,242.02] 2636[2636,2636] 2636
erlang 128.22[123.16,180.40] 1020[1020,1020] 1020
```

## Frozen scorecard

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | decision | 16.34/17.60 | 14.44/16.02 | 14.44/15.65 | 1.1365 [1.1098, 1.1512] | miss |
| 2 | decision | 16.12/17.57 | 14.26/15.22 | 14.36/15.25 | 1.1303 [1.1287, 1.1619] | miss |
| 3 | decision | 16.25/17.79 | 14.52/16.92 | 14.47/16.14 | 1.1403 [1.1178, 1.1426] | miss |
| 1 | cold | 3510.09/4315.11 | 3376.14/4264.97 | 3409.50/4503.59 | 1.0750 [1.0383, 1.0839] | inconclusive |
| 2 | cold | 3554.69/4103.84 | 3221.85/3495.44 | 3289.06/3818.69 | 1.1231 [1.0639, 1.1605] | miss |
| 3 | cold | 3608.73/4352.21 | 3328.12/3892.25 | 3328.78/4048.18 | 1.0990 [1.0690, 1.1225] | miss |
| 1 | snapshot | 21.77/27.82 | 20.76/22.42 | 20.44/25.20 | 1.0731 [1.0469, 1.1019] | inconclusive |
| 2 | snapshot | 21.76/24.17 | 20.25/21.95 | 20.07/21.99 | 1.0860 [1.0554, 1.1126] | miss |
| 3 | snapshot | 22.01/24.58 | 20.49/23.80 | 20.17/22.15 | 1.0913 [1.0616, 1.1180] | miss |
| 1 | shared_decision | 16.33/18.81 | 15.70/17.55 | 15.67/17.93 | 1.0389 [1.0280, 1.0433] | parity |
| 2 | shared_decision | 15.99/17.29 | 15.67/17.15 | 15.43/16.57 | 1.0409 [1.0314, 1.0523] | inconclusive |
| 3 | shared_decision | 16.32/17.40 | 15.91/16.78 | 15.93/19.59 | 1.0383 [1.0253, 1.0518] | inconclusive |
| 1 | shared_cold | 3551.27/4172.85 | 4107.91/4812.50 | 4055.34/4833.33 | 0.8704 [0.8519, 0.9588] | lead |
| 2 | shared_cold | 3528.81/4121.42 | 4045.57/4367.84 | 4069.50/4372.40 | 0.8744 [0.8661, 0.9777] | lead |
| 3 | shared_cold | 3669.92/4391.27 | 4114.42/4897.46 | 4089.19/4929.04 | 0.8975 [0.8565, 0.9120] | lead |
| 1 | shared_snapshot | 21.77/24.36 | 23.77/27.16 | 23.64/26.61 | 0.9131 [0.8985, 0.9605] | lead |
| 2 | shared_snapshot | 21.75/24.07 | 23.64/25.66 | 23.47/27.56 | 0.9293 [0.9166, 0.9547] | lead |
| 3 | shared_snapshot | 22.02/27.52 | 23.84/27.04 | 24.44/27.68 | 0.9284 [0.8948, 0.9358] | lead |
| 1 | holdout | 1597.58/1764.16 | 1444.99/1674.97 | 1462.16/1806.80 | 1.1063 [1.0858, 1.1648] | miss |
| 2 | holdout | 1594.48/1781.25 | 1401.94/1646.97 | 1507.08/1714.36 | 1.1373 [1.1163, 1.1602] | miss |
| 3 | holdout | 1586.91/1845.21 | 1464.60/1639.97 | 1446.21/1843.91 | 1.1199 [1.0849, 1.1387] | miss |
| 1 | counter | 989.09/1111.82 | 1065.92/1256.67 | 1069.50/1208.50 | 0.9263 [0.9221, 0.9307] | lead |
| 2 | counter | 983.56/1027.18 | 1063.96/1130.53 | 1061.44/1145.84 | 0.9259 [0.9214, 0.9300] | lead |
| 3 | counter | 986.41/1053.39 | 1061.04/1366.70 | 1065.84/1197.59 | 0.9264 [0.9159, 0.9373] | lead |

```text
VM case language ops/s reductions/op GC/batch allocated_words/op
1 decision ternlo 61191410 9.4198 50 10.625
1 decision elixir 69261727 5.6357 50 10.625
1 decision erlang 69240432 5.636 50 10.625
2 decision ternlo 62028769 9.4198 50 10.625
2 decision elixir 70113875 5.6357 50 10.625
2 decision erlang 69642024 5.636 50 10.625
3 decision ternlo 61524134 9.4198 50 10.625
3 decision elixir 68876511 5.6357 50 10.625
3 decision erlang 69103466 5.636 50 10.625
1 cold ternlo 284893 3029.6328 67 3615.0
1 cold elixir 296197 1818.2031 67 3615.0
1 cold erlang 293298 1818.25 67 3615.0
2 cold ternlo 281319 3029.6328 67 3615.0
2 cold elixir 310381 1818.2031 67 3615.0
2 cold erlang 304038 1818.25 67 3615.0
3 cold ternlo 277106 3029.6328 67 3615.0
3 cold elixir 300469 1818.2031 67 3615.0
3 cold erlang 300411 1818.25 67 3615.0
1 snapshot ternlo 45944457 16.0181 59 15.0
1 snapshot elixir 48179379 12.076 59 15.0
1 snapshot erlang 48928787 12.0767 59 15.0
2 snapshot ternlo 45947162 16.0181 59 15.0
2 snapshot elixir 49380409 12.076 59 15.0
2 snapshot erlang 49830972 12.0767 59 15.0
3 snapshot ternlo 45427008 16.0181 59 15.0
3 snapshot elixir 48804318 12.076 59 15.0
3 snapshot erlang 49576449 12.0767 59 15.0
1 shared_decision ternlo 61253407 9.4201 50 10.625
1 shared_decision elixir 63712237 7.4212 85 10.625
1 shared_decision erlang 63810438 7.4212 85 10.625
2 shared_decision ternlo 62526893 9.4201 50 10.625
2 shared_decision elixir 63818268 7.4212 85 10.625
2 shared_decision erlang 64793595 7.4212 85 10.625
3 shared_decision ternlo 61289152 9.4201 50 10.625
3 shared_decision elixir 62841664 7.4212 85 10.625
3 shared_decision erlang 62786516 7.4212 85 10.625
1 shared_cold ternlo 281589 3027.5859 113 3615.0
1 shared_cold elixir 243433 3028.6562 113 3615.0
1 shared_cold erlang 246588 3028.7031 113 3615.0
2 shared_cold ternlo 283382 3027.5859 113 3615.0
2 shared_cold elixir 247184 3028.6562 113 3615.0
2 shared_cold erlang 245731 3028.7031 113 3615.0
3 shared_cold ternlo 272485 3027.5859 113 3615.0
3 shared_cold elixir 243048 3028.6562 113 3615.0
3 shared_cold erlang 244547 3028.7031 113 3615.0
1 shared_snapshot ternlo 45944457 16.0247 60 15.0
1 shared_snapshot elixir 42068721 17.0117 60 15.0
1 shared_snapshot erlang 42292696 17.012 60 15.0
2 shared_snapshot ternlo 45968627 16.0247 60 15.0
2 shared_snapshot elixir 42308586 17.0117 60 15.0
2 shared_snapshot erlang 42611183 17.012 60 15.0
3 shared_snapshot ternlo 45411269 16.0247 60 15.0
3 shared_snapshot elixir 41938531 17.0117 60 15.0
3 shared_snapshot erlang 40913103 17.012 60 15.0
1 holdout ternlo 625948 1297.9023 97 1545.0
1 holdout elixir 692048 780.3008 58 1545.0
1 holdout erlang 683921 782.9922 97 1545.0
2 holdout ternlo 627163 1297.9023 97 1545.0
2 holdout elixir 713299 780.3008 58 1545.0
2 holdout erlang 663536 782.9922 97 1545.0
3 holdout ternlo 630154 1297.9023 97 1545.0
3 holdout elixir 682780 780.3008 58 1545.0
3 holdout erlang 691463 782.9922 97 1545.0
1 counter ternlo 1011027 779.0547 0 3.0
1 counter elixir 938158 780.0547 0 3.0
1 counter erlang 935016 780.0547 0 3.0
2 counter ternlo 1016714 779.0547 0 3.0
2 counter elixir 939881 780.0547 0 3.0
2 counter erlang 942115 780.0547 0 3.0
3 counter ternlo 1013777 779.0547 0 3.0
3 counter elixir 942474 780.0547 0 3.0
3 counter erlang 938231 780.0547 0 3.0
```

## Isolated recovery

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | cold | 3556.80/4354.82 | 3177.25/3488.61 | 3156.74/3539.06 | 1.1712 [1.1287, 1.2768] | miss |
| 2 | cold | 3496.42/4433.27 | 3115.40/3472.33 | 3127.12/3735.35 | 1.1303 [1.0652, 1.3232] | miss |
| 3 | cold | 3458.66/4358.40 | 3168.46/3689.12 | 3059.08/3803.39 | 1.1392 [1.0626, 1.1807] | miss |
| 1 | snapshot | 27.19/31.07 | 26.32/27.98 | 25.59/32.42 | 1.0581 [1.0504, 1.0945] | miss |
| 2 | snapshot | 27.39/29.69 | 26.12/31.19 | 25.91/28.94 | 1.0601 [1.0249, 1.0876] | inconclusive |
| 3 | snapshot | 27.48/34.54 | 26.30/28.29 | 25.75/30.08 | 1.0643 [1.0419, 1.0695] | inconclusive |

```text
VM case language ops/s reductions/op GC/batch process_bytes p50_us p95_us p99_us dispatch95_us
1 cold ternlo 281152 3021.2891 112.0 88464.0
1 cold elixir 314738 1815.2891 112.0 88464.0
1 cold erlang 316783 1815.2891 112.0 88464.0
2 cold ternlo 286007 3021.2891 112.0 88464.0
2 cold elixir 320986 1815.2891 112.0 88464.0
2 cold erlang 319783 1815.2891 112.0 88464.0
3 cold ternlo 289129 3021.2891 112.0 88464.0
3 cold elixir 315611 1815.2891 112.0 88464.0
3 cold erlang 326895 1815.2891 112.0 88464.0
1 snapshot ternlo 36780082 16.0746 1213.0 5680.0
1 snapshot elixir 37997435 12.0746 1213.0 5680.0
1 snapshot erlang 39081219 12.0746 1213.0 5680.0
2 snapshot ternlo 36508598 16.0746 1213.0 5680.0
2 snapshot elixir 38280374 12.0746 1213.0 5680.0
2 snapshot erlang 38594131 12.0746 1213.0 5680.0
3 snapshot ternlo 36388673 16.0746 1213.0 5680.0
3 snapshot elixir 38021243 12.0746 1213.0 5680.0
3 snapshot erlang 38838127 12.0746 1213.0 5680.0
```

## Sensor workloads

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | alerts | 746.66/880.53 | 923.01/978.36 | 738.53/844.07 | 1.0102 [1.0060, 1.0110] | parity |
| 2 | alerts | 750.49/909.99 | 951.82/1062.01 | 745.20/828.12 | 1.0145 [0.9897, 1.0337] | parity |
| 3 | alerts | 749.27/794.27 | 947.10/1080.08 | 745.52/796.22 | 1.0075 [1.0015, 1.0250] | parity |
| 1 | decode | 14.42/15.68 | 14.45/18.06 | 14.38/15.07 | 1.0045 [1.0007, 1.0075] | parity |
| 2 | decode | 14.49/16.38 | 14.44/15.82 | 14.42/16.32 | 1.0085 [1.0026, 1.0143] | parity |
| 3 | decode | 14.50/16.25 | 14.37/16.57 | 14.37/16.24 | 1.0121 [1.0045, 1.0202] | parity |
| 1 | rpc1 | 882.57/962.89 | 887.94/995.93 | 884.44/1027.83 | 1.0009 [0.9920, 1.0132] | parity |
| 2 | rpc1 | 896.97/1036.62 | 889.81/1077.64 | 894.45/988.12 | 1.0046 [1.0027, 1.0289] | parity |
| 3 | rpc1 | 891.44/1185.55 | 888.27/1035.81 | 886.80/1052.08 | 0.9951 [0.9834, 1.0075] | parity |
| 1 | rpc8 | 698.49/824.71 | 695.88/782.06 | 703.70/771.16 | 1.0037 [0.9982, 1.0080] | parity |
| 2 | rpc8 | 697.18/736.98 | 701.82/755.21 | 704.75/906.90 | 0.9952 [0.9934, 1.0115] | parity |
| 3 | rpc8 | 691.81/875.32 | 693.44/836.75 | 697.51/783.04 | 0.9977 [0.9966, 1.0518] | inconclusive |
| 1 | rpc32 | 696.62/802.57 | 699.71/863.12 | 696.94/820.15 | 0.9997 [0.9892, 1.0073] | parity |
| 2 | rpc32 | 699.30/838.71 | 699.79/794.76 | 700.20/1040.69 | 0.9993 [0.9969, 1.0011] | parity |
| 3 | rpc32 | 692.38/785.64 | 697.19/731.45 | 696.62/771.32 | 0.9996 [0.9314, 1.0099] | inconclusive |

```text
VM case language ops/s reductions/op GC/batch process_bytes p50_us p95_us p99_us dispatch95_us
1 alerts ternlo 1339290 203.1172 34.0 163512.0
1 alerts elixir 1083408 461.0977 41.0 153164.0
1 alerts erlang 1354050 203.002 34.0 163512.0
2 alerts ternlo 1332466 203.0605 34.0 163512.0
2 alerts elixir 1050614 465.0977 61.0 163512.0
2 alerts erlang 1341923 199.9297 12.5 142816.0
3 alerts ternlo 1334637 203.002 34.0 163512.0
3 alerts elixir 1055851 465.0977 61.0 163512.0
3 alerts erlang 1341339 201.5254 23.0 153164.0
1 decode ternlo 69368763 5.6524 21.0 142816.0
1 decode elixir 69209794 5.6523 21.0 142816.0
1 decode erlang 69546614 5.6524 21.0 142816.0
2 decode ternlo 69015630 5.6524 21.0 142816.0
2 decode elixir 69240213 5.6523 21.0 142816.0
2 decode erlang 69350265 5.6524 21.0 142816.0
3 decode ternlo 68948974 5.6524 21.0 142816.0
3 decode elixir 69571125 5.6523 21.0 142816.0
3 decode erlang 69571125 5.6524 21.0 142816.0
1 rpc1 ternlo 1133059 26.1758 55.0 5768.0 0.792 1.166 2.0 0.583
1 rpc1 elixir 1126200 26.1758 55.0 5768.0 0.791 1.1455 1.9375 0.5835
1 rpc1 erlang 1130657 26.1758 55.0 5768.0 0.791 1.1455 1.917 0.583
2 rpc1 ternlo 1114861 26.1758 55.0 5768.0 0.792 1.167 2.0205 0.5835
2 rpc1 elixir 1123835 26.1758 55.0 5768.0 0.792 1.167 1.959 0.583
2 rpc1 erlang 1118004 26.1758 55.0 5768.0 0.792 1.167 2.0 0.583
3 rpc1 ternlo 1121784 26.1758 55.0 5768.0 0.792 1.166 2.0 0.583
3 rpc1 elixir 1125787 26.1758 55.0 5768.0 0.7915 1.166 1.917 0.583
3 rpc1 erlang 1127649 26.1758 55.0 5768.0 0.792 1.166 2.0 0.583
1 rpc8 ternlo 1431667 22.4062 42.0 24592.0 4.958 7.8125 9.3335 3.9165
1 rpc8 elixir 1437024 22.4062 42.0 24592.0 4.958 7.7915 9.271 3.9375
1 rpc8 erlang 1421070 22.4062 42.0 24592.0 5.0 7.7295 9.2705 3.938
2 rpc8 ternlo 1434342 22.4062 42.0 24592.0 4.958 7.833 9.3335 3.958
2 rpc8 elixir 1424862 22.4062 42.0 24592.0 4.9585 7.958 9.4795 3.958
2 rpc8 erlang 1418939 22.4062 42.0 24592.0 4.958 7.9585 9.5205 3.917
3 rpc8 ternlo 1445478 22.4062 42.0 24592.0 4.9165 7.8125 9.229 3.917
3 rpc8 elixir 1442083 22.4062 42.0 24592.0 4.958 7.7085 9.2085 3.896
3 rpc8 erlang 1433672 22.4062 42.0 24592.0 4.917 7.8545 9.25 3.9375
1 rpc32 ternlo 1435513 22.7422 43.0 29480.0 20.0625 23.8125 24.5 14.3955
1 rpc32 elixir 1429170 22.7422 43.0 29480.0 20.0415 23.812 24.604 14.3755
1 rpc32 erlang 1434845 22.7422 43.0 29480.0 20.042 23.729 24.708 14.2705
2 rpc32 ternlo 1430000 22.7422 43.0 29480.0 19.9585 23.646 24.5 14.375
2 rpc32 elixir 1429002 22.7422 43.0 29480.0 19.9375 23.729 24.646 14.416
2 rpc32 erlang 1428169 22.7422 43.0 29480.0 19.8545 23.896 24.667 14.2705
3 rpc32 ternlo 1444288 22.7422 43.0 29480.0 19.8125 23.7915 24.5 14.208
3 rpc32 elixir 1434338 22.7422 43.0 29480.0 19.958 23.7915 24.521 14.3125
3 rpc32 erlang 1435513 22.7422 43.0 29480.0 19.875 23.6045 24.4795 14.229
```

## Ternlo change from #51

```text
VM case median_change p95_change investigation
1 decision -7.68% -5.25% -
2 decision -9.57% -7.74% -
3 decision -7.88% -3.92% -
1 cold -23.30% -12.85% -
2 cold -21.84% -20.57% -
3 cold -19.95% -11.51% -
1 snapshot -15.75% +1.80% -
2 snapshot -15.01% -12.48% -
3 snapshot -13.65% -10.08% -
1 shared_decision -8.29% +1.20% -
2 shared_decision -9.94% -9.12% -
3 shared_decision -7.53% -6.12% -
1 shared_cold -22.16% -16.78% -
2 shared_cold -22.87% -19.59% -
3 shared_cold -19.23% -12.69% -
1 shared_snapshot -16.57% -12.30% -
2 shared_snapshot -15.57% -16.10% -
3 shared_snapshot -13.86% +0.45% -
1 holdout -19.09% -15.86% -
2 holdout -20.00% -15.37% -
3 holdout -19.26% -11.55% -
1 counter -11.27% -7.38% -
2 counter -11.39% -14.43% -
3 counter -11.52% -13.66% -
```
