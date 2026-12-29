# M14 · Virtual host deployment and fault measurements

**Three separate Linux hosts on one Apple silicon Mac survived the loss of a host. The PostgreSQL primary took approximately 24 seconds to replace and resume writes.** This deployment is a reproducible fault lab. The physical computer and virtual switch are shared. See the [runbook](ops/hosts/README.md) and [raw samples](measurements/m14/).

## Scale the API tier

All three Debian guests ran etcd, HAProxy, Patroni and PostgreSQL 17 throughout. Each had four vCPUs, 3 GiB RAM and its own persistent disk. One, two or three guests also ran the packaged 1.2.1 service with OTP 29, three schedulers and an eight-connection pool each. Host 2 was primary for every scaling sample. A synchronous standby had to confirm each commit.

Eight closed-loop clients issued four GETs per PUT on average across three sensors and three gateways. Each request opened a new TLS connection. Each sample lasted 30 seconds after 75 successful warmup writes. The 4- and 12-client samples ran after failover and certificate rotation. Rates and percentiles cover successful first attempts only. Samples are single observations on a growing data set.

| API hosts | Clients | Attempts | Failures | Successful/s | p95 ms | p99 ms | Stored writes |
|---:|---:|---:|---:|---:|---:|---:|---:|
| [1](measurements/m14/scale-1-8.json) | 8 | 33,885 | 6 | 1,129.07 | 13.425 | 15.859 | 6,775 |
| [2](measurements/m14/scale-2-8.json) | 8 | 34,069 | 8 | 1,135.15 | 14.023 | 16.627 | 6,812 |
| [3](measurements/m14/scale-3-8.json) | 8 | 31,511 | 4 | 1,049.95 | 14.783 | 17.293 | 6,303 |
| [1](measurements/m14/scale-1-4.json) | 4 | 29,772 | 1 | 992.23 | 7.383 | 8.691 | 5,954 |
| [3](measurements/m14/scale-3-12.json) | 12 | 41,460 | 28 | 1,380.70 | 17.283 | 20.411 | 8,280 |

At fixed concurrency, three replicas delivered 7.0% less throughput than one. With four clients per replica, throughput rose 39.1% from one to three, while p95 more than doubled. Concurrency changed in the second comparison, so it cannot establish a capacity gain from additional machines.

47 of 170,697 attempts failed. Five returned 503 and 42 had transport or OS errors. The first sample's strict runner stopped after saving its results. The other samples preserved first-attempt errors while checking acknowledged keys and event integrity. All five runs matched the number of 201 responses to the database increase. Each failed scaling write was left unretried. There were 34,124 successful timed writes.

In the three-host, eight-client run, 4,205 of 6,303 decisions crossed host boundaries. Every forwarded ask matched a receiver count. The [guest profiles](measurements/m14/profile.json) aggregate successful spans across the exercise. Remote classification averaged 1.69–1.73 ms with 3 ms p95 on each node. Local classification often rounded to zero at millisecond resolution. The measurements include shared virtual networking, fresh TLS, cross-host SQL and synchronous replication. They do not isolate a single throughput bottleneck.

## Abrupt host power loss

The driver cut virtual power two seconds into paced traffic at 30 requests/s. A guest lost its entire OS, gateway, BEAM, etcd member and database process. The driver removed that guest from its own endpoint list after a fixed 500 ms. This models a client that knows the failed endpoint, independent of gateway backend health checks. No timed request was retried. Each trial waited until after traffic and reconciliation to start the lost host.

| Scenario | Failed / attempted | First read | First write | Longest gap | Replayed writes | Rejoin after start |
|---|---:|---:|---:|---:|---:|---:|
| [Async standby h1](measurements/m14/failure-secondary.json) | 19 / 300 | 137 ms | 503 ms | 171 ms | 5 | 4.58 s |
| [Primary h1](measurements/m14/failure-primary.json) | 724 / 1,440 | 23.804 s | 24.005 s | 23.839 s | 145 | 4.60 s |

Host 2 became primary automatically in the 48-second trial. Patroni's effective leadership lease was 20 seconds. Applications require an available writer even for latest reads. The outage included lease expiry, election, promotion and gateway readmission. All 348 intended writes across these two trials had matching events after replay. All 150 failed PUTs were absent before replay. No acknowledged write was lost. Rejoin required different boot IDs, three-member application discovery and both PostgreSQL replicas streaming. Guest restart was operator-driven.

Two earlier primary tests are retained. The [initial test](measurements/m14/initial-primary.json) found a missing shared-memory mount that blocked election. Mounting it allowed promotion. The [second test](measurements/m14/short-primary.json) ended before election completed. Both saw 720 failures in 780 attempts. After recovery each had 12 stored writes and 144 absent writes. Replaying the missing keys produced 156 matching rows per test. The guest bootstrap now mounts shared memory, and the primary trial runs for 48 seconds.

## Additional evidence

- Three distinct [HTTPS leaf replacements](measurements/m14/rotation.json) were verified against the running listeners.
- The independent RPC check invoked a compiled Ternlo actor on h3 from h1 for both boolean outcomes and rejected a mismatched pin.
- The compiler suite passed 191 tests including the isolated worker. Two Python policy tests passed. The packaged release inventory verified against `a943edf96a5938c43d23846edd9b12be967ac994efe9908198bf52daaf14598a`.
- All three database copies had 35,162 readings and 35,162 events, with zero missing pairs or wrong alert flags. This includes seed, warmup and recovery activity.

The [cold restart](measurements/m14/restart.json) preserved all audited records. All three HTTPS gateways were ready and both database replicas resumed streaming.
