# What would a Ternlo 1.0 proof cover?

This proposed contract uses the development preview at `9a7747a` as its reference. The [Lean models](../verification/README.md) cover evaluator agreement and fragments of V2–V7. Broader correspondence and successive compiler comparisons remain proof obligations. Each claim applies only to the fragment and assumptions given here. The [1.0 verification track](https://github.com/gonz0w/Ternlo/issues/191) records decisions and evidence.

For example, a proof that replay reconstructs stock assumes the snapshot contains the state of the correct journal prefix. A host can supply the wrong balance at the right position. Checking the position alone cannot detect that mistake.

## From source to a claim

Start with a closed module and resolved, well-typed declarations. The first sequential core includes immutable bindings, first-order functions, integers, booleans, records, closed variants, calls, branches and matches. Add the error, authority and actor rules below explicitly. An expression may step, return a value, propagate a declared error or reach a specified fault such as division by zero. A missing rule or type error is stuck, never a catch-all fault. Infinite execution need not return.

Compare the [lexer](../compiler/lib/ternlo/lexer.ex), [layout](../compiler/lib/ternlo/layout.ex) and [parser](../compiler/lib/ternlo/parser.ex) with the [grammar](../design/grammar.md) and [fixture index](../fixtures/v1/cases.tsv). Compare token text and spans, tree shape and first diagnostic separately. For example, a missing arm arrow gives `P1001` at line 2, column 23 in [this fixture](../fixtures/v1/invalid/arrow.ternlo). Parsing alone says nothing about type safety. The proofs start at the modeled tree. The mapping from bytes to that tree needs independent conformance evidence for each frontend.

For every claim below, require an accepted, reachable example as well as a negative witness. Some witnesses describe deliberate changes to a model or input for a future check. Existing tests establish what to compare. They cannot establish universal agreement.

## V2 · Types and pattern coverage

[Checked subset](../verification/README.md#type-safety-and-pattern-coverage) covers lexical bindings, closures, calls, bits, one nested closed variant and unguarded matches. The theorems concern modeled steps and finite coverage. Agreement with the production checker is tested on examples.

**Progress and preservation.** Given type-correct inputs and primitive operations with defined outcomes, prove each closed, typed core expression is terminal or can step. Every step preserves the declared result type and allowed exits. Observe types and terminal outcomes. Relate the [checker](../compiler/lib/ternlo/checker.ex) to the declarative typing rules in both directions where claimed. The [checker cases](../compiler/test/checker_test.exs) accept a recursive chain traversal and reject a reference to another match arm’s local with `E1004`. A rule that lets that binding escape can leave evaluation stuck.

**Coverage.** For a successful [coverage check](../compiler/lib/ternlo/checker/coverage.ex) on a closed variant, prove every well-typed value has a matching unguarded arm, including nested payloads. Observe the selected arm in source order when earlier guards succeed. A guarded arm alone can fail. Remove the only unguarded case for one constructor and require rejection with an uncovered value as evidence. The [type design](../design/types.md) also rejects a wildcard hiding a partially listed variant. The checker tests expect `E2041` even though a wildcard could match at runtime. Keep that language rule separate from runtime exhaustiveness.

## V3 · Pending Results

[Checked subset](../verification/README.md#result-transfer) includes nested tuple, record and argument construction. The [bootstrap examples](../compiler/test/result_transfer_test.exs) exercise actual failure during construction and after destructuring. The independent checker comparison remains open in [#197](https://github.com/gonz0w/Ternlo/issues/197).

For checked calls with known handling contracts, track each pending Result through bindings, branches and argument evaluation. Prove each normal or propagated exit handles, returns, propagates or transfers every obligation to a checked recipient. A join keeps anything pending on either continuing path. Observe the pending set and the error returned to the nearest named fallible function. A process fault ends this claim.

Compare the [obligation walk](../compiler/lib/ternlo/checker/obligations.ex) with the [rejection tests](../compiler/test/checker_test.exs). The checker rejects `handle(save(), save()?)` with `E3001` because a second-call error would bypass the handler while the first Result was pending. The test helper always succeeds. This conservative rejection cannot demonstrate reachable failure. Changing the propagated error type must also fail checking.

Use the [backend control](../compiler/test/backend_test.exs) to exercise both exits. The call `pair(3)` succeeds with fields 25 and 3. In `pair(-1)`, the first written field propagates `Rejected` before the division by zero in the next field. The caller `recover(-1)` returns zero. Require both traces in the model. A proof limited to successful executions would miss the second path.

## V4 · Effects and authority

[Checked subset](../verification/README.md#authority-and-pure-calls) covers linked summaries, delegation and admission. The [import tests](../compiler/test/authority_transfer_test.exs) distinguish static acceptance from runtime permission. The independent checker comparison remains open in [#198](https://github.com/gonz0w/Ternlo/issues/198).

**Purity.** With accurate effect signatures for primitives and callees, prove evaluation of a checked pure expression emits no protected event. Observe the ordered event trace, including nested calls. The [actor tests](../compiler/test/actors_test.exs) reject a pure send with `E2001`. A pure computation can still fault or loop.

**Provenance.** For modeled output and supervision operations, start with host-issued grants and explicit transfers. Prove every admitted protected event has a chain to a matching live grant at the authorization point. Compare the [runtime grant checks](../compiler/src/ternlo_rt.erl) with the [monitor checks](../examples/monitor/verify.erl) for successful output, missing scope and revocation. Remove the required scope and expect grant denial. Revoke before admission and require no newly authorized operation. Already accepted work need not roll back. Trust host issuance and isolation of grant representations from raw foreign terms.

## V5 · Actor protocols and restart

[Counter proofs and restart evidence](../verification/README.md#actor-protocols-and-restart) cover a single protocol and a bounded supervisor.

For a typed reference to a live compatible actor, prove every checked delivery agrees with the declared send or ask mode, constructor, arity and payload. A normal reply must have the declared type. Compare [actor expansion](../compiler/lib/ternlo/actors.ex), [OTP dispatch](../compiler/src/ternlo_rt.erl) and the [counter tests](../compiler/test/actors_test.exs). Sending `Read()` as a cast fails with `E5002`. Passing a boolean to `Add` fails with `E1001`.

Explore crash, restart, deadline and revocation schedules separately. Record queue and restart bounds, ordering per sender, fairness and the identity each reference denotes. Observe which generation receives a message and which caller receives a reply. Delay an old reply across restart and check that it cannot satisfy a different request. Replay the trace on OTP. Bounded exploration cannot guarantee delivery, termination or freedom from deadlock. Raw mailbox traffic and distributed discovery are outside the typed delivery theorem.

## V6 · Durable state

[Checkpoint proofs and traces](../verification/README.md#checkpoint-replay) cover contiguous committed histories and valid snapshots.

**Replay.** Assume a total deterministic reducer, a single committed stream, a fixed interval and a checkpoint equal to folding its prefix. Prove folding the remaining contiguous suffix gives the same state and head as cold replay. Compare [generated adapters and runtime tests](../compiler/test/persistent_test.exs) with the [runtime](../compiler/src/ternlo_persistent.erl) and [checkpoint rules](../design/m19-persistent.md). For interval three, use a checkpoint at three and events four and five. Drop four or repeat it and require rejection at head five. A checkpoint at two is invalid. A forged state at three violates the premise.

**Transfers.** The [journal proofs and crash schedules](../verification/README.md#warehouse-transfers) cover conservation and credit uniqueness under the following assumptions. In the [three-depot saga](../examples/durable/saga/transfer.ternlo), assume the [host append contract](../examples/durable/saga/README.md), stable request keys and atomic journal decisions. Prove by induction that available plus held stock across depots stays at 300 and each key credits at most once. Observe balances, holds and phase after every committed step. After a seven-unit debit, 293 are available and seven held. A successful credit releases the hold. Refusal keeps it until refund. Replay a lost acknowledgement and repeat the credit. The [saga tests](../compiler/test/saga_test.exs) exercise retries and compensation. Removing the duplicate check must expose a second effect or an invalid transition. This covers journal decisions only. External writes and eventual completion need separate guarantees.

## V7 · Compilation

[Checked subset and correspondence evidence](../verification/README.md#lowering-and-erlang-forms) cover a finite big-step simulation, scoped operand bindings and a private Result exit. The more general stepwise and generation obligations below remain open.

**Lowering.** Given a checked core tree and corresponding source and target environments, prove each source step is simulated by the [typed IR](../compiler/lib/ternlo/ir.ex), allowing finite internal steps. Preserve binding identity, values, error destinations, faults and event order. Require progress for simulated execution so a target cannot silently stall. In the [backend cases](../compiler/test/backend_test.exs), evaluate record fields in written order before placing them in declared order. Swap two evaluations with distinct observable outcomes to expose a broken lowering.

**Code generation.** For the modeled [Erlang forms](../compiler/lib/ternlo/forms.ex) subset, prove the same observations survive emission under specified primitive semantics. Check that `?` exits only its own function. A translation that exits its caller must change the surrounding result. Compare reference execution with [backend](../compiler/lib/ternlo/backend.ex) output on OTP. Check compilation without loading user modules separately. Compare pinned artifacts, manifests and behavior across bootstrap and two successive self-built generations. Identical binaries can repeat the same wrong translation.

## Trust and unresolved coverage

The proposed Lean proofs concern definitions checked by the kernel under reviewed axioms. Record the declarations and transitive assumptions. The Elixir bootstrap, later self-hosted implementations, model adapters, OTP compiler, VM, scheduler, operating system, foreign functions and storage remain trusted wherever their correspondence is unproved. Checking source must never require executing user code. Test that boundary independently.

| Boundary | Disposition proposed for review |
| --- | --- |
| [Early grammar fixtures](../fixtures/v1/README.md) list an unsupported actor, while the current counter runs | The parser rejects an empty actor with `P1005` because it lacks state and handlers. Keep that negative case. Include supported actor protocols in V5. |
| [Flow examples](../design/flow.md) discuss collections of Results and capturing capabilities | Require explicit handling and delegation rules before extending V3 or V4 to collections, generic callbacks or escaping closures. |
| [Persistent actors](../design/m19-persistent.md) restrict checkpoint positions while the older audit API accepts other positions | Apply the interval premise only to the generated recovery interface. Assess the audit API separately. |
| Binary patterns, numeric ranges, inference, interfaces, lease cleanup, async tasks, packages, networking and native workers | Outside the initial proof fragment. Classify each stable use and its evidence before extending a claim. |

For every discrepancy, record a minimal example, expected and observed outcomes, affected theorem and implementation revision. Require independent review and an owner decision to correct the implementation, revise the model or explicitly limit the claim. An unresolved mismatch blocks the affected guarantee. The [compatibility assessment](https://github.com/gonz0w/Ternlo/issues/154) needs an approved baseline. The [candidate audit](https://github.com/gonz0w/Ternlo/issues/206) must revisit additions and changes on the exact release tree.
