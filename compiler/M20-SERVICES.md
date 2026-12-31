# M20 · How much does the decoder matter in a supervised service?

Read the [matched recovery investigation](M20-DRIFT.md) before using warehouse timings from this suite.

**Binary decoding and supervised calls reached practical parity on all
three guests.** The collection transform produced one directional lead,
one practical tie and one inconclusive result. All six warehouse comparisons
were inconclusive. These are workload-specific results. The experiment
does not establish overall language parity or a speedup from a particular
compiler change.

## Where throughput levels off

The service decodes temperature packets including malformed messages. Each
caller waits for a reply before sending the next request. With eight callers,
Ternlo completed 1.31–1.32 million calls/s per guest, up from 1.04–1.06
million with one. At 32 callers throughput changed by at most 1% from eight
on each guest, while the typical batch's individual-call p95 rose from
8.90–9.08 µs to 26.15–26.77 µs. Dispatch p95 rose from 4.69–5.00 µs to
15.83–16.85 µs. More callers mostly added waiting at this load.

All languages used the same single-scheduler OTP supervisor and server.
Handler entry timing includes scheduling, message transport and queueing.
The shared work can mask differences in a short decoder. The application
uses no network, database, disk or permission grants in the timed path.
Elixir uses the OTP list filter/map function, Erlang and Ternlo use
comprehensions. The collection results apply to those implementations.

## Reproduce and interpret

