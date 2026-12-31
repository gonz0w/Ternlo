# Offline lifecycle and store conformance

[Phase 2C.3A](https://github.com/gonz0w/Ternlo/issues/71) exercises the
[proposed store contract](https://github.com/gonz0w/Ternlo/issues/3#issuecomment-8222191870).
From `compiler/` run

```sh
mix format --check-formatted ops/hosts/lifecycle.exs test/lifecycle_test.exs
mix test --warnings-as-errors test/lifecycle_test.exs
```

The [tests](../../test/lifecycle_test.exs) load the [experiment](lifecycle.exs)
directly. Each trace uses one trusted test driver, one disposable incarnation,
one implicit slot and one synthetic recipient. Use only opaque local markers.
No credentials, database, network, real clock, entropy or checked code are
involved. The [live handoff](live_handoff.md) remains a separate experiment.

## Reading a trace

The immutable store returns a new value on every step. Thread that value
through the trace. The process store serializes calls in a monitored
GenServer. It uses its own transition code and a serial scoped to its
incarnation. Only the opening driver can submit events. Each backend runs
against the same explicit expectations. Opaque identities are compared for
continuity and replacement within a trace.

A plan records the action, evidence, current version and deadline. Separating
planning from commit lets a test advance time or perform a competing mutation
without scheduling sleeps. A stale version fails even when the slot has
become empty again. Owner revocation instead compares the targeted family
with the current family at commit, including during pending delivery.

| Step | State after the step | Lifecycle writes | Installations |
| --- | --- | ---: | ---: |
| A stages issuance | Pending | 1 | 0 |
| A activates and collects | Active | 2 | 1 |
| B replaces the current generation | Pending | 3 | 1 |
| B activates and collects | Active | 4 | 2 |
| C presents A's old evidence | Active | 4 | 2 |
| D renews with B's evidence | Active | 5 | 2 |
| Logout with current evidence | Empty | 6 | 2 |

Activation installs one marker. Collection acknowledges it once without
changing the lifecycle version. A failed preparation leaves the previous
generation intact. After replacement commits, abandonment can only empty
the slot. A denied or stale operation cannot restore the old generation.

## Time and failed replies

The driver advances logical milliseconds explicitly, including during
quarantine. Operation and idle limits are 2,000 ms. Rotation and renewal
preserve the original 8,000 ms absolute limit. Expiry wins equality. The
sequence is bounded by 10,000 ms and 32 plans with four possible phases
per plan. A clock failure or regression closes the domain.

- `unavailable` models known failure before a mutation takes effect.
- `lost_before` withholds a response with no recorded result.
- `lost_after` withholds a response after recording the phase result in
  the same state transition. Collection history contains no presentation.

After a lost response only the matching incarnation, operation and phase
can resolve uncertainty. Missing or unavailable lookup discards the domain.
There is no automatic retry. Historical results survive ordinary deletion
and cannot authorize another installation or collection. The view and
outcome queries are driver assertions, never authorization decisions.

This is a deterministic store experiment. It assumes a trusted owner
supplies the action and synthetic evidence. The
[checked lifecycle trace](checked_lifecycle.exs) connects compiled callers
to each store. Packages must review the contract before adoption.

## Checked lifecycle trace

The first [Phase 2C.3B increment](https://github.com/gonz0w/Ternlo/issues/76)
uses a fresh local VM per backend. From `compiler/` run

```sh
mix format --check-formatted ops/hosts/{provider_check,provider_loader,checked_lifecycle,lifecycle_vm}.exs test/checked_handoff_test.exs
mix test --warnings-as-errors test/checked_handoff_test.exs test/lifecycle_test.exs
```

The [launcher](../../test/checked_handoff_test.exs) selects the immutable
or process profile and pins that choice along with the model, bootstrap,
adapter, toolchain and workspace lock. The [child](lifecycle_vm.exs) checks
the exact four permissions and literal forwarding functions in both
packages before loading. Each action requires its own opaque grant.
The loader checks the individual tail calls because swapping two targets
can preserve the import list.

Each monitored caller receives a fresh reference. The owner alone plans
and commits against the selected store, checks the recorded outcome and
waits for the compiled result and normal caller exit before activation
and collection. Only the owner sees the collected marker.

Issue and rotation each write twice. Verification of the old marker
leaves the view unchanged. Verification of the replacement renews once.
Logout writes once and later verification leaves the empty view unchanged.
A second sequence checks that an owner revocation planned before rotation
still applies after rotation and cannot affect a new family.

The model clock advances only at explicit trace steps. Receive timeouts
bound waits in this fixture.

## Live OTP lifecycle

The [live child](live_lifecycle_vm.exs) uses the same exact four-action
workspace with separate pins for the adapter, host, provider and selected
backend. From `compiler/` run

```sh
mix format --check-formatted ops/hosts/{provider_check,provider_loader,lifecycle,live_lifecycle,live_lifecycle_vm}.exs test/{lifecycle,checked_handoff}_test.exs
mix test --warnings-as-errors test/lifecycle_test.exs test/checked_handoff_test.exs --only live_store
```

The [owner](live_lifecycle.exs) runs one request at a time. Each checked
runner gets a fresh local grant. A private tag binds the runner, action,
operation and reply. The owner checks the store receipt and compiled
return before releasing a candidate. The `:renewed` receipt records the
commit even if the owner subsequently revokes the family. The separate
decision returns `:verified` only for a timely active view matching the
committed version. Revocation before that decision yields `:denied`. Family revocation stays owner-only.

The provider keeps the bytes. The owner maps the current collected marker
to a separate recipient reference and verifier job. Missing or retired
markers use an absent recipient reference. The provider compares before
renewal, rotation or logout. Rotation stages new material only after that
comparison. Neither rotation nor logout calls the renewal operation.
The selected store owns the mutation version and generation. Each live
step samples monotonic time inside the store handler and checks the
original request deadline and caller liveness before dispatching the
conditional operation. A suspended process store exercises queue delay.

The success trace checks the original write counts, eight provider
comparisons, two stages and nine tagged drains through logout and later
denial. It then interrupts a committed replacement, revokes during
delivery and after renewal, and reconciles a lost logout acknowledgement
by operation and phase without retry. Separate disposable VMs lose the
provider after staging or the process store after submission. The former
abandons delivery. The latter reports an unknown outcome. A request has
a two-second budget, a tagged drain has one second and an independent
monitor bounds the sequence to ten seconds.

These are fixed synthetic schedules. Preparation failure is injected after
comparison. The expiration test uses a controlled clock origin at the
store boundary. The experiment does not establish arbitrary concurrent
interleavings, real transport delivery, persistent recovery or a public
session API. The VM discards an incomplete run.

## Offline receipt and one-use authorization model

[Issue #85](https://github.com/gonz0w/Ternlo/issues/85) exercises the
[host-to-package proposal](https://github.com/gonz0w/Ternlo/issues/3#issuecomment-8255083733).
From `compiler/` run

```sh
mix format --check-formatted ops/hosts/{lifecycle,offline_receipt,provider_loader}.exs test/offline_receipt_test.exs
mix test --warnings-as-errors test/offline_receipt_test.exs test/lifecycle_test.exs test/checked_handoff_test.exs
```

A trusted driver issues, installs and collects a fictional session before
binding one principal, audience, record, scope and recipient. Binding
selects the offline model for the rest of this store incarnation. The
driver uses only `{:authorization, event}` thereafter. The existing
loader pins include the [policy module](offline_receipt.exs) because the
store file loads it. The profiles grant no new package permissions.

Each store runs the shared policy inside its own transition. The value
driver must thread the latest immutable state through every operation.
The process driver queues calls to the store and only its owner can send
commands. Both retain their original session mutation rules. The store
supplies its internal transition function. Events cannot supply a callback.

| Event | Required outcome |
| --- | --- |
| Grant | Bind fresh caller and runner markers to a renewal plan, presentation, private drain tag and original two-second deadline. |
| Renew | Match the binding and conditionally renew. Record incarnation, family, generation, resulting version, binding, operation, phase and observation time before returning. |
| Checked return and drain | Observe exact success, then a matching successful drain within one second and the original budget. Require a current receipt before marking the operation ready. |
| Consume | Recheck binding, active generation, version and time. Terminate the operation, increment the record's synthetic counter and record the effect together. A second use is denied. |
| Denial, cancellation or caller loss | End the attempt. A renewal receipt can survive without any counter increment. |
| Lost response | Fence the operation and quarantine the domain. Only an exact incarnation, operation and phase lookup can recover a recorded outcome. Missing history or failed lookup closes the domain. Recovery never enables use or repeats a mutation. |

Controlled time continues during quarantine. Caller loss and cancellation
still fence outstanding work. The owner can inspect counts to assert the
trace, but those observations do not authorize an effect. Expiry cleanup
and session writes are counted separately from effects. The existing
32-plan and 10-second logical limits bound the experiment.

The [tests](../../test/offline_receipt_test.exs) interpose renewal B
before the first receipt read for A. They also exercise both orders of
cancellation and use, and queue two process requests before reading
either reply. This proves the modeled serial orders. The model assumes
trusted identity inputs, loss notifications and checked-result events.
It uses no live provider, external write, durable clock or package admission
change. Arbitrary scheduling, copied immutable histories and external
transaction atomicity are outside its guarantees.
