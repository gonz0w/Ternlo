# Offline checked package experiment

[Phase 2B.1](https://github.com/gonz0w/Ternlo/issues/43) checks the
[verification proposal](https://github.com/gonz0w/Ternlo/issues/3#issuecomment-8202324143)
using a disposable workspace created by the [tests](../../test/provider_check_test.exs).
From `compiler/` run

```sh
mix format --check-formatted ops/hosts/provider_check.exs test/provider_check_test.exs
mix test --warnings-as-errors test/provider_check_test.exs
```

The root imports only `member`. Its public `run` forwards the original grant
to `member.verify`. The member imports only `std.provider` and forwards the
same argument to `provider.verify`. Each function takes one `VerifyGrant`
and returns the unchanged `Result<Unit, ProviderError>`. Both manifests
declare exactly `provider_verify` and the root allows it for that member alone.

The [private checker](provider_check.exs) reads this fixed graph directly.
It compares parsed declarations before aliases disappear. It supplies a
bodyless, effectful function signature, an opaque grant and a closed error
type directly to ordinary semantic checking. It then checks the resolved
signatures and single tail calls. Neither the project cache nor the registry
solver participates. Only these two bodies qualify. This restriction says
nothing about general linearity or the safety of arbitrary packages.

Resolution writes a format 1 lock and returns its digest. Offline verification
rechecks both sources, lock bytes, approval receipt and any operator pin.
The tests simulate review by writing a digest in their own temporary directory.
The lock records the imported name and the package hashes. It cannot approve
a future host, adapter or executable profile. The normal package commands
continue to reject this capability.

No checked entries leave the experiment. It performs no lowering, loading,
grant issuance or provider calls. The [OTP experiment](otp_broker.md) remains
separate. Any execution experiment needs independent review and caller-side
receipt confirmation before the runner exits. A lost confirmation leaves
the outcome unknown. To remove this experiment, remove the script, its test
and this note and revert the shared lock helper extraction.
