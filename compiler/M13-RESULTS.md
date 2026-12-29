# M13 · Sensor service scaling and recovery

**Three replicas kept serving during every single-VM crash. One VM delivered the highest throughput on this host.** Adding two replicas reduced throughput by 17.4% with eight clients. Use the three-member profile to exercise availability and distributed execution. Capacity planning needs a separate multi-host experiment.

[Deployment and reproduction guide](../examples/cluster/README.md) · [Captured JSON](measurements/m13/)

## Scaling

One Apple silicon Mac ran the client, TCP gateway, one to three Erlang/OTP 29 VMs and PostgreSQL 18.6. Each VM ran sensor_api 1.2.1, release `a943edf96a5938c43d23846edd9b12be967ac994efe9908198bf52daaf14598a`. Each timed run followed 150 writes and 90 reads to warm the system. Closed-loop clients opened fresh TLS connections and interleaved four latest reads per PUT across sensors 7–9. Times below are end-to-end successful response latencies. Each row is one 30-second sample, with a shared baseline for both series.

| VMs | Clients | Requests | PUTs | Successes/s | p50 ms | p95 ms | p99 ms |
|---:|---:|---:|---:|---:|---:|---:|---:|
| [1](measurements/m13/scale-1.json) | 8 | 108,045 | 21,609 | 3,601.11 | 2.105 | 2.953 | 3.424 |
| [2](measurements/m13/scale-2.json) | 8 | 91,908 | 18,381 | 3,063.29 | 2.455 | 3.547 | 4.138 |
| [3](measurements/m13/scale-3.json) | 8 | 89,288 | 17,858 | 2,975.91 | 2.516 | 3.672 | 4.233 |
| [2](measurements/m13/pressure-2.json) | 16 | 101,786 | 20,357 | 3,392.32 | 4.506 | 6.353 | 7.493 |
| [3](measurements/m13/pressure-3.json) | 24 | 97,934 | 19,586 | 3,263.81 | 7.061 | 10.397 | 13.356 |

All 488,961 timed requests passed. PostgreSQL added 97,791 readings and as many events during the timed intervals. With three VMs and eight clients, the gateway sent 29,843, 29,843 and 29,842 connections to its backends including warmup. Of 18,008 decisions, 12,155 crossed VM boundaries and matched receiver counts. The gateway balanced work evenly.

Increasing to 24 clients raised three-VM throughput by 9.7% over eight clients and nearly tripled p95. The experiment adds peer calls while sharing CPU, storage, gateway and database. It cannot isolate the bottleneck. The data set grew between runs. The fixed series ran in ascending replica order and the extra-client series in descending order. Repeat on separate hosts with independent generators and a fixed database snapshot before projecting speedups.

## Hard failures

Eight paced clients targeted 200 requests/s combined. The operator sent SIGKILL to a different VM in each trial. Times are observed offsets from fault injection. Survivor agreement means both remaining nodes saw the same two-member view. Rejoin requires a new PID, all three ready and full membership. The gap is the largest interval between successful completions anywhere in the trial.

| Killed VM | First-attempt failures | Survivors agreed | Full rejoin | Longest gap | Reconciled PUTs |
|---|---:|---:|---:|---:|---:|
| [1](measurements/m13/recovery-1.json) | 1 / 1,042 | 211.55 ms | 1,156.41 ms | 21.80 ms | 209 |
| [2](measurements/m13/recovery-2.json) | 3 / 1,041 | 134.72 ms | 1,142.96 ms | 35.33 ms | 209 |
| [3](measurements/m13/recovery-3.json) | 3 / 1,037 | 143.68 ms | 1,112.46 ms | 27.19 ms | 207 |

Six reads and one write failed in flight. The write was absent in PostgreSQL and succeeded on one replay. All 625 intended writes had matching events after reconciliation. No acknowledged write was missing. During replacement, 675 requests initiated before full rejoin succeeded across the trials. These observations cover one failure at a time under moderate load.

## Partition, trace and rolling checks

The [acceptance record](measurements/m13/checks.json) captures a trace spanning node 1 and the classifier on node 2. A peer without its certificate could not join. A read-only token could not write. Interrupting node 2's mesh links fenced it in 237.02 ms. Its direct PUT returned 503 while the majority committed the key with 201. Membership recovered in 195.71 ms after restoring the links. An identical replay returned 204. A conflicting payload was separately rejected with 409.

Rolling from 1.2.1 to 1.2.0 and back completed 1,112 successful reads. Both versions speak the same protocol. The test did not simulate a host outage, database failover, schema incompatibility or simultaneous node loss.

After all exercises, a full outer join on tenant, sensor and sequence found 99,171 readings, 99,171 events and zero missing pairs or incorrect alert flags. This count includes warmup and test activity. All three direct latest endpoints agreed for sensor 7.
