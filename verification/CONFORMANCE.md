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
