# Check the reference evaluator

The [Lean core](Core.lean) evaluates integer literals, lexical variables, addition, truncating division, local bindings and a positive-integer conditional. It evaluates operands left to right, remembers the environment in each continuation and records each literal and variable read. An unbound variable or zero divisor ends evaluation. Exhausting the step budget returns no observation, even if a longer run would succeed.

Two [required statements](Contract.lean) connect a bounded run to the finite closure of the machine’s small steps. `Ternlo.sound` gives a path to the reported outcome and trace for any completed run. `Ternlo.complete` gives sufficient fuel for every such path. Both definitions use the same transition function. This establishes agreement about iteration and stopping, leaving the transition rules themselves subject to review. Neither result proves termination or compiler correctness. The [verification contract](../docs/verification.md) identifies the broader obligations.

## Compare the frontend paths

The [probe](probe.ternlo) is handwritten and paired with [Lean expressions](Examples.lean). The comparison builds it with both #109 lexer options and the [opt-in Ternlo frontend](../compiler/M22-INTEGRATION.md). Its line breaks and nested blocks exercise layout (#110), its module and signatures exercise declarations (#111), and its bindings, expressions and branches exercise bodies (#112). The build client consumes the result (#113). The lexer-only builds share Elixir layout and parsing. The full frontend build runs Ternlo layout and parsing as well. All three use the same checker and backend.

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

## Actor protocols and restart

