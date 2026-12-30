# Offline OTP provider experiment

[Phase 2A](https://github.com/gonz0w/Ternlo/issues/40) follows the
[provider design](https://github.com/gonz0w/Ternlo/issues/3#issuecomment-8198999664).
The test uses local OTP processes and ephemeral synthetic data only.
Never send credentials or enable tracing. No listener, persistent storage,
external provider, Ternlo grant or package approval is involved.

From `compiler/` run

```sh
mix format --check-formatted ops/hosts/otp_broker.exs ops/hosts/otp_domain.exs ops/hosts/otp_provider.exs test/otp_broker_test.exs
mix test --warnings-as-errors test/offline_broker_test.exs test/otp_broker_test.exs
```

The [Phase 1 model](offline_broker.md) remains a separate scripted reference.
It can present an unreleased proof in a fixture. The OTP experiment requires
a successful handoff for both session and proof presentation.

## Boundaries

- The [broker](otp_broker.exs) starts one linked, monitored provider. Only
  the owner grants a local caller one action for store A or revokes it.
  The caller can cancel. One pending job and at most 32 grants including
  closed receipts bound a run. Busy preparation preserves an unused grant.
- The [domain](otp_domain.exs) records the recipient, current session and
  proof generation, opaque slot references and receipts. It samples local
  monotonic milliseconds through the broker. A request lasts at most 2 s.
  Session idle expiry is 2 s, capped at 8 s from issue. Equality expires.
  A tagged timer handles inactivity. Neither origin nor expiry is portable.
- The [provider](otp_provider.exs) alone holds the live table. It stages 32
  bytes from OTP strong randomness and keeps a separate SHA-256 digest.
  A bounded digest history rejects reuse across purposes. A presentation
  reads the synthetic recipient slot and computes a fresh digest for
  fixed-length OTP comparison with the selected record. The proof purpose
  models one fixed action. No bytes or digests are returned. Local process
  isolation assumes trusted BEAM code. No memory erasure guarantee is made.

The [checked OTP host](checked_otp.md) also uses this private broker.
Its owner can supply an absolute monotonic grant cutoff. The broker checks
the remaining budget at dispatch. A separate owner-only finish operation
requires a live domain with no pending job or drain and requests a normal
provider exit. The original close operation remains available for teardown.

## Ordering and loss

The broker serializes decisions. A private job reference identifies the
staging slot before the provider starts. A successful response installs
the record and receipt in one transition. The caller can release an issued
candidate once. Release gives the synthetic recipient permission to present
the slot. No external delivery occurs. Cancelling an undelivered rotation
discards the replacement and leaves the old generation invalid. A receipt
confirms the mutation only. Never infer cancellation from a call timeout.

Revocation fences work before acknowledgement. A separate drain tag and the
job identity bind cleanup. The broker sends the provider its live slot set
after ending a job or removing a slot. With one ordered sender, the provider
processes that cleanup after the work even when the broker ignores a late
result. The provider prunes before reporting its retained count. No new
preparation starts until the latest matching acknowledgement. The count
in owner statistics reflects the last acknowledged cleanup.

Provider loss, clock regression or a missed 1 s drain deadline invalidates
the domain. Only sanitized outcomes remain available for reconciliation.
Owner exit ends the pair. Broker failure cannot restart a provider. The
[test watchdog](../../test/otp_broker_test.exs) monitors both processes
separately and fails after 5 s if it cannot confirm termination. Logical
revocation is independent of physical cleanup. A watchdog cannot guarantee
that a native call has returned.

## Evidence limits

The live suite uses OTP generation, comparison, process monitors and timers.
Suspending the provider at a message boundary exercises delayed work.
Separate model fixtures supply virtual instants, scripted replies, failures
and fixed markers without changing the live entry point. No tests establish
entropy quality, timing resistance, native interruption or real transport.
The experiment makes no change to the checked language or its release.
Remove the three host scripts, this note and the focused test to roll back.
