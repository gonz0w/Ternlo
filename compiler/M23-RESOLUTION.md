# Resolve declarations in Ternlo

The [bootstrap resolver](ops/self_hosting/semantic/resolution.ternlo) is
the first stage of the semantic checker port. From `compiler/`, run

```sh
mix test --warnings-as-errors test/ternlo_resolution_test.exs
```

The command compiles the resolver with the Elixir bootstrap and runs it
in a fresh OTP VM. Only the first-party resolver is loaded as test code.
The projects it analyzes are data. Normal builds still use the Elixir
checker with either frontend.

## What gets compared

The [adapter](ops/self_hosting/resolution_differential.exs) checks that
both parsers supply identical syntax facts. It supplies file order,
sorted module roots, bundled source files, built-in type arities,
reserved names and the standard operation catalog. Type trees travel in
preorder with arities. Reference sites and spans come from the parser.
No reference checker output goes into the Ternlo run.

The resolver visits dependencies before callers. It builds alias and
member scopes, binds references and constructors, registers declarations,
checks signature visibility and orders function and constant bodies.
For example, importing `lib.api.{Box}` and writing `Box<Int>` must
identify the same type as `api.Box<Int>` through `import lib.api as api`.
A hidden member fails at the import or qualified use that names it.

The Elixir side checks the project and reads its public interfaces. It
reconstructs declaration tables before inference so inferred private
types cannot mask a missing annotation. The comparison includes

- file order, imported keys, resolved uses and body dependency order
- local and exported declaration names, kinds, type variables, nested
  signature types, purity flags, field order and variant payload widths
- refinement bases, measures and inclusive bounds
- parameter labels and source spans of frozen default values
- the first rejection's file, code, message and half-open byte span

The [fixtures](test/ternlo_resolution_test.exs) include the compiler's
Ternlo sources, core, alerts and sensor examples, transitive dependencies,
cycles, hidden exports, alias collisions and multiple simultaneous errors.

## Boundary

This stage compares source declarations. Generated interface witnesses,
inference, pattern checking, effect and Result rules, actor expansion
and expression-local binding checks remain with the Elixir checker.
The adapter uses an empty SQL catalog. A successful resolver result alone
cannot authorize compilation. Matching the corpus provides evidence
about these cases and does not prove equivalence.
