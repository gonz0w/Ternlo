# Phase 0.7 · Production services

The [30 production decisions](README.md) are locked. Commands, diagnostic codes, schemas and APIs are design examples. The CLI name is ternlo. Track implementation in the [roadmap](roadmap.md).

## One failure, nine decisions

A dashboard worker submits an alert to an existing Elixir delivery service. The service accepts the alert, but its reply arrives after the deadline. The worker sees a timeout. Restarting the worker cannot tell us whether the alert was delivered.

Assume a durable job record and a provider that supports lookup by a stable submission key. Persist intent and the key before dispatch. A replacement worker reconciles pending attempts before sending anything again. If the provider offers neither lookup nor idempotency, surface an unresolved outcome to an operator. Never promise exactly-once effects from supervision alone.

## 1. Error architecture

```rust
module dashboard.outcome

pub type DeliveryError {
    Rejected,
    UnavailableBeforeSend,
    OutcomeUnknown,
}

pub type Decision {
    Stop,
    RetryWithinBudget,
    Reconcile,
}

pub pure fn decide(error: DeliveryError) -> Decision {
    match error {
        Rejected => Stop,
        UnavailableBeforeSend => RetryWithinBudget,
        OutcomeUnknown => Reconcile,
    }
}
```

Use closed error variants for each public operation. Keep Option for ordinary absence. Preserve ? and explicit map_error conversions. A module can change internal providers without exposing their exceptions in its public API. Do not introduce a universal string error or a second exception mechanism.

| Event | Surface | Owner |
|---|---|---|
| No alert is due | None | Scheduler |
| Known rejection | Err(Rejected) | Caller corrects or drops the job |
| Positive evidence that nothing was sent | Err(UnavailableBeforeSend) | Caller checks deadline, attempts and backoff |
| Timeout, invalid reply or disconnect after possible dispatch | Err(OutcomeUnknown) | Reconciler checks durable state |
| Broken internal invariant | Process fault | Supervisor applies its restart budget |
| Invalid required startup grant | Startup failure | Deployment controller withholds readiness |

The adapter maps transport errors according to dispatch evidence. The application owns retry policy. Even a crash before recording a result leaves an outstanding intent. A definitive provider lookup can resolve it. An inconclusive lookup keeps it pending.

Keep a separate bounded diagnostic record for stage, stable reason code, trace ID and approved cause codes. Preserve no arbitrary foreign exception text. Render public responses through an explicit domain mapping. A stable public code such as delivery.outcome_unknown survives message wording changes. Faults and typed failures have different recovery owners.

## 2. Diagnostics

Start with one structured diagnostic model for terminal, editor and CI. Include a stable code, severity, primary source span, related spans, expected and actual types where relevant, an explanation and a suggested action. Automated fixes require unambiguous semantics. Use source locations from before lowering to BEAM. For generated code include the initiating declaration and failing field path.

If the last arm of decide is removed, a useful diagnostic would read as follows.

```text
E2041  Incomplete match in dashboard.outcome.decide
  match error {
        ^^^^^
  DeliveryError.OutcomeUnknown is unhandled.
  The provider may have accepted the alert.
  Add an explicit arm for OutcomeUnknown.
```

The provider-specific sentence is illustrative and would require documentation attached to the variant. The compiler cannot infer business meaning from the name. Do not autofill a retry. A machine-readable form includes the same code and spans. Allow documentation lookup with ternlo explain E2041. Avoid emitting source excerpts containing sensitive literals in shared CI logs.

## 3. Testing

```rust
@test
fn uncertain_delivery_needs_lookup() {
    match decide(OutcomeUnknown) {
        Reconcile => (),
        RetryWithinBudget => assert.fail("unexpected retry"),
        Stop => assert.fail("unresolved job abandoned"),
    }
}
```

This test belongs in dashboard.outcome with the standard assertion module imported. Each test gets an isolated supervision tree, a bounded deadline and explicit test grants. Use fake capabilities for time, transport and storage. An actor tree isolates test state, while untrusted dependencies still require OS isolation. Building discovers tests without executing them. Tests run only under the test command.

| Test kind | Example |
|---|---|
| Unit | Classify the three public failure outcomes |
| Compile-fail | Ignore the dispatch Result and expect a stable diagnostic code |
| Property | For generated event sequences, no second dispatch occurs while the first remains unresolved |
| Actor integration | Accept, delay the reply, advance a fake clock and terminate the worker |
| Adapter contract | Exercise valid, malformed and unexpected foreign terms against the actual pinned library |
| Release smoke | Boot with test grants, verify readiness, drain, stop and inspect redacted outputs |

