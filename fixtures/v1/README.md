# Ternlo fixtures · v1

This corpus targets [grammar revision 0.7](../../design/grammar.md). Its revision is independent of the compiler version. Run from compiler/ with `mix test`. The [index](cases.tsv) is tab-separated, one file per row, with no header.

| Column | Contract |
|---|---|
| Path | Relative to this directory |
| Productions | Comma-separated EBNF names |
| Outcome | ok or first diagnostic code |
| Line, column | One-based primary position for a rejection, otherwise dashes |

The harness checks every file is listed once, all listed productions exist, each positive parses, and each rejection has the expected first code and position. Tests also check structural details of the sensor decoder, every truncated prefix of that fixture, operator association, layout, generic closers, limits, recovery and Unicode. Unsupported-feature cases describe M1 behavior only. Promote them to positive fixtures when support lands.

## M0 coverage matrix

Each row pairs an accepted file with examples of rejected syntax. Paths omit the .ternlo suffix. A syntactically valid item need not pass type checking.

| Positive in valid/ | Grammar focus | Near misses in invalid/ |
|---|---|---|
| decoder | Module, public record and variants, pure function, binary match, nested calls, let and propagation | separator, mixed, function, binding, call, width, endian, closing, result |
| binary | Signed fields, sized bytes, rest and empty patterns | length, rest, binary_open |
| generics | Imports, aliases, generic declarations and nested type arguments | import, late_import, generic, range |
| guards | Nested constructors and guard arrow | arrow, guard |
| layout | Metadata, defaults, constants, arithmetic, precedence, conditional, pipelines and lambdas | attr, arg, number, constant, chain, condition, pipe, closure |
| strings, string_feature | UTF-8, interpolation, raw route, byte list and tuple | quote, list, tuple |
| errors | Typed let, grouped propagation and named override | pipe, call, result |
| units | Test attribute, constructor with Unit payload | unit |
| newlines | Contextual name, nested block and member continuation | block, postfix, semicolon |

The empty actor in unsupported is rejected because actors require state and handlers. The [monitor](../../examples/monitor/src/cache.ternlo) exercises complete actor and supervisor declarations. [Later preview pairs](preview.md) describe the M2 semantic checks and later milestones. The semantic/ files are indexed here by syntax outcome only.

## Diagnostic catalog

| Code | Meaning |
|---|---|
| P0001 | Source, token or nesting limit |
| P0002 | Invalid UTF-8 |
| P0003 | Unexpected character |
| P0004 | Invalid decimal integer spelling |
| P0005 | Unsupported string feature |
| P0006 | Invalid escape or unterminated string |
| P1001 | Expected delimiter, separator or declaration |
| P1002 | Expected token category |
| P1003 | Expected expression |
| P1004 | Expected pattern |
| P1005 | Unsupported declaration or expression |
| P1101 | Chained comparison |
| P1102 | Propagation on ungrouped pipeline |
| P1201 | Binary delimiter or field |
| P1202 | Invalid integer field format |
| P1203 | Invalid rest pattern |
| P1204 | Invalid byte length syntax |