Use the [suite instructions](ops/scorecard/README.md#ordinary-workloads-for-issue-54)
and [saved measurements](measurements/m20/services.json). The
[reviewed driver](https://github.com/gonz0w/Ternlo/commit/e5f8323) ran on
2026-12-31 with Elixir 1.20.4 and OTP 29.0.5 on the build host. The three
4-vCPU, 3072 MiB ARM Linux guests reported OTP 29 and ERTS 17.1.4. They
share one Mac. Admission samples showed 75.5–78.9% idle on AC with normal
memory pressure. The filesystem events daemon occupied a core. These are
separate guest observations on shared hardware. Background activity can
affect absolute times.

One approved window used five fresh BEAM sessions per guest, rotating
guest and language order. All 9,450 batches passed, including 1,036,800
synchronous calls. Guest readiness and removal of temporary files passed.
There were no retries or live deployment changes.

Each language cell gives the median and p95 of batch means in ns/operation,
each summarized by its median across five sessions. Ratios use Ternlo time
divided by the faster reference time within each session. Brackets show
the full range. A lead requires five ratios below 1. Otherwise parity
requires all five within 0.95–1.05. A miss requires all five above 1.05.

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | alerts | 2436.36/3727.70 | 4023.52/5814.13 | 2467.85/3520.34 | 0.9851 [0.9528, 1.0110] | parity |
| 2 | alerts | 2465.98/3552.25 | 4021.32/5991.05 | 2619.39/3836.59 | 0.9809 [0.9358, 0.9958] | lead |
| 3 | alerts | 2439.53/3736.33 | 3962.48/5958.82 | 2512.45/3770.83 | 0.9796 [0.9167, 1.0848] | inconclusive |
| 1 | decode | 54.50/80.67 | 55.31/81.50 | 55.87/82.91 | 0.9953 [0.9754, 1.0381] | parity |
| 2 | decode | 54.90/83.33 | 57.11/82.85 | 57.00/84.16 | 1.0127 [0.9802, 1.0263] | parity |
| 3 | decode | 56.98/83.32 | 55.82/83.84 | 57.55/84.36 | 1.0187 [0.9762, 1.0344] | parity |
| 1 | rpc1 | 959.23/1050.29 | 950.52/1050.78 | 961.83/1067.22 | 1.0040 [0.9855, 1.0146] | parity |
| 2 | rpc1 | 953.04/1044.27 | 951.50/1068.03 | 956.71/1064.29 | 1.0051 [0.9899, 1.0241] | parity |
| 3 | rpc1 | 946.12/1046.71 | 952.64/1118.65 | 948.00/1035.64 | 0.9963 [0.9917, 1.0097] | parity |
| 1 | rpc8 | 764.65/844.24 | 764.00/838.05 | 761.56/845.70 | 1.0068 [0.9935, 1.0160] | parity |
| 2 | rpc8 | 756.43/830.73 | 753.26/818.85 | 750.73/824.22 | 1.0055 [0.9994, 1.0093] | parity |
| 3 | rpc8 | 756.18/865.89 | 758.06/819.99 | 747.72/816.08 | 1.0036 [0.9859, 1.0134] | parity |
| 1 | rpc32 | 766.28/877.44 | 772.13/849.61 | 765.62/923.34 | 1.0102 [0.9829, 1.0141] | parity |
| 2 | rpc32 | 757.32/856.12 | 755.37/868.81 | 757.40/852.70 | 0.9998 [0.9981, 1.0113] | parity |
| 3 | rpc32 | 748.78/926.27 | 757.49/875.16 | 755.54/879.55 | 0.9971 [0.9763, 1.0115] | parity |

## Separate warehouse control

The generated stock actor and reference reducers all recovered the expected
balances from the real M19 event history and the checkpoint tail. The
[baseline](M20-BASELINE.md) investigation threshold is a rise above 5%
in either Ternlo statistic. All six controls exceeded it. Median time was
4.92–5.07 times baseline for cold replay and 3.89–4.00 times for snapshots.
The Elixir and Erlang references also rose by 6.53–7.11 times for cold
replay and 4.87–5.04 times for snapshots. The shared shift makes attribution
uncertain. The mixed driver changes heap history, instrumentation and work
between batches. [Investigation #83](https://github.com/gonz0w/Ternlo/issues/83)
proposes separating these effects from host conditions with identical
artifacts before drawing a regression conclusion.

| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |
|---|---|---:|---:|---:|---:|---|
| 1 | cold | 23006.84/36565.10 | 21769.54/34233.08 | 22559.57/35344.08 | 1.0568 [0.9806, 1.0867] | inconclusive / investigate |
| 2 | cold | 22358.56/34540.70 | 21800.46/34367.84 | 22026.20/32625.32 | 1.0511 [1.0093, 1.0905] | inconclusive / investigate |
| 3 | cold | 22865.23/35373.70 | 22612.14/34825.20 | 23083.82/35824.87 | 1.0112 [0.9559, 1.1018] | inconclusive / investigate |
| 1 | snapshot | 102.99/148.18 | 101.49/157.63 | 100.95/154.86 | 1.0586 [1.0202, 1.0852] | inconclusive / investigate |
| 2 | snapshot | 99.74/153.78 | 101.75/154.82 | 101.59/157.35 | 1.0193 [0.9554, 1.1085] | inconclusive / investigate |
| 3 | snapshot | 101.92/153.91 | 101.39/157.78 | 99.97/153.03 | 1.0206 [0.9747, 1.0502] | inconclusive / investigate |

## Throughput, resource use and request latency

The last four columns appear only for calls. They are medians of batch
percentiles across sessions, measured in microseconds. Bytes measure
post-batch process memory. Reductions and bytes refer to the worker for
calls and the driver for other cases. GC counts cover the whole VM.
The diagnostic counters include instrumentation and heap history.

```text
guest workload finding ratio range language ops/s reductions/op bytes GC/batch p50_us p95_us p99_us dispatch95_us
1 alerts parity 0.9851 0.9528-1.0110 ternlo 410448 202.975 537124.0 21.0
1 alerts parity 0.9851 0.9528-1.0110 elixir 248539 464.193 537124.0 36.0
1 alerts parity 0.9851 0.9528-1.0110 erlang 405210 203.066 537124.0 21.0
1 decode parity 0.9953 0.9754-1.0381 ternlo 18349292 5.679 537124.0 33.0
1 decode parity 0.9953 0.9754-1.0381 elixir 18080962 5.682 537124.0 33.0
1 decode parity 0.9953 0.9754-1.0381 erlang 17898265 5.682 537124.0 33.0
1 rpc1 parity 1.0040 0.9855-1.0146 ternlo 1042504 26.176 5768.0 56.0 0.792 1.27 2.25 0.625
1 rpc1 parity 1.0040 0.9855-1.0146 elixir 1052054 26.176 5768.0 56.0 0.792 1.27 2.292 0.605
1 rpc1 parity 1.0040 0.9855-1.0146 erlang 1039683 26.176 5768.0 56.0 0.792 1.291 2.25 0.625
1 rpc8 parity 1.0068 0.9935-1.0160 ternlo 1307791 22.406 24592.0 42.0 5.042 9.084 10.166 4.833
1 rpc8 parity 1.0068 0.9935-1.0160 elixir 1308904 22.406 24592.0 42.0 5.021 9.334 10.562 4.958
1 rpc8 parity 1.0068 0.9935-1.0160 erlang 1313100 22.406 24592.0 42.0 5.042 9.063 10.229 4.687
1 rpc32 parity 1.0102 0.9829-1.0141 ternlo 1305014 22.742 29480.0 43.0 20.895 26.771 27.604 16.854
1 rpc32 parity 1.0102 0.9829-1.0141 elixir 1295111 22.742 29480.0 43.0 20.98 26.271 27.209 16.521
1 rpc32 parity 1.0102 0.9829-1.0141 erlang 1306122 22.742 29480.0 43.0 21.0 26.958 27.812 16.395
1 cold inconclusive 1.0568 0.9806-1.0867 ternlo 43465 3025.516 551884.0 113.0
1 cold inconclusive 1.0568 0.9806-1.0867 elixir 45936 1821.137 551884.0 113.0
1 cold inconclusive 1.0568 0.9806-1.0867 erlang 44327 1821.137 551884.0 113.5
1 snapshot inconclusive 1.0586 1.0202-1.0852 ternlo 9709877 16.063 551884.0 60.0
1 snapshot inconclusive 1.0586 1.0202-1.0852 elixir 9853061 12.051 551884.0 60.0
1 snapshot inconclusive 1.0586 1.0202-1.0852 erlang 9905680 12.055 551884.0 60.0
2 alerts lead 0.9809 0.9358-0.9958 ternlo 405518 202.975 537124.0 21.0
2 alerts lead 0.9809 0.9358-0.9958 elixir 248674 464.193 537124.0 36.0
2 alerts lead 0.9809 0.9358-0.9958 erlang 381769 203.066 537124.0 21.0
2 decode parity 1.0127 0.9802-1.0263 ternlo 18215414 5.679 537124.0 33.0
2 decode parity 1.0127 0.9802-1.0263 elixir 17509736 5.682 537124.0 33.0
2 decode parity 1.0127 0.9802-1.0263 erlang 17542939 5.682 537124.0 33.0
2 rpc1 parity 1.0051 0.9899-1.0241 ternlo 1049271 26.176 5768.0 56.0 0.792 1.25 2.271 0.605
2 rpc1 parity 1.0051 0.9899-1.0241 elixir 1050976 26.176 5768.0 56.0 0.792 1.25 2.25 0.584
2 rpc1 parity 1.0051 0.9899-1.0241 erlang 1045252 26.176 5768.0 56.0 0.792 1.25 2.25 0.625
2 rpc8 parity 1.0055 0.9994-1.0093 ternlo 1322003 22.406 24592.0 42.0 4.979 9.042 10.083 5.0
2 rpc8 parity 1.0055 0.9994-1.0093 elixir 1327570 22.406 24592.0 42.0 4.958 8.958 9.938 4.667
2 rpc8 parity 1.0055 0.9994-1.0093 erlang 1332033 22.406 24592.0 42.0 4.979 8.812 10.063 4.812
2 rpc32 parity 0.9998 0.9981-1.0113 ternlo 1320442 22.742 29480.0 43.0 20.666 26.667 27.52 16.188
2 rpc32 parity 0.9998 0.9981-1.0113 elixir 1323853 22.742 29480.0 43.0 20.646 26.166 26.834 16.334
2 rpc32 parity 0.9998 0.9981-1.0113 erlang 1320299 22.742 29480.0 43.0 20.626 26.334 27.105 15.812
2 cold inconclusive 1.0511 1.0093-1.0905 ternlo 44726 3025.5 551884.0 113.0
2 cold inconclusive 1.0511 1.0093-1.0905 elixir 45871 1821.133 551884.0 113.5
2 cold inconclusive 1.0511 1.0093-1.0905 erlang 45400 1821.137 551884.0 113.0
2 snapshot inconclusive 1.0193 0.9554-1.1085 ternlo 10026161 16.063 551884.0 60.0
2 snapshot inconclusive 1.0193 0.9554-1.1085 elixir 9828313 12.051 551884.0 60.0
2 snapshot inconclusive 1.0193 0.9554-1.1085 erlang 9843317 12.055 551884.0 60.0
3 alerts inconclusive 0.9796 0.9167-1.0848 ternlo 409914 202.975 537124.0 21.0
3 alerts inconclusive 0.9796 0.9167-1.0848 elixir 252367 464.193 537124.0 36.0
3 alerts inconclusive 0.9796 0.9167-1.0848 erlang 398018 203.066 537124.0 21.0
3 decode parity 1.0187 0.9762-1.0344 ternlo 17551152 5.679 537124.0 33.0
3 decode parity 1.0187 0.9762-1.0344 elixir 17915390 5.682 537124.0 33.0
3 decode parity 1.0187 0.9762-1.0344 erlang 17377028 5.682 537124.0 33.0
3 rpc1 parity 0.9963 0.9917-1.0097 ternlo 1056943 26.176 5768.0 56.0 0.792 1.25 2.208 0.605
3 rpc1 parity 0.9963 0.9917-1.0097 elixir 1049716 26.176 5768.0 56.0 0.792 1.27 2.25 0.604
3 rpc1 parity 0.9963 0.9917-1.0097 erlang 1054854 26.176 5768.0 56.0 0.792 1.25 2.209 0.584
3 rpc8 parity 1.0036 0.9859-1.0134 ternlo 1322430 22.406 24592.0 42.0 4.958 8.896 9.959 4.688
3 rpc8 parity 1.0036 0.9859-1.0134 elixir 1319163 22.406 24592.0 42.0 4.958 9.062 10.104 4.854
3 rpc8 parity 1.0036 0.9859-1.0134 erlang 1337398 22.406 24592.0 42.0 4.979 8.959 9.938 4.875
3 rpc32 parity 0.9971 0.9763-1.0115 ternlo 1335507 22.742 29480.0 43.0 20.584 26.145 27.062 15.833
3 rpc32 parity 0.9971 0.9763-1.0115 elixir 1320156 22.742 29480.0 43.0 20.521 26.312 27.375 16.542
3 rpc32 parity 0.9971 0.9763-1.0115 erlang 1323565 22.742 29480.0 43.0 20.709 26.105 27.063 16.062
3 cold inconclusive 1.0112 0.9559-1.1018 ternlo 43735 3025.676 551884.0 114.0
3 cold inconclusive 1.0112 0.9559-1.1018 elixir 44224 1821.137 551884.0 113.5
3 cold inconclusive 1.0112 0.9559-1.1018 erlang 43320 1821.137 551884.0 113.0
3 snapshot inconclusive 1.0206 0.9747-1.0502 ternlo 9812003 16.063 551884.0 60.0
3 snapshot inconclusive 1.0206 0.9747-1.0502 elixir 9862949 12.051 551884.0 60.0
3 snapshot inconclusive 1.0206 0.9747-1.0502 erlang 10003331 12.055 551884.0 60.0
```
