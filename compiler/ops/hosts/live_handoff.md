# Checked handoff with a live OTP provider

[Phase 2C.2](https://github.com/gonz0w/Ternlo/issues/65) exercises one local
issuance and verification sequence in a disposable, non-distributed VM. Use
only the synthetic workspace and recipient. Never supply credentials or enable
tracing. From `compiler/` run

```sh
mix format --check-formatted ops/hosts/{live_handoff,live_handoff_vm,handoff_broker,provider_loader,provider_check,otp_provider}.exs
mix test --warnings-as-errors test/checked_handoff_test.exs test/handoff_broker_test.exs test/cross_request_test.exs test/checked_otp_test.exs test/provider_loader_test.exs test/provider_check_test.exs test/otp_broker_test.exs test/offline_broker_test.exs test/ecosystem_test.exs
```

## Approval and execution

The [launcher](../../test/checked_handoff_test.exs) uses the same literal
forwarders and permissions as the [model experiment](checked_handoff.md).
The local `ternlo-handoff-otp-1` profile independently pins the [child](live_handoff_vm.exs),
[host](live_handoff.exs), [adapter](live_handoff_provider.erl), [broker](handoff_broker.exs),
[transition rules](cross_request.exs) and [provider](otp_provider.exs).
The loader checks artifacts and forwarders before atomic load. The child
loads the live host scripts only after admission. Pins assume a trusted,
unchanged checkout and installed toolchain throughout each run.

The broker owns one disposable record and serializes lifecycle transitions
using the offline model with elapsed monotonic milliseconds. It derives the
caller from each local GenServer request. The trusted runner consumes its
local slot before dispatch. Only the slot reference and typed result cross
the checked boundary.

1. Runner A invokes checked issuance. The existing OTP provider generates
   fresh material and keeps the verifier and synthetic recipient under
   separate keys. A staged result permits a conditional store commit.
   The broker waits for a matching provider drain before replying.
2. A checks its receipt and exact compiled result before releasing once.
   The owner waits for normal exit and collects the installed presentation
   once before creating runner B.
3. B gets its own verification grant bound to the incoming presentation.
   The broker resolves the expected record and presented input separately.
   The provider compares them inside its vault. Renewal requires provider
   success and current store eligibility. B must still confirm its own
   receipt and obtain a timely decision. Revocation can preserve historical
   commit evidence while denying that decision.
4. The guard requires normal exits and cooperative shutdown. A successful
   trace has two distinct runners, three writes, one delivery and two drains.
   Each drain matches the provider key, job, fresh tag and expected record
   count. Revocation or loss of an unreleased candidate also prunes material.

## Interpreting results

The host sets each two-second deadline before granting authority. The
independent guard allows five seconds for the sequence after loading and
one further second for forced cleanup. A drain has a one-second limit.
Expired work cannot authorize a result. No mutation is retried.

| Output | Evidence |
| --- | --- |
| `not_started` | Admission failed before live host startup. |
| `live_verified` | Both checked calls and final shutdown succeeded. |
| `live_denied` | A denial scenario produced its expected counts and clean shutdown. |
| `unavailable` | Setup or required completion evidence failed. |
| `unknown` | Dispatch was possible and confirmation was lost. |
| `committed_undelivered` | A commit was confirmed but successful completion could not be established. |

[Broker tests](../../test/handoff_broker_test.exs) exercise interrupted staging,
same-store replacement, revocation with pending work and provider loss.
Scripted guard tests isolate setup, possible submission and lost confirmation.
The fixture assumes trusted local processes. It provides no public grants,
durable storage, browser transport, application write authority or deployment
approval. Checked rotation, logout and a replacement backend remain separate.
