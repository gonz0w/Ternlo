# M20 performance scorecard

See [checked replay measurements](../../M20-REPLAY.md) for the untraced runtime, generated reducer loops and their comparison with the original implementation.

Use [the M19 experiment](../../M19-RESULTS.md) to check the arithmetic. Run the following from `compiler/` with the [repository toolchain](../../../PROJECT.md#verification). The first three commands require only Python 3.11+ and local files.

```sh
python3 -B ops/scorecard/score.py
python3 -B ops/scorecard/test_score.py
python3 -B ops/scorecard/test_campaign.py
python3 -B ops/scorecard/campaign.py
```

The default report checks all 810 original rows and reproduces the 27 stored median/p95 pairs. One historical observation per guest cannot establish a lead. The default controller compiles and verifies the three implementations in a temporary directory. It exercises the output checks in a fresh local Erlang VM without collecting timings. CI runs those checks. A missing result, unexpected ordering or inconsistent VM version invalidates a comparison.

## Frozen procedure for issue 51

Use Elixir 1.20.4 and OTP 29.0.5 on the build host, the pinned [ARM Linux guest image](../hosts/Dockerfile) on the existing three 4-vCPU, 3072 MiB guests and a consistent OTP 29 runtime across sessions. Record the actual ERTS version. Compile the application and [second actor](counter.ternlo) together with the default Ternlo build and verify the output. Use normal compiler optimizations, `erlc -Werror`, `elixirc --warnings-as-errors` with the build on its code path and no environment compiler overrides. Within a campaign use one bundle. One scheduler per fresh BEAM (`+S 1:1 -noshell -noinput`). No native extensions, profiling or service changes in the timed processes.

### Equal work

The [score driver](score_driver.erl) reuses the [M19 oracles and sampling loop](../warehouse/recovery_bench.erl). Every batch includes the same expected-result matches. Inputs and closures are built before timing. Check all cases once before warmup. Keep these inputs fixed for comparisons.

| Case | Work and expected output | Operations per batch |
| --- | --- | ---: |
| decision | Eight original step decisions including rejection and invalid inputs, 4,096 cycles | 32,768 |
| cold | Replay 602 typed events to 93 available and zero held | 128 |
| snapshot | Replay the same last two events from checkpoint 600 to the identical state | 16,384 |
| shared_decision | Same decisions with the Ternlo permission helper called by each implementation | 32,768 |
| shared_cold, shared_snapshot | Same recoveries with the same persistent runtime and event delta module, each language supplying its own reducer | 128 and 16,384 |
| holdout | Previously unused stock history of 64 reserve/refund/debit/credit cycles and a final credit, yielding 105 available and zero held | 256 |
| counter | Sum 257 integers from −127 through 129 to 257 through the same persistent runtime | 256 |

Use the standalone [Elixir](../warehouse/warehouse_elixir.ex) and [Erlang](../warehouse/warehouse_erlang.erl) references for primary comparisons and holdout. The [Elixir](boundary.ex) and [Erlang](boundary.erl) shared variants intentionally call Ternlo helpers. These controls isolate boundary costs and cannot substitute for standalone competitors. Keep holdout out of tuning choices and report it even if it regresses. Inspect gaps and malformed snapshots before timing. All workloads operate on predecoded data. No database, network traffic, setup or serialization inside the timing loop.

### Sampling and decision rules

With explicit owner permission and a verified exclusive handoff, check AC, quiet CPU, memory, free disk, service health and isolation. Start immediately after admission. One ten-minute window includes build, five sessions and cleanup. No retries. The controller sets a 550-second deadline, stops admitting stages with 180 seconds remaining, uses remote timeouts and a cleanup trap, and checks each service and scratch directory on exit. Retain a failed attempt and verify cleanup before seeking a fresh decision. Never run the guest command in shared CI.

```sh
python3 -B ops/scorecard/campaign.py --guests _build/unused-campaign.json
python3 -B ops/scorecard/score.py _build/unused-campaign.json
```

Each session visits all guests serially, cycling the first guest from 1 through 3. Each process runs three warmup rounds and 30 measured rounds. Within each workload rotate the initial Ternlo, Elixir and Erlang order by zero-based session + guest index + round. Run explicit GC before starting each batch. Record monotonic elapsed nanoseconds and operation count. Inspect all 10,800 measured rows. These are five independent process starts per guest in one shared physical environment. They cannot establish between-host variance or independence from common host noise.

1. Within each guest, session, workload and language, divide elapsed time by operation count. Sort the 30 means. Average entries 15 and 16 for the median. Use entry 29 for nearest-rank p95. These are batch statistics, unsuitable for request tail latency.
2. For each session divide Ternlo’s median by the smaller reference median. Target ≤1.00. Report the median and full range of the five paired ratios. Separately show the median of the five medians and of the five p95s for each language, in ns/op. Do not pool guests. The range describes observed variation only.
3. Use unrounded values. All five ratios below 1 give a directional lead. Otherwise all within [0.95, 1.05] give practical parity. All above 1.05 give a miss. Anything else is inconclusive. A lead is descriptive, without a statistical significance claim.
4. Use `score.py CANDIDATE --baseline BASELINE` on matching builds of the suite and the same host configuration. Investigate increases above 5% in either Ternlo statistic per guest and workload. Do not turn timing into a CI gate or drop slow batches.

### Diagnose separately

Run `python3 -B ops/scorecard/campaign.py --profile _build/unused-profile.json` locally. In a separate untimed VM the driver records process reductions and VM-wide collection counts around one batch after forced GC. It then traces one outer call with `call_memory` for allocated heap words including untraced callees. Divide by operations for per-operation figures. Collection counts include other VM work and heap history. Reductions include instrumentation overhead and are scheduler accounting units, not CPU cycles.

For call inspection build the [warehouse](../../../examples/durable/README.md) and use OTP’s `beam_disasm:file/1` on the generated stock, workflow and persistent runtime modules. Look for indirect calls, cross-module dispatch and work in the tracing-disabled path. Validate any proposed change on the original workload, the boundary control and the second reducer separately.
