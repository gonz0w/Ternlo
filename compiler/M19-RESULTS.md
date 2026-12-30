# Warehouse recovery on three Erlang VMs

**Both interrupted writes recovered.** After the run the three depots had 83, 100 and 107 units available. Ten units had been reserved and none remained on hold. Together they account for all 300 starting units.

One authorized comparison on 2026-12-30 UTC used [candidate 1d441a0](https://github.com/gonz0w/Ternlo/commit/1d441a07a00109c9f57af06f2c19ce6ba08c110b). The three local ARM Linux guests shared one physical Mac. The validation slot was exclusive, with the existing sensor services running. Each guest used OTP 29. The [protocol and reproduction guide](../design/m19-warehouse.md) separates two questions.

## How quickly can a replacement finish a command?

The [probe](ops/warehouse/warehouse_probe.erl) used the migrated Ternlo application, its Erlang transaction host and an isolated schema on PostgreSQL 17. Each fault halted one disposable BEAM after a write was staged and before commit. The next guest checked the original committed state before continuing.

| Work lost before commit | Replacement | Single elapsed observation |
| --- | --- | ---: |
| Fifth two-unit reservation | Guest 1 → 2 | 3,065.97 ms |
| Seven-unit credit after a committed debit | Guest 2 → 3 | 137.66 ms |

The reservation had to wait for guest 1’s three-second ownership window to expire. Guest 3 was already the preferred owner for the destination of the credit. The two observations cover different paths. Each starts after the controller receives evidence of the exit and ends after remote startup, redelivery, duplicate checks and projection reads. Neither measures outage detection, database failover or HTTP latency.

- Before the first takeover, depot 1 still had 92 available. Redelivery produced 90 exactly once. Conflicting reuse of the key was rejected.
- At the second takeover, depot 1 had 83 available and seven held. Depot 3 still had 100. Completion raised depot 3 to 107 and released the hold.
- A later 20-unit transfer exceeded destination capacity and was refunded. An oversized reservation was rejected. The [audit](ops/warehouse/journal.py) matched cold journal sums to recovered projections, checked ten events and verified eight terminal receipts and corresponding delivered outbox records.

The temporary schema and guest scratch were removed. All three services passed readiness checks. No guest OS or database was stopped. These observations cover worker loss on a shared host.

## How expensive is replay in each language?

Each cell is **median / p95 in nanoseconds per operation** across 30 batch averages. A decision is one step. A cold replay processes 602 already decoded events. A snapshot replay starts at sequence 600 and applies the final two. Each returns 93 available and zero held for this synthetic history.

| Guest | Language | Decision | Cold replay | Snapshot replay |
| ---: | --- | ---: | ---: | ---: |
| 1 | Ternlo | 17.6 / 18.8 | 4,449.1 / 4,778.3 | 25.7 / 27.9 |
| 1 | Elixir | 14.2 / 14.9 | 3,276.5 / 3,519.5 | 20.5 / 21.6 |
| 1 | Erlang | 14.2 / 14.9 | 3,251.5 / 3,562.5 | 19.6 / 20.7 |
| 2 | Ternlo | 17.5 / 18.9 | 4,534.3 / 6,475.9 | 25.4 / 27.5 |
| 2 | Elixir | 14.1 / 17.1 | 3,290.5 / 3,492.5 | 20.1 / 21.4 |
| 2 | Erlang | 14.0 / 14.6 | 3,337.7 / 4,227.5 | 19.7 / 22.0 |
| 3 | Ternlo | 17.5 / 21.9 | 4,464.7 / 5,208.3 | 25.3 / 37.4 |
| 3 | Elixir | 14.3 / 15.8 | 3,078.9 / 4,194.3 | 19.6 / 26.9 |
| 3 | Erlang | 14.1 / 17.1 | 3,118.7 / 4,417.3 | 19.8 / 22.2 |

Ternlo’s cold medians were 4.45–4.53 µs, compared with 3.08–3.29 µs for Elixir and 3.12–3.34 µs for Erlang. Ternlo also had the highest median decision and snapshot costs on each guest. In all three implementations, skipping 600 events saved much more time than the difference between implementations. The comparison does not isolate the cause of that difference.

The [common driver](ops/warehouse/recovery_bench.erl) ran one scheduler per guest, sequentially across guests, with three warmup rounds and rotating language order. It checked equal results during timing. The Elixir and Erlang references implement the matched functions only. Startup, decoding, storage and network costs are excluded. Batch percentiles cannot predict individual request tails. One run provides no cross-run variance or production capacity estimate.

### Check the arithmetic

The [raw report](measurements/m19/recovery.json) contains 810 rows in guest order. Each row holds language, workload, elapsed nanoseconds and operation count. Divide elapsed time by count before grouping by guest, language and workload. Sort each group of 30. Average entries 15 and 16 for the median and use entry 29 for nearest-rank p95, counting from one. The table rounds only after aggregation.

[Run the warehouse locally](../examples/durable/README.md) · [Understand the design](../docs/decisions.md) · [Previous warehouse experiment](M18-RESULTS.md)
