# Scanning Ternlo with Ternlo

The new [physical lexer](ops/self_hosting/scanner.ternlo) reads raw source
bytes and returns ordered tokens or the first lexical diagnostic. The
bootstrap still runs the [Elixir reference](lib/ternlo/lexer.ex) by default.
This stage ends before layout inserts logical separators.

## Trace a token

For the input `let x = "é"`, the scanner emits keyword, name, symbol,
string and EOF. Starting at line 1, column 1, the string occupies bytes
[8, 12). Its opening quote is at column 9 and EOF is at column 12.
The multibyte letter occupies two bytes and one scalar column.

Call `lexer.scanner.scan` with `Bytes` and a [Location](M21-SPANS.md).
Each successful row contains a fixed kind string, absolute start and
exclusive stop, starting line and scalar column. The caller retains the
original binary. Subtract the initial byte offset from both ends before
slicing it. The [test adapter](test/ternlo_lexer_test.exs) checks the kind
against a fixed vocabulary, recovers the original spelling and compares
every field, including comment text, physical newlines and EOF.
An error returns a typed problem with a code, message and source range.

## Where decisions happen

- [Words and numbers](ops/self_hosting/words.ternlo) consume the whole
  word before classifying it. A keyword prefix does not make an identifier
  a keyword. A period starts a fraction only before a digit.
- [Literals and comments](ops/self_hosting/literals.ternlo) advance through
  [checked UTF-8](M21-UTF8.md). Interpolation tracks nested braces and
  quoted strings. It defers a malformed-byte error until the expression
  closes. Multiline strings keep nonblank line prefixes for comparison
  with the closing indentation. The scanner never evaluates expressions.
- [The scanner](ops/self_hosting/scanner.ternlo) rejects input larger than
  1 MiB before scanning. It checks EOF before the 100,000-token cap and
  checks the cap before skipping trivia. Delimiter and interpolation
  nesting each have a limit of 128. The token accumulator is reversed once.

## Run the comparison

From `compiler/` with the repository toolchain, run

```sh
mix test --warnings-as-errors test/ternlo_lexer_test.exs test/lexer_differential_test.exs test/frontend_test.exs
```

The bootstrap builds the five trusted Ternlo modules. A separate stock
Erlang VM executes them with fixture bytes as data. The [pinned comparison](M21-DIFFERENTIAL.md)
checks the original corpus without regenerating expected values. Additional
cases cover the scanner's own source, every possible first byte, numeric
suffixes, nonzero origins, nested interpolation and competing errors.

Matching these cases establishes a candidate for bootstrap integration.
It does not establish equivalence for every input or measure performance.
The default compiler, parser and layout path are unchanged.