Record a seed and explicit event schedule where the harness controls them. Shrink failing property cases with synthetic inputs. Do not claim a seed reproduces arbitrary BEAM scheduling. Prefer synchronization on observed events over wall-clock sleeps.

## 4. Debugging

Keep release-matched source maps from generated modules and functions to original files, lines, columns and derivations. Include the build ID so stale symbols fail visibly. Offer local breakpoints, stack inspection and actor views in development. Show queue depth, current operation, restart history and pending request ages before exposing any payload.

Pausing an actor can itself cause timeouts. Mark paused actors in the debugger and keep the rest of the system running by default. Inspect real values only under an explicit development grant. Hide secrets, captured credentials and lease internals. Disable arbitrary expression evaluation, remote shells and live attachment in the production profile. Native crash dumps and raw VM tools sit outside language redaction guarantees. Restrict access and retention independently.

## 5. Logging

Use an explicit Logger capability and declared event schemas. At the owning boundary, emit one actionable outcome event after mapping the failure. Avoid logging every ? as it propagates. Library code can return context without requiring a logger. Pure functions cannot log.

```json
{
  "level": "warn",
  "event": "delivery.outcome_unknown",
  "stage": "await_reply",
  "attempt": 1,
  "next_action": "reconcile",
  "trace_id": "example-trace"
}
```

Allow approved enum values, bounded numbers and generated correlation IDs. Exclude submission keys, recipients, request bodies, arbitrary strings, dynamic field names and raw errors by default. Redact before buffering or export. Reject a secret nested inside a structured field. Ordinary String may still contain personal data. Require a reviewed schema for each free-text field.

Use bounded queues for operational logs. Count dropped events under pressure. Keep required audit records on a separate durable path with an explicit failure policy. Never rely on operational logs as the job ledger.

