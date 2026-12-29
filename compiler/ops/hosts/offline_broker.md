# Offline broker experiment

[Phase 1](https://github.com/gonz0w/Ternlo/issues/36) tests the
[scoped provider proposal](https://github.com/gonz0w/Ternlo/issues/3#issuecomment-8197697166)
with one trusted local process, one disposable store and synthetic integer
markers. Never supply credentials. No runtime grant, listener, package
declaration or persistent state is involved.

From `compiler/`, run

```sh
mix format --check-formatted ops/hosts/offline_broker.exs test/offline_broker_test.exs
mix test --warnings-as-errors test/offline_broker_test.exs
```

The [tests](../../test/offline_broker_test.exs) load the
[experiment](offline_broker.exs) directly. The release does not need this
module. Removing these files and their test rolls back the experiment.

## Ordering

The launcher controls the provider outcomes and two logical clocks. It
grants one operation to a local process for store A. Broker calls check
the calling process. The launcher can revoke and the caller can cancel.
Each completed call is a test barrier. The order in which the broker
processes events decides races. Sending a message or timing out at the
client does not establish that a cancellation took effect.

1. The designated caller prepares a matching operation. One pending slot
   holds its fresh reference. A busy slot leaves an unused grant intact.
2. The launcher supplies a scripted result for that reference. A successful
   transition commits the change and receipt together. A failed attempt spends
   its grant. Late or duplicate results cannot target a replacement job.
3. Issue, rotation and proof creation leave a candidate awaiting handoff.
   Only the designated caller can take it. The sink counts delivery once
   and returns a status. No marker crosses the handoff. The original caller
   can reconcile the commit through a receipt even after losing a reply.
   This reports the committed mutation only. It cannot repeat delivery.
4. Acknowledged revocation or cancellation retires the operation before
   another call can proceed. A prior commit stands. Logout, expiry and
   rotation invalidate the session generation. Replacing or consuming
   a proof invalidates its outstanding handoff and presentation grants.

The clocks start at 10. The request deadline is exclusive. The session
clock has a five-tick idle window capped at twelve ticks from issue.
Expiration applies at equality. Advancing either clock backwards or losing
the clock ends the domain. Caller exit retires live operations. Owner exit
ends the broker. A fresh broker accepts no old references. Time advances
only at explicit barriers, so a stalled fixture needs its driver to advance
time, cancel or stop. The 32-operation lifetime limit includes retired
receipts. Exhaustion denies new work and preserves earlier receipts.

## Evidence limits

The launcher scripts provider completion after authorization. Issued markers
must be fresh across the run. The equality checks exercise purpose and
generation binding only. They cannot verify entropy quality or real secret
handling. The model counts successful store transitions separately from
expiry cleanup. Owner-only counters and redacted status support inspection.
Trusted local code can inspect a BEAM process directly. No sandbox is
claimed. Real transport, durable clock continuity, external store atomicity,
runtime purity checks and package approval require separate evidence.
