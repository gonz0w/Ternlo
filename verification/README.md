# Check the reference evaluator

The [Lean core](Core.lean) evaluates integer literals, lexical variables, addition, truncating division, local bindings and a positive-integer conditional. It evaluates operands left to right, remembers the environment in each continuation and records each literal and variable read. An unbound variable or zero divisor ends evaluation. Exhausting the step budget returns no observation, even if a longer run would succeed.

Two [required statements](Contract.lean) connect a bounded run to the finite closure of the machine’s small steps. `Ternlo.sound` gives a path to the reported outcome and trace for any completed run. `Ternlo.complete` gives sufficient fuel for every such path. Both definitions use the same transition function. This establishes agreement about iteration and stopping, leaving the transition rules themselves subject to review. Neither result proves termination or compiler correctness. The [verification contract](../docs/verification.md) identifies the broader obligations.

## Compare the frontend paths

The [probe](probe.ternlo) is handwritten and paired with [Lean expressions](Examples.lean). The comparison builds it with both #109 lexer options. Its line breaks and nested blocks exercise layout (#110), its module and signatures exercise declarations (#111), and its bindings, expressions and branches exercise bodies (#112). The build client consumes the result (#113). Both options currently share the rest of the bootstrap frontend. Repeat the comparison as each stage moves to Ternlo.

| Call | Required observation | Reason |
| --- | --- | --- |
| `result(3)` | 25 | The bound denominator is four. |
| `result(-1)` | −1 | The else branch reads the outer variable and avoids division by zero. |
| `result(0)` | 100 | Evaluating the unselected branch would fault. |
| `fault(-1)` | `badarith` | The model maps a zero divisor to the OTP arithmetic fault. |
| `fault(-4)` | −33 | The denominator is negative. |
| `half(-5)` | −2 | Lean’s default integer division gives −3. Use `Int.tdiv` to match BEAM. |

Only terminal observations cross the boundary. Read traces, fuel exhaustion and unbound variables are checked inside Lean. There is no source parser in the model. The argument environment and bodies are supplied directly. Calls, general booleans, types, patterns, Results, effects and concurrency are outside this first fragment.

## Run locally

