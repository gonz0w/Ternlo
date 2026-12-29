# Phase 0.7 · composing a service

The [decision list](README.md) is locked. Detailed APIs below remain illustrative. Assume a standard prelude with Sendable, Deadline, CallError, TaskScope, Pair and TaskError. The running example is a live dashboard showing the latest reading from one sensor. Its history lives elsewhere. Losing a cached reading on restart is acceptable.

## 1. Generics with inferred arguments

```rust
module dashboard.model

pub type Reading<T> {
    sequence: Int,
    value: T,
}

pub pure fn map_value<A, B>(
    reading: Reading<A>,
    convert: pure fn(A) -> B,
) -> Reading<B> {
    Reading(sequence: reading.sequence, value: convert(reading.value))
}
```

Inside a function, the following calls infer both type arguments.

```rust
let sample = Reading(sequence: 7, value: 21)
let display = map_value(sample, n => "{n} C")
let empty: Option<Reading<Int>> = None
```

The first reading contains an Int. The display reading contains a String. A callback that logs the sample fails the purity check. The annotation on empty supplies the information missing from None.

- Use the same angle brackets for records, variants, functions and actors. Type parameters are invariant. Type arguments do not grant permissions or add runtime validation.
- Infer from arguments and expected types. When inference fails, request a type annotation on the binding. No separate syntax for explicit function type arguments initially.
- Check the generic body once using only its declared bounds. A function over arbitrary T cannot assume T is printable, comparable or safe to send.
- Start with ordinary type parameters. Defer higher-kinded types, specialization and generic defaults. The implementation can share BEAM code between instantiations.

## 2. Explicit interfaces with separate implementations

Append these declarations to dashboard.model.

```rust
pub interface Sequenced {
    pure fn sequence_of(self: Self) -> Int
}

impl<T> Sequenced for Reading<T> {
    pure fn sequence_of(self: Self) -> Int {
        self.sequence
    }
}

pub pure fn newest<T: Sequenced>(left: T, right: T) -> T {
    if Sequenced.sequence_of(right) > Sequenced.sequence_of(left) {
        right
    } else {
        left
    }
}
```

Why explicit conformance? Two types may both have an integer field called sequence and disagree on whether larger means newer. The implementation records a deliberate interpretation. The compiler checks signatures and purity. The author still has to uphold the meaning of the sequence number.

- Self means the implementing type. The receiver is an ordinary immutable argument. Use `Interface.operation(value)` to distinguish interface calls from fields and built-in operations.
- The module defining the concrete type may implement an interface for it. Reject overlapping implementations, even across dependencies. Wrap an external type in a local record to adapt it. An implementation for a public type and public interface is visible with that pair. Import order never selects behavior.
- Combine requirements with `T: Sequenced + Sendable`. Only the compiler can establish sealed constraints such as Sendable. An ordinary interface cannot manufacture authority.
- A pure requirement must be implemented by a checked pure function. An effectful requirement may accept a pure implementation, but callers rely on the declared contract.
- Start with generic bounds only. No inheritance, implicit conformance, interface-valued variables or runtime casts. For a closed mix of different types, use a variant. A compiler may pass a hidden record of operations to generic code.

## 3. Explicit modules with opaque public types

```rust
module dashboard.sensor

pub opaque type SensorId {
    number: Int,
}

pub pure fn from_number(number: Int) -> Option<SensorId> {
    if number > 0 {
        Some(SensorId(number: number))
    } else {
        None
    }
}
```

A client can hold a SensorId and call exported operations. Only dashboard.sensor may construct, destructure, update or inspect its representation. Automatic decoders must respect this boundary. Application opacity alone cannot create a runtime capability.

```rust
module dashboard.view

import dashboard.model.{Reading, map_value}
import dashboard.sensor as sensor

pub pure fn label(reading: Reading<Int>) -> Reading<String> {
    map_value(reading, n => "{n} C")
}

pub pure fn identify(number: Int) -> Option<sensor.SensorId> {
    sensor.from_number(number)
}
```

- For package dashboard, module dashboard.view lives at src/view.ternlo. Nested modules map to directories. One file owns a module. Folders do not confer visibility.
- Default to module-private. Export with pub. Public signatures cannot expose private types. Public variants expose constructors through the type name. Within the defining module, constructors can be unqualified. Option and Result constructors are in the prelude.
- Use dotted paths, explicit member imports or a module alias. Reject name collisions and wildcard imports. Reject cycles between modules in the first version. Place shared contracts in a third module. No executable top-level bindings or import-time effects.
- Importing a plugin client makes its type available. Obtaining a live handle still requires an authorized caller. An import cannot load unapproved dependency code into the host.

## 4. Typed actors, supervision and scoped parallel work

### A stateful service

