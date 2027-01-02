# Logical lines in Ternlo

The [Ternlo layout pass](ops/self_hosting/frontend/layout.ternlo) decides
which physical newlines separate statements. It accepts the complete
physical token stream, including comments and EOF. The production compiler
still uses [Elixir layout](lib/ternlo/layout.ex), including when a build
selects the [Ternlo lexer](M21-INTEGRATION.md).

## Where a statement ends

Consider this fragment.

```ternlo
let total = first +
    second
// Carry this value forward.
let next = total
```

The plus continues the first statement. The comment disappears. The break
between statements retains the newline immediately after `second`, including
its original spelling and byte range. Leading and trailing breaks disappear,
and EOF keeps its location.

Call `frontend.layout.logical` with a list of `Token` records. Each record
contains the kind as a string, original text, start and exclusive stop in
bytes, starting line and scalar column. The pass preserves the records it
keeps. It holds the first pending break until it sees the next significant
token and can inspect both sides.

Only the innermost delimiter controls line sensitivity. Parentheses and
brackets suppress breaks. A block inside a call restores them until its
closing brace. Like the reference, a closer pops one level if present,
even on a mismatch. Syntax diagnostics belong to the parser.

## Reproduce the comparison

From `compiler/` run

```sh
mix test --warnings-as-errors test/ternlo_layout_test.exs test/lexer_differential_test.exs test/frontend_test.exs
```

The [fixture manifest](ops/self_hosting/layout.sha256) records an ID and
three SHA-256 hashes per case. They cover source with origin, physical
tokens and logical tokens from the Elixir frontend at
[the accepted M21 revision](https://github.com/gonz0w/Ternlo/commit/d19c5ca402764a1720b7ac03a53e1a3a89bf438e).
The [harness](ops/self_hosting/layout_differential.exs) verifies all three
before comparing a candidate. Review any reference change explicitly.
Tests never rewrite the pins.

The [tests](test/ternlo_layout_test.exs) run the compiled pass in a separate
OTP VM. First they give both layout implementations identical physical
tokens. Then they run the isolated Ternlo scanner, compare its physical
tokens and pass them to Ternlo layout. Both paths compare ordered tokens
field by field. The host only converts records between representations.

The 21 fixtures cover continuation operators on both sides, CRLF, comments,
nested blocks, malformed delimiters, unfinished declarations, Unicode at
a nonzero origin, multiline literals, 128 levels of nesting, 100,000
physical tokens plus EOF, the sensor decoder and scanner source. Negative
controls remove a break, shift its stop and remove EOF. Lexical failures
are checked separately by the [lexer harness](M21-DIFFERENTIAL.md).
