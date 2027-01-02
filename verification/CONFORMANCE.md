# Reproduce the bounded comparisons

Use a clean, trusted checkout with the compiler toolchain and pinned Lean on PATH.
The [grammar](conformance.exs) starts from seed 204 with OTP's exsss generator.
It produces 12 pairs of integer expressions at depths up to four. Each invalid
partner replaces the first digit with true. The two retained regression terms
also run independently of the seed. Only accepted integer expressions enter
the executable fixture. The comparison checks malformed types without emitting
or running their modules.

For the expression, independently derive the physical tokens, half-open byte
spans and expected call tree from the grammar. Compare complete token streams
and syntax trees between frontend paths. Check the first E1001 span, including
the enclosing block when the whole return expression is invalid. The independent
fold predicts subtraction results and ordered helper arguments. Interpret actual
IR bindings and require the same trace. Compile the valid terms together and
check each returned value on a fresh OTP VM. The retained order witness also
appears in [Lean](LoweringExamples.lean). The generated grammar omits comments,
Unicode, other types, other diagnostics and external effects.

Run the fixed corpus and unit checks from the repository root.

```sh
python3 -B verification/test_solvers.py
elixir verification/test_conformance.exs
(cd compiler && mix run --no-start -r ../verification/compare_generated.exs -e 'CompareGenerated.check()')
```

## Mutation controls

Run each command from compiler in a separate disposable process. The scripts
replace exactly one implementation site in memory and stop if that site drifts.
They never write a replacement module into the checkout. The checker mutation
admits a Bool in place of an Int. The lowering mutation reverses materialized
arguments while retaining their positions at the call site.

```sh
mix run --no-start ../verification/mutations.exs checker
mix run --no-start ../verification/mutations.exs lowering
```

The reducer tries subtrees and recursively replaces positive digits by zero.
It accepts only reductions preserving the failing predicate. This gives a
local minimum under those operations. Run the normal comparison again in a
fresh process to replay the retained cases against unmodified code. For a new
disagreement record the seed, term, phase and actual observation. Preserve
the reduced term in the fixed corpus before changing the compiler.

StreamData would provide generator composition and integrated shrinking, at
the cost of a new test dependency. For this closed grammar, the explicit tree
reducer can keep the same diagnostic or ordering failure throughout reduction.
Revisit that choice when the grammar needs binding-aware generators.

## Independent arithmetic checks

[The optional driver](solvers.py) sends identical SMT-LIB queries to both
solvers, one process per query with a five-second timeout. It uses quantifier-free
linear integer arithmetic over mathematical integers. All inputs are bounded.
There is no machine overflow, wrapping or integer division. Each strict query
asks for a violation and must return unsat. The relaxed query must return sat
with the exact witness below. A timeout, unknown, diagnostic, unexpected model
or disagreement leaves the result unresolved. No solver result discharges a
Lean obligation.

| Scope | Removed condition | Expected witness and replay |
| --- | --- | --- |
| Three Option Bool tags numbered 0 to 2 | Arm for Some(true) | 2 is missing in [sparse](SafetyExamples.lean) and [the coverage comparison](check_cases.exs) rejects the match with E2041 |
| Zero or one outstanding job before a second argument propagates | Empty pending stack | 1 job is abandoned in [the early exit](TransfersExamples.lean) and [the tuple case](../compiler/test/result_transfer_test.exs) fails with E3001 |
| Checkpoint 3, one supplied version in 4 through 5, trusted head 5 | Next version must be 4 | 5 skips a row in [replay](ActorsExamples.lean) and [both recovery paths](../compiler/test/schedules/checkpoints.erl) reject the gap |

Run the Lean and compiler replays with the [normal checks](README.md#run-locally)
and the two focused test files from compiler. These cases cover one fault per
encoding. They cannot establish general pattern coverage, arbitrary stack safety
or replay equivalence.

## Trial results and decision

On Apple silicon at bootstrap revision `4d0b9ab`, seed 204 covered 12 generated
pairs plus one retained pair. Both lexer paths shared the parser and checker.
The comparison also ran on a separate export of the [#250 frontend
candidate](https://github.com/gonz0w/Ternlo/commit/2792fd9bb1932977735f61e1a522e5306ef1c165).
After #250 merged at `22f8647`, the default comparison selects the complete
frontend. Missing support fails the command. To isolate scanner differences
while sharing the bootstrap parser, run the following from compiler.

```sh
mix run --no-start -r ../verification/compare_generated.exs -e 'CompareGenerated.check(:with_lexer)'
```

Each comparison requires identical valid artifacts including IR, BEAM and
manifest before executing the shared artifact. The full frontend still shares
the bootstrap checker and backend. The IR trace records helper calls, while the
OTP check compares returned values. No successive compiler claim follows.

Both isolated mutations were detected. The checker failure reduced to returning
`true` from an Int function. The lowering failure reduced to
`delta(delta(0, 0), delta(0, 1))`. Reversing the temporary bindings preserves
the result 1 but changes the first call from (0, 0) to (0, 1). Neither mutation
survived. This does not measure coverage of unrelated checker or lowering rules.
Keep the dependency-free grammar and these two local controls. The approved
bounds are 64 generated cases and four isolated mutations per run.

For the optional solver replay, verify the official Apple silicon archives
against these SHA-256 digests before extracting into a temporary directory.

| Archive | SHA-256 |
| --- | --- |
| [Z3 5.5.0](https://github.com/Z3Prover/z3/releases/download/z3-5.5.0/z3-5.5.0-arm64-osx-13.3.zip) | `ee0afc8a316653cf3b81a6aeb715d69fe910b761465d2e9f0d8d42de2e6bc44b` |
| [cvc5 1.5.0](https://github.com/cvc5/cvc5/releases/download/cvc5-1.5.0/cvc5-macOS-arm64-static.zip) | `6958a0816f2dffda05ba1fa576e4614fceeaf58651132c5e5100860f304694de` |

```sh
python3 -B verification/solvers.py /path/to/z3 /path/to/cvc5
(cd compiler && mix test test/result_transfer_test.exs:76 test/persistent_test.exs:72 --warnings-as-errors)
```

Both tools returned unsat for all three strict queries and sat with the three
listed witnesses after removing the guards. Six subprocesses took 0.047 s
for Z3 and 0.031 s for cvc5 on one local run, excluding version checks.
The two archives and selected extracted files occupied 176 MiB. The initial
cvc5 banner check stopped before any query. The runner now accepts the official
version line and rejects other versions.

Keep both as optional local cross-checks. Do not add a solver to the trusted
base or required CI. These small finite domains already have direct Lean and
compiler replays, and both solvers share one encoding, so agreement cannot
expose a shared specification mistake. Reconsider automation if larger bounds
yield useful new counterexamples. No solver is downloaded by the test suite.
