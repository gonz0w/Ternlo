# Reading lexer input as bytes

The [capability audit](M21-AUDIT.md) found two missing conveniences.
For the first lexer port, existing Ternlo byte patterns plus the trusted
host's original source are sufficient. The [Ternlo probe](test/self_hosting/bytes.ternlo)
and [tests](test/lexer_bytes_test.exs) demonstrate the boundary. They do
not replace the production lexer or add a public text API.

## Decode only what the lexer needs

Keep the host's 1 MiB limit before the first step. Pass the bounded source
as `Bytes`. Calling `step` inspects at most four bytes and returns one of
three values.

| Result | Cursor action |
|---|---|
| `End` | Finish at the current offset. |
| `Scalar(code, width, rest)` | Consume one Unicode scalar, add its width to the byte offset and continue on the untouched suffix. |
| `Invalid` | Stop at the offending prefix. Let the lexer choose the diagnostic and its location for the current token. |

For example, the UTF-8 encoding of é followed by FF yields scalar 233,
width 2 and a one-byte remainder. Only the next step reports invalid input.
This lets a lexer reject an earlier unexpected character before inspecting
later malformed bytes. The recursive `walk` function exercises traversal
and reports a byte count or failure offset. Do not use it to prevalidate
a whole file. Comments and strings can have their own error locations.

## Recover the original text

Retain the same immutable binary in the host. Record half-open byte ranges
at scalar boundaries as the cursor advances. For the bytes of A🐦B, the
bird occupies [1, 5). Bounds-check the range, extract its bytes and check
the selected text for valid UTF-8. Reject empty slices inside a multibyte
scalar too. The test helper assumes cursor-derived offsets and does not
certify arbitrary prefixes. There is no normalization or grapheme counting.

## Check the evidence

From `compiler/` run

```sh
mix test --warnings-as-errors test/lexer_bytes_test.exs test/lexer_differential_test.exs test/self_hosting_test.exs test/text_test.exs test/frontend_test.exs test/backend_test.exs
```

The trusted fixture runs in fresh stock OTP processes. Its imports are
limited to arithmetic and module metadata. The tests compare scalar values
with OTP, reconstruct reference token text using cursor widths and check
empty input, ASCII, combining marks, CRLF and one- through four-byte boundaries.
They reject truncated and overlong encodings, bad continuations, surrogates
and values above U+10FFFF. A full 1 MiB of spaces reaches EOF. One additional
invalid byte triggers the host size guard first.

The reference supplies the token spans. Recognizing tokens, preserving
all diagnostic precedence and proving full equivalence remain work for
the lexer port and [differential harness](M21-DIFFERENTIAL.md).
