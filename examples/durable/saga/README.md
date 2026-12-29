# Recover a warehouse transfer

The [Ternlo module](transfer.ternlo) models transfers among three depots. Each starts with 100 available units and has capacity for 120. The book is an opaque projection of one ordered journal. The host owns storage. This example leaves the [running warehouse](../README.md) and its PostgreSQL schema unchanged.

## Ask what to deliver next

```ternlo
module client
import warehouse.transfer as t

pub pure fn resume() -> Option<t.Step> {
    let r = t.Request(key: 1, source: 1, destination: 2, units: 7)
    match t.recover([(1, r, t.Debit)], 1) {
        Some(book) => t.retry(book, r),
        None => None,
    }
}
```

This returns `Some(Credit)`. On a failed recovery stop and check the journal. Never substitute an empty book. The host must preserve the original request until its outcome is known. Use a positive signed 64-bit key, distinct depots from 1 through 3, and 1 through 10,000 units. The depot-zero reservation path stays in the existing ledger.

## Commit one decision

Call `deliver(book, request, step)` against the current committed book.

| Step | Precondition | Committed result |
| --- | --- | --- |
| Debit | Unseen key | Move units from available to held at the source and enter Crediting. Insufficient stock records Rejected without changing balances. |
| Credit | Crediting | If destination available plus holds plus incoming units fits, credit it and release the source hold together. Record Done. Otherwise record Refunding and keep the hold. |
| Refund | Refunding | Return held units to available at the source and record Compensated. |

Only `Applied(next)` proposes an append. The host serializes writers or checks the expected head atomically on append. Commit the next sequence number, exact request and step as one row before exposing the new book or acknowledging delivery. A rejected debit and refused credit are durable decisions too. On a competing commit discard the proposal and replay. Do not perform a separate stock write. Each accepted row determines both the receipt and stock effect.

- `Duplicate(phase)` returns the current receipt for a previously committed step. Do not append again. This also covers a late debit after compensation.
- `Conflict` means the same key identified another valid request. `Invalid` means a request field was out of range. `OutOfOrder` means the step was never authorized by this history. All leave stock unchanged.
- After an uncertain acknowledgement, reload the trusted journal. Redelivery uses the original key and step. For scheduling, `retry` selects the next unfinished step, including Debit for a new request. It returns `None` for invalid, conflicting or finished requests. Inspect `status` and the original request to distinguish these. A timeout or missing remote owner cannot authorize compensation.

`recover(rows, head)` takes an independently trusted committed head and contiguous positions starting at one. It rejects invalid requests, repeated steps, conflicts, illegal transitions, gaps and a mismatched head. It cannot authenticate the log or detect a different valid history supplied by the host. Keep the initial stock, capacity and policy fixed for this history. The example retains every key and replays the whole journal. Bound input size in the host.

## Test interruption and recovery

From `compiler/` run

```sh
mix test test/saga_test.exs --warnings-as-errors
python3 -B ops/hosts/saga_check.py
```

The [probe](../../../compiler/ops/hosts/saga_probe.erl) interrupts monitored test workers before commit and after commit but before acknowledgement. Three fresh Erlang VMs exchange only validated journal prefixes through a [single controller](../../../compiler/ops/hosts/saga_check.py). It checks the exact rows at heads 3, 5 and 6. The probe checks that each balance stays nonnegative and within capacity and that total available plus outstanding holds remains 300. The seven-unit transfer succeeds, the 21-unit transfer is compensated and the 73-unit transfer is rejected. Final available balances are 93, 107 and 100 with zero holds.

For an authorized [three-guest lab](../../../compiler/ops/hosts/README.md) window, add `--guests` to the Python command. It runs one stage per existing guest using pinned SSH, the service account and temporary files. It checks readiness and cleanup. The file handoff tests recovery across worker and VM lifetimes. It does not establish disk durability across power loss, multi-writer fencing, live mailbox integration or a distributed transaction guarantee.
