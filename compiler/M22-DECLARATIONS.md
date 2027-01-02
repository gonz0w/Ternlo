# Parse declarations in Ternlo

The [Ternlo parser](ops/self_hosting/frontend/declarations.ternlo) reads
[logical tokens](M22-LAYOUT.md) from a complete module, including EOF.
The bootstrap compiler still uses the [Elixir parser](lib/ternlo/parser.ex)
with either lexer.

Consider this signature and body.

```ternlo
module demo
import store as db
pub fn load<T: Sendable>(key: db.Key) -> List<T> ! Missing { fetch(key) }
```

Call `frontend.declarations.parse` with the logical stream. A successful
`Parsed` value contains the module path and ordered items. Here the import
precedes the public function. Its signature retains the qualified parameter
type, generic parameter, Sendable bound, nested result and error type.
The body is a `Hole` covering the opening brace through the closing brace.

## What the comparison checks

Each `Branch` holds the node kind, start byte, exclusive stop byte and named
fields. A `Leaf` retains the complete token. `Series` preserves list order.
`Missing` represents an absent field value. Flags, labels and numbers carry
derived data such as visibility, bound names and signed refinement limits.
The [comparison adapter](ops/self_hosting/declaration_differential.exs)
reconstructs Elixir nodes and tokens using existing atoms. It rejects
duplicate fields before comparing maps.

On a declaration error the parser resumes at the next eligible declaration
boundary. `Invalid` carries up to 20 diagnostics in source order. The test
compares code, message, byte range, line and column. Header errors end
parsing immediately.

Expressions in constants, attribute arguments, defaults, initializers and
block bodies retain only their ranges. The parser balances delimiters to
find these boundaries. It preserves the synthetic function type, block and
lambda that Elixir creates for async functions. A successful declaration
parse makes no claim about expression validity. Full expression and pattern
parsing belongs to [#112](https://github.com/gonz0w/Ternlo/issues/112).

## Run the checks

From `compiler/` run

```sh
mix test --warnings-as-errors test/ternlo_declarations_test.exs test/ternlo_layout_test.exs test/frontend_test.exs
```

The [fixtures](test/ternlo_declarations_test.exs) compare both scanners
at a nonzero origin, check that both layout passes produce identical inputs
and run the compiled declaration parser in a separate OTP VM. They cover
21 valid modules and 28 malformed inputs, including nested types, incomplete
signatures, malformed imports, actor and supervisor declarations, CRLF,
the parser's own source and the [verification probe](../verification/probe.ternlo).
The probe checks declaration structure here. The [Lean evaluator](../verification/README.md)
covers a separate set of evaluation rules. Neither establishes parser correctness
beyond the tested cases.
