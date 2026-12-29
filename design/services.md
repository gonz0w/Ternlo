# Phase 0.7 · Protocols and services

The [platform decisions](README.md), [grammar format](grammar.md) and [name](naming.md) are locked. All APIs below are illustrative.

## One reading from the wire to storage

A sensor reports 21.5 °C as 215 tenths. A client sends the seven bytes `01 00 00 00 2A 00 D7` to `PUT /sensors/7/readings/42`. Version 1 has a one-byte version, four-byte sequence and signed two-byte temperature. The host separately authorizes access to sensor 7. A database commit succeeds but the HTTP reply is lost. The retry must identify the same reading and must never replace it with a different value.

## 1. Binary matching

```rust
module sensors.wire

@derive(Equal)
pub type Reading {
    sequence: Int,
    tenths: Int,
}

@derive(Equal)
pub type FrameError {
    UnsupportedVersion,
    Malformed,
}

pub pure fn decode(packet: Bytes) -> Reading ! FrameError {
    let result = match packet {
        <<1:u8, seq:u32be, temp:i16be>> =>
            Ok(Reading(sequence: seq, tenths: temp)),
        <<v:u8, .._>> if v != 1 => Err(UnsupportedVersion),
        _ => Err(Malformed),
    }
    result?
}
```

A binary pattern consumes the entire input unless it ends in a rest pattern. Failure falls through to the next arm. A short version-1 frame or an extra byte is malformed. An unknown nonempty version is unsupported at the decoder, even if the rest is empty. Apply an independent transport byte limit first. A match proves shape only. Validate domain constraints and permissions separately.

- Start with signed and unsigned 8, 16, 32 and 64 bit integers. Require be or le on multibyte fields. Decoded values are Int. Encoding checks bounds and returns an error on overflow. No truncation. Use library encoders initially.
- `<<n:u16be, payload:bytes(n), ..tail>>` binds exactly n bytes followed by the remaining Bytes. A length can be a nonnegative literal or an earlier unsigned field. Check the remaining input and configured limits before slicing. No expressions that execute code in a size field.
- `.._` discards the rest deliberately. Payloads stay binary until strict UTF-8 decoding. A socket reader must frame partial or coalesced input with a bounded buffer before passing a complete packet to decode.
- Defer sub-byte fields, native byte order, binary constructors and arbitrary bit strings. Erlang's [bit syntax](https://www.erlang.org/doc/system/expressions.html#bit-syntax-expressions) gives the backend a natural lowering target. Keep byte patterns separate from numeric casts and ordinary collection patterns.

## 2. Distributed computing

Keep a local actor handle distinct from a remote service client. A service owner supplies a scoped `Remote<ReadingStore>` capability. Discovery returns candidate endpoints. Membership is a hint about routing, never proof of identity, authorization, leadership or exclusive ownership. Begin with configured endpoints and health checks. Defer transparent cross-node actor sends, global registration and cluster consensus.

```rust
let outcome = store.call(PutReading(sensor, reading), deadline)
```

This fragment assumes the authorized client already scopes the tenant. The remote interface declares a versioned data schema and operation errors. The Result must be handled. A connection loss after possible dispatch becomes OutcomeUnknown. A caller can use an authorized lookup by the same key to reconcile. Use the locked [production error model](production.md).

