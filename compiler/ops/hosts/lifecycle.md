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

The logical clock advances only at explicit trace steps. Receive timeouts
bound waits in this fixture. Live OTP comparisons, deadlines during queued
mutations, loss reconciliation and tagged cleanup remain unverified.
Neither profile exposes a public session API.
