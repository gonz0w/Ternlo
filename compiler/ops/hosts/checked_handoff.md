# Checked handoff against the offline model

The first [Phase 2C.2 experiment](https://github.com/gonz0w/Ternlo/issues/65)
executes two compiled calls in separate monitored processes in a fresh local
VM. The [offline model](cross_request.md) supplies all provider responses.
Use synthetic workspaces only. Run from `compiler/` with the pinned toolchain.

```sh
mix format --check-formatted ops/hosts/{provider_check,provider_loader,checked_handoff,handoff_vm}.exs test/checked_handoff_test.exs
mix test --warnings-as-errors test/checked_handoff_test.exs test/cross_request_test.exs test/provider_loader_test.exs test/provider_check_test.exs
```

## Admission

The [test launcher](../../test/checked_handoff_test.exs) constructs a local
baseline and passes it to the [child](handoff_vm.exs). The private
`ternlo-handoff-model-1` profile accepts only the two literal forwarders
in each of the root and member. Both declare issue and verify permissions.
The root must also allow the member both actions. Ordinary manifests and
the [single-runner OTP profile](checked_otp.md) retain their own rules.

The [checker](provider_check.exs) requires distinct opaque grant types,
effectful calls and explicit Result returns. The [loader](provider_loader.exs)
checks the snapshot, approval, compiler, runtime, host, model and fixed
[adapter](handoff_provider.erl). On the pinned BEAM it also checks that each
forwarder calls its own target. Swapping the two targets preserves the import
list and must still fail. The child loads the three binaries together before
starting the [host](checked_handoff.exs). Rejected admission yields
`not_started`. These local pins assume trusted files and tools throughout.

## What the result establishes

The owner grants each runner one action with a two-second deadline. The
adapter consumes a process-local slot before requesting work. Only a fresh
reference enters the checked code. The owner matches the tagged report to
the PID, checked return and model receipt. It models delivery and acknowledgement
and waits for A's normal exit before creating B. B gets a fresh verification
grant bound to the selected presentation.

- `model_verified` requires three writes (stage, activate and renew), one
  delivery and two distinct terminated runners.
- `model_denied` requires the expected denial and counts for missing or
  unrelated evidence, a transferred reference, a wrong action or revocation.
- `model_failed` indicates an incomplete or unexpected trace.

Receipt checks, release and acknowledgement are owner-driven model events.
There is no live entropy, OTP provider, asynchronous drain, durable store or
browser transport in this profile. A live experiment needs its own pins,
caller-authenticated receipts, tagged drain confirmation and an independent
watchdog for uncertain completion and shutdown. Model success cannot authorize
an application write.
