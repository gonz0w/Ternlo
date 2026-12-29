# Phase 0.7 · Control flow, functions and compilation

The [22 decisions](README.md) are locked. Exact APIs and detailed policies remain illustrative. The example is a sensor dashboard that selects readings for an alert digest. Selection is pure. Sending the digest requires an explicit client. Examples use illustrative library APIs.

```rust
module dashboard.alerts

import dashboard.delivery.{Sink, SendError}

const DEFAULT_LIMIT: Int = 30

@derive(Equal)
pub type Reading {
    sensor: String,
    degrees: Int,
}

pub pure fn alerts(
    readings: List<Reading>,
    limit: Int = DEFAULT_LIMIT,
) -> List<String> {
    [for r in readings if r.degrees >= limit => "{r.sensor}: {r.degrees} C"]
}

pub fn deliver(sink: Sink, readings: List<Reading>) -> Unit ! SendError {
    for line in alerts(readings) {
        sink.send(line)?
    }
}
```

For north at 29, west at 30 and east at 34, the default digest contains west and east in that order. Calling `alerts(readings, limit: 34)` yields only east. If east fails to send, west may already have received its alert. A retry needs an explicit duplicate-handling policy. The sink here is an application client whose send operation returns Unit ! SendError.

## 1. Control flow

Use if for a Boolean choice, match for data and ? for expected errors. An else if is another if in the else branch. No implicit truthiness, fallthrough, ternary operator or general early return in the first version.

```rust
pub pure fn label(value: Int) -> String {
    if value < 0 {
        "freezing"
    } else if value >= DEFAULT_LIMIT {
        "hot"
    } else {
        "normal"
    }
}
```

Both branches must produce the same type. A branch that exits via break or continue has no value to unify. An if without else is valid only in a Unit context. Use match on Option for absence and explicit recovery. A function that accumulates nested branches is a good candidate for a small named helper. Revisit early return if real examples remain deeply nested.

## 2. Loops

Use sequential for blocks for effects, fold for accumulation and a tail-recursive helper when each step determines the next input.

```rust
pub fn send_until_blank(sink: Sink, lines: List<String>) -> Unit ! SendError {
    for line in lines {
        if line == "" { break }
        if line == "skip" { continue }
        sink.send(line)?
    }
}

pub pure fn total(values: List<Int>) -> Int {
    list.fold(values, 0, (sum, value) => sum + value)
}
```

Assume import std.list for total. The iterable expression runs once. Begin with lists and vectors in index order. An empty collection produces (). Each iteration binds fresh immutable names. Patterns must be irrefutable. A normally completed body must produce Unit. No implicit concurrency. Do not silently flatten a stream that can fail while producing its next element.

break and continue target the nearest enclosing for in the same function. Neither crosses a lambda, task or actor handler boundary. Exit from a using block first releases its leases. Release failure interrupts break or continue and follows the enclosing error policy. Propagating ? exits the enclosing fallible function. Previously completed effects remain.

```rust
pure fn sum_down(n: Int, acc: Int) -> Int {
    if n <= 0 { acc } else { sum_down(n - 1, acc + n) }
}
```

Guarantee stack-safe direct self calls in tail position. Calls with pending cleanup, error conversion or other work after the return are outside this guarantee. Defer while, C-style loops, labels and value-producing break. A future loop expression with explicit immutable state deserves comparison if recursive code proves difficult to read.

## 3. Comprehensions

```rust
let names = [for r in readings => r.sensor]
let hot = [for r in readings if r.degrees >= 30 => r.sensor]
```

Use a single source, optional pure Bool filter and pure projection. The resulting list preserves order and duplicates. Evaluate the source once, then test each element before projecting it. Empty input yields []. No break, continue, implicit skipping of failed patterns or ? in the filter or projection. A comprehension producing List<Result<T, E>> needs tracked consumption. The [first compiler proposal](types.md) rejects this until it can prove handling.

Use a for block for delivery, list.fold for a reduction and ordinary collection operations for map or set construction. Defer nested generators, parallel comprehensions and map comprehensions with implicit duplicate handling.

## 4. Functions

Functions are first-class values. Keep one named signature per module and name, typed public and recursive signatures, inferred private helpers, arrow lambdas and a final expression. No implicit partial application or argument-count overloading.

```rust
pub pure fn at_least(limit: Int) -> pure fn(Reading) -> Bool {
    r => r.degrees >= limit
}

let is_hot = at_least(30)
let selected = list.filter(readings, is_hot)
```

