# Typed warehouse events

Run the migration checks from the repository root with the [project toolchain](../README.md).

```sh
cd compiler
mix test test/event_codec_test.exs test/durable_test.exs --warnings-as-errors
```

The tests compile the [audit modules](../examples/durable/audit/replay.ternlo) and run them in fresh Erlang VMs. They replay the [M18 history](../compiler/measurements/m18/recovery.json) in both wire formats. Expect stock of 57, 99 and 105 with zero holds. No database or guest access is needed.

## Upgrade one event

The [v1 fixture](../examples/durable/fixtures/debit-v1.json) represents a transfer debit. Depot 1 loses ten available units and reserves ten units of capacity for a possible refund.

```json
["warehouse.stock",1,[1,6,6,2,1,"debit",-10,10]]
```

Use the [warehouse codec](../examples/durable/audit/events.ternlo) to read either revision. Encoding a validated record always produces [v2](../examples/durable/fixtures/debit-v2.json).

```ternlo
module warehouse.upgrade
import warehouse.events as codec

pub pure fn upgrade(wire: String) -> String ! ServiceError {
    let value = codec.decode(wire)?
    codec.encode(value)?
}
```

```json
["warehouse.stock",2,[1,6,6,2,1,["reserve",10]]]
```

## Wire contract

[std.event](../compiler/priv/stdlib/event.ternlo) is a pure source library in the values group. Its envelope is a JSON array of nonempty schema name, positive integer version and payload. `event.encode(schema, version, payload)` returns a fallible String. `event.decode(wire, schema, read)` checks the identity and calls a pure `read(Int, Json) -> Result<T, ServiceError>` to select supported revisions and construct a typed value. Handle errors before using the result. The JSON codec limits each message to 65,536 bytes and a nesting depth of 32.

The warehouse uses arrays to fix field order. Both payloads begin with depot, stream sequence, command key, worker and original SQL writer revision. Depot and worker range from 1 to 3. Sequence and key are positive signed 64-bit integers. Writer revision 1 or 2 survives migration independently of the envelope version. The wire formats are projections of the journal, separate from [SQL storage](../examples/durable/sql/002.sql) and peer messages.

V1 ends with three fields for phase, signed stock change and signed hold change. V2 ends with one pair of tag and integer units. For 1 through 10,000 units, the only accepted mappings are

| V1 phase | Stock change | Hold change | V2 tag |
| --- | --- | --- | --- |
| debit | −units | 0 | debit |
| debit | −units | +units | reserve |
| credit | +units | 0 | credit |
| refund | +units | −units | refund |
| release | 0 | −units | release |

Unknown identities, revisions or variants, wrong shapes and invalid values return `Err(ServiceError.InvalidRequest)`. The application must supply a trusted snapshot and expected head. `warehouse.audit.recover_encoded(depot, snapshot, wires, expected)` returns `None` for a bad record, wrong depot, gap, duplicate sequence or missing tail. Otherwise it returns `Some((available, held))`. It validates the complete suffix in memory, so callers should bound batch size. It neither mutates storage nor authenticates event origin or rechecks the original command decisions.
