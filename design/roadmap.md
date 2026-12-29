# Ternlo · First compiler and implementation roadmap

Historical design and acceptance record through M15. See the [M18 implementation](m18.md) and [GitHub milestones](https://github.com/gonz0w/Ternlo/milestones) for current scope. Phase 2 starts with the M8 language core. M6 limits isolated execution to a checked integer worker profile. M7 implements the fixed v1 readings service. See the [compiler](../compiler/README.md) for the current front end.

## Architecture decision

Bootstrap in Elixir with Mix for the compiler project. Target the locally available Elixir 1.20.4 and OTP 29 combination first. Keep compiler modules separate from the small Ternlo runtime. A compiled pure module must load on stock OTP without starting the compiler or importing Elixir application modules. An application using Elixir adapters can package those dependencies explicitly.

Elixir provides direct access to the Erlang compiler interface and makes a small bootstrap practical. Rust would add an additional toolchain and an OTP bridge. Revisit self-hosting once semantics and diagnostics have settled. Do not require self-hosting or a second backend to declare the first preview usable.

| Pass | Output and responsibilities |
|---|---|
| 1. Inputs | Validated source, canonical module identities, byte spans and line index. Cap source size and nesting before expansion. |
| 2. Lexing and parsing | Tokens retaining comments and physical newlines, then contextual layout and a source tree. Recursive descent for declarations and patterns, precedence parsing for expressions. Recover at declaration boundaries. |
| 3. Resolution | Import graph, symbol IDs, signatures, scopes and visibility. Represent names as data. No dynamic module execution. |
| 4. Checking | Constraints, typed expressions, exhaustive patterns, effects, pending Results, grants, captures and lease scopes. Diagnose before lowering. |
| 5. Typed intermediate representation | Explicit temporaries, calls, branches, typed returns, error edges and cleanup actions. Preserve source origins. Mark eligible tail calls after cleanup analysis. |
| 6. OTP backend | Generate Erlang abstract forms and compile with compile:forms using fixed options, binary output and collected errors. No generated source evaluation, user parse transforms or hand-written BEAM instructions. |
| 7. Artifacts | Emit .beam, typed public interface summary, source mapping and build identity. Load only on an explicit run or test action. |

Use the [OTP compiler interface](https://www.erlang.org/doc/apps/compiler/compile.html). Check compiler environment options and code paths in the trusted launcher so external configuration cannot introduce unreviewed transforms. Keep the language server free of application code loading.

A pipeline becomes a single evaluated temporary followed by a direct call. A fallible binding becomes an explicit success branch and an error edge. Pure guards may need branch continuations. Input validation survives optimization. Reuse OTP implementations for scheduling and collection. Reserve private tags for variants, fixed-layout tuples for records and validated UTF-8 binaries for String. Runtime type erasure must not remove wire checks. No public ABI depends on these layouts.

## Scope by milestone

| Milestone | Deliverable | Acceptance test |
|---|---|---|
| M0 · Specification fixtures | Versioned positive and negative examples linked to grammar and diagnostic IDs | Each preview feature has a success case and a rejected near miss. Track unsupported features explicitly. |
| M1 · Front end | One source file, lexer, layout, parser, source spans and parse diagnostics | Parse the decoder below. Distinguish generic closers, binary delimiters, trailing commas and guards. Reject invalid width and malformed syntax with locations. |
| M2 · Semantic checker | Int, Bool, Bytes, Unit, records, variants, let, functions, calls, pure, match, built-in Result, ! and ?, fixed byte patterns | Reject missing fallback, impure guard, mismatched error, discarded Result and wrong field type. Unsupported syntax gets a specific diagnostic. |
| M3 · First executable | OTP module producing typed decoder outcomes on a clean VM | Load the module without compiler dependencies and compare all five vectors below. No host capability or network needed. |
| M4 · Useful language core | Multi-module visibility, String, Option, lists, constrained literals, if, pipelines, lambdas, defaults, generic functions and the test command | Compile the alert selection example in [Flow](flow.md) with a fixture module. Check default override, pure callback and scalar-length failures. |
| M5 · First application preview | Typed local actor, declarative supervisor, bounded admission, ask deadline, explicit scoped output and CLI entry point | Feed the decoder through a supervised cache. Reject a wrong message, stale handle, excess queue entry and ungranted output. No untrusted packages. |
| M6 · Resource and package boundary | using, monitored cleanup, sealed constraints, locked artifacts, worker broker and Linux isolation tests | Deny escaped lease and unauthorized worker access. Prove cleanup after kill. Fail closed on missing isolation. |
| M7 · Service preview | Versioned remote client, typed PostgreSQL bindings, authorized HTTP routes, traces and release smoke tests | Run the [lost-reply scenario](services.md) across a worker restart and verify a single row, no leaked payload and a graceful drain. |

M3 is an internal executable checkpoint. M5 is the local developer preview checkpoint for trusted local programs. A production release requires separate readiness review. M6 and M7 may split as implementation evidence arrives. The wider language keeps its approved features, including Decimal, interfaces, comprehensive collections, documentation, debugger and package tooling. A milestone must diagnose unsupported features rather than silently interpreting them another way.

## M3 contract

Use the decoder in [Protocols and services](services.md) without optional Equal derivations. Compare observations through a trusted test harness. Source path for package sensors is src/wire.ternlo. The test entry point is sensors.wire.decode. The initial executable has no main function or application permissions.

| Input in hex | Expected Ternlo value |
|---|---|
| 01 00 00 00 2A 00 D7 | Ok(Reading(sequence: 42, tenths: 215)) |
| 01 00 00 00 2A FF F6 | Ok(Reading(sequence: 42, tenths: -10)) |
| 01 00 00 00 2A 00 | Err(Malformed) |
| 01 00 00 00 2A 00 D7 00 | Err(Malformed) |
| 02 | Err(UnsupportedVersion) |

M3 requires checked built-in Result constructors, not a general implementation of user-defined generics. No live network or database is needed to observe success. Do not count a parser-only demo or a handwritten Erlang equivalent as completion.

## M5 application contract

Use a single public main entry point with a host-provided grants record and a Unit success result. The launcher constructs only the authorized handles after checking operator policy. The application receives a supervisor grant and a restricted output grant. It has no implicit filesystem, environment, network or package permissions.

Use a concrete LatestReading instance for one sensor. Submit sequences 8 then 3 from the same sender. A read from that live instance must report 8. Restart the child, verify the old handle fails and resolve a new empty instance. Deny output after revocation. The preview demonstrates typed local recovery. Persistence and transparent replay are outside this milestone.

## Review discipline

For each milestone keep source fixtures, expected output or diagnostic code, verification command, target versions and measured results. Record failures and limits. Preserve the [review cases](review.md) as future acceptance criteria. The M2 verification run on Elixir 1.20.4 and OTP 29 passed 115 tests with mix test --warnings-as-errors, including all six semantic acceptance pairs. The checker accepted the sensor decoder and rejected the unhandled fixture with E3001 at 10:9. M3 passed 123 tests in the full suite on the same toolchain. The [sensor example](../examples/sensors/src/wire.ternlo) compiled to sensors.wire.beam. A clean OTP 29 VM ran the [verification harness](../examples/sensors/verify.erl) and passed all five vectors with no Elixir or Ternlo compiler on the code path. See [reproduction commands](../compiler/README.md).

M4 passed 134 compiler tests with warnings as errors on Elixir 1.20.4 and OTP 29. All [eight core acceptance pairs](../compiler/test/core_test.exs) passed. The [application](../examples/alerts/src/main.ternlo) passed three Ternlo tests. The deliberate [assertion failure](../fixtures/v1/semantic/failing_test.ternlo) exited with status 1. A clean OTP 29 VM ran the [alert verifier](../examples/alerts/verify.erl) without Elixir or the compiler. It returned west at 30 C and east at 34 C for the default limit, east alone for 34, and an empty list for empty input. The five M3 vectors also passed again.

M4 covers local fixture selection and formatting. Alert delivery, supervision, scoped output and untrusted package isolation remain outside this checkpoint. See the [M4 commands and supported operations](../compiler/README.md#m4-sensor-alerts).

M5 passed 140 tests with warnings as errors on Elixir 1.20.4 and OTP 29. The [supervised monitor](../examples/monitor/README.md) reused the M3 decoder and M4 alert engine. West reported 30 C at sequence 8 and east reported 34 C at sequence 9. The [standalone OTP harness](../examples/monitor/verify.erl) passed ten consecutive runs. It verified concurrent updates, timeout handling, bounded admission, empty recovery with stale handle rejection, restart budget exhaustion, grant denial and revocation. The [actor tests](../compiler/test/actors_test.exs) include all five M5 acceptance pairs. This is a trusted local checkpoint. Remote delivery, durable state, general actor generics, untrusted package isolation and release packaging remain outside this preview.

## M6 verification

The [read lease example](../examples/resources/README.md) and [locked package example](../examples/packages/README.md) supply reproduction commands. On Elixir 1.20.4 and OTP 29 the suite passed 152 tests with the Linux worker enabled. A standalone OTP run observed two open leases return to zero 149 microseconds after killing their borrower. This is a sample, not a latency guarantee. Tests cover checked release, a preserved primary error, grant revocation, escaped references, sealed Sendable bounds, locked transitive inputs and artifact drift.

The OTP broker returned 42 for input 20 from the calibrated integer package in a fresh Linux ARM64 container. The worker self-check and container policy test passed, including idle timeout and removal. Missing approval, invalid scope, altered artifacts and a missing image were rejected. This profile uses one operator-supplied file path, offline exact versions and a restricted pure integer worker language. General resource adapters, registries, third-party BEAM execution and production isolation review remain open.

## M7 verification

The [service fixture](../examples/service/README.md) ran on a bundled OTP 29 runtime with PostgreSQL 18. A test peer discarded a committed response. The Ternlo client reported OutcomeUnknown. After a full server VM restart the authorized read returned 215 tenths, replay returned 204 and a conflicting write returned 409. PostgreSQL contained one row. Six simultaneous writes to a new key produced one creation and five replays. A partial request completed during drain. The release verifier rejects changed or extra artifacts. This preview supports a closed v1 query and route set. General query analysis, multi-tenant provisioning and production readiness remain open.

## Phase 2 · M8 language core

The [M8 guide](../examples/core/README.md) and [acceptance cases](../fixtures/v1/preview.md) cover inferred rank-1 generics, parameterized interfaces, explicit owner implementations, combined bounds and hidden method arguments on BEAM. Opaque declarations, record updates, tuple and list patterns, integer intervals, loops, vector iteration, map and set operations, fallible traversal, Unicode counts, Byte, Float and Decimal extend the core. The [language tests](../compiler/test/language_test.exs) cover both execution and rejected programs.

On OTP 29 the full suite passed 162 tests including the Linux worker profile and the M8 fixture passed eight Ternlo tests. The [stock OTP harness](../examples/core/verify.erl) returned west at sequence 8 and east at sequence 9 across duplicate and out-of-order input, preserved decimal scale and summed 100,000 integers. Independent rebuilds verified all 11 artifacts and the existing M7 service release.

This milestone covers the core subset documented above. General actor generics, streams, nested interval patterns, calendar types, an expanded time library, full metaprogramming and a stable foreign ABI remain open.

## Phase 2 · M9 database and web libraries

The [multi-sensor application](../examples/rest/README.md) uses declarative Ternlo routes, middleware, typed JSON codecs, a deadline-bound client and scope-bound named SQL. Its OTP host uses a monitored pool and supervised TLS workers. It includes checksummed SQL migrations, trace propagation, metrics, cancellation, bounded retries and graceful drain.

On OTP 29 the regression suite passed 167 tests including the Linux worker. The live PostgreSQL fixture passed replay, rollback, tenant isolation, concurrency, saturation, deadline, cancellation, trace and drain checks. After restarting PostgreSQL and the VM, four demo writes replayed with 204 and three latest readings remained available. M7 still verified independently. The M9 preview uses a restricted SQL grammar, two-part database scope, numeric route parameters, local TLS credentials and a Unix socket database.

## Phase 2 · M10 developer tools

The [developer tools guide](../compiler/TOOLS.md) covers the unified CLI, project templates, generators, formatter, interactive OTP shell, offline docs and [VS Code extension](../editors/vscode/README.md). The language server checks unsaved sources and uses compiler types for completion, hover, references, rename, highlighting and quick fixes. Its first version uses full document synchronization and fail-fast project checks.

The multi-sensor application exercises editor navigation into checked SQL, local and cross-module edits, a pure validation call in the shell and a verified release against PostgreSQL. See the [protocol test](../compiler/test/tools/lsp.py) and [extension host test](../compiler/test/tools/vscode.js).

## Phase 2 · M11 package ecosystem

The [package guide](../compiler/PACKAGES.md) describes source manifests, version resolution, reviewed locks, signed registry bundles, explicit capability policy and the CycloneDX inventory. The standard library catalog groups the compiler's built-ins. Local publication and static HTTPS distribution target trusted first-party sources. The isolated M6 worker format remains separate.

The [REST workspace](../examples/rest-packages/README.md) extracts validation, client and middleware packages. On OTP 29, 182 regression tests and five workspace tests passed. A clean HTTPS consumer rebuilt all five web modules byte for byte offline. The verified release passed the PostgreSQL fixture including restart recovery and tenant separation. Advisory matching uses an operator-supplied feed.

## Phase 2 · M12 production readiness

The [runbook](../compiler/PRODUCTION.md) covers parallel code generation, a local incremental cache, verified releases, runtime configuration, scoped credentials, metrics and tracing, transactional migrations, two-slot deployment, rollback and a Linux container. The [measurement report](../compiler/M12-RESULTS.md) documents the sustained load test and the equal-rate comparison of the latest queries. The active 1.1.0 build ran 301,041 requests in 120 seconds with no failed responses. High availability, external monitoring and managed identities remain deployment work.

## Phase 2 · M13 distributed services

The [cluster guide](../examples/cluster/README.md) covers the typed sensor service, authenticated peer discovery, rendezvous hashing, tracing, quorum checks, rolling deployment and supervised replacement of failed VMs. The [measurements](../compiler/M13-RESULTS.md) cover one to three local VMs, partition recovery and hard process failures. General remote protocols, independent hosts and failover of shared infrastructure remain open.

## Phase 2 · M14 distributed infrastructure

The [virtual host deployment](../compiler/ops/hosts/README.md) runs a three-voter etcd service, Patroni, synchronous PostgreSQL replication, three independent gateways and supervised services across three guest kernels. It includes an interface-bound remote ask adapter, lease discovery, adaptive admission, HTTPS certificate rotation, profiling and [measured recovery](../compiler/M14-RESULTS.md). The virtual hosts share one physical computer. Physical-host failover, open membership and fully managed certificate lifecycles remain future work.

## Phase 2 · M15 performance and resilience

The [M15 operator](../compiler/ops/hosts/M15.md) adds confirmed-guest-loss handling, read replicas, sequence floors, HTTP/2 ingress, persistent clients, workload-based reader scaling, HTTPS renewal, distributed profiling, typed batches and [replicated values](../examples/distributed/src/replicas.ternlo). The [measurements](../compiler/M15-RESULTS.md) separate end-user reads from individual network attempts and include unsuccessful trials. Testing remains on three local guests.
