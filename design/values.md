# Phase 0.7 · Values and resource lifetimes

The [20 decisions](README.md) are locked. Detailed syntax and library APIs remain illustrative. Start with one configuration file whose entire contents should be a decimal port number.

```rust
module app.config

import std.text
import std.file
import std.file.{ReadDir, RelativePath, FileError}

pub type Port = Int where value in 1..=65535

pub type ConfigError {
    Io(FileError),
    InvalidText,
    InvalidPort,
}

pub pure fn parse_port(bytes: Bytes) -> Port ! ConfigError {
    let raw = text.decode_utf8(bytes).map_error(_ => InvalidText)?
    let digits = text.trim_ascii(raw)
    let number = Int.parse_decimal(digits).ok_or(InvalidPort)?
    Port.parse(number).ok_or(InvalidPort)?
}

pub fn load_port(dir: ReadDir, path: RelativePath) -> Port ! ConfigError {
    using input = file.open_read(dir, path).map_error(Io)? {
        let bytes = input.read_all(64).map_error(Io)?
        parse_port(bytes)?
    }
}
```

Here read_all takes a byte limit and fails if more data exists.

The directory grant limits which files can be opened. A relative path is only a value. The broker enforces actual directory confinement. Trim ASCII whitespace at the edges and accept a nonempty sequence of ASCII decimal digits, including leading zeros. Reject signs, embedded spaces and alternate digit scripts. Empty input fails. A valid result needs no further range check. Cleanup rules appear in section 7.

## 1. Standard data types

| Type | Meaning |
|---|---|
| Bool, Unit | true or false, and the single value () |
| Int | Arbitrary precision signed integer, limited by resources |
| Float | Finite binary64 value for approximate measurements |
| Decimal | Standard library base-ten value for exact decimal quantities |
| Byte | Unsigned integer in 0..=255 with checked conversion |
| String, Bytes | Valid UTF-8 text and arbitrary binary data |
| Scalar | One Unicode scalar value, distinct from a displayed character |
| Option<T>, Result<T, E> | Absence and expected failure |
| (A, B), (A, B, C) | Fixed tuples with pattern destructuring |
| Duration, Instant, Deadline | Elapsed time, monotonic point and cutoff |
| Date, Timestamp | Calendar date and UTC timeline value |
| Secret<T> | Opaque value consumed through approved operations |

Int is the default for 42, Float for 1.5 and Decimal for 1.50d. Decimal retains a base-ten coefficient and scale. Compare numerically, so 1.0d equals 1.00d. Require explicit scale and rounding for division. Currency needs a separate type. Keep fixed-width integers in binary codecs initially. Reject implicit numeric conversions and nonfinite floats at decoding boundaries. Time literals such as 250ms and 10s are durations. Reading a clock requires authority. A monotonic instant is local to its clock domain.

Tuple position conveys meaning only for small groups. Use records when positions could be confused. Pair<A, B> in the task API is a standard two-field record with .first and .second. Decide later whether to replace it with a tuple.

## 2. Collections

```rust
let ports = [443, 8080]
let all_ports = [80, ..ports]
let routes = map { "https": 443, "http": 80 }
let names = set { "http", "https" }
let secure = map.get(routes, "https")
let updated = map.put(routes, "admin", 8443)
let empty: List<Int> = []
```

Assume imports of the corresponding standard modules. The prefixes map and set introduce literals only before a brace. Empty literals need an expected type. The originals remain unchanged.

| Collection | Intended use | Rule |
|---|---|---|
| List<T> | Sequential transformations | Cheap prepend and head/tail. Index and length can be linear. |
| Map<K, V> | Keyed lookup | get returns Option<V>. Reject duplicate literal keys. Dynamic updates use put. |
| Set<T> | Membership and uniqueness | Repeated values collapse. Iteration order unspecified. |
| Vector<T> | Indexed immutable sequences | Library type with checked get. Defer representation until measured. |
| Stream<T> | Incremental processing | Library design deferred. Resource-backed streams must stay in scope. |

Use list.map, list.filter and list.fold with pure callbacks for transformations. Keep fallible traversal separate and stop on the first error. Maps and sets have no portable iteration order. Sort explicitly before producing reproducible output. Start with compiler-approved keys whose equality is stable, including Int, String, Byte and tuples of keys. Exclude Float, secrets, functions and live handles. Collection equality follows the elements. Maps and sets compare by contents irrespective of iteration order.

## 3. Pattern matching

```rust
pub pure fn describe(ports: List<Int>) -> String {
    match ports {
        [] => "none",
        [443, .._] => "HTTPS first",
        [only] => "one port {only}",
        [first, .._] => "several starting with {first}",
    }
}

pub pure fn classify(pair: (Bool, Option<Int>)) -> String {
    match pair {
        (false, _) => "disabled",
        (true, None) => "missing",
        (true, Some(1..=1023)) => "low",
        (true, Some(n)) if n > 65535 => "too high",
        (true, Some(_)) => "other",
    }
}
```

Try arms top to bottom. Use literal, inclusive integer interval, tuple, record, list and variant patterns. A list without a rest pattern has exact length. A rest pattern appears once at the end. Record patterns name fields, as in User(name: n, ..). Require .. to omit fields. Opaque representations stay private. Do map lookup with map.get and match the Option, avoiding confusion between missing keys and stored None.

