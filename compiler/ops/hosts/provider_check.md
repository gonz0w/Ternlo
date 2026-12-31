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

The check-only entries return no checked code and perform no lowering,
loading, grant issuance or provider calls. The separate
[inert binding](provider_loader.md) consumes the same private snapshot only
after approval. The [checked OTP host](checked_otp.md) uses a separate execution profile.

## Verification-only source admission

[Issue #90](https://github.com/gonz0w/Ternlo/issues/90) exercises the source
part of the [admission proposal](https://github.com/gonz0w/Ternlo/issues/3#issuecomment-8256475940).
The [separate checker](source_admission.exs) has no loader or CLI entry.
Run its [synthetic fixtures](../../test/source_admission_test.exs) from
`compiler/` with the project toolchain.

```sh
mix format --check-formatted ops/hosts/source_admission.exs test/source_admission_test.exs
mix test --warnings-as-errors test/source_admission_test.exs test/provider_check_test.exs test/ecosystem_test.exs
```

The trusted driver selects `:verify_v1` explicitly. Only a local `app`
and its one workspace member `sessions`, both at 1.0.0, qualify. Each
has a single `src/main.ternlo` file. The member has no dependency of
its own. Both declare exactly `provider_verify` and the root allows
exactly that permission for `sessions`. The checker compares both
complete manifests against this fixed policy. It never adds the name to
ordinary compiler permissions or invokes the registry solver.

The member receives the declaration-only provider signature, opaque
grant and closed error type. The root receives the same type nodes and
the checked member signature only. The checker compares headers before
alias rewriting and uses the ordinary semantic checker on both bodies.
The only accepted calls are `app.run(g)` returning `sessions.verify(g)`
and `sessions.verify(g)` returning `provider.verify(g)`. Both must be
effectful and return the unchanged Result. This narrow rule relies on
one parameter and no intermediate bindings.

### Review and checking

1. `SourceAdmission.review(root, :verify_v1)` returns
   `{:review, bytes}` for a conforming candidate. These are canonical
   format-1 lock bytes. Review neither writes nor approves files.
2. The driver must separately review the source snapshot, lock, profile
   and declaration. The fixture independently constructs the expected
   graph and simulates local approval in its own temporary directory.
3. `SourceAdmission.check(root, :verify_v1, pins)` requires the exact
   profile and declaration digest, matching lock bytes, the local
   approval receipt and a mandatory matching `TERNLO_APPROVED_LOCK`
   digest supplied independently by the operator. A valid source edit,
   even a whitespace change, needs a new matching lock and approval.
4. The only check results are `:source_conformant` and
   `{:error, stage}`. Policy and semantic failures precede lock checks.
   Neither result carries checked code or grants runtime authority.

The test driver checks ordinary behavior before and after profile use.
A trace uses parsing as its positive control and observes compiler,
loading and host entry points on success and rejection. Host and target
module presence is checked separately. These tests assume a trusted
driver, static synthetic files and a pinned compiler. They do not prove
artifact identity, compiled forwarding or host behavior. Those need
separate admission and execution reviews.
