# Persistent actors on BEAM

See [checked replay measurements](../compiler/M20-REPLAY.md) for the untraced runtime, generated reducer loops and their comparison with the original implementation.

A persistent actor reconstructs a state from a trusted journal. It owns a disposable projection of committed events. The host owns storage, decides what to commit and supplies the stream identity, head and snapshot. This keeps database access out of the reducer.

## Run the example

From the repository root with the [project toolchain](../README.md), run

```sh
cd compiler
mix test test/persistent_test.exs --warnings-as-errors
bin/ternlo check ../examples/durable/audit
```

The tests start Erlang VMs, replay the three depot histories, compare emitted checkpoints with the [recorded snapshots](../compiler/measurements/m18/recovery.json), stop each process and reconstruct it from a checkpoint and tail. No database credentials are needed.

## Declare a projection

```ternlo
module durable.counter
pub persistent actor Counter {
    state total: Int = 0
    snapshot every 3
    apply(amount: Int) { total + amount }
}

pub pure fn cold() -> Option<Int> {
    counter_recover(None, [(1, 4), (2, 5)], 2)
}
```

The initial expression and reducer are pure. The reducer has one event argument and returns the declared state type. The compiler applies actor data checks to both types, including nested fields. Grants, functions and pending Results cannot become state or events. An interval must be a literal integer from 1 through 1,000,000. An out-of-range interval produces E5006.

The compiler derives a snake_case prefix from the actor name. The generated functions share its visibility. A duplicate name is a compilation error. For state S and event E, the signatures for Counter are

| Function | Parameters | Result |
| --- | --- | --- |
| `counter_recover` | `Option<(Int, S)>`, `List<(Int, E)>`, expected head `Int` | `Option<S>` |
| `counter_recover_trace` | same as `counter_recover` | `(Option<S>, List<(Int, String)>)` |
| `counter_snapshot` | version `Int`, state `S` | `Option<(Int, S)>` |

The example returns `Some(9)`. Cold replay starts at zero using the initializer. A supplied snapshot must have a positive version divisible by the interval. Events must advance by one and end exactly at the expected nonnegative head. Gaps, duplicates, stale heads and invalid snapshot positions return `None`. A snapshot candidate is emitted only at positive multiples of the interval. Changing the interval can invalidate older checkpoint positions. Use cold replay if the full trusted history is available.

## Inspect replay

```ternlo
pub pure fn explain() -> (Option<Int>, List<(Int, String)>) {
    counter_recover_trace(None, [(1, 4), (2, 5)], 2)
}
```

The first tuple member is private state. Extract only the second for diagnostics. The example gives `[(0, "initial"), (1, "applied"), (2, "applied")]`. Starting from a valid checkpoint replaces the initial entry with `(version, "snapshot")`. An invalid head or checkpoint produces `invalid_head` or `invalid_snapshot` at zero. A missing, repeated, extra or out-of-order row yields `invalid_sequence` at the last accepted position. A rejected recovery returns `None` alongside its decisions. Never log the whole tuple, a reducer exception, the input or a projection handle.

The trace contains no actor names, event contents, state or rejected input. It reveals sequence positions and counts. Restrict access accordingly. Use the trusted snapshot, ordered events, expected head and the same total reducer to reproduce state. Equal traces alone cannot establish equal inputs. Tracing allocates one entry per accepted row plus the starting decision and any rejection. Use bounded histories. Ordinary recovery uses the same traversal without collecting a trace. Regenerate callers together when adopting this adapter and check for conflicting names ending in `_recover_trace`.

See [actor discovery](m19-discovery.md) for remote lookup and the three-guest probe.

## Host an actor

A public declaration also generates a host-only BEAM entry point. For the compiled counter, a trusted Erlang process can run

```erlang
{ok, Handle} = 'durable.counter':'$Counter$start_link'(none, [{1,4},{2,5}], 2),
{ok, {some, {3,11}}} = ternlo_persistent:committed(Handle, 3, 2),
{3,11} = ternlo_persistent:state(Handle),
ok = ternlo_persistent:stop(Handle).
```

Startup checks the history before publishing a linked process. The starting process owns the handle. Calls need the owner and its reference. Other callers receive `{error, denied}`. The projection terminates when its owner exits. It has no implicit supervisor grant, remote protocol or durable mailbox.

Only call `committed/3` after the transaction commits. A sequence mismatch returns `{error, invalid_history}` without advancing the projection. Save a returned checkpoint through the trusted storage layer. A timeout or reducer fault can leave the caller unsure of progress. Consult the committed head and reconstruct from storage before continuing. Keep batches bounded. Supply type-correct values at the Erlang boundary and a total reducer. The sequence checks cannot authenticate snapshot contents or validate arbitrary Erlang terms.

## Warehouse boundary

[Stock](../examples/durable/audit/persistent.ternlo) starts with 100 available units and zero held. It snapshots every three events to match the [PostgreSQL journal](../examples/durable/sql/001.sql). The [audit module](../examples/durable/audit/replay.ternlo) validates [wire events](m19-events.md) and checks depot identity before replay. Map the SQL version-zero seed to `None`. The existing audit API still accepts snapshots at any valid journal position.

The M18 PostgreSQL worker remains responsible for locking, writing events and snapshots, and making command decisions. The local example uses retained data. It does not change the deployed worker or qualify a new failover path.
