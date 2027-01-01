# Can Ternlo write its own lexer?

**Proceed to differential testing. Keep the Elixir lexer as the reference
and recovery path.** Ternlo can walk valid UTF-8, construct typed data,
traverse a recursive tree and return diagnostic fields on stock OTP.
The first unresolved boundary is turning arbitrary source bytes into
tokens or a recoverable error. A first lexer need not port the parser,
checker, build system or BEAM emitter.

This audit covers the [bootstrap at b35af17](https://github.com/gonz0w/Ternlo/commit/b35af17).
“Supported” identifies an available capability at the stated scope.
“Missing” identifies a specific absent interface. “Uncertain” needs
another test or a design decision. None implies complete pass parity.

## Reproduce the evidence

From `compiler/` with Elixir 1.20.4 and OTP 29, run

```sh
mix test --warnings-as-errors test/self_hosting_test.exs test/text_test.exs test/frontend_test.exs test/backend_test.exs
```

All 28 tests passed in the local check. The [three audit tests](test/self_hosting_test.exs)
compile a [fixed, trusted Ternlo fixture](test/self_hosting/capabilities.ternlo)
and check the reference and type errors. Only a separate stock Erlang VM
runs the generated fixture. The compiler VM checks that the module
remains unloaded. The probes run in the ordinary test suite.
No user corpus is executed and no compiler behavior changes.

| Need | Evidence | Result |
|---|---|---|
| Scalar scanning and ordered accumulation | `offsets` consumes one scalar, adds its UTF-8 width, prepends a pair and calls `list.reverse` at EOF | Empty input gave an empty list. A, é, 🐦, e and a combining acute accent gave scalar values 65, 233, 128038, 101, 769 at byte offsets 0, 1, 3, 7, 8. |
| Raw input | `first_byte` matches a `u8` prefix. A separate negative probe passes Bytes to `text.split_first_scalar`. | Empty gave −1, a truncated lead byte gave 195 and a leading FF gave 255. The checker rejected the Bytes call with E1001. A space followed by C3 gave reference P0002 at byte 1, line 1, column 2. |
| Recursive data | `tree` constructs nested Branch and Leaf variants and pattern matches recursively | The three leaves summed to 7. This exercises a small tree, not a depth bound. |
| Locations and diagnostic records | `problem` advances through a valid prefix and constructs a P0003 record. The reference sees the prefix followed by a dollar sign. | Both gave [7,7) at line 2, column 1 after a comment containing é and CRLF, and [4,4) at line 1, column 4 after a quoted é. The probe supplies the error kind. It does not recognize invalid tokens. |
| OTP handoff | `Ternlo.compile/1` and stock `erl` with the temporary BEAM directory | The compiled module ran all trusted assertions in a fresh process with exit status zero. The [backend tests](test/backend_test.exs) also check deterministic emission. |

## What the first lexer needs

| Status | Current pass and capability | Consequence |
|---|---|---|
| Supported | [Source intake](lib/ternlo/cli.ex) bounds reads. [Lexer](lib/ternlo/lexer.ex) tracks a 1 MiB source limit, a 100,000 token counter and depth 128. Ternlo has Int, Bytes patterns and pure functions. | Leave file access in the trusted host. Preserve the reference order of checks, including EOF before the token counter guard. |
| Supported | [Text operations](lib/ternlo/stdlib.ex) expose `split_first_scalar` and `byte_length`. Lists, tuple patterns and records support a cursor, token accumulation and spans. | Count scalar columns from one and byte ranges from zero. Never normalize input. Keep comments and physical newlines for layout. |
| Missing | No checked scalar step from Bytes to a valid scalar, suffix or typed malformed-input result in the [builtin signatures](lib/ternlo/checker/core.ex). [Lowering](lib/ternlo/forms.ex) faults on a malformed String prefix, as [text tests](test/text_test.exs) demonstrate. | Resolve this boundary before replacing the lexer. Passing unchecked bytes as String loses the reference diagnostic. Test existing byte patterns first. |
| Missing | The public text operations have no arbitrary byte-range slice returning validated String. | Try carrying offsets and retaining the original bytes in the host. Require boundary-safe lexeme extraction before adding any API. A missing convenience operation alone need not block migration. |
| Uncertain | [Quoted and interpolated text](lib/ternlo/text_literal.ex), literal errors and exact diagnostic precedence across invalid bytes, escapes and nesting | Compare complete results on mixed failures. Eager validation of a whole file could report a later bad byte before an earlier illegal token. |
| Uncertain | [Token and diagnostic fields](lib/ternlo/source.ex), nonzero start locations, large streams and retained suffixes | Check original token text, kind, half-open offsets, line, column, error code and message at and beyond limits. Small examples do not establish bounded space or exact parity. |

## Later compiler work

| Pass | Supported building blocks | Missing or uncertain work |
|---|---|---|
| [Layout](lib/ternlo/layout.ex) and [parser](lib/ternlo/parser.ex) | Lists as stacks, variants, recursive functions and exhaustive matching | Uncertain representation for the full heterogeneous syntax tree, precedence, nested layout and recovery. Keep these passes in Elixir during lexer migration. |
| [Project resolution](lib/ternlo/project.ex) and [checking](lib/ternlo/checker.ex) | [Map, set, vector and list examples](../examples/core/src/collections.ternlo), typed Results and pure functions | Uncertain graph scale, substitutions, coverage, effects and pending error checks. Keep names as data. |
| [Typed IR](lib/ternlo/ir.ex) and [forms](lib/ternlo/forms.ex) | Recursive values and tagged expressions can model nodes. The existing backend accepts checked IR. | Uncertain full representation of types, source origins, cleanup and Erlang forms. A small tree does not prove round-trip fidelity. |
| [OTP emission](lib/ternlo/backend.ex) | Existing [isolated worker](priv/compile.escript) accepts compiler-generated forms. Stock OTP runs the fixture. | Missing a Ternlo-native compiler bridge in the standard library. Retain host mediation and limits. No general execution capability is needed for lexing. |
| [Artifacts](lib/ternlo/artifacts.ex), [metadata](lib/ternlo/metadata.ex) and [tooling](lib/ternlo/workspace.ex) | Existing host writes BEAM and canonical metadata and analyzes sources. | Uncertain byte-identical replacement of manifests, package validation and editor diagnostics. Keep publication, paths and authority checks with the host. |

## Bootstrap without a circular dependency

1. Pin the existing Elixir compiler and its stock OTP toolchain. Build a
   reference token and error oracle from source without a generated lexer.
   Verify the comparison detects deliberate changes to tokens, locations
   and errors. Record baseline resources before porting.
2. Use that same unmodified bootstrap to compile the trusted lexer
   implementation, including its own source. Compare it in isolation
   against the reference with corpus files supplied strictly as data.
   Preserve complete results and fail visibly on a mismatch.
3. Consider integration only after matching malformed input, diagnostics,
   locations and resource limits as well as valid files. Require a clean
   recovery build with the generated lexer absent. If equivalence or
   recovery fails, retain the reference and isolate the first divergence.

This is a proposed sequence for owner review. The [M21 milestone](https://github.com/gonz0w/Ternlo/milestone/4)
tracks the remaining decisions. The probes establish feasibility only.
