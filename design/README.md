# Ternlo · Language specification

Working draft 0.7 · Ternlo is a security-first concurrent language targeting BEAM. The command is `ternlo` and source files end in `.ternlo`. The [compiler guide](../compiler/README.md) describes the implemented subset. Treat unimplemented designs as proposals. [GitHub Issues](https://github.com/gonz0w/Ternlo/issues) owns live work.

New here? [Write a first program](../docs/start.md) or [follow the design decisions](../docs/decisions.md) from typed failures to crash recovery. For M19, see [event compatibility](m19-events.md), [persistent actors](m19-persistent.md), [discovery](m19-discovery.md), [mailboxes](../examples/mailbox/README.md) and [transfers](../examples/durable/saga/README.md).

The [M18 implementation profile](m18.md) covers durability and recovery on top of the [M17 compiler and runtime](m17.md).

## Decisions already made

- Use braces and expression-oriented functions, with pipelines.
- Check types statically and infer them extensively.
- Require capabilities for privileged operations and isolate untrusted packages.
- Design for secure, concurrent applications. Target BEAM first.

## Locked core syntax and semantics

1. Bind names with immutable `let`.
2. Write lambdas with `=>`. Allow `.field` for unambiguous field projections.
3. Declare expected failure with `T ! E`, represented by `Result<T, E>`. Propagate with `?`.
4. Pass capabilities explicitly. Offer optional, compiler-enforced `pure` functions.
5. Keep local values immutable. Actors own evolving state and replace it through immutable transitions.

## Locked composition decisions

1. Use `<T>` for generics and infer arguments at call sites.
2. Combine bounds with `<T: Sequenced + Sendable>`.
3. Declare conformance explicitly with `impl Interface for Type`.
4. Call interfaces by name, directly or through pipelines.
5. Compose types and behavior without inheritance.
6. Use one module per file and dotted imports.
7. Default to private. Export with `pub` or hide representation with `pub opaque`.
8. Use first-class `actor`, `on` and `ask` declarations.
9. Commit state transitions with `next` or `reply`.
10. Use a structured task library initially.
11. Declare supervision trees backed by explicit capabilities.
12. Expire instance handles on restart. Offer optional stable service handles for new calls.

See [Composition](composition.md) for the worked example. Detailed spellings and policies beyond these decisions remain provisional.

## Locked data and resource decisions

1. Use arbitrary-precision integers.
2. Use binary64 for Float.
3. Provide a standard Decimal type.
4. Require explicit numeric conversions.
5. Include duration literals and first-class time types.
6. Provide immutable lists, maps, sets and tuples.
7. Provide vectors and streams through the standard library.
8. Return Option for collection access where the item may be missing.
9. Require exhaustive matches and support nested patterns and ranges.
10. Allow only pure match guards.
11. Keep a small fixed operator set.
12. Omit user-defined operator overloading initially.
13. Truncate integer division toward zero and offer checked alternatives.
14. Support UTF-8 strings, interpolation, multiline literals and raw literals.
15. Expose byte, Unicode scalar and grapheme operations explicitly.
16. Use BEAM garbage collection.
17. Scope resource leases with using blocks.
18. Check at compile time that leases cannot escape their scope.
19. Release in reverse order. Surface release failure after success. Preserve an earlier operation error and record secondary cleanup failures in redacted diagnostics.
20. Enforce explicit runtime budgets and use stronger OS isolation where necessary.

See [Values and resource lifetimes](values.md) for examples and proposed library details.

## Locked control flow and compilation decisions

1. Use expression-oriented if and match.
2. Omit general early return initially.
3. Iterate with immutable for bindings.
4. Support break and continue.
5. Accumulate through collection operations and tail recursion.
6. Guarantee stack safety for eligible direct tail calls.
7. Defer while loops.
8. Write comprehensions as `[for x in items if condition => expression]`.
9. Require pure comprehension filters and projections.
10. Make functions and closures first-class values.
11. Omit function overloading initially.
12. Allow trailing parameters with compile-time constant defaults.
13. Require named overrides for optional arguments.
14. Extend behavior through module functions and pipelines.
15. Use compiler-recognized @ attributes.
16. Write documentation comments with ///.
17. Use compiler-controlled derivation.
18. Make generated code inspectable and fully checked.
19. Defer unrestricted user macros.
20. Limit compile-time evaluation to bounded deterministic constant expressions.
21. Deny ambient system access during compilation.
22. Prevent arbitrary dependency execution during compilation.

See [Control flow and compilation](flow.md) for examples.
## Locked production decisions

1. Use typed domain-specific errors.
2. Recover from internal process faults through supervision.
3. Represent unknown distributed outcomes explicitly.
4. Convert error types explicitly with map_error.
5. Keep bounded diagnostic context separate from typed errors.
6. Provide human-readable structured diagnostics.
7. Assign stable searchable diagnostic codes.
8. Include an official test runner.
9. Include property testing in standard tooling.
10. Support expected compilation failure fixtures.
11. Give actor tests isolated supervision and controllable time.
12. Support source-level, actor-aware debugging.
13. Restrict production debugging by default.
14. Require capabilities for structured logging.
15. Combine compiler checks and runtime redaction for sensitive logs.
16. Integrate OpenTelemetry-compatible observability.
17. Monitor actors, supervisors and resource usage.
18. Provide an integrated package manager.
19. Lock exact dependency versions and verify artifacts.
20. Require explicit trust decisions and review permission changes.
21. Support Hex through controlled foreign artifacts.
22. Use approved typed Erlang bindings.
23. Provide approved bidirectional Elixir wrappers.
24. Validate foreign values at runtime boundaries.
25. Require explicit trust or OS isolation for native extensions.
26. Bundle target-specific OTP releases.
27. Use hardened production defaults.
28. Support readiness, draining and graceful shutdown.
29. Start with rolling and canary deployments.
30. Defer hot code replacement until state migration is designed.

See [Production services](production.md) for examples.
## Locked platform and identity decisions

1. Match binary data with `<< >>` patterns.
2. Declare field width, signedness and byte order explicitly.
3. Require exact matches with bounded dynamic lengths.
4. Start with checked library encoders.
5. Defer sub-byte fields until byte patterns are stable.
6. Pass remote service capabilities as `Remote<T>`.
7. Authenticate and encrypt distributed communication.
8. Disable native Erlang distribution by default.
9. Configure and authorize service discovery explicitly.
10. Version and validate distributed message schemas.
11. Require deadlines and represent unknown outcomes.
12. Bind typed SQL files through generated functions.
13. Check queries against offline schema snapshots.
14. Bind SQL parameters with checked types.
15. Scope database capabilities.
16. Support PostgreSQL first.
17. Provide HTTP through an official library.
18. Use typed handlers and declarative routes.
19. Bound requests and apply secure web defaults.
20. Add real-time web packages after the HTTP foundations.
21. Keep the prelude small and layer the standard library.
22. Put data first in pure operations and authority first in privileged ones.
23. Version official ecosystem packages independently.
24. Generate searchable offline documentation.
25. Type-check examples and run them only through explicit tests.
26. Maintain EBNF as the official grammar.
27. Require parser fixtures before grammar stabilization.
28. Name the language Ternlo.
29. Use `ternlo` as the CLI command.
30. Use `.ternlo` as the source suffix.

[Protocols and services](services.md), [grammar](grammar.md) and [identity](naming.md) describe these decisions.

## Locked compiler and implementation decisions

1. Accept the 18 consistency resolutions in the final review.
2. Use rank-1 polymorphism and bidirectional inference.
3. Give declared types nominal identity.
4. Keep local bindings monomorphic initially.
5. Instantiate named generic functions automatically.
6. Track pending Result obligations.
7. Track purity and captured authority separately.
8. Check scope identities and nonescaping leases.
9. Adopt the eight security invariants.
10. Verify Linux first for untrusted workers.
11. Benchmark against equivalent Erlang and Elixir programs.
12. Use native BEAM values with private layouts.
13. Use semantic versioning and language editions.
14. Bootstrap in Elixir.
15. Use Mix initially.
16. Target OTP 29 first.
17. Write the lexer by hand.
18. Use recursive descent and precedence parsing.
19. Lower to a typed compiler-owned IR.
20. Generate Erlang abstract forms.
21. Separate compiler and runtime.
22. Execute the binary decoder first at M3.
23. Target M5 for the 0.1.0 developer preview.
24. Follow the M0 through M7 roadmap.
25. Revisit self-hosting after stabilization.

## Phase 1

**148 approved decisions** across four founding choices and seven groups of 5, 12, 20, 22, 30, 30 and 25. The numbered decisions govern when an illustrative example disagrees.

- [Final design review](final-review.md) covers consistency, enforcement, performance and compatibility.
- [Type system](types.md) specifies inference and checking rules.
- [First compiler and roadmap](roadmap.md) defines the approved scope, architecture and acceptance criteria.

[Syntax](syntax.md), [Security](security.md) and [Review cases](review.md) track the supporting rules.

## One feature, end to end

Imagine a support service that lets a third-party package suggest a ticket category. The package needs a short summary. It has no reason to see the customer's address, write to the database, or contact the internet.

```rust
module tickets.schema

pub type Category {
    Billing,
    Delivery,
    Other,
}

pub type Summary = String where length in 1..=240
```

The service and its clients import the shared schema so that the schema never depends on the service.

```rust
module tickets

import tickets.schema.{Category, Summary}
import app.{Inbox, TicketId, TicketWriteError}
import plugins.triage.{Classifier, PluginError}

pub type RouteError {
    InvalidSummary,
    Classification(PluginError),
    Save(TicketWriteError),
}

pub fn route(
    inbox: Inbox,
    classifier: Classifier,
    id: TicketId,
    raw: String,
) -> Category ! RouteError {
    let summary = Summary.parse(raw).ok_or(InvalidSummary)?
    let category = classifier.classify(summary).map_error(Classification)?
    inbox.assign(id, category).map_error(Save)?
    category
}
```

Assume the host owns the shared schema. The generated classifier client accepts a Summary and returns Category ! PluginError. The host's Inbox handle permits category assignment only for tickets in the caller's authorized scope. Neither handle is passed into the isolated package. The user-facing API hides the wire protocol.

Follow the data through four decisions.

1. A bad length stops execution before any external call. Length says nothing about confidentiality. The caller must be authorized to disclose this text to the classifier.
2. The host sends only the summary over a bounded channel. The plugin can still lie. A well-formed category is a suggestion suitable for routing, never evidence of identity or authorization.
3. The host checks the reply against the schema. A malformed reply, timeout or worker crash becomes a typed failure. No assignment happens on these paths.
4. The trusted host writes to the supplied ticket. A write timeout can mean unknown completion. Retry requires an idempotent operation or reconciliation.

Remove the classifier parameter and the function loses its way to call that plugin. Remove the inbox parameter and it loses its way to persist the result. This property depends on controlling imports, global state, closures and foreign calls as described in the security model.
