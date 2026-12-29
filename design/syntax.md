# Syntax and semantics · draft 0.7

Snippets that show standalone bindings illustrate function bodies or REPL input. Module files contain declarations only.

See [Values and resource lifetimes](values.md) for the locked data model and [Control flow and functions](flow.md) for the locked control flow rules.

## Reading a file

```rust
module catalog

import std.list
import app.{Product, ProductId}

pub fn active_ids(products: List<Product>) -> List<ProductId> {
    products
        |> list.filter(p => p.active)
        |> list.map(.id)
}
```

One module per file. Imports name modules or explicit members. No wildcard imports, import-time execution or implicit global services. Declarations are private unless marked pub. Public signatures and recursive functions spell out parameter and return types. Local functions and bindings may omit inferable types. Ambiguity is an error. No fallback to dynamic typing.

Use snake_case for functions, fields, modules and bindings. Types and variant constructors use PascalCase. The initial identifier alphabet is ASCII. Strings and comments support Unicode. Use // for comments and /// for documentation.

## Expressions

- A block evaluates to its last expression. An empty block evaluates to Unit, written (). Earlier expressions must have type Unit. Bindings introduce names without producing a value. A block ending in a binding produces Unit.
- A newline ends a complete expression. An open parenthesis or bracket, a trailing operator, or a following line beginning with |> or . continues it. Braces contain blocks or comma-separated declarations. Commas separate arguments, fields and match arms. Trailing commas are allowed. No semicolons. Indentation is cosmetic.
- Always use parentheses for calls and braces for blocks. An if expression requires Bool and both branches must agree in type. Omitting else is allowed only for a Unit body.
- Use let for immutable bindings. No reassignment, shadowing of visible local names, implicit returns from a nested block or early return keyword in this draft. A single _ pattern deliberately ignores ordinary data. Ignoring a Result, including via let _, is an error. Explicitly handling both branches is allowed.
- Calls evaluate left to right. Required arguments are positional. Record construction uses named fields. [Function defaults](flow.md) use named overrides for trailing defaults. No function overloading.
- A pipeline evaluates the left side once, then inserts it as the first argument of the call on the right. The right side must be a call. There are no placeholders. A pipeline never unwraps an error implicitly.
- Dot syntax selects a field, qualifies a name or calls an operation declared by the receiver's type. No global extension lookup. Generic parameters use angle brackets in type positions. Infer call-site type arguments from arguments and expected result.
- Precedence from tight to loose is postfix calls, field selection and ?, then unary - and !, then *, / and %, then + and -, comparisons, &&, ||, and finally |>. Binary operators associate left except comparisons, which cannot chain. Boolean operators short-circuit. Parentheses group expressions. ! in a return type is separate from boolean negation.

```rust
fn discounted(price, percent) {
    price * (100 - percent) / 100
}

let cents = 1200 |> discounted(25)
let label = if cents < 1000 { "sale" } else { "regular" }
```

In this draft, Int literals infer Int, arithmetic on Int stays Int and division truncates toward zero. Division by zero faults. Use a checked division API for fallible input. No implicit mixing of numeric types. Int is arbitrary precision subject to runtime resources. Decimal and money semantics are separate library design work.

## Lambdas and purity

Use `p => p.id`, `(x, y) => x + y` or `() => 42`. The body is an expression or a block. In a callback position with a known single input type, `.id` means `p => p.id` only when id is an accessible field. Methods, chains, unknown receiver types and multiple parameters require an explicit lambda. A newline before a leading dot continues the previous expression except where a new argument is expected.

```rust
pub pure fn twice<T>(value: T, apply: pure fn(T) -> T) -> T {
    apply(apply(value))
}

let answer = twice(40, n => n + 1)
```

A pure body may call only checked pure operations. A lambda passed to a pure callback slot is checked under that rule. A pure callback can fill an ordinary callback slot. The reverse requires a purity guarantee. Named functions without a pure declaration expose no such guarantee. A pure body cannot read the clock, generate randomness, log, send messages, spawn work, invoke privileged operations or call unchecked foreign code. Returning a typed error is compatible with purity. Purity does not imply termination, absence of faults or permission to disclose data.

