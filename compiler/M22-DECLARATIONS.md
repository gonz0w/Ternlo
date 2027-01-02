# Parse a complete module in Ternlo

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

Call `frontend.declarations.parse` with the logical stream and a map of
string chunks keyed by the opening token’s byte offset. Here the map
is empty. A successful
`Parsed` value contains the module path and ordered items. Here the import
precedes the public function. Its signature retains the qualified parameter
type, generic parameter, Sendable bound, nested result and error type.
The body is a block containing a call. Its target is a reference to
`fetch` and its single argument is a reference to `key`. The parser does
not resolve either name.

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

## How expressions fit together

The parser reads a primary expression, attaches member access, calls and
propagation, then combines operands by precedence. For example, in
`x + y * z |> emit()` the multiplication belongs to the right side of the
addition. The sum is the pipeline input. Chained comparisons produce
`P1101`. To propagate a pipeline result, write `(x |> emit())?`.

Patterns have their own grammar. In `match xs { [n, ..tail] if ok => n, _ => 0 }`
the guard stops before the arrow. The parser expands literal alternatives
into individual arms with the same span, guard and body. It accepts up to
16 alternatives and rejects a nested alternative in a shared body. Binary
patterns require adjacent angle brackets and an explicit field format.

### Interpolation boundary

The comparison adapter uses the existing Elixir [literal helper](lib/ternlo/text_literal.ex)
to split a quoted token and decode escapes and indentation. Each chunk is
plain text, a physical token stream from the Ternlo scanner, or a lexical
diagnostic. The adapter checks embedded tokens against Elixir at the
original source position. Ternlo applies layout, parses each embedded
expression and checks for trailing input. No reference subtree is supplied
to the parser. The two paths share the literal helper, so this comparison
cannot expose a defect common to that step.

## Run the checks

From `compiler/` run

```sh
mix test --warnings-as-errors test/ternlo_expressions_test.exs test/ternlo_declarations_test.exs test/ternlo_layout_test.exs test/frontend_test.exs
```

The [declaration cases](test/ternlo_declarations_test.exs) and
[expression cases](test/ternlo_expressions_test.exs) compare both scanners
at a nonzero origin and both layout passes before running the compiled
parser in a separate OTP VM. They compare full trees, including defaults,
initializers, attribute arguments, async wrappers and block bodies. They
also check truncated input, invalid patterns, recovery, 128 nested
delimiters, all example modules, the frontend sources and the
[verification probe](../verification/probe.ternlo). A mismatch identifies
the first differing field or list position.

The [Lean checks](../verification/README.md) cover separate models.
Parser evidence is limited to the tested cases. Compiler client selection
and recovery are tracked in [#113](https://github.com/gonz0w/Ternlo/issues/113).
