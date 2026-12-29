# M12 · Deployment and benchmark results

The packaged sensor service ran on a single Mac17,7 host with ARM64 macOS, Elixir 1.20.4, OTP 29 and PostgreSQL 18.6. The released service runs on the Erlang VM with four schedulers. The load generator, local TCP gateway, BEAM and database shared the machine. All connections used loopback TLS 1.3. See the [runbook](PRODUCTION.md) for replay instructions.

## Sustained mixed traffic

Eight closed-loop Python clients issued four GET latest requests per PUT, rotating over sensors 7, 8 and 9. Every request opened a new TLS connection. Each run began with 150 seed inserts and 90 warmup reads excluded from timings. The client checked status, sensor identity, temperatures, sequence consistency and alerts, then compared committed row deltas against acknowledged writes. Latency includes TLS, gateway, service, database and response decoding.

| Measurement | 1.0.0 baseline | 1.1.0 active |
|---|---:|---:|
| Duration | 60.005 s | 120.007 s |
| Requests | 162,893 | 301,041 |
| Successful requests/s | 2,714.65 | 2,508.54 |
| HTTP 200 reads | 130,314 | 240,833 |
| HTTP 201 writes | 32,579 | 60,208 |
| Errors or invalid responses | 0 | 0 |
| p50 | 2.825 ms | 2.992 ms |
| p95 | 3.763 ms | 4.405 ms |
| p99 | 5.008 ms | 5.844 ms |
| Maximum | 87.871 ms | 94.378 ms |
| GET p95 | 3.677 ms | 4.158 ms |
| PUT p95 | 3.990 ms | 5.034 ms |
| Mean instrumented query duration | 351.76 µs | 181.00 µs |

The active version sustained 2,018–2,752 requests/s across ten-second windows. Its overall rate was 7.6% lower in the longer run. The runs were sequential, with different durations, database sizes and host conditions. These tests establish observed local rates and latency. They cannot attribute a capacity change to the SQL edit, predict a production SLO or establish long-term memory stability. There was no retry in the load generator.

Including warmups and one deployment-check write, PostgreSQL contained 93,088 readings and 93,088 events. A full outer join found zero missing rows or inconsistent alert decisions.

## Same-data read comparison

The original latest endpoint returned one record from a 50-row history query. Version 1.1.0 adds a scoped query with LIMIT 1. A first unpaced direct-connection trial exhausted local client addresses. The completed comparison used eight clients at 25 requests/s each, no writes, direct loopback TLS to the two BEAM slots and the same PostgreSQL data. After warmup, eight six-second windows ran in the order A B B A B A A B. All 9,600 reads matched the database. Durations below summarize the four windows per release.

| Window statistic | LIMIT 50 | LIMIT 1 |
|---|---:|---:|
| Median of p95 client latency | 2.111 ms | 1.311 ms |
| Range of p95 latency | 1.464–2.644 ms | 1.259–2.772 ms |
| Median of mean instrumented query time | 294.15 µs | 93.60 µs |

The new query had lower median latency at this request rate. The ranges overlap. Instrumented query duration includes pool checkout, protocol and decoding, so it is distinct from PostgreSQL execution time alone.

## Compiler

Three runs per configuration used the same eight modules and produced identical artifacts. The medians cover checks through artifact assembly in a running compiler VM. CLI startup and final file writes are excluded.

| Build | Median | Code generation |
|---|---:|---|
| Serial cold | 1,165.932 ms | 8 misses |
| Four workers cold | 358.683 ms | 8 misses |
| Four workers warm | 10.531 ms | 8 hits |

The four-worker cold median was 3.25 times faster. The warm path still checks and lowers the project. A regression test edits one module, checks that one entry is reused and one recompiled, and verifies that a changed type invalidates dependent code. Cache corruption triggers a rebuild.

## Acceptance evidence

- 184 compiler tests passed with the Linux worker enabled. All five Ternlo tests passed in both workspace and registry builds. Independent verification covered 24 artifacts.
- Two clean local releases matched the deployed inventory digest **4bd7b2c82994d4da4f4a97e061a150173a5bc850394163a9b0400fc1624f0657**.
- 822 successful reads continued through upgrade, rollback, re-upgrade and reader credential rotation. The old credential was rejected. Invalid settings and unsafe token file modes blocked candidate startup.
- The migration failure fixture intentionally divided by zero after creating a table. Both DDL and ledger updates rolled back. Readiness returned 503 during database shutdown and recovered on restart.
- The disposable service suite covered tenant isolation, deadlines, cancellation, pool saturation, trace propagation and redaction, restart reconciliation and in-flight drain.
- The Linux application image ran with PostgreSQL 17 in a separate network-disabled container test and returned the expected sensor reading. SIGTERM triggered a clean drain. The benchmark measured the native OTP deployment.
- The CI script was run locally. The GitHub workflow has not run on a hosted runner.
