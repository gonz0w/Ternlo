# M20 performance scorecard

See the [sensor profile](../../M20-SENSOR-PROFILE.md) for the cost of each snapshot build phase.

See [snapshot sessions](../../M20-SNAPSHOT.md) for repeat builds with a fixed compiler.

See the [parallel freshness profile](../../M20-REPROFILE.md) for the cost of checking compiler files on every build.

See [compiler freshness verification](../../M20-FRESHNESS.md) for repeat-build measurements and upgrade instructions.

See the [persistent build profile](../../M20-PROFILE.md) for five phases and the 3 ms repeat goal.

See [resident compiler comparisons](../../M20-RESIDENT.md) for matched Ternlo, Elixir and Erlang build requests.

See the [final comparison](../../M20-FINAL.md) for archived samples, results and offline verification.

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

## Ordinary workloads for issue 54

[Sensor inputs](holdout_inputs.erl) and expected outputs were fixed in
[25694a3](https://github.com/gonz0w/Ternlo/commit/25694a3) before implementation.
Build the same warehouse and the standalone [Ternlo](sensor.ternlo),
[Elixir](sensor.ex) and [Erlang](sensor.erl) functions. All three accept the
same values with no grants, storage or network access.

From `compiler/`, check the report validator and run all BEAM oracles without
collecting timings. CI runs both. Reproduce a saved campaign with the third
command.

```sh
python3 -B ops/scorecard/test_holdout.py
python3 -B ops/scorecard/holdout.py
python3 -B ops/scorecard/holdout.py --report measurements/m20/services.json
```

Only with separate timing and pinned guest approval under the admission and
cleanup rules above, run `python3 -B ops/scorecard/holdout.py --guests _build/unused-services.json`.
The [driver](holdout_driver.erl) uses the same five-session rotation,
three warmups, 30 measured rounds, one scheduler and #51 verdicts.

| Case | One operation | Operations per batch |
| --- | --- | ---: |
| alerts | Filter 128 sensor readings at 300 tenths and return 64 ordered sequence/excess pairs | 256 |
| decode | Decode a seven-byte sensor packet or return None. Four valid packets including signed limits, four invalid including wrong version and length | 16,384 |
| rpc1, rpc8, rpc32 | One synchronous decode on a shared [OTP service](sensor_service.erl), at 1, 8 or 32 concurrent callers | 256 |
| cold, snapshot | Original M19 stock recovery from 602 events or two after checkpoint 600, with the same result and gap checks | 128 and 16,384 |

The service uses one supervised decoder per language. Each closed-loop client
has one outstanding request and cycles through all eight frames. Release the
ready clients together and measure through the final client's completion.
Exclude tree creation, client setup and percentile sorting. Include message
passing, scheduling, clock reads and result checks. A failed call, wrong
reply or lost worker aborts the run. This isolates the kernel inside the same
OTP path. It cannot rank native actor frameworks, storage or HTTP servers.

Each row stores language, case, elapsed ns, count, reductions, final process
bytes and VM collection delta. The measured process is the decoder worker
for RPC and the benchmark caller otherwise. Force GC on it before each
batch. Final bytes depend on heap history and do not measure allocations
or peak usage. VM collections include client and driver activity.
RPC rows append nearest-rank p50, p95 and p99 of 256 individual call times
and p95 from call start to handler entry, all in ns. Dispatch includes
mailbox wait, message transfer and scheduler delay. Percentiles summarize
batches and cannot be subtracted to infer execution time.

Report median batch values within each session and medians of those five
values per guest. Throughput is the reciprocal of median time per operation.
The ratio uses the faster reference per session. Compare queueing and
throughput as callers increase. A plateau under this finite closed-loop load
does not establish an open-loop capacity limit.

## Warehouse slowdown investigation

[The investigation](../../M20-DRIFT.md) compares the original workload
order with the mixed sensor suite. Run from `compiler/`. These commands
check the archived evidence, rejection paths and untimed BEAM oracles.

```sh
python3 -B ops/scorecard/drift.py --history
python3 -B ops/scorecard/test_drift.py
python3 -B ops/scorecard/drift.py
```

Only under separate owner approval for timing and pinned guest access,
use `python3 -B ops/scorecard/drift.py --guests _build/unused-drift.json`
with the same exclusive window, host admission and teardown rules as #51.
The target must be new. Preserve logs, including the bundle digest. Never
retry an incomplete run without a new decision. Each of the 15 turns uses
the same bundle for four successive single-scheduler VM starts. Rotate the
first arm by guest visit index plus twice the session index, modulo four.
Rotate the language order independently as in #51. No observations from
warmup enter the report.

| Arm | Work in the measuring process |
| --- | --- |
| original | Run the original scorecard, retaining all rounds. |
| mixed | Run the entire #54 suite, retaining all rounds. |
| stream | Use the same mixed cases, checks, warmup, round function and batch counters. Send each completed round to a linked collector and retrieve all results after the final batch. |
| fresh | Run only the two recovery cases. Use a new process per batch and copy just the selected closure and language tag before forced GC and timing. |

The [driver](drift_driver.erl) records the runtime clock source, resolution,
time warp mode, emulator and scheduler settings. The controller checks for
one online scheduler, consistent OTP and ERTS versions, consistent setup
across arms, correct result shape and the complete schedule. The original
driver retains its four-field sample schema. The other arms record the
[service suite metrics](#ordinary-workloads-for-issue-54). No instrumentation
is inserted inside the timed replay loops. Do not compare individual batch
positions across different workload orders as if they ran simultaneously.

For a completed campaign, split the single top-level JSON object by arm
without altering the session arrays. Keep each value as `<arm>.json` and
run `python3 -B ops/scorecard/drift.py --report DIRECTORY`. The report
uses the median of each session's 30 batch means and the 29th sorted
value for p95. Report the median of the five session statistics on each
guest. Effects pair session medians within a guest, case and language,
then report their median and full observed range. These are driver
comparisons. The #51 language verdicts and investigation threshold stand.

## M20 final comparison

The [final harness](final.py) runs the frozen scorecard and isolated replay
without changing the #51 verdicts, batch widths or measured functions.
Run these checks from `compiler/`. The default path collects no timings.

```sh
python3 -B ops/scorecard/test_final.py
python3 -B ops/scorecard/final.py
```

Only with separate owner approval for one exclusive timing campaign and
pinned guest access, use
`python3 -B ops/scorecard/final.py --guests _build/new-final`.
Choose a new directory. Apply #51 admission, power, timeout, cleanup and
no-retry rules. Build once and record the bundle digest. Rotate four
independent VM starts per guest turn in the same order as #83, advancing
the initial arm by the guest visit index plus twice the session index.
Use the same 30 rounds and three warmups in each timed arm.

| Arm | Contents |
| --- | --- |
| original | The full #51 driver including the standalone M19 trio, shared boundary controls, alternate stock history and counter |
| fresh | #83 fresh-process replay only. Exclude process creation, closure transfer and result collection from each interval |
| sensors | #54 sensor transforms, frame decoding and the three client loads. A monitored process with exit trapping disabled sends completed rounds to its parent and checks its mailbox before leaving |
| profile | One separate untimed #51 allocation and reductions profile per guest turn. No tracing during timing |

The [sensor and profile driver](final_driver.erl) supplies the same clock
and scheduler metadata as the [replay driver](drift_driver.erl).
An unexpected message, failed oracle or mismatch in configuration,
identity, order or widths invalidates the campaign. No HTTP or database
work occurs inside these timings. The separate disposable PostgreSQL
check in `ops/hosts/warehouse_check.py` covers crash takeover and audits.

Host costs use five builds of each standalone sensor module into new
directories. Rotate the starting language one place each round. Time
each CLI invocation after toolchain warmup, including process startup
and Ternlo's Mix checks. Run the same sensor oracle on the resulting BEAM
outside the interval. Sizes refer to one module and exclude manifests,
dependencies, shared runtime modules and the VM. These observations do
not compare whole application build systems.

Preserve `costs.json` and split `raw.json` by top-level arm name into
`<arm>.json` without changing any records. The offline
[report generator](final_report.py) verifies the archived data and
recomputes tables. Keep missed or inconclusive findings open for owner
review. Never use the timing verdict as a CI threshold.

## Untimed CLI build checks

From `compiler/`, run `python3 -B ops/scorecard/test_build_phases.py` for
synthetic accounting and `python3 -B ops/scorecard/build_phases.py` for a
local smoke check. The latter builds two disposable copies of the current
compiler with the [repository toolchain](../../../PROJECT.md#verification).
It adds markers to one copy, warms both toolchains, then compares CLI streams
and every output file for clean and repeat sensor and route builds. A type
error must preserve the diagnostic and exit status without producing files.

The five markers divide a future observation into six intervals.

| Boundaries | Included work |
| --- | --- |
| Launch to alias entry | Shell, VM startup and early Mix setup |
| Alias entry to checked | Toolchain check and restoration of the output stream |
| Checked to artifacts | Dispatch, caller directory, options and cache setup |
| Artifacts to write | Compilation and preparation to write |
| Write to written | Output directory, files and logging |
| Written to exit | Return, shutdown and process collection |

The smoke check records order only. The unit tests use invented observations
on one clock. Any later timing study needs separate approval, a common clock
for all boundaries, and a comparison with uninstrumented builds to assess
marker and observation overhead. The [earlier measurements](../../M20-BUILDS.md)
cannot separate these intervals.