OTP Logger handles events and metadata from other parts of the VM. Configure handlers and filters at boot, review foreign output and test crash reports separately. A typed application logger alone cannot govern all VM output. See the [OTP logging guide](https://www.erlang.org/doc/apps/kernel/logger_chapter.html).

## 6. Observability

Expose an OpenTelemetry-compatible export boundary for traces, metrics and logs. Keep exporter choice in deployment configuration. See [OpenTelemetry signals](https://opentelemetry.io/docs/concepts/signals/).

| Operator question | Signal |
|---|---|
| How often are outcomes unknown? | Counter of attempts by bounded outcome |
| Are unresolved jobs piling up? | Pending count and oldest pending age from durable storage |
| Where is time spent? | Queue and provider duration histograms |
| Did recovery help? | Supervisor restarts, exhausted budgets and completed reconciliations |
| What happened to one submission? | Correlated dispatch and lookup spans, linked across worker restarts |

Propagate an approved trace context through typed task and actor envelopes. Keep business payloads out of trace attributes. Treat inbound context as untrusted data and never as authority. Link asynchronous reconciliation to the original dispatch. Avoid trace IDs, per-user IDs, raw paths and individual actor IDs as metric labels. Keep labels bounded. Exports need an explicit destination grant and a bounded buffer. Export failure must not trigger a repeat delivery.

## 7. Dependency management

Use project.toml to declare intent and project.lock for the resolved graph. Keep deployment grants and host trust approvals under operator control. Neither a package manifest nor a lockfile can approve its own privileges.

```toml
[dependencies]
alert_client = { version = "1.4.2", source = "internal", mode = "isolated" }
```

The illustrative name identifies the Elixir client packaged behind a restricted worker interface. A deployment grant may allow a specific delivery operation via the broker. The default worker has no direct network access.

1. Resolve explicit sources and compatible versions using data-only metadata. Reject ambiguous sources and conflicting host module names. Keep test tools outside the production closure.
2. Record exact source identities, transitive edges, content digests, target compatibility, generated bindings and worker artifacts. Review changes to trust, native components and requested permissions separately.
3. Fetch in a distinct step with scoped credentials. Verify locked content before use. Frozen CI builds fail on missing inputs or drift. Do not rewrite the lockfile during a build.
4. Compile Ternlo source under the locked constant-evaluation rules. Accept foreign components only as reviewed, pinned artifacts with declared application dependencies. Never run downloaded Mix, Rebar, native build or install scripts as part of ordinary compilation.
5. Default third-party execution to an isolated worker. Approving a component inside the host requires an exact artifact and dependency review. Changed contents invalidate approval. Reject a required worker when isolation is unavailable.

This deliberately limits initial Hex compatibility. Some packages need a separate, explicitly authorized packaging workflow before use. [Mix dependency management](https://hexdocs.pm/mix/Mix.Tasks.Deps.html) supports multiple build managers. Calling that workflow automatically would violate the build decisions.

## 8. Erlang and Elixir interoperability

Offer the same typed adapter contract for both ecosystems. A binding names an exact module, function, arity, artifact, input and output schemas, execution location, effects, deadline behavior and error mapping. Only approved adapter tooling may declare these targets. Ordinary application imports expose typed clients. No runtime module name from user data.

| Example target | Conversion contract |
|---|---|
| Erlang lists:reverse/1 | A bounded proper list of integers in and out |
| Elixir AlertClient.submit/2, hypothetical | Two bounded UTF-8 binaries in, a closed set of tagged replies out |
| Ternlo exported decision function | Generated Erlang and Elixir wrappers validate known tags before calling the typed function |

Erlang modules use names such as lists. The Elixir example uses the BEAM module name Elixir.AlertClient. Verify exports at packaging and include necessary OTP applications and Elixir runtime dependencies. See [Elixir interoperability](https://hexdocs.pm/elixir/erlang-libraries.html), [module aliases](https://hexdocs.pm/elixir/alias-require-and-import.html) and [Erlang lists](https://www.erlang.org/doc/apps/stdlib/lists.html).

The illustrative submission protocol accepts only {ok, receipt_binary} with a validated receipt or {error, rejected} with a documented definitive rejection. A worker checks foreign terms locally, then sends bounded schema data to the host for independent validation. Unknown replies after dispatch yield an internal contract diagnostic and public OutcomeUnknown. A worker exit or missing reply has the same uncertainty. Do not serialize exception terms across the boundary.

Map String to validated UTF-8 binaries and Bytes to arbitrary binaries. Require explicit mappings for charlists, structs, optionals and tagged unions. Do not equate nil with None globally. Reject improper lists, unrecognized tags, invalid constrained values, raw process IDs, functions and capability handles at the ordinary data boundary. Never create atoms from untrusted strings.

Also support explicit exports from Ternlo through generated wrappers with opaque internal layouts. No implicit export of every pub function, no ambient root grants and no exposure of arbitrary actor mailboxes. Host-side foreign code remains trusted. A [native extension failure](https://www.erlang.org/doc/apps/erts/erl_nif.html) can take down its VM. Keep untrusted native components in restricted workers.

## 9. Deployment

Build target-specific OTP releases that bundle the compatible runtime by default. Include application metadata, boot instructions, worker artifacts, lock digest, permission requests, build ID and an inventory of packaged components. Store debugging symbols separately. Keep live secrets and operator approvals outside the artifact. See [OTP release structure](https://www.erlang.org/doc/system/release_structure.html) and [Mix release target requirements](https://hexdocs.pm/mix/Mix.Tasks.Release.html).

Proposed commands, assuming an existing reviewed lockfile and a configured target.

```text
ternlo deps fetch --locked
ternlo check --locked --offline
ternlo test --locked --offline
ternlo release --target linux-x86_64 --locked --offline
```

Offline here disables fetching. Tests require explicit grants and default to no network. A target profile must pin OS, architecture, compatible system libraries and OTP runtime. Build on compatible infrastructure. A target flag alone cannot make a macOS release runnable on Linux.

- **Boot.** Verify artifact identity, policy, configuration, sandbox support and required bindings before handling work. Start the supervisor tree. Distribution and remote debugging remain off by default.
- **Readiness.** Accept traffic when required dependencies and recovery workers are usable. Report degraded telemetry separately. Do not restart a healthy VM solely because an external service is slow.
- **Upgrade.** Start a small canary, compare failure rates and pending job age, then roll forward. Maintain compatibility with the previous job schema and submission keys. Defer live code replacement.
- **Drain.** Withdraw readiness, stop new work and allow in-flight calls to finish within a deadline. Persist unresolved work for reconciliation. Stop children in dependency-aware order.
- **Rollback.** Restore the prior approved artifact only if it can read current durable state. Never assume a binary rollback undoes a database migration or provider side effect.

## Acceptance walkthrough

Simulate a provider accepting a job and dropping the response. Verify one dispatch, one pending record and no immediate retry. Kill the worker and roll out a new release. The replacement queries status using the original key. A confirmed acceptance closes the pending record without another dispatch. An inconclusive lookup leaves a visible pending job. Repeat while the telemetry exporter is unavailable and compare the business outcomes. These are future acceptance cases, not executed tests.
