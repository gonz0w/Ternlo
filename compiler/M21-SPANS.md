# Source locations and lexical diagnostics

The pure Ternlo module [lexer.spans](ops/self_hosting/spans.ternlo) computes
locations from original source text. It is a building block for the lexer
port. The [Elixir lexer](lib/ternlo/lexer.ex) still recognizes tokens and
chooses which diagnostic to report.

## Use the location functions

Start with a `Location` from the caller. The default is byte zero, line one,
column one. Keep the initial location when scanning a fragment inside a file.

- Call `span(at, spelling)` to get a token's start and exclusive stop in bytes,
  with its starting line and column. An empty spelling gives the EOF span.
- Call `advance(at, spelling)` to obtain the next cursor. Include skipped
  whitespace. LF starts a new line at column one. CRLF consumes two bytes
  and starts one new line. Other Unicode scalars each add one column,
  including a tab or combining mark.
- Call `diagnostic(at, reason)` with the saved location of the offending
  token. The typed reason selects a fixed code and message. The returned
  `Problem` preserves both offsets and the starting line and column.

For example, start at byte 40, line 7, column 5. The original spelling
`"é"` occupies bytes [40, 44) and advances three columns. A dollar sign
immediately afterwards produces `input:7:8 P0003 unexpected character`
with the existing renderer. A following CRLF instead moves the cursor
to byte 46, line 8, column 1.

Pass only validated spelling to the text functions, before unescaping,
normalization or indentation changes. For [invalid bytes](M21-UTF8.md),
advance through the valid prefix and report the error at the appropriate
saved location. Never pass a malformed suffix as a String.

## Reproduce the checks

From `compiler/` run

```sh
mix test --warnings-as-errors test/lexer_spans_test.exs test/lexer_differential_test.exs
```

The [tests](test/lexer_spans_test.exs) compile the module and run it on
stock OTP in a separate VM. Fixtures supply spelling boundaries and error
categories independently. The tests compare token and EOF positions and
all six diagnostic fields with the reference, including literal errors,
multiline text, nonzero origins and the three scanner limits. A negative
control shifts only the diagnostic stop by one byte and requires the
[differential harness](M21-DIFFERENTIAL.md) to identify the changed field.

These checks cover location arithmetic and diagnostic construction.
Token recognition, error selection and parser recovery are outside this module.
