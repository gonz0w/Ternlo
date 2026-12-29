# M15 · Sensor service availability and performance

[Recovery dashboard](measurements/m15/dashboard.html) · [Captured samples](measurements/m15/) · [Reproduction and operations](ops/hosts/M15.md)

## Final power-loss campaign

Each row represents a separate 16-second trial with 384 reads and 96 writes. The boot identity changed after each power cut. Times to the first read and write start at power-off. Guest rejoin starts at the later restart command.

| Lost role | Host | First read | First PUT | Read failures | PUTs replayed | Already committed | Rejoin |
|---|---|---:|---:|---:|---:|---:|---:|
| [async](measurements/m15/final-0.json) | h2 | 39.7 ms | 0.172 s | 0 | 2 | 0 | 3.05 s |
| [sync](measurements/m15/final-1.json) | h3 | 37.5 ms | 3.588 s | 0 | 14 | 6 | 4.48 s |
| [primary](measurements/m15/final-2.json) | h1 | 35.6 ms | 2.838 s | 0 | 17 | 0 | 9.96 s |
| [primary](measurements/m15/final-3.json) | h2 | 33.7 ms | 3.005 s | 0 | 18 | 0 | 6.28 s |
| [primary](measurements/m15/final-4.json) | h3 | 34.3 ms | 2.171 s | 0 | 14 | 0 | 5.96 s |

Of 1,920 logical reads, 0 failed. There were 26 unsuccessful or stale read attempts. The longest interval between successful read completions was 75.87 ms. The slowest successful read took 46.14 ms. Of 480 PUTs, 65 needed replay and 6 of those had already committed. All 480 readings had matching events after reconciliation. No acknowledged write was missing.

## What was measured

Three existing Debian ARM64 guests shared one Mac, its virtual switch and storage. Each ran a gateway, a Ternlo write service, one or two read services, PostgreSQL 17, Patroni and etcd. The benchmark used the verified 1.2.1 application on OTP 29. The driver used the Mac's monotonic clock for fault timing. It did not tell the HTTP client which guest was lost. All measured requests used TLS.

**Failover** is the interval from issuing the virtual power cut until a PUT started after that point returned 201. The new database role and acknowledged keys were checked independently. An election announcement alone cannot satisfy the target. Time to restart the guest is separate.

**Read availability** means successful, validated latest reads before a one-second deadline, including transparent retries. The session checks sensor, temperature, alert and a per-sensor minimum sequence. A standby may lag, so raw attempts can see an older sequence or a failed connection. Clients pinned to one dead gateway or requiring primary reads do not get this availability. Tests sample the service at discrete times.

## Steady traffic

The [four-minute soak](measurements/m15/soak.json) sent 240 requests/s, including one PUT per four GETs. All 57,600 requests succeeded. All 11,520 writes were stored with matching events. Of 46,080 reads, 278 individual attempts returned a stale sequence, three timed out and two disconnected. The client recovered within the deadline. All three guests scaled to a second reader during the run.

| Operation | p50 | p95 | p99 | Maximum |
|---|---:|---:|---:|---:|
| Latest GET | 1.72 ms | 2.07 ms | 2.71 ms | 285.24 ms |
| Reading PUT | 4.82 ms | 5.69 ms | 6.74 ms | 28.99 ms |

In a [separate 30-second run](measurements/m15/throughput.json) eight closed-loop clients on three API hosts achieved **2,079.93 successful requests/s**. One of 62,411 requests failed, a PUT that committed on replay. All 49,928 logical reads succeeded. The [M14 run](measurements/m14/scale-3-8.json) measured 1,049.95 successful requests/s. M15 reused client connections, applied retries, routed reads to the local database and placed writes near the owning actor. These are end-to-end configurations with different semantics. The 98% increase cannot be assigned to one optimization. The main benchmarks used HTTP/1.1 keep-alive. A separate HTTP/2 check negotiated h2 and reused one connection.

The M15 throughput run recorded 12,482 local classifications and zero remote classifications. The earlier M14 run forwarded 4,205 of 6,303 classifications across hosts. A deliberate cross-host replay [linked HTTP, SQL, classifier and actor spans](measurements/m15/diagnostics.json). All three hosts used existing primary-key indexes for latest, history and event queries. Plans were inspected before deciding to keep the current indexes.

## Development trials and misses

The [pilot](measurements/m15/pilot.json) recovered a first write in 2.51 s. Each subsequent campaign sent 30 requests/s for 16 seconds per trial. The driver varied which role was lost and when it cut power. The former primary remained off during reconciliation. The controller restarted the guest after the surviving service was healthy.

| Series | Primary write recovery | Sync standby loss | Async standby loss | Failed logical reads |
|---|---|---|---|---:|
| Initial | 4.50, 3.50, 5.34 s | No new write within 13 s | 169 ms | 0 / 1,920 |
| Replication tuning | 3.17 s, two misses over 11 s | 3.30 s | 7 ms | 0 / 1,920 |
| Process exit detection | No new write within 14 s, 2.70, 0.51 s | 2.51 s | 170 ms | 0 / 1,920 |
| Before fresh-connection retry | 2.67, 1.34, 2.75 s | 3.30 s | 6 ms | 1 / 1,920 |

The [initial synchronous standby failure](measurements/m15/fault-4.json) included 19 ambiguous PUTs that had committed despite missing client confirmations. Reconciliation checked the actual sequence keys before replay. Shorter replication timeouts reduced this stall. Two subsequent [primary](measurements/m15/tuned-3.json) [losses](measurements/m15/tuned-4.json) exposed a separate issue when the benchmark parent had started the guest in an earlier trial. The observer saw the PID until the parent reaped the exited child. The final controller reaps children promptly and watches macOS kernel exit events. It verifies death and disk availability under a replacement lock before conditionally retiring leadership.

The next [miss](measurements/m15/exit-2.json) coincided with an etcd comparison conflict. The original observer stopped on a failed comparison. The controller now re-reads the candidate and sync records and retries only if the dead leader and member revisions still match. That revision recovered all three writes within three seconds but [one read failed](measurements/m15/pooled-0.json) after broken connections and a refused connection. The final client gives GETs one additional pass with fresh connections under the same deadline. Writes are never silently retried.

Each configuration is reported separately. The pilot, soak and throughput measurements preceded the final changes to failed-connection handling. One collection of guest tests was performed after an unrelated pause of the whole local lab. Clocks were resynchronized and the API tier restarted before taking measurements. The pause itself is excluded from these results.

The 20-second Patroni lease still applies outside the confirmed virtual power-loss path. These experiments do not establish a five-second bound for network-only partitions, physical failures, multiple simultaneous outages or an unavailable observer.

## Final verification

[All gateways](measurements/m15/acceptance.json) negotiated HTTP/2, reused their connection for a second authenticated request, denied a reader outside its sensor scope, and returned identical local and primary readings. The [database check](measurements/m15/database.json) recorded 61,730 readings and 61,730 events on each guest, no missing pairs or incorrect alerts, and two streaming replicas. The live public HTTPS fingerprints changed on all [three rotations](measurements/m15/renewal.jsonl). The test suite passed 192 compiler/runtime tests, five application tests, two replicated-value tests and 11 host policy and client tests.

All three final primary trials met the five-second objective. The longest recovery was 3.005 seconds compared with the [24.005-second M14 observation](M14-RESULTS.md). This is a small sample of complete virtual power cuts. It is not a guaranteed recovery time.