A binding pattern in let must always match. Use match for fallible destructuring. Repeating a name is illegal. Compare two bound values in a guard. Only pure Bool guards are allowed. Guards never establish coverage. Check coverage across tuples and nested variants. A wildcard may ignore a whole payload, as in (false, _). Once a closed variant is inspected at a position, name all its constructors for that branch. Never hide a newly added case behind a catch-all. Ignoring a Result is still forbidden, including inside a tuple or omitted record field.

## 4. Operators

From tightest to loosest, with binary operators left-associative except nonchainable comparisons.

| Level | Operators | Meaning |
|---|---|---|
| 1 | call, . and ? | Invoke, select, propagate |
| 2 | ! and unary - | Boolean negation and arithmetic negation |
| 3 | * / % | Multiply, divide, remainder |
| 4 | + - | Add, subtract |
| 5 | == != < <= > >= | Compare matching types |
| 6 | && | Short-circuit and |
| 7 | \|\| | Short-circuit or |
| 8 | \|> | Insert as first argument |

Use = for binding and initialization only. No truthiness, chained comparisons, implicit string concatenation or user-defined operators. Reserve .. and ..= for patterns, updates and constraints initially. Lambdas extend through their body expression until an enclosing delimiter. Keep the current rule that ? applies to a completed pipeline only with parentheses.

Integer division truncates toward zero. Remainder has the dividend's sign, so -7 / 3 gives -2 and -7 % 3 gives -1. Zero divisors and nonfinite arithmetic results fault. Supply checked operations such as Int.checked_div(a, b) returning Result<Int, ArithmeticError> for data-dependent input. Decimal division uses a named operation. Equality is structural for comparable data. There is no universal ordering across unrelated types.

## 5. Strings and bytes

```rust
let message = "Listening on {port.value()}"
let literal = "{{port}}"
let lines = "one\ntwo"
let packet = bytes [0, 255, 10]
```

The proposed literal spellings are shown below.

```rust
let path = r"images\{year}\file"
let greeting = """
    Welcome, {name}.
    Your account is ready.
    """
```

Raw strings preserve backslashes and braces literally. A double quote closes the raw string. Multiline strings interpolate, require delimiters on separate lines and strip the closing delimiter’s indentation from each nonblank line. Reject insufficient indentation. Exclude the opening and closing line breaks. The greeting has one internal newline.

Use double quotes, escaped quotes and backslashes, newline and tab escapes, and doubled braces for literal braces. Interpolation permits only checked printable expressions. It performs no escaping for the output destination. Never interpolate secrets. Use text.join for repeated assembly. No integer indexing into a String.

| Text | UTF-8 bytes | Unicode scalars | Grapheme clusters |
|---|---:|---:|---:|
| A | 1 | 1 | 1 |
| é (precomposed) | 2 | 1 | 1 |
| e plus combining acute | 3 | 2 | 1 |
| 🇨🇦 | 8 | 2 | 1 |

Expose text.byte_length, text.scalar_count and text.grapheme_count. Keep the existing length constraint measured in scalars. Use byte limits before decoding and grapheme limits where a UI counts perceived characters. Equality compares exact UTF-8 sequences. The two accented examples differ until explicitly normalized. Decode strictly by default. No silent replacement of malformed bytes.

## 6. Memory model

Values are immutable. Passing a value never gives another caller permission to modify it. The compiler may share storage when unobservable. There is no pointer identity, exposed raw address, manual free, shared mutable reference or lifetime annotation for ordinary data. Garbage collection reclaims unreachable storage on the runtime's schedule. Retaining a closure, queue entry or actor state can retain its captured data.

BEAM generally copies messages between processes, with exceptions for certain binaries and literals. A short slice can retain its backing binary. Offer bytes.copy for deliberate detachment when retaining a small part of a large input. Neither sending nor slicing carries a universal zero-copy guarantee. See [OTP process costs](https://www.erlang.org/doc/system/eff_guide_processes.html) and [binary handling](https://www.erlang.org/doc/system/binaryhandling.html).

Budget bytes as well as message count. Bound reads before allocation and cap decoded structure sizes and numeric digits. Treat Secret as disclosure control. Neither collection nor copying promises erasure. A limit on one process heap cannot serve as a complete worker memory limit.

## 7. Resource management

Use a lexical using block for files, sockets and similar live leases. The grant to open files can outlive the block. The individual file lease cannot. A successful acquisition registers one release operation. Acquisition failure registers none. The block produces its final value only after successful cleanup.

- The body is part of the enclosing function. A propagated error unwinds acquired resources in reverse order. A pure function cannot acquire a privileged resource.
- A lease cannot escape via a return value, record, closure, task or actor message. A helper can borrow a lease only for the call through a checked nonescaping parameter. Ordinary owned bytes read from the lease can escape.
- A resource type declares a release error and its mapping. For file.open_read, the same Io mapping on acquisition also applies to FileError on release. If the body succeeded, release failure becomes the function error. If both fail, preserve the body error and record the secondary failure in redacted runtime diagnostics. This implicit mapping is a design question worth testing against explicit alternatives.
- During a fault, attempt cleanup while unwinding. If an actor is killed, a monitored resource owner must reclaim outstanding leases independently. Bound cleanup time. Abrupt VM or machine loss can prevent cleanup. Never rely on cleanup for durable commit.
- Transactions need an explicit commit operation. Leaving without a successful commit requests rollback where possible. A lost commit response can leave the outcome unknown. Avoid automatic retries.

## Details still open

Review the exact error mapping for release, string length constraint units and collection API names. The cleanup order and primary error policy are settled.