Use the [compiler toolchain](../README.md) and put the pinned Lean binary on PATH. The [official release](https://github.com/leanprover/lean4/releases/tag/v4.37.1) for Apple silicon is `lean-4.37.1-darwin_aarch64.tar.zst` with SHA-256 `0df6123af7fc756bd9f5688afebf700f1bf6412d997e581b27e341afb45c8a75`. Check the digest before extracting. The [hosted script](release.sh) pins the Linux archive. No Mathlib, Lake build or application dependency is required.

From the repository root run

```sh
python3 -B verification/test_gate.py
python3 -B verification/gate.py
```

The [gate](gate.py) rebuilds in a fresh directory, treats Lean warnings as errors, checks the required types and reports transitive axioms. The allowed set is empty. The tests use disposable fixtures for placeholders, assumptions, absent or changed obligations and missing or stale inputs. Compilation and execution of the fixed probe are separate steps. Only use a trusted checkout.

If the inventory is stale, inspect the source diff first. Review changes to proof statements and examples against the implementation. From this directory run `python3 -B -c 'import gate; gate.record(gate.HERE)'` to refresh [input digests](review.sha256), then repeat both checks. The inventory detects drift in the paired files. It cannot determine which compiler changes affect semantics. That judgment requires independent review. Each full release rebuilds and compares against its own checkout.

On a missing tool or failed download, restore access to the pinned archive and verify its checksum. Keep failures visible. Never substitute a cached proof result. Revert a defective integration through a reviewed PR. The release job retains the existing main audit and full fallback.

## Type safety and pattern coverage

[Safety.lean](Safety.lean) models a separate typed fragment. It uses bits, a closed box with either no payload or one bit, and functions with captured environments. Local variables use numeric indices after name resolution. Applications, constructor payloads and match scrutinees refer to already bound values. Use a binding to evaluate a compound operand first. A frame saves the remaining body and its lexical environment.

A final state returns a value to an empty stack. Every other well-typed state can step. No error transition absorbs an unbound variable, a call on a bit or a missing arm. Those are stuck states. This fragment has no arithmetic faults, fallible calls, recursive declarations, effects or process steps. It does not extend the integer interpreter above or claim termination.

The [required types](SafetyContract.lean) fix six theorem statements. Environment lookup produces a value of the type at the same index. Progress applies to any safe machine state, including a closed typed term started with an empty environment and stack. Preservation keeps the final result type across each transition, even when the current expression changes type. The [examples](SafetyExamples.lean) follow a closure call through two bindings to a boxed value. A deliberately invalid application rule allows calling a bit. Lean checks that this state can neither step nor finish.

| Model rule | Bootstrap evidence and expected correspondence for [#115](https://github.com/gonz0w/Ternlo/issues/115) |
| --- | --- |
| Bit and variable | Resolve parameter and local names before index lookup. The [checker cases](../compiler/test/checker_test.exs) reject references outside a branch. |
| Bind and resume | Extend the saved environment only for the body. The comparison rejects parameter shadowing with E1002 before lowering. |
| Lambda and application | The local identity function accepts a bit. A call to an imported Boolean function with an integer fails with E1001. Imported declarations require [resolution](../compiler/lib/ternlo/checker/imports.ex) before checking. |
| Empty and full | Map the box to Option of Bool. None and Some exhaust the outer constructors. Check the payload type of Some. |
| Match | Compare [constructor coverage](../compiler/lib/ternlo/checker/coverage.ex) against the finite cases below. All branches must return the same type. |

For unguarded rows, the model searches in source order for each of the three inhabitants. The coverage theorems establish that success selects a body for every value, the chosen pattern belongs to the rows and accepts that value, and a reported missing value selects no body. This checks the finite specification independently of the compiler’s matrix algorithm. It does not verify the algorithm for arbitrary variants.

The [comparison](check_cases.exs) consumes all seven nonempty subsets of the three disjoint patterns and two wildcard controls from Lean. It replays missing witnesses and checks acceptance, diagnostic category and exact byte span. For example, None and Some(false) leave Some(true) uncovered. A separate closed variant case rejects an outer wildcard hiding a missing named constructor even though it covers every current value. Guards, unreachable arms and explicit constructor policy need separate checks beyond the coverage theorem.

Both lexer modes feed the same bootstrap checker. A self-hosted lexer cannot establish agreement between two type checkers. Replay this corpus through the independent checker when [#114](https://github.com/gonz0w/Ternlo/issues/114) and #115 supply that path.

## Result transfer

The [transfer model](Transfers.lean) separates a static judgment from possible runtime traces. The [gate](TransfersContract.lean) checks `Results.conserved` for both normal and propagated exits. Every identifier present on entry or created during a checked terminating run appears in the settlement trace. Give distinct obligations fresh identifiers. This is a membership guarantee, with no uniqueness or exactly-once claim.

- Bindings and intermediate operands occupy a stack. A push makes a Result pending. Packing a tuple, record or argument list combines the last two fields in written order. Larger aggregates nest. Unpacking and exchanging stack entries model destructuring and local use.
- A match handles a Result. A checked call or return transfers all obligations in its payload to a recipient. These steps assume the recipient contract. Ignoring a payload is permitted only when it carries no obligations.
- A branch includes the continuation in each arm. Both must check. The [bootstrap walk](../compiler/lib/ternlo/checker/obligations.ex) instead joins live bindings by union. A propagation step checks all outstanding siblings before either outcome. Error-type compatibility is checked separately in the compiler.
- The runtime relation permits unchecked loss at an early exit. The [negative witness](TransfersExamples.lean) creates two jobs and settles only the second. Its static derivation is impossible. This models the failing path in the argument-order example. Faults, nontermination, generic summaries, untracked collections and remote delivery are outside the theorem.

The [compiler tests](../compiler/test/result_transfer_test.exs) include both nesting directions. In `ordered`, the tag expression runs first and can safely propagate before the job exists. Reversing written order leaves a pending job and raises E3001. In `run`, a pending tuple crosses a function boundary and the extracted job can still propagate failure. See the [handling contract](../design/types.md#4-results-and-control-flow).

## Authority and pure calls

`Authority.pureSilent` rules out a protected event from a checked pure body, including nested calls. Imported code is represented by its linked body with a checked effect summary. `Authority.authorized` starts from an environment derived from host-issued grants. Every modeled event uses an issued grant with matching scope that is live at admission. A forwarding step only passes a grant already present. These proofs share no assumption that checking itself executes the program.

The [import tests](../compiler/test/authority_transfer_test.exs) check a helper through both lexers without loading it. In a separate VM the [launcher](../compiler/src/ternlo_rt.erl) requires both supervisor and output scopes to construct Grants. The [provider tests](../compiler/test/provider_check_test.exs) impose additional forwarding rules. The [loader](../compiler/test/provider_loader_test.exs) exercises revocation and the [broker tests](../compiler/test/otp_broker_test.exs) exercise expiry. The model takes the live decision at the event as an input. It does not prove timers, host issuance, external messages, foreign code, provider implementations or rollback of already admitted work.

Both compiler paths still use one bootstrap checker. Replay the Result and authority cases against the [self-hosted checker](https://github.com/gonz0w/Ternlo/issues/116) before closing the corresponding verification issues.
