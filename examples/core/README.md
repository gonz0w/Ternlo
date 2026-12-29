# Phase 2 · M8 language core

The [dashboard](src/dashboard.ternlo) folds unordered sensor readings into an immutable map. It selects the highest sequence per sensor through a generic function, checks membership in a set, then reports alerts in a configured vector order. The count includes every distinct sensor. Alerts are limited to west and east, in that order. A tie keeps the earlier value. The M7 service separately enforces conflicting write policy.

## Run on stock OTP

From the compiler directory with Elixir 1.20 and OTP 29 on PATH, run

```sh
mix ternlo.test ../examples/core/src
mix ternlo.build --out _build/core ../examples/core/src
mix ternlo.verify ../examples/core/src _build/core
erl -boot start_clean -noshell -pa _build/core -eval "$(cat ../examples/core/verify.erl)"
```

The [Erlang harness](verify.erl) checks that Elixir and the compiler are absent. It tests empty input, below-threshold data, duplicates and late arrivals. It expects three sensors, west at sequence 8 and 300 tenths, east at sequence 9 and 340 tenths. It also checks decimal multiplication and a tail-recursive sum of 100,000 elements. This is a local computation with no database or network grants.

## Interfaces and generics

The [model](src/model.ternlo) defines a generic record, two public interfaces and their implementations. The [client](src/monitor.ternlo) implements an imported interface for a local event type.

```rust
pub interface Payload<A> {
    pure fn read(self: Self) -> A
}

impl<T> Payload<T> for Reading<T> {
    pure fn read(self: Self) -> T { self.payload }
}

pub pure fn sample<A, R: Payload<A> + Sequenced>(reading: R) -> (Int, A) {
    (Sequenced.sequence_of(reading), Payload.read(reading))
}
```

A named function can quantify multiple parameters. Each call gets fresh type variables. A generic body can use only declared operations. Combine interfaces and compiler-checked Sendable with +. Each required method becomes a hidden BEAM function argument, chosen from the concrete type or forwarded from the caller. First-class references capture those operations. The public manifest lists source parameters and interface requirements separately. Raw BEAM arities may therefore differ.

The type owner supplies one implementation per interface across all parameters of that type. Methods require a Self receiver and full signatures. The checker verifies the method set, substituted signatures and purity. Methods cannot declare their own type variables or defaults. Interface values, casts, inheritance and overlapping specializations are outside this preview. Public opaque records and variants hide constructors and representation from importing Ternlo modules. This is a compiler boundary. Foreign Erlang code can still inspect raw terms.

## Collections and control flow

See [collections.ternlo](src/collections.ternlo) for executable examples. Import the relevant std module for operations.

| Module | Supported operations |
|---|---|
| std.map | get, put, remove, contains, keys, values, size |
| std.set | contains, insert, remove, size, union, intersection, difference, from_list, to_list |
| std.vector | from_list, to_list, length, get |
| std.list | map, filter, fold, traverse, reverse, sum, length, first |
| std.text | byte_length, scalar_count, grapheme_count, split_first_scalar |

The pure call `text.split_first_scalar(s)` takes a String and returns
`Option<(Int, String, String)>`. Empty input returns `None`. Otherwise the
three fields are the scalar number, its exact text and the remaining suffix.
For example, `text.split_first_scalar("🐦é")` returns `Some((128038, "🐦", "é"))`.
A decomposed accent takes two steps. NUL is a scalar with code zero.
The operation preserves the original UTF-8 and performs no normalization.

Each step consumes one to four bytes. The [search example](src/scalars.ternlo)
can stop early. A retained suffix may keep the source binary alive. Validate
foreign input before treating it as a String. A malformed prefix supplied by
foreign code faults with `invalid_utf8`. The unvisited suffix is never scanned.

Map literals require distinct literal keys. Use map.put for a computed key. Keys and set elements can be Int, Byte, String, Bool or tuples of supported keys. Empty collections need enough type context. Map lookup and zero-based vector indexing return Option. Vector storage uses OTP tuples and iteration converts the vector to a list. Sets use maps with a constant value. Map and set enumeration order is unspecified. list.traverse applies a pure fallible callback in order and stops at the first Err.

Loops and comprehensions accept lists and vectors. Loop bodies produce Unit. A break or continue targets the nearest loop in that function. Tuple and record destructuring in let and generators must be irrefutable. Record patterns use named fields and require a final .. to omit fields. Updates such as Reading(..previous, sequence: 2) evaluate operands in source order. Exact lists and final list tails work in match. Inclusive integer ranges are supported at the top level of a match arm. An unguarded fallback is required for Int.

## Numbers

[Numeric tests](src/numbers.ternlo) exercise Int, binary64 Float and base-ten Decimal. Fractional literals such as 1.5 are Float and 1.50d is Decimal. Mixed arithmetic is rejected. Byte accepts 0 through 255 and Byte.parse performs checked conversion. Decimal retains coefficient and scale. Equality compares numeric value, including inside collections. Decimal division requires an explicit scale and either "half_even" or "toward_zero". It returns None for zero divisors, invalid scales or unknown modes. Scale is capped at 4096. Multiplication exceeding the cap faults. Exponent notation and implicit conversions are unsupported. Keep the generated ternlo_decimal.beam alongside modules using its operations.