## Data

```rust
pub type User {
    id: Int,
    name: String,
    active: Bool,
}

let cam = User(id: 7, name: "Cam", active: true)
let archived = User(..cam, active: false)

pub type Lookup<T> {
    Found(T),
    Missing,
    Unavailable(String),
}

fn describe(result: Lookup<User>) -> String {
    match result {
        Found(user) if user.active => "Hello, {user.name}",
        Found(_) => "Inactive",
        Missing => "Unknown",
        Unavailable(reason) => reason,
    }
}
```

Records have lowercase named fields. Variants have uppercase constructors with optional positional payloads. A declaration cannot mix them. Types are nominal. Record updates require the same type, list the base first and reject duplicate or unknown fields. Public records expose their fields. Opaque types expose only the operations their module exports. Capability handles are sealed by the runtime.

Patterns bind fresh names. Repeating a binding in one pattern is illegal. Matching tries arms in order. Guards do not count toward exhaustiveness. Unreachable arms are errors. Closed variants require explicit coverage of each constructor, including when matched inside another pattern. Use _ inside a payload or for the remainder of an open domain such as Int. There is no nil. Option<T> has Some(T) and None.

String is valid UTF-8. Bytes is arbitrary binary data. Interpolation accepts printable values only and uses doubled braces for literal braces. A record containing a secret cannot derive printable output. Ordinary interpolation provides no HTML, SQL or shell escaping.

## Constrained types

```rust
pub type Port = Int where value in 1..=65535
pub type Summary = String where length in 1..=240

let port: Port = 443
let candidate = Port.parse(number)
```

The first draft supports inclusive integer intervals and string length intervals measured in Unicode scalar values. A contextual literal is checked at compile time. Other values require checked construction via parse, returning Option<T>. Only the defining check can construct the refined value. Explicit .value() retrieves the base value. Transforming the base value loses the refinement. Decoders recheck it. Byte limits on incoming data apply before decoding.

## Expected errors

```rust
pub type ConfigError {
    BadPort,
}

pub fn read_port(number: Int) -> Port ! ConfigError {
    Port.parse(number).ok_or(BadPort)?
}
```

T ! E in a function return position abbreviates Result<T, E>. The body supplies T and the compiler wraps success once. The postfix ? unwraps Ok or exits the nearest fallible function with the same error type. It does not cross a closure boundary. Use .map_error(Constructor)? to change error types. Use .ok_or(error)? for an Option. No optional chaining, exception conversion or implicit coercion.

An ordinary function returning Result<T, E> explicitly constructs Ok or Err and does not use ?. At a call site both spellings produce exactly the same value. Match Ok(value) and Err(reason) to recover locally. Unexpected faults terminate the process unless a trusted runtime boundary handles them.

## Actors

```rust
pub actor Counter {
    state count: Int = 0

    on Add(amount: Int) {
        next(count + amount)
    }

    ask Read() -> Int {
        reply(count, count)
    }
}

pub fn sample(counter: Counter, deadline: Deadline) -> Int ! CallError {
    counter.send(Add(5)).map_error(CallError.Admission)?
    counter.ask(Read(), deadline)?
}
```

An actor declaration defines a typed handle and its protocol. Only a supervisor with spawn authority can create an instance. State belongs to one process. Each handler computes the next immutable state. next takes that state, reply takes the response then the next state. The runtime commits the transition after the handler succeeds. External side effects are never rolled back.

send returns Unit ! SendError for admission to a bounded runtime queue. CallError.Admission wraps a SendError. ask requires a deadline and returns a typed transport error on timeout, overload or process loss. Admission does not guarantee processing. The same sender's admitted messages to the same live instance are ordered. A restart invalidates old instance handles. Raw BEAM mailboxes do not enforce these rules. The runtime needs its own admission layer.
