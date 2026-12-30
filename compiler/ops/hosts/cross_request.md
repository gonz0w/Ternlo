# Offline cross-request model

[Phase 2C.1](https://github.com/gonz0w/Ternlo/issues/60) tests the
[handoff proposal](https://github.com/gonz0w/Ternlo/issues/3#issuecomment-8207820854)
with synthetic markers only. The [tests](../../test/cross_request_test.exs)
load the [model](cross_request.exs) directly. From `compiler/` run

```sh
mix format --check-formatted ops/hosts/cross_request.exs test/cross_request_test.exs
mix test --warnings-as-errors test/cross_request_test.exs
```

## Reading a trace

The test driver owns time, request identities, the order of events and fault
injection. Each step returns a reply and the next state. Only the driver can
inspect this state. Never supply credentials. A fresh model starts at time
zero with an empty store. The mutation count is also the store version, even
when the record is absent. Fresh references distinguish grants, generations,
verifiers and presentations across runs.

1. The owner grants A one issuance attempt for the sole synthetic recipient.
   Commit writes an inactive candidate. A reads its own receipt. Release
   models a trusted runner confirming checked success and atomically activating
   the record and installing the presentation. This is the second write and
   the only delivery.
2. Acknowledgement and exit allow B to enter. Exit before release discards
   the candidate. After installation, a lost acknowledgement leaves the
   session active but blocks admission until the owner reconciles the exact
   delivery. An uncertain write ends the domain on either side of commit.
   Counters let the test distinguish those traces without permitting a retry.
3. B supplies a presentation when granted a verification attempt. The fake
   provider binds that marker to a separate verifier. Changing the recipient
   later cannot change B's input. A successful conditional renewal changes
   the version while preserving the generation and absolute deadline.
   Decision requires the matching receipt and current version. Revocation
   can leave a historical commit visible while preventing a successful decision.

Each request identity gets one grant. At most 32 grants, one pending job,
one provider binding and one delivery slot exist per domain. Logical time
uses milliseconds. The sequence ends at 10,000, each grant lasts at most
2,000, and idle renewal is capped by the original 8,000 lifetime. Expiry
wins ties. Owner loss or an invalid clock sample discards the domain.

## Limits

Events stand in for authenticated calls, monitored exits and checked returns.
Cleanup is synchronous. There are no workers or asynchronous drains here.
The [checked OTP experiment](checked_otp.md) remains separate. Actual caller
identity, tagged drain ordering, watchdogs and checked execution across
runners still need live verification. This model supplies no entropy, durable
store, browser transport or authority for application writes.
