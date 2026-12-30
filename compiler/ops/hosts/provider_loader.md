# Inert verification binding

The first gate of [Phase 2B.2](https://github.com/gonz0w/Ternlo/issues/47)
runs the two Ternlo functions from the [checked fixture](provider_check.md)
in a fresh local VM. Run from `compiler/` with the repository toolchain.

```sh
mix format --check-formatted ops/hosts/provider_check.exs ops/hosts/provider_loader.exs ops/hosts/inert_vm.exs
mix test --warnings-as-errors test/provider_loader_test.exs test/provider_check_test.exs
```

## Trust and approval

The [test launcher](../../test/provider_loader_test.exs) is the trusted
operator for synthetic fixtures. It records a known workspace digest and
the local toolchain identity before each case. It passes those expectations
to a [disposable child](inert_vm.exs) outside the workspace.
The child uses the compiler build directory and fixed host files. The
workspace supplies no code path, adapter or configuration. This assumes
a trusted, unchanged checkout and installed toolchain. The test pins are
local comparisons, not portable release attestations.

The [checker](provider_check.exs) validates the closed graph once per load.
It verifies the exact lock, receipt, operator pin when present and independent
launcher digest. The [loader](provider_loader.exs) compares the profile,
compiler binaries, runtime and emulator, resolved escript, compiler worker,
bootstrap scripts and deterministic adapter binary. Only then does the checker
compile both in-memory entries without a shared build cache.

For each generated module the loader compares source and BEAM hashes with
the manifest, checks its export signature and requires exactly the expected
remote import plus OTP metadata. These checks rely on the trusted compiler
and the previously checked function bodies. The three fixed module names
must be absent before atomic loading. A fresh VM discards the modules after
one run. Ordinary package and browser entry points stay unchanged.

## What the test observes

A fresh owner waits for runner setup and sets one monotonic two-second
cutoff before authorizing a single call. The linked, monitored runner passes
a fresh reference through `app.run/1` and `member.verify/1`. The
[inert adapter](inert_provider.erl) consumes the matching process-local
slot and records the argument, count and synthetic outcome. The runner
checks the reference, clears its private state and reports the observed
outcome separately from the compiled return. The owner requires exactly
one matching observation before the cutoff and normal runner termination.
The launcher watches the owner independently with a five-second limit.

The pending-load test holds a synthetic member in its OTP load callback.
Both freshness checks pass while the module is pending. The child VM uses
call counters to confirm one atomic load attempt and zero owner or runner
calls. It checks that all three targets and the OTP broker and provider
remain unloaded before releasing the fixture. The counters collect no
arguments. The callback belongs only to the test fixture and never enters
the approved batch.

The reuse test probes the inert adapter separately in a disposable VM.
No real grant, store, entropy provider or broker participates. Synthetic
observations establish call routing only. Live commit receipts, setup and
verification drains, domain loss and provider shutdown require the separate
[checked OTP path](checked_otp.md). To roll back this gate, revert the inert loader,
fixture, tests, notes and checker snapshot refactor together.