The [Lean model](Actors.lean) fixes a single Counter protocol. A reference names a slot and generation. Given a running match and a valid FIFO, `Protocol.enqueue` preserves validity for a checked cast of Add with one integer or an ask of Read with no arguments. `Protocol.dispatch` supplies a handler transition. `Protocol.receiveTyped` preserves the tail and constrains the outcome to a cast step, an integer reply with the same request ID or a timeout for that ask. `Protocol.stale` excludes earlier generations. Exits are lifecycle events in the separate [supervision model](Supervision.tla). Foreign envelopes lie outside the validity premise. See the [actor](../compiler/test/actors_test.exs) and [mailbox](../compiler/test/mailbox_test.exs) tests. Connecting arbitrary declarations and the self-hosted checker remains work for [#116](https://github.com/gonz0w/Ternlo/issues/116).

Run the local model check with Java on PATH (tested with OpenJDK 26) and the official [TLC 1.8.0 archive](https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar). The runner verifies SHA-256 before starting either model. The release job runs Lean and OTP tests. TLC is a separate local check.

```sh
python3 -B verification/check_supervision.py /path/to/tla2tools.jar
```

Each run has one worker, a 512 MiB heap and 120 seconds. Two clients may each issue two asks with nonreused IDs and one active wait per client. Enqueues interleave into a two-place FIFO. Replies may arrive in any order, including after a timeout or crash. A crash discards queued work. Only one restart is allowed, and a client must resolve a fresh reference to address it. Revocation closes admission. Neither crash nor revocation retracts replies already in flight. There is no fairness assumption, wall clock, deadlock check or progress claim.

With request matching disabled for stale replies, breadth-first exploration found this shortest violation in eight steps. Client 1 asks, the worker serves, crashes and restarts, the client times out, resolves again and asks again, then the previous reply satisfies the new wait. With matching enabled, TLC exhausted 4,397 distinct states (17,111 generated) without violating mailbox or reply identity. [Apalache](https://apalache-mc.org/docs/apalache/index.html) could explore symbolic bounded traces for larger domains. We deferred it because TLC completed the finite graph here.

The [OTP schedule](../compiler/test/schedules/generation.erl) uses explicit barriers in a disposable VM for reproducibility without a scheduler plugin. A relay holds the old worker’s actual result 7 across a supervised restart. Both old-reference operations fail. After timeout the relay answers the expired OTP alias before answering the fresh request with 0. The test checks for a leaked reply too. This exercises OTP aliases at the relay boundary and Ternlo generation checks separately. It does not force internal VM delivery order.

## Checkpoint replay

For one immutable committed stream and one pure total deterministic reducer, `History.contiguous` consumes successive versions from the supplied position through the exact head. `History.cold` returns the full fold. `History.resume` gives the same result for any split at a positive interval multiple when the snapshot equals the prefix fold. Version here counts events. The host must ensure a consistent head, atomic publication of committed rows and snapshots, and the same stream, schema and reducer throughout recovery.

The [checkpoint schedule](../compiler/test/schedules/checkpoints.erl) compares generated and runtime paths against a decimal string fold and explicit traces. Cold replay starts with initial, resume starts with snapshot, and only tail rows report applied. Empty and full prefixes work. Invalid snapshot versions fail before replay. Gaps, duplicates, excess and missing rows fail at the last good position. Lean compares the final head after consumption, while OTP rejects an excess row before applying it. Only the result is compared across those semantics. A forged state 999 at version 3 yields 9994 after digit 4, demonstrating why alignment alone is insufficient.

The [persistent test](../compiler/test/persistent_test.exs) models interruption after commit and before notification by stopping at checkpoint 3. Restart rejects a missing fourth row, recovers 1234 with it and rejects a duplicate without changing state. This tests the journal interface. Physical torn writes and host durability remain outside the proof.

## Warehouse transfers

The [Lean journal](Saga.lean) projects three depots onto total available and held stock and keeps a phase per key. Starting at 300 available, each committed debit moves units into a hold or records rejection. Success releases the hold into available stock at the destination. Refusal keeps it until compensation returns the units to the source. Capacity and availability choose the branch in the [warehouse implementation](../examples/durable/saga/transfer.ternlo). Lean permits either decision subject to the phase and sufficient aggregate stock. Per-depot placement and capacity are checked in the finite model and tests.

For every finite committed prefix, `Saga.conservation` proves available plus held equals 300. `Saga.once` counts successful credit transitions independently of receipts. Induction shows the count for each key is one exactly in Done and zero otherwise. Keys identify immutable requests. The [host](../examples/durable/saga/README.md) serializes appends at the expected head, commits the decision and stock effect together, retains receipts across recovery and rejects repeated steps and conflicting requests. Acknowledgements never mutate stock. There is no separate external credit. Neither safety result needs fairness. Completion would require eventual storage availability, recovery, fair retries and a chance to commit without interruption. We do not prove liveness.

Run `python3 -B verification/test_gate.py` and `(cd compiler && mix test test/saga_test.exs --warnings-as-errors)`. The [breadth-first model](saga.py) starts with 100 at each depot and capacity 120. It interleaves three requests from depot 1 for 7, 21 and 73 units to depots 2, 3 and 2. Each key has at most three decisions. A pre-commit crash discards the proposal. A post-commit crash leaves a pending acknowledgement. Each committed step can be acknowledged in any order or repeatedly. Equivalent projections share a state, so retries and aborted proposals can loop. This exhausts 2,087 states, including orders where 73 units can be reserved.

Without credit deduplication, a shortest failure debits seven units, commits the credit with a lost acknowledgement, then credits again. The destination reaches 114 with a negative source hold of −7. The total alone still equals 300. The [generated saga test](../compiler/test/schedules/saga.erl) instead observes Duplicate(Done) and 107. It also reconstructs both possible journal prefixes around six decisions, checks balances and receipts after each and retries under reversed and repeated acknowledgements. These are simulated cuts at an atomic append boundary. They do not exercise disk failure or prove compiler correspondence.

## Lowering and Erlang forms

[Lowering.lean](Lowering.lean) starts after checking and name resolution. Every expression produces an integer, propagates Rejected to its enclosing fallible function, or faults. Each binary primitive records its operation and both arguments. The environment maps resolved binding IDs to integers. Source and target share that mapping, extended only after evaluating the right-hand side. A structured IR block saves the first operand, then the second, then invokes the operation. Each nested block has its own scoped temporary slots.

- `Lowering.simulation` proves equality of the outcome and ordered event list for any initial environment, temporary values and common total primitive semantics. The induction relates complete evaluations of each subtree. Structural recursion gives a finite target evaluation, including for either early exit. There are no loops, recursive calls or diverging primitives in this fragment.
- `Lowering.emission` translates those blocks to scoped match sequences, variables, integer literals, a helper call, integer division and a Result case. The target distinguishes normal values, a private return throw and badarith. `Lowering.boundary` composes the passes and interprets the private catch at the function boundary. Only the private signal becomes an error reply. Faults escape.
- These are big-step proofs. Instruction-by-instruction simulation, arbitrary effects, runtime services, recursive functions and unrelated exceptions remain outside them. The production [lowerer](../compiler/lib/ternlo/ir.ex) can keep trivial operands inline and uses byte offsets and span-derived temporaries. The [emitter](../compiler/lib/ternlo/forms.ex) generates fresh Erlang variables. The model abstracts those choices. Neither production translation is kernel-verified.

The standard gate runs [five reference cases](LoweringExamples.lean) on the [same fixed program](lowering.ternlo). The [IR interpreter](check_lowering.exs) walks the real bootstrap tree, looks up binding IDs and interprets the two helpers by contract. Reusing names across functions is valid. Shadowing a parameter inside a function must fail with E1002. At zero the first argument propagates Rejected before division. Swapping the two actual temporary bindings instead gives badarith in both the interpreter and the recompiled OTP program.

The [OTP probe](forms.erl) compares helper call order and arguments, results and recovery by a caller returning 42 on rejection. Division is an operator and produces no helper trace. The IR comparison includes it. These observations concern pure calls, leaving external effects untested. Compilation uses the [isolated worker](../compiler/priv/compile.escript) to compile forms to bytes. The gate checks that the fixture remains unloaded in the compiler VM. Execution happens only in disposable VMs. OTP compilation, VM semantics and tracing remain trusted.

For fixed source and one toolchain the gate requires identical IR, forms, BEAM, manifest and first shadowing diagnostic across Elixir, Ternlo and restored Elixir lexer selection. It executes the shared artifact once. Matching bytes alone cannot detect a common mistranslation. [#117](https://github.com/gonz0w/Ternlo/issues/117) owns self-hosted lowering. [#203](https://github.com/gonz0w/Ternlo/issues/203) still needs the Ternlo backend, two successive full compiler builds, effect and diagnostic comparisons and independent recovery on matching revisions. No artifact differences have been approved here.

## Generated conformance and solver checks

See [bounded comparisons](CONFORMANCE.md) for the seeded grammar, the two
minimized mutation fixtures, optional solver runs and replay commands.
