# Token streams at the lexer limit

Existing Ternlo records, recursive variants, lists and `Result` support
a stream of 100,000 physical tokens plus EOF on stock OTP. The
[probe](test/self_hosting/stream.ternlo) uses the current compiler.
There is no new collection API or change to the production lexer.

## How the probe works

1. Scan a small alphabet of valid text. A plus or comma emits a symbol,
   LF emits a newline, and spaces and tabs advance the cursor. The probe
   uses a dollar sign to exercise an unexpected character.
2. Wrap the previous stream in `Push(token, previous)` for each token.
   Each typed record retains kind, spelling, half-open byte offsets,
   line and column. No step appends to the end of a growing list.
3. At EOF, push the final token. Recursively walk from newest to oldest,
   prepending each row to a list. This restores source order in one pass.
   A failure returns the diagnostic through `Result` without publishing
   any partial stream.

For example, the input `+,` produces a chain with EOF at its head.
The returned list contains plus, comma and EOF in that order.

## What the tests establish

The [comparison](test/lexer_stream_test.exs) runs the trusted compiled
probe in a separate Erlang VM. It compares every returned field against
the [reference](lib/ternlo/lexer.ex), including EOF or the error code,
message and complete location. Only the input text goes to the probe.

| Input | Expected result |
|---|---|
| Empty or whitespace only | EOF at the final cursor |
| Mixed punctuation, spaces, tabs and LF | Six physical tokens and EOF |
| 25,000 repetitions of plus, comma, LF, plus | 100,000 physical tokens and EOF |
| Same stream followed by another plus, a space or a dollar sign | P0001 at byte 100,000 |
| Dollar sign after 99,999 tokens | P0003 at byte 99,999 |

Check for EOF before enforcing the token cap. At the cap, any remaining
input triggers the limit before skipping whitespace or reporting an
unexpected character.

From `compiler/` run

```sh
mix test --warnings-as-errors test/lexer_stream_test.exs
```

The probe exercises collection behavior on ASCII fixtures. It leaves
[raw UTF-8 handling](M21-UTF8.md), full token recognition and the
[differential comparison](M21-DIFFERENTIAL.md) separate. This check
establishes correctness for these cases without measuring memory or speed.
