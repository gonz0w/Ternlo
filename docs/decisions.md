# Why Ternlo works this way

This guide pairs language choices with programs you can run. The [specification archive](../design/README.md) goes further into proposed features. Use the [compiler guide](../compiler/README.md) and linked tests to check the current preview.

## Follow seven units

Imagine moving seven units from depot 1 to depot 2. Each starts with 100 units and has space for 120. The [transfer example](../examples/durable/saga/README.md) assigns a key to the request and keeps it through every retry.

| Committed history | Depot 1 available | Depot 1 held | Depot 2 available | Next action |
| --- | ---: | ---: | ---: | --- |
| Empty | 100 | 0 | 100 | Debit 7 |
| Debit | 93 | 7 | 100 | Credit 7 under the same key |
| Debit and successful credit | 93 | 0 | 107 | Return the stored outcome |

The hold leaves room for a refund even if deliveries arrive at depot 1 while the transfer is pending. The table shows the logical steps of the [pure transfer model](../examples/durable/saga/transfer.ternlo). The storage layer may record additional events to release a hold.

If a worker disappears after the debit, consult committed progress. A missing reply alone tells you nothing about whether the credit took effect. Retry the same step under the same key if the debit is all that committed. Refund only after a confirmed refusal. Reusing a key with different details is a conflict.

Run the [transfer tests](../compiler/test/saga_test.exs) and [recovery tests](../compiler/test/persistent_test.exs) from `compiler/`.

```sh
mix test test/saga_test.exs test/persistent_test.exs --warnings-as-errors
```

## What belongs in the language?

### Let supervisors restart workers and keep history elsewhere

BEAM gives each actor a process with its own lifetime. Restarting the process loses its in-memory state. A [persistent actor](../design/m19-persistent.md) declares an initial value, snapshot interval and pure event reducer. Generated replay checks that the supplied events reach the expected sequence without gaps. A snapshot shortens the work by letting recovery start partway through history.

The trusted host still has to select the right stream, supply its committed head and keep snapshots trustworthy. An internally consistent history can still be the wrong history. Inspect [the stock reducer](../examples/durable/audit/persistent.ternlo), [versioned events](../design/m19-events.md) and [the replay adapter](../examples/durable/audit/replay.ternlo) together.

### Make failures visible where callers decide

The [first program](start.md) uses `Option` when absence is enough information. An operation that needs to explain a failure can return `Result<T, E>`. The spelling `T ! E` describes a fallible function result. Match to handle an error locally or use `?` to propagate a compatible error. Binding the result to an unused name leaves the obligation open.

Try the [deliberately invalid example](../fixtures/v1/semantic/unhandled.ternlo) from `compiler/`. This command should fail.

```sh
bin/ternlo check ../fixtures/v1/semantic/unhandled.ternlo
```

The [checker tests](../compiler/test/checker_test.exs) also cover propagation, nested matches and guards. A type checker can find a missing case. You still need tests for a wrong answer of the right type.

### Pass permission alongside data

In the [file example](../examples/resources/src/main.ternlo), `load` takes a `ReadFile` and a byte limit. The caller supplies the grant. A `using` block bounds the lifetime of the open resource, and `?` carries failures back to the caller. The [run instructions](../examples/resources/README.md) show exactly which file the launcher makes available.

A pure reducer can run during normal processing and again during replay without resending a notification. The host decides when to perform effects. Native code and external services need their own controls. See [package approval](../compiler/PACKAGES.md) and the [security design](../design/security.md).

### Separate finding an actor from delivering a command

[Discovery](../design/m19-discovery.md) checks the owner generation and instance identity. A stale reference requires a fresh lookup. The trusted host must fence old owners. For work that must survive a consumer crash, [durable mailboxes](../examples/mailbox/README.md) add scheduling, leases and acknowledgements. An expired lease can cause redelivery, so the application still needs a stable key and a way to recognize prior effects.

## Read the deeper design

- [Syntax](../design/syntax.md), [types](../design/types.md) and [grammar](../design/grammar.md)
- [Composition](../design/composition.md), [values](../design/values.md) and [control flow](../design/flow.md)
- [Implemented language features](../design/m16.md), [remote actors](../design/m17.md) and [warehouse durability](../design/m18.md)

[Back to Ternlo](../README.md)