- Use an authenticated, encrypted service transport with explicit peer identity and operation grants. Deny unrecognized peers and incompatible protocols. No user-supplied address may silently redirect a granted client. Native Erlang distribution remains off by default. [OTP describes its default transport and cookie limitations](https://www.erlang.org/doc/system/distributed.html).
- Only explicitly declared wire data crosses the link. Local Sendable alone is insufficient. Exclude process identifiers, arbitrary terms, closures, secrets and live capability handles. Bound frame size, queued bytes, concurrency and retries. Validate inbound values independently.
- A Deadline belongs to a local monotonic clock. Send a remaining duration, clamp it at the receiver to local policy and keep the original local cutoff. Transit delay means remote execution may outlive the caller. Cancellation cannot prove that a write did not happen.
- A partition does not authorize a fallback write to an independent replica. In this example a single authoritative store owns the unique key. If unreachable, return an explicit failure or unknown outcome according to dispatch evidence.

## 3. Database access

Start with a PostgreSQL adapter behind a portable connection and transaction API. Keep SQL in named .sql files. The build consumes an explicitly refreshed, reviewed schema snapshot and query files as declared data inputs to the query checker. No live database, credentials, vendor script or application code runs during compilation.

```sql
INSERT INTO readings (tenant_id, sensor_id, sequence, tenths)
VALUES ($1, $2, $3, $4)
ON CONFLICT (tenant_id, sensor_id, sequence) DO NOTHING
RETURNING tenths
```

Require a unique constraint on the non-null key and store immutable rows. Use BIGINT for the unsigned 32-bit sequence with a range check. SMALLINT fits the decoded temperature. Bind the authorized tenant from the grant, never from the body. Use a scoped repository that binds the authorized sensor and tenant. Do not hand general SQL authority to the handler.

1. One returned row means this operation inserted it.
2. No returned row means the insert did nothing. Read the existing row by the same authorized key in a fresh statement using PostgreSQL [Read Committed semantics](https://www.postgresql.org/docs/current/transaction-iso.html#XACT-READ-COMMITTED). Equal content means a replay. Different content means a conflict. An absent or unreadable row is unresolved, never proof of success. Keep the uniqueness record through the entire retry window.
3. If the commit response is lost, reconcile through a fresh connection before deciding the outcome. Never infer rollback from a dropped connection. Assume the device does not reuse sequence numbers within its identity. Devices that reset or wrap need an additional provisioned generation in the key.

See PostgreSQL [parameter binding](https://www.postgresql.org/docs/current/sql-prepare.html) and [INSERT conflict behavior](https://www.postgresql.org/docs/current/sql-insert.html).

Check supported statements against the snapshot for names, parameter types, nullability and result shapes. Map nullable fields to Option, validate integer ranges and decode results at runtime. Refuse unsupported constructs in checked mode. Snapshot checks cannot establish live permissions, actual schema compatibility, latency or query cost. Verify migration compatibility at deployment. Parameterize values and choose identifiers from declared alternatives. Use scoped leases for connections and explicit commit for transactions. Set resource budgets on pool acquisition, statement execution, result rows and bytes.

## 4. Web services

HTTP belongs in a library. A proposed startup fragment uses an authorized listener, a router and bound handlers. Building the route table requires no network access.

```rust
let routes = http.router()
    |> http.put(r"/sensors/{sensor}/readings/{seq}", put_reading)
    |> http.get(r"/sensors/{sensor}/readings/{seq}", get_reading)
```

Raw strings keep route placeholders literal. Check duplicate and ambiguous routes before binding a listener. Handlers receive a typed request, deadline and authorized application client. Use the same scope checks on reads and writes.

| Step | Expected behavior |
|---|---|
| Accept | Enforce connection, header, time and body budgets while reading. Require application/octet-stream for PUT. Reject oversized input with 413 and wrong media type with 415. |
| Authorize | Authenticate the caller and check the requested sensor before deriving the scoped repository. Do not trust the packet as identity. |
| Decode | Require the supported frame and equal path and packet sequence. Reject malformed input or mismatch with 400 before storage. |
| Persist | First insert returns 201 with Location. Identical replay returns 204. Conflicting content returns 409. |
| Reconcile | A gateway timing out after forwarding returns 504 with a stable unknown-outcome code when it can still respond. An authorized GET can confirm persisted content. A missing record during an outstanding write is inconclusive. |
| Read | GET returns 200 with a reviewed response schema or 404 for a missing authorized record. No raw database or foreign errors escape. |

PUT is chosen because the client knows the resource key. Repeating a request can produce a different response while preserving the intended effect. See [HTTP idempotency](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.2). Defer WebSockets and server-sent events until cancellation, queue limits and slow-consumer policies have acceptance cases.

## 5. Standard library

| Layer | First contents | Availability |
|---|---|---|
| Prelude | Basic values, Option, Result and their constructors, standard type constraints | Implicit, no live grants |
| Pure standard modules | std.list, std.map, std.set, std.text, std.bytes, std.decimal | Explicit imports |
| Runtime modules | std.time, std.file, std.task, std.actor, std.log, std.remote | Operations use scoped handles |
| Official packages | HTTP, JSON, PostgreSQL, telemetry exporters | Explicit locked dependencies with ordinary review rules |
| Developer tools | Formatter, documentation, tests, package manager, release builder | Separate from deployed application code |

Keep the prelude small. The additional actor and task names assumed in [Composition](composition.md) are shorthand for explicit imports under this proposal. Favor data-first pure operations for pipelines and capability-first privileged operations. A module import never performs initialization. Separate the interface contract from replaceable drivers so tests can supply fakes.

## 6. Documentation

Generate searchable offline API references from signatures, /// comments and checked examples. For each public operation show possible failures, needed grants, data limits, side effects and retry semantics. Link to source, diagnostic explanations and reviewed examples. Do not imply the compiler can infer domain-specific retry behavior.

```rust
/// Decode exactly one version-1 sensor reading.
/// No external authority required.
///
/// ~~~example
/// let packet = bytes [1, 0, 0, 0, 42, 0, 215]
/// assert.equal(decode(packet), Ok(Reading(sequence: 42, tenths: 215)))
/// ~~~
```

The example relies on the two checked Equal derivations. Documentation generation parses and type-checks examples without executing them. An explicit test command runs examples with the same isolated grants as tests. External effects require fixtures. Never execute dependency examples automatically. Include a section on failure paths in every service tutorial. Begin with the seven-byte example, then change the final two bytes to FF F6 to demonstrate signed decoding of −10 tenths.