Closures capture immutable bindings. Capturing a capability delegates authority when the closure is passed on. A closure capturing a borrowed lease cannot escape. A pure callback slot requires checked purity. A lambda returning a Result value can forward a call directly. The short lambda syntax has no implicit error boundary for ?. Use a named fallible helper for propagation within a callback.

## 5. Default arguments

```rust
let standard = alerts(readings)
let stricter = alerts(readings, limit: 35)
let same = readings |> alerts(limit: 35)
```

Require positional arguments first, then trailing parameters with defaults overridden by name only. Evaluate supplied arguments left to right in written order. Reject duplicate or unknown names, a positional override such as alerts(readings, 35), and required parameters after a default. A default must be a type-checked constant independent of parameters, clocks, secrets and capabilities. An omitted parameter never triggers a runtime lookup. Optional presence in data still uses Option.

Defaults belong to directly named functions. A function value has the full positional signature, so `let f = alerts` requires `f(readings, 35)`. Use `xs => alerts(xs)` to retain the default. Interface requirements, callbacks and actor messages have no defaults initially. Public parameter labels and default values are API commitments. The compiler must track default changes when rebuilding callers.

## 6. Extension methods

Keep reusable operations as module functions whose first argument is the receiver. The pipeline already supplies the call syntax.

```rust
import dashboard.alerts as digest

let lines = readings |> digest.alerts(limit: 35)
```

This client fragment imports a module alias and shows a call inside a function. A module cannot add a dot method to another module's type. Importing a helper cannot redirect an existing method or gain access to private fields. Dot operations declared by the type and explicit interface calls remain available. Revisit opt-in extension imports only if pipeline examples prove cumbersome.

## 7. Metadata

```rust
/// Return a digest for the default threshold.
@deprecated("Use alerts instead")
pub pure fn old_digest(readings: List<Reading>) -> List<String> {
    alerts(readings)
}
```

Attach attributes to the following declaration. Start with a closed list of compiler-known attributes such as @deprecated, @test and @derive. Validate target, argument types and duplicates. A misspelling is a build error. Documentation comments remain ordinary text. Calling a deprecated function produces a diagnostic. A test declaration runs only under the test runner with its granted capabilities. No attribute gets to execute a dependency hook, suppress a security check or grant authority.

## 8. Metaprogramming

Start with compiler-owned derivation. In the example @derive(Equal) requests structural equality for Reading. Equal is the proposed compiler-known constraint for ==. The operator keeps its fixed meaning. No user-supplied operator bodies. Derivation must check each field recursively and reject unsupported types such as Secret or live leases. Opaque types expose equality only when the defining module opts in. Never derive a decoder that can bypass private construction or constrained validation.

Show the requested operation, originating attribute and failing field path in diagnostics. Generated operations obey visibility, purity, resource and type rules. Reject overlap with existing implementations. Provide a way to inspect generated declarations in developer tooling. Defer user macros, syntax-tree rewriting, reflection over private modules and procedural compiler plugins.

## 9. Compile-time execution

Start with constants over a small expression language. This is enough for portable limits, defaults and static checks.

```rust
const KIB: Int = 1024
const MAX_DIGEST_BYTES: Int = 64 * KIB
```

Allow typed literals, references to other constants, immutable data constructors, selected built-in arithmetic, comparisons and if. Check both branches, evaluate only the selected branch. Detect dependency cycles and report their paths. Reject calls to user functions, even pure ones. Purity alone says nothing about how much work a function performs. No arbitrary comptime blocks, source generation, ambient build input or VM execution.

Use a bounded evaluator over checked expressions. Give each build deterministic limits on steps, nesting, integer size, materialized bytes and generated declarations. Check size before constructing a large value. Charge across dependencies and repeated expansion. A budget failure is a diagnostic, never a fallback to runtime behavior. Exclude secret values, external files, environment access, time, random sources, network, foreign calls, process creation and host reflection. Evaluate only the portable subset whose behavior matches the runtime. Start with Int arithmetic, Bool logic and literal text. Defer floating-point folding until equivalence is established.

A constant may refer to another module's public constant through a normal import. Record the dependency for incremental builds. A module still cannot execute a top-level statement. Syntax-only processing of untrusted sources also needs limits on parsing and type checking. These rules supplement the [build trust policy](security.md).

## Follow-up usability checks

- Can an ordinary developer express a state-dependent retry without a while loop? Compare a tail-recursive helper against a dedicated loop with explicit state and a deadline.
- Is it surprising that assigning a function to a variable removes default argument syntax? Compare a named wrapper with an explicit lambda.
- Is closed derivation enough for a real record codec? Walk through an opaque identifier, a constrained port and a secret before offering automatic serialization.