```rust
module dashboard.cache

import dashboard.model.{Sequenced, newest}

pub actor Latest<T: Sequenced + Sendable> {
    state current: Option<T> = None

    on Publish(item: T) {
        match current {
            None => next(Some(item)),
            Some(old) => next(Some(newest(old, item))),
        }
    }

    ask Read() -> Option<T> {
        reply(current, current)
    }
}
```

Each instance belongs to a single sensor. Equal sequence numbers keep the earlier value. A send to the wrong sensor is still an application mistake. Provision a separate scoped handle per sensor. For a read-only dashboard, expose a restricted client through a trusted broker instead of sharing the full actor handle.

```rust
module dashboard.live

import dashboard.cache.Latest
import dashboard.model.Reading

pub fn publish_and_read(
    cache: Latest<Reading<Int>>,
    reading: Reading<Int>,
    deadline: Deadline,
) -> Option<Reading<Int>> ! CallError {
    cache.send(Publish(reading)).map_error(CallError.Admission)?
    cache.ask(Read(), deadline)?
}
```

The receiver determines the message constructors in send and ask. This keeps Read local to its protocol. Messages are checked before erasure. Sendable covers immutable data whose contents recursively qualify, including Reading<Int>. For this draft exclude closures, secrets and privileged handles from ordinary message payloads. Supplying a handle during supervised startup is a separate explicit delegation. Sendable does not imply permission to disclose data to a plugin.

- A successful send confirms admission only. Same-sender ordering applies to one live instance. Other publishers can interleave. Use one ask handler to update and return a value atomically if required.
- An ask has a mandatory absolute monotonic deadline. None means an empty cache. Err means the call failed. Expiry after admission can leave the outcome unknown. Discard late replies. Do not replay writes.
- A handler must end every successful path with next or reply as appropriate. A fault discards the pending transition. Earlier external effects survive. Queue limits require runtime admission control.
- In a service module, a supervisor handle with spawn authority starts a typed instance. The type annotation fixes T.

```rust
let cache: Latest<Reading<Int>> = supervisor.start(Latest(), policy)?
```

This fragment assumes a fallible startup function returning StartError and a policy supplied by the owner. The policy specifies queue capacity, restart strategy, restart budget and shutdown deadline. Restart begins at None with a fresh instance handle. A supervisor-owned lookup may supply the replacement to authorized callers. Existing handles fail. Ordinary code has no global process registry.

### Short-lived parallel work

Append this function to dashboard.live. Use an ordinary library operation for independent reads. No new async function syntax or detached spawn keyword.

```rust
pub fn read_pair(
    tasks: TaskScope,
    a: Latest<Reading<Int>>,
    b: Latest<Reading<Int>>,
    deadline: Deadline,
) -> Pair<Option<Reading<Int>>, Option<Reading<Int>>> ! TaskError<CallError> {
    tasks.both(deadline, () => a.ask(Read(), deadline), () => b.ask(Read(), deadline))?
}
```

TaskScope is a bounded spawn capability. The two callbacks return Result<A, E> and Result<B, E>. Success produces a Pair in argument order. TaskError<E> distinguishes child failure, crash, refusal and deadline expiry. The first observed failure requests sibling cancellation. The scope owns cleanup and must stop or join both children before returning. The deadline bounds useful work. Cleanup may take longer. Cancellation cannot retract messages already admitted.

These callbacks cross a process boundary through a dedicated scoped operation. The compiler checks captures. Immutable Sendable data and explicitly delegable local actor clients are allowed here. Secret values, unrestricted closures and nondelegable handles are rejected. The runtime passes the specific captured clients to the supervised children. No plugin receives a closure.

### Declarative supervision

This alternative startup example belongs in dashboard.live. It assumes a sensor per supervisor instance.

```rust
pub supervisor SensorTree {
    strategy: OneForOne
    max_restarts: 5
    within: 10s

    child latest: Latest<Reading<Int>> = Latest()
}
```

The declaration describes a tree. Importing the module starts nothing. At startup the owner uses a supervisor capability and a bounded policy. The following fragment assumes a fallible function with StartError.

```rust
let tree = supervisor.start(SensorTree(), policy)?
let live: Service<Latest<Reading<Int>>> = tree.service.latest
```

A named child can expose an optional Service handle scoped to this tree and child. An authorized holder can resolve the current instance for a new request. A direct instance handle never changes its target. During restart, resolution can fail with Unavailable. A service call resolves once, never retries after dispatch and never silently switches instances in a sequence of calls. Resolve once and retain the instance for ordered send then ask. Closing the tree invalidates its service handles. Grant checks still apply to every operation. The runtime must reject policies exceeding the owner's restart or resource budgets.

For interface calls, `item |> Sequenced.sequence_of()` and `Sequenced.sequence_of(item)` are equivalent. Method syntax never searches imported interfaces.
