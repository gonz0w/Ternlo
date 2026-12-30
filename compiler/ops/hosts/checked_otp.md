# Checked verification with a live OTP provider

[Phase 2B.2](https://github.com/gonz0w/Ternlo/issues/47) connects the
[checked workspace](provider_check.md) to the [OTP broker](otp_broker.md)
in a fresh local VM. Use synthetic inputs only. Never use credentials or
enable tracing. There is no listener, browser, shared database or public
compiler option.

From `compiler/` run

```sh
mix format --check-formatted ops/hosts/{checked_otp,otp_broker,otp_domain,otp_vm,provider_loader,provider_check}.exs
mix test --warnings-as-errors test/checked_otp_test.exs test/provider_loader_test.exs test/provider_check_test.exs test/otp_broker_test.exs test/offline_broker_test.exs test/ecosystem_test.exs
```

## Approval and execution

The [test launcher](../../test/provider_loader_test.exs) provides a local
baseline for the trusted checkout and installed toolchain. The
[child](otp_vm.exs) requires the OTP profile, which pins the broker, domain,
provider, bootstrap and [fixed adapter](checked_provider.erl) separately
from the inert profile. The [loader](provider_loader.exs) uses the same
snapshot, lock, operator and artifact checks as the [inert path](provider_loader.md).
It requires the adapter to call only the host verification function plus
OTP metadata. It loads all three binaries together before loading the broker
scripts. The tests assume the checkout and installed tools remain unchanged
throughout the run. These local test pins give no deployment approval.

The [host](checked_otp.exs) starts a fresh owner, one broker and its linked
provider, and a single runner. A separate process monitors all four before
allowing setup. The runner prepares a synthetic session, checks its receipt
and releases it once. The owner waits for setup cleanup and checks one
write before granting a separate verification in the new generation.

The same runner calls compiled `app.run`, which calls `member.verify` and
then `std.provider.verify`. The argument is a fresh reference. The runner
keeps the corresponding broker and operation in a private single-use slot.
Only the original caller can query the matching receipt. A verification
commit renews idle time without extending the absolute session lifetime.
It requires no second release. The owner checks a second drain and two
total writes. The denial fixture revokes the grant before dispatch and
requires one setup write with no verification read or write.

## Completion and evidence

Each operation has one monotonic two-second cutoff set before its grant
request. Queue time counts. The runner and owner reject equality. The
owner can fence expired work and wait briefly for a receipt without
extending eligibility. No operation is retried. A separate five-second
watchdog bounds the run after loading. It can force teardown and wait
up to one further second for termination. Forced teardown cannot succeed.

| Child result | Evidence |
| --- | --- |
| `not_started` | The profile failed admission before broker loading. |
| `verified` | The checked return, tagged outcome and receipt agreed in time. Both drains completed and all monitored processes stopped normally. |
| `denied` | The revoked operation had an uncommitted receipt and made no verification write. |
| `committed_undelivered` | A commit was confirmed but delivery or teardown failed. |
| `unknown` | The host lacks conclusive confirmation. Never infer rollback. |
| `unavailable` | Setup, service or delivery failed without a confirmed verification commit. |

The [ordering tests](../../test/checked_otp_test.exs) use separate scripted
monitors and a virtual clock to cover lost reports, delayed shutdown, stale
drains, cancellation and expiry. The compiled VM tests exercise renewal and
revocation with real local OTP processes. They do not establish durable
sessions, browser proof validation, production isolation or native call
interruption. Revert this integration together with its private broker
extensions to return to the inert fixture.
