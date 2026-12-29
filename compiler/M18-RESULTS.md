# M18 · Persistent warehouse failure and recovery

Three Erlang VMs ran the [warehouse](../examples/durable/README.md), one per existing local Linux guest on one Mac. Two abrupt exits targeted warehouse VMs only. PostgreSQL and the existing sensor services stayed up. This was a functional exercise without a recovery-time target. The [implementation profile](../design/m18.md) describes the guarantees and limits.

## Reservation failure and rolling upgrade

[Captured commands, stock and placement](measurements/m18/rolling.json)

- Three clients submitted the same ten-unit reservation concurrently. The first depot moved from 100 to 90 once. A changed payload using that key returned conflict.
- After four commands the first depot held 75 units, with a version 3 snapshot and one later event. VM 1 staged command 5, targeting 70 units, then exited before COMMIT. VM 2 reclaimed the command and recorded one debit. Replaying command 5 returned the existing outcome.
- A ten-unit transfer succeeded. A second transfer exceeded destination capacity and triggered a refund. VM 1 returned and reclaimed depot 1 with 60 units.
- The deployed schema gained an event format column. The upgraded VM wrote a version 2 event while a version 1 peer still wrote the original format. After the remaining rolling restarts the journal contained eleven v1 events and two v2 events. All three warehouse processes then stopped.

## Cold recovery and interrupted transfer

[Captured events, command results, receipts and snapshots](measurements/m18/recovery.json)

All three fresh VMs restored the original ten-command state. Redelivery of an already consumed notification left one receipt. VM 2 debited seven units from depot 2. VM 3 staged a destination balance of 105, then exited before commit. VM 1 committed the credit and released the source hold. A second oversized transfer exercised compensation again.

| Depot | Restored | Final | Capacity held at end |
|---|---:|---:|---:|
| 1 | 57 | 57 | 0 |
| 2 | 106 | 99 | 0 |
| 3 | 98 | 105 | 0 |
| Total | 261 | 261 | 0 |

The 12 commands generated 18 events and 12 receipts. No notifications remained pending. The three PostgreSQL copies matched on events, command outcomes, receipts and snapshots. A separate Ternlo test reconstructed all final balances and holds from both the full history and snapshot suffixes. The initial 300 units less 39 reserved units reconcile to 261.

## Verification and retained state

- 214 compiler and runtime tests passed with Linux worker coverage and warnings treated as errors. Both warehouse revisions passed their boundary tests. Five artifacts verified for each revision. The public manifest compatibility check passed.
- The M16 sensor release still verified with digest `e2aa9afd137b9d9b32cbf074014f83b3994abebfbaa43b90e0f10751e6387ae4`. All three sensor gateways were healthy after teardown. The warehouse listeners were closed.
- The successful run retained schema `wh18_02d9ef8341b1`. An earlier installation in `wh18_71d3f1e77db1` accepted a command but failed to resolve a table in the claim function. I fixed its schema search path and completed that queued command through a separate SQL transaction using the application role. The migration source now captures the schema when creating the function. The results above come from a fresh installation using the corrected migration.

The exercise demonstrates database-backed actor recovery and cross-worker sagas. It does not test loss of the physical Mac, loss of the PostgreSQL primary, independent storage clusters or external exactly-once delivery.
