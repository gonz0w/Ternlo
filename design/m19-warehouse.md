# Recovering the warehouse on BEAM

See the [three-guest recovery results](../compiler/M19-RESULTS.md) for worker takeover and matched Ternlo, Elixir and Erlang replay measurements.

Build the whole [warehouse](../examples/durable/README.md) with the project toolchain. From `compiler/` run

```sh
mix test test/warehouse_test.exs test/saga_test.exs test/persistent_test.exs --warnings-as-errors
python3 -B ops/hosts/warehouse_check.py
```

The second command requires an ordinary user with PostgreSQL server tools on PATH through `pg_config`. It builds and verifies the application, checks all three language implementations and uses a disposable Unix-socket database. It stops two temporary BEAM instances inside uncommitted transactions and verifies recovery, including the older schema before expansion. The final local check injects a malformed event and verifies the command stays pending. The default command never connects to the lab.

## Where the state lives

1. [PostgreSQL](../examples/durable/sql/001.sql) retains durable commands, identity, ownership, event positions, checkpoints, outbox and terminal receipts. A claim locks the command and affected streams in depot order. Existing SQL ownership expiry and delayed polling continue to govern redelivery. The command row already provides durable delivery. Adding a second mailbox or a separate lease would create competing authorities.
2. The [worker](../compiler/ops/hosts/warehouse_store.erl) reads the snapshot and ordered tail under those locks. It translates the original SQL event shape to the version-one envelope, retaining the stored writer revision when migration 002 is present. A version-zero seed must mean 100 available and zero held. Every third committed event checkpoints the stream, so at most two rows may follow a valid snapshot.
3. The [workflow](../examples/durable/workflow.ternlo) decodes each event with the [audit module](../examples/durable/audit/replay.ternlo), checks the depot and invokes the generated [persistent Stock actor](../examples/durable/audit/persistent.ternlo) recovery adapter. It validates stock and holds. A credit also checks the source projection has sufficient escrow. The host rejects a disagreement between the recovered active balance and the SQL claim.
4. Ternlo chooses the next phase, acceptance and resulting balance. It shares [typed step rules](../examples/durable/saga/transfer.ternlo) with the standalone transfer book. Depot zero as destination still means a reservation. The worker uses per-depot streams and the locked command phase in place of a second global book. Its supervised Inventory actor checks the proposed balance independently. SQL rechecks ownership, version and capacity and returns the stored phase. Any mismatch aborts the transaction.
5. Only committed stock and receipts survive a lost worker. After uncertain delivery, submit the same key and arguments or inspect status. Never infer compensation from silence. Missing or malformed history requires operator reconciliation before continuing. Snapshot contents and event authenticity remain trusted storage responsibilities.

The HTTP routes and peer preview are unchanged. The host owns TLS, process supervision, transport, transaction boundaries, retries, clocks and database writes. No new installation or live schema conversion is necessary. To roll back, drain the candidate and restore the previous verified application and worker together, preserving the database. Do not discard committed events or the additive writer revision column.

## Comparison protocol

The [driver](../compiler/ops/warehouse/recovery_bench.erl) calls compiled Ternlo, [Elixir](../compiler/ops/warehouse/warehouse_elixir.ex) and [Erlang](../compiler/ops/warehouse/warehouse_erlang.erl) in one single-scheduler BEAM per guest. The references implement the same typed inputs and expected outputs. They are comparison functions, not complete HTTP services. All three execute the same eight decision cases and replay identical predecoded tagged events. The driver checks each result inside the measured loop. Full replay starts with 100 units and consumes 602 events. Snapshot recovery starts at position 600 and consumes the same last two events. Both must yield 93 available and zero held. Rejection checks run before timing.

Per guest the driver warms up for three rounds, then rotates the first language over 30 measured rounds with a guest-specific offset. A batch contains 32,768 decisions, 128 full replays or 16,384 snapshot recoveries. Explicit garbage collection precedes timing. The driver divides monotonic elapsed nanoseconds by batch size and reports the median and nearest-rank p95 of batch averages. Loop and assertion costs are included. This measures CPU-side work including runtime overhead, excluding decoding, I/O, database access, process startup and network latency. These percentiles cannot estimate individual request tails.

## Authorized guest campaign

Run only in an approved exclusive window with the existing [three-host lab](../compiler/ops/hosts/README.md), a healthy primary, stable power and no competing validation. From `compiler/`, choose an unused report path in an existing private scratch directory.

```sh
python3 -B ops/hosts/warehouse_check.py --guests _build/warehouse-run.json
```

The [controller](../compiler/ops/hosts/warehouse_check.py) uses pinned SSH and service-account BEAM processes in private temporary directories. It runs one benchmark per guest sequentially and creates a random isolated [test schema](../compiler/ops/warehouse/journal.py) for the application check. No sensor process, PostgreSQL node or operating system is stopped. Only the disposable [warehouse workers](../compiler/ops/warehouse/warehouse_probe.erl) are interrupted. The controller measures each takeover from confirmed precommit exit and receipt of staged evidence through a fresh remote call, committed redelivery, duplicate checks and projection reads. These single observations include SSH, staging, startup, database and queue waiting. They exclude crash detection and are separate from language timings.

After exit verify that all three services are ready and the temporary files, test schema and warehouse processes are gone. On unexpected failure retain diagnostics, stop the campaign and reconcile ownership and cleanup before considering another run. Never operate on another schema or delete a lab build tree.

Start the controller immediately on admission. The 550-second controller limit includes the build and leaves 50 seconds of a ten-minute slot for handoff and external verification. Normal work stops admitting new stages and SQL statements with 180 seconds remaining for in-flight work and cleanup. Keep the private mode-0600 report sidecar (`.schema`) out of version control. If creation acknowledgement is lost, use the recorded name for read-only reconciliation and confirm ownership before cleanup. The controller never drops an unconfirmed schema.
