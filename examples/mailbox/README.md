# Durable mailboxes and scheduled deliveries

Run the mailbox tests from a full checkout with the [project toolchain](../../README.md) and PostgreSQL server tools. Run as an ordinary user with `pg_config` on PATH. Its binary directory must contain `initdb`, `pg_ctl` and `psql`.

```sh
cd compiler
mix test test/mailbox_test.exs --include mailbox_pg --warnings-as-errors
```

The [test](../../compiler/test/mailbox_test.exs) uses fresh Erlang VMs, a private temporary PostgreSQL cluster and a Unix socket. It advances a controlled clock through a deadline and lease expiry. The test kills a compiled Ternlo consumer before acknowledgement and verifies that its supervisor replaces it. Two consumers then race for the expired message. Only the winning attempt can finish it. After acknowledgement the test kills the replacement, verifies another restart and checks the durable receipt in a fresh VM. It also races cancellation against the first claim. Tests never contact an existing warehouse.

## Schedule work

The [Ternlo policy](../../compiler/priv/stdlib/mailbox.ternlo) describes a receipt for one message. The [delivery module](src/delivery.ternlo) translates locked storage rows into typed receipts. The [trusted host](mailbox_store.erl) supplies time, PostgreSQL transactions and access to a single mailbox. Use [mailbox.sql](mailbox.sql) in a dedicated test database with the existing ternlo_app role.

With the compiled example, host module and an existing ternlo_db pool and a supervisor grant Sup, one delivery looks like this in Erlang.

```erlang
Delivery = 'warehouse.delivery',
{ok, Tree} = Delivery:boot(Sup),
Box = mailbox_store:open(Pool, 1),
{ok, {'Pending', 100}} = mailbox_store:schedule(Box, 7, <<"reserve">>, 100),
{ok, none} = mailbox_store:poll(Box, 99, 10),
{ok, {7, <<"reserve">>, 1, 110}} = mailbox_store:poll(Box, 100, 10),
{ok, {some, {7, -1}}} = Delivery:deliver(Tree, 7, <<"reserve">>, ternlo_rt:deadline(1000)),
% The consumer proposes a stock change. Commit any real effect idempotently here.
{ok, {'Acknowledged', 1}} = mailbox_store:ack(Box, 7, 1, 109).
```

Use a consistent, nondecreasing host clock across restarts. Due times and poll and acknowledgement times are absolute milliseconds, starting at zero. Lease durations are positive milliseconds. Integers must fit signed PostgreSQL bigint. The last possible due time is 9223372036854775806, leaving room for a one-millisecond lease. A lease ending at 9223372036854775807 cannot be renewed or redelivered because the clock has no room for another lease. Choose deadlines and lease lengths that leave time for retries. Pass a due time of zero for immediate eligibility. The host decides when to poll. No actor-local timer or sleeping process is required.

## Delivery rules

- Mailbox and message IDs are positive. Payloads are opaque UTF-8 text of 1–4096 bytes without NUL. Repeating an ID with identical payload and original due time returns its current receipt. Changing either returns `{error, conflict}`. Different mailboxes can reuse an ID.
- Poll locks one eligible row in order of next eligibility and message ID, skipping rows locked by other transactions. An empty poll means no unlocked row was available. Retry later. A successful poll commits the new attempt and lease before returning the payload. The returned expiry is exclusive.
- Acknowledge with the same ID and attempt before expiry. An expired or superseded attempt returns `{error, stale}`. Retrying an already committed acknowledgement with its original attempt succeeds. A new attempt starts only when a consumer polls at or after expiry.
- Cancel before the first claim with `mailbox_store:cancel(Box, Id)`. Cancellation is repeatable and terminal. After a claim, even an expired one, cancellation returns `{error, claimed}`. Acknowledging or cancelling an unknown ID returns `{error, missing}`.
- The host retains terminal receipts and their original inputs for deduplication. Plan storage capacity accordingly. Removing receipts would change the duplicate guarantee.

## Recovery and limits

Delivery is **at least once** with continued polling. A consumer may complete a side effect and die before recording its acknowledgement. Use the mailbox and message ID as an idempotency key in the destination. An attempt number distinguishes leases and is not a secret or a storage grant. Only trusted code should select a mailbox, supply time or handle the pool.

If a commit outcome is unknown, retry scheduling with identical inputs or repeat the same acknowledgement. A lost poll response can delay a message until its lease expires. The database is the authority for the next attempt. PostgreSQL serialization of a receipt does not make external side effects atomic. No cross-service compensation, background clock, live schema migration or change to ordinary actor mailboxes is included.
