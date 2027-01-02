# Compare a lexer with the Elixir reference

Run the [differential tests](test/lexer_differential_test.exs) from
`compiler/` with the repository toolchain (Elixir 1.20.4 and OTP 29).

```sh
mix test --warnings-as-errors test/lexer_differential_test.exs
```

The ordinary test suite includes this check. It compares **physical
tokens before layout**. The current control runs the Elixir scanner
against its pinned results and a second Elixir scan. It establishes a
baseline and checks the comparator. It cannot demonstrate parity with
a future Ternlo lexer yet. No timing threshold applies.

## Use the harness

The [test helper](test/self_hosting/lexer_differential.exs) exposes
`Ternlo.LexerDifferential.verify!/1`. Pass a trusted two-argument scanner
function in a test. Keep the reference control when adding a candidate.
The current control passes `&Ternlo.Lexer.scan/2`.

1. The function receives the original bytes (possibly invalid UTF-8)
   and an immutable map with `start`, `stop`, `line` and `column`.
   Read corpus files as data only. Never evaluate, compile, load or
   run the corpus. The callback is trusted test code with no sandbox.
2. Return `{:ok, tokens}` or `{:error, diagnostics}` with the same
   [record shapes](lib/ternlo/source.ex) as the reference. Preserve
   order, comments, documentation, physical newlines and EOF. Keep
   token kind and exact text or diagnostic code and message. Preserve
   zero-based half-open byte offsets and one-based scalar columns and
   lines. Never intern arbitrary source text as atoms in an adapter.
3. Expect `:ok` only after the full corpus passes. A mismatch raises
   at the first difference. For example, `empty token[0].column mismatch`
   identifies a shifted EOF location. Indexes start at zero. The helper
   names fields without logging token text or diagnostic payloads.
   A missing or extra record, different shape, wrong outcome or callback
   failure also fails the comparison. Inspect the named input and both
   results locally. Do not normalize differences away.

## What is pinned

[lexer.sha256](test/self_hosting/lexer.sha256) records ordered case IDs,
SHA-256 of the input tuple `{source_bytes, initial_location}`, then SHA-256
of the complete result from the [Elixir scanner at 42fd4af](https://github.com/gonz0w/Ternlo/blob/42fd4af/compiler/lib/ternlo/lexer.ex).
Both use deterministic Erlang external term encoding with minor version 2.
These are behavior pins for this corpus, not a portable compiler ABI.
Verification checks the inventory and each pair of digests before
comparing the corresponding candidate result directly, record by record.
A matching change on both sides still fails the reference pin.

For an intentional reference or fixture change, review the semantic
difference against that revision before updating the pins. To inspect
the proposed rows without changing the tracked file, run

```sh
MIX_ENV=test mix run -r test/self_hosting/lexer_differential.exs -e 'IO.write(Ternlo.LexerDifferential.manifest())'
```

Review changed IDs, bytes, origins and outcomes together. Include the
reason and new reference identity in the PR. Never regenerate pins in CI.

## Reference observations

The initial 26 cases produced 13 token streams and 13 errors. Counts
below include EOF. These are lexer observations only.

| Cases | Reference result |
|---|---|
| [Decoder](../examples/sensors/src/wire.ternlo), [collections](../examples/core/src/collections.ternlo), [audit](test/self_hosting/capabilities.ternlo) | 129, 931 and 541 tokens |
| Empty input, comments, CRLF, combining marks, emoji, operators, numbers, raw, interpolated and multiline strings | Preserve physical spelling and position, including EOF on empty input |
| Truncated scalar, malformed comment, string or interpolation | P0002. A preceding illegal dollar sign wins with P0003 before a later bad byte. |
| Bad numeric separator, bad escape, unterminated raw string | P0004 for the number and P0006 for both strings |
| 1,048,576 spaces and one more | EOF only at the limit, P0001 at byte zero above it |
| 100,000 plus signs | 100,001 tokens with immediate EOF. Another plus or even a trailing space gives P0001 at byte 100,000. |
| 128 nested pairs and 129 opening parentheses | 257 tokens at the limit, P0001 at byte 128 beyond it |
| Start at byte 40, line 7, column 5 | Quoted é followed by CRLF and a name succeeds. A dollar sign directly after the quoted é gives P0003 at byte 44. |

The negative controls change every token and diagnostic field, reorder
tokens, truncate or extend results, and change outcome and pin identity.
They pass only when the harness rejects the mutation. See the
[capability audit](M21-AUDIT.md) for the remaining migration limits.
