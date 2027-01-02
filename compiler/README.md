# Ternlo bootstrap compiler

[Compare name resolution and declaration signatures](M23-RESOLUTION.md) in Ternlo and Elixir.

[Try the Ternlo frontend](M22-INTEGRATION.md) for builds, diagnostics, formatting and the language server, or recover with Elixir.

[Parse declarations, expressions and patterns](M22-DECLARATIONS.md) and compare syntax trees with Elixir.

[Compare logical line layout](M22-LAYOUT.md) in Ternlo and Elixir before parsing.

[Build with the opt-in Ternlo lexer](M21-INTEGRATION.md), recover with Elixir and compare bootstrap costs.

[Run the Ternlo lexer](M21-LEXER.md) against the Elixir reference and trace a token from raw bytes to its source span.

Read [source locations and lexical diagnostics](M21-SPANS.md) for the Ternlo span functions and their reference checks.

See [token streams at the lexer limit](M21-STREAM.md) for typed accumulation, recursive traversal and diagnostic propagation.

Read [how to scan raw UTF-8](M21-UTF8.md) with checked byte patterns and recover original token text.

See the [bootstrap baseline](M21-BASELINE.md) for startup, lexer and build costs before the first compiler port.

Run the [lexer differential harness](M21-DIFFERENTIAL.md) to compare physical tokens and diagnostics against the pinned Elixir reference.

Read the [self-hosting capability audit](M21-AUDIT.md) to see what Ternlo can already express and how to reproduce the lexer probes.

See the [sensor profile](M20-SENSOR-PROFILE.md) for the cost of each snapshot build phase.

See [snapshot sessions](M20-SNAPSHOT.md) for repeat builds with a fixed compiler.

See the [parallel freshness profile](M20-REPROFILE.md) for the cost of checking compiler files on every build.

See [compiler freshness verification](M20-FRESHNESS.md) for repeat-build measurements and upgrade instructions.

See the [persistent build profile](M20-PROFILE.md) for five phases and the 3 ms repeat goal.

See [resident compiler comparisons](M20-RESIDENT.md) for matched Ternlo, Elixir and Erlang build requests.

See [reusable OTP workers](M20-WORKER.md) for serial code generation in an isolated VM.

See [persistent compiler sessions](M20-SESSION.md) for first and repeat build costs.

See [prepared builds](M20-LAUNCHER.md) for the opt-in launcher without Mix startup.

See [CLI build times](M20-BUILDS.md) for the single-launch compiler and comparison with Elixir and Erlang.

See [reducer inlining](M20-REDUCERS.md) for frozen and isolated persistent replay results.

See [private predicate results](M20-PREDICATES.md) for the latest pure decision comparison and remaining gap.

See the [M20 scorecard](M20-FINAL.md) for Ternlo, Elixir and Erlang results, isolated recovery and build costs.

See [warehouse recovery drift](M20-DRIFT.md) for the matched driver comparison and mailbox diagnostic.

See [ordinary workload results](M20-SERVICES.md) for sensor transforms, supervised calls and warehouse controls.

See [pure decision measurements](M20-DECISIONS.md) for guarded matches, generated code and a route selector example.

See [checked replay measurements](M20-REPLAY.md) for the untraced runtime, generated reducer loops and their comparison with the original implementation.

See the [M20 performance baseline](M20-BASELINE.md) and [scorecard guide](ops/scorecard/README.md) to compare replay and decision costs on BEAM.

See the [three-guest recovery results](M19-RESULTS.md) for worker takeover and matched Ternlo, Elixir and Erlang replay measurements.

See [durable mailboxes](../examples/mailbox/README.md) for lease recovery and scheduled delivery with PostgreSQL.

See [persistent actors](../design/m19-persistent.md) for generated recovery adapters and replay traces. See [actor discovery](../design/m19-discovery.md) for checked remote lookup and the warehouse probe.

See [typed journal events](../design/m19-events.md) for the M19 JSON envelope and warehouse migration tests on BEAM.

Phase 2, milestone M19. This dependency-free Mix project compiles a UTF-8 source file or a directory of Ternlo modules into standalone BEAM files. The compiler never loads the generated module.

See the [M18 results](M18-RESULTS.md), [durability profile](../design/m18.md) and [warehouse runbook](../examples/durable/README.md) for persistent stock, distributed transfers and recovery.

See the [M17 results](M17-RESULTS.md) and [language profile](../design/m17.md) for typed remote actors, structured I/O, source libraries, the debugger and the three-guest warehouse exercise.

See the [M16 results](M16-RESULTS.md), [implemented language profile](../design/m16.md) and [distributed application](../examples/mature/README.md) for the current three-guest deployment.

See the [M15 runbook](ops/hosts/M15.md), [benchmark analysis](M15-RESULTS.md) and [recovery dashboard](measurements/m15/dashboard.html) for replicated reads, faster promotion, HTTP/2, batching and elastic readers.

See the [M14 virtual host runbook](ops/hosts/README.md) and [M14 results](M14-RESULTS.md) for three Linux guests, replicated PostgreSQL, service discovery and power-loss tests.

See the [M13 cluster guide](../examples/cluster/README.md) and [scaling and failure results](M13-RESULTS.md) for distributed actors, deployment and recovery.

See the [deployment runbook](PRODUCTION.md) and [measured M12 results](M12-RESULTS.md) for parallel builds, incremental code generation, signed source verification, rollout and load testing.

Start with the [developer tools guide](TOOLS.md) for the CLI, formatter, language server, VS Code extension, offline docs and interactive shell.

See the [package guide](PACKAGES.md) for reviewed source workspaces, registry operations, approval and auditing. The [M11 REST example](../examples/rest-packages/README.md) exercises independently versioned packages on OTP and PostgreSQL.

## Try it

From the repository root with Elixir 1.20 and OTP 29 installed, run

```sh
cd compiler
mix compile --warnings-as-errors
mix test --warnings-as-errors
mix format --check-formatted
mix ternlo.parse ../fixtures/v1/valid/decoder.ternlo
mix ternlo.parse --ast ../fixtures/v1/valid/decoder.ternlo
mix ternlo.check ../fixtures/v1/valid/decoder.ternlo
mix ternlo.build ../examples/sensors/src/wire.ternlo
erl -boot start_clean -noshell -pa _build/ternlo -eval "$(cat ../examples/sensors/verify.erl)"
```

For a failure example, run `mix ternlo.parse ../fixtures/v1/invalid/width.ternlo`. Expect a nonzero exit and P1202 at line 2, column 25. The Mix task is a development entry point. It does not install a global ternlo command.

## M9 typed database and HTTP libraries

The [multi-sensor REST tutorial](../examples/rest/README.md) covers the new std.sql, std.db, std.http and std.json APIs. Pass the project root to `mix ternlo.check ../examples/rest` to load its offline query catalog. Build with `mix ternlo.release ../examples/rest _build/m9-release`. The [compiler tests](test/web_test.exs) include a second schema and negative cases. The [live fixture](../examples/rest/verify.py) uses a dedicated PostgreSQL cluster.

### Offline HTTP handler experiment

From `compiler/`, run the [Phase 1 fixture](test/offline_http_test.exs) with
the [repository toolchain](../README.md) and no service configuration.

```sh
mix test test/offline_http_test.exs test/web_test.exs --warnings-as-errors
```

The test host checks a freshly compiled module's public signature, purity,
ordered record fields, nested header types, BEAM digest and actual export arity.
A constrained generic example shows why counting visible parameters alone
is insufficient. The host accepts only this concrete fixture layout.

A fresh OTP VM passes the method, raw path, query, selected headers, body
and a host-created deadline to the pure handler. The matching request returns
200 and the five bytes `hello`. Changing any one request field produces
`InvalidRequest`. A well-typed response with the wrong status or media type
fails separately at the host boundary.

This is a test of the current compiler representation with trusted local
inputs. It defines no stable ABI and grants no listener permission. It does
not test transport, deadline enforcement, cancellation or packaging.
The [host proposal](https://github.com/gonz0w/Ternlo/issues/2) tracks those decisions.

### Offline browser contract

[Phase 3B.1](https://github.com/gonz0w/Ternlo/issues/20) exercises a separate
[checked browser handler](ops/hosts/browser_v1.ternlo). From `compiler/`, run

```sh
mix format --check-formatted ops/hosts/browser_contract.exs
bin/ternlo format --check ops/hosts/browser_v1.ternlo
mix test test/browser_contract_test.exs test/offline_http_test.exs --warnings-as-errors
```

The [tests](test/browser_contract_test.exs) create and approve only synthetic
workspaces. The [offline harness](ops/hosts/browser_contract.exs) takes an
explicit pair of profile name `browser-v1` and approved lock digest.
Manifest format 1 stays unchanged. The root is `web.app`, optionally with
`web.helper` in the same package. No grants, external packages or web.json.
The harness checks generic parameters in the checked source, compares the
public layouts and export against a fixed schema, and checks source and BEAM
digests and arity before invoking the verified snapshot in a fresh OTP VM.

The fixture receives raw path and body bytes, an optional raw query, ordered
selected fields, a synthetic reference and a deadline. Header values must
be valid UTF-8 without control characters. The GET cases distinguish absent
query (HTML), empty query (explicit `NoReply`), and `a%20b` (plain text).
The POST fixture checks form bytes and returns a local 303 with an empty
body. These are test signals only. The fixture performs no writes.

This experiment trusts reviewed local code. It has no socket, Cowboy dependency
or production sandbox. Header counts, serials and remaining time are supplied
by the test. The optional browser loopback experiment below exercises the wire boundary.
The existing development launcher retains its original GET contract.

### Offline synthetic feedback

[Phase 3B.3A](https://github.com/gonz0w/Ternlo/issues/24) exercises one
in-memory submission. Run from `compiler/` with the pinned toolchain.

```sh
mix format --check-formatted ops/hosts/browser_contract.exs ops/hosts/feedback*.exs
mix test test/feedback_test.exs test/browser_contract_test.exs --warnings-as-errors
```

The [test driver](test/feedback_test.exs) starts a fresh VM for each
[scenario](ops/hosts/feedback_test.exs). It creates and approves only a
synthetic workspace. Select `browser-feedback-v1` with the approved digest
and `:synthetic_board`. The checked handler stays pure and returns
`Respond(BrowserReply)` or `SubmitFeedback(String)`. Direct POST successes
are rejected. The original browser-v1 schema and behavior remain separate.

The [fixture](ops/hosts/feedback.exs) recognizes one preloaded member,
board and form with a fixed origin, proof and exact encoded examples of
“Good morning”. Only the owner can reserve that form and atomically append
the message and receipt. It rechecks permission and the absolute deadline
before committing. Cancellation before commit consumes the reservation.
After commit, caller loss leaves the receipt available for a scoped lookup.
A matching repeat can recover the result without another attempt.

The independent gate watches the caller, owner and helpers. It holds one
slot through worker termination and cleanup acknowledgement. The 500 ms
teardown allowance cannot extend the request deadline. Owner loss or missing
cleanup closes the gate. Tests use barriers to control ordering and inspect
dispatch, attempts, board contents, receipts and termination separately.

All state disappears with the VM. This experiment has no listener,
session provider, external writer, crash recovery or deployment path.
It does not exercise the Web application or prove transport cancellation.

### Checked Web module compatibility

[Phase 3C](https://github.com/gonz0w/Ternlo/issues/28) adds an explicit
`browser-feedback-web-v1` selection to the [feedback loader](ops/hosts/browser_contract.exs).
Use `Feedback.start_link(root, {"browser-feedback-web-v1", digest}, :synthetic_board, observer)`
in a disposable test VM. The approved root must contain exactly `web.app`,
`web.http` and `web.routes`. The entry point retains the pure feedback
decision schema. The loader verifies all three artifacts before loading them
together. It rejects existing modules, capabilities, dependencies and web.json.
The original browser and feedback profiles keep their existing module sets.

Run from `compiler/` with the pinned toolchain. The [Mix tests](test/web_modules_test.exs)
use small synthetic modules and do not require another checkout.

```sh
mix test test/web_modules_test.exs test/browser_contract_test.exs --warnings-as-errors
```

For the optional offline check, set `TERNLO_WEB_ROOT` to a separate local copy
of [Ternlo-Web at abcf1ea](https://github.com/gonz0w/Ternlo-Web/tree/abcf1eafea82e3364b9e33954e0516f2a7b5bccb).
The [probe](ops/hosts/web_modules_test.exs) checks the SHA-256 pins for
`src/http.ternlo` and `src/routes.ternlo` before including those exact bytes
in its temporary workspace. Only the synthetic workspace is approved.
The loader itself relies on the selected workspace digest.

```sh
MIX_ENV=test mix compile --warnings-as-errors
elixir -pa _build/test/lib/ternlo/ebin ops/hosts/web_modules_test.exs "$TERNLO_WEB_ROOT/src"
```

The probe calls `http.request_id` and passes a synthetic query to
`routes.segment`. Expect one passing scenario with a decoded `a-b` result,
rejection of an encoded slash and zero write attempts. This checks imported
module execution. Web still owns its real request adapter and end-to-end tests.

### Optional browser-v1 loopback experiment

[Phase 3B.2](https://github.com/gonz0w/Ternlo/issues/22) uses the verified
local Cowboy stack described below. Run the [wire tests](ops/hosts/browser_loopback_test.exs)
in their own VM from `compiler/` with the pinned archives already cached.

```sh
MIX_ENV=test mix compile --warnings-as-errors
sh ops/hosts/h2.sh
elixir -pa _build/test/lib/ternlo/ebin -pa _build/m16/h2/ebin ops/hosts/browser_loopback_test.exs
```

Only the test creates and approves a synthetic workspace. The
[adapter](ops/hosts/browser_loopback.exs) verifies the explicit profile and
digest and loads the checked modules once before allowing a listener to start.
The test uses ephemeral ports on 127.0.0.1. Stop explicitly or use
`wait(ref, io)` to stop on a line containing `stop` or EOF.

One connection at a time gets one HTTP/1.1 request and two seconds from
admission through output. The adapter checks raw bytes before Cowboy parses
them and compares the parsed method, path, query, fields and body before
dispatch. It rejects duplicate headers, buffered surplus, transfer coding
and upgrades. Use a numeric loopback Host, bodyless GET or form POST with a
canonical decimal Content-Length. The target including query, headers including
terminator and body allow 256, 8192 and 1024 bytes respectively. The host
checks typed replies and limits serialized headers to 8192 bytes and bodies
to 4096 bytes. A linked pure handler exercises cancellation during execution.
Expect Ranch reports for deliberate port conflict and deadline expiry.

Use only reviewed synthetic code and data. The 303 fixture performs no write.
Browser integration, sessions, real writes and deployment remain out of scope.

### Optional synthetic feedback over loopback

[Phase 3B.3B](https://github.com/gonz0w/Ternlo/issues/26) combines the
[synthetic form](ops/hosts/feedback_fixture.exs) and feedback gate with the
[HTTP adapter](ops/hosts/browser_loopback.exs). From `compiler/`, use the
verified local archives as in the browser-v1 trial. Run each
[scenario](ops/hosts/feedback_loopback_test.exs) in its own disposable VM.

```sh
MIX_ENV=test mix compile --warnings-as-errors
sh ops/hosts/h2.sh
(
for scenario in reconcile cancel success guards partial expiry late shutdown stalled loss output early
do
  elixir -pa _build/test/lib/ternlo/ebin -pa _build/m16/h2/ebin ops/hosts/feedback_loopback_test.exs "$scenario" || exit 1
done
)
```

Start with `reconcile`. The test holds the response after commit, closes the
client and checks the surviving receipt by lookup. Expect one dispatch, one
attempt and one append. The `cancel` case closes the connection before commit
and checks that a second connection cannot dispatch during cleanup. The
`output` case holds the connection after the board acknowledges cleanup.
Both must finish before the gate can admit another request.

The listener binds only to 127.0.0.1 and reserves the slot before reading.
Its original two-second deadline and request serial travel with the request.
Only the board's confirmed result selects the empty 303 to `/greeting`.
Test barriers are selected by the local runner. HTTP inputs cannot select
them. Owner loss or cleanup failure closes the listener. Ranch may log
intentional connection kills. Check each VM's exit status and test result.

This demonstration uses the same fixed synthetic origin and member as the
offline fixture. It has no real sessions, persistent store or Web application.
Stop the disposable VM to discard the board. Existing launchers do not select
this experiment.

### Optional loopback HTTP experiment

[Phase 2](https://github.com/gonz0w/Ternlo/issues/16) exercises the same
[checked fixture](ops/hosts/http_fixture.exs) in a fresh test VM.
From `compiler/` in a fresh checkout, use the repository toolchain and
the existing local Hex cache. [The lab builder](ops/hosts/h2.sh) verifies
Cowboy 2.14.2, Ranch 2.2.0 and Cowlib 2.16.0 archives before extraction.
Stop if any archive is missing or its digest differs. This optional test
uses the resulting dependency beams only and requires no database or keys.

```sh
MIX_ENV=test mix compile --warnings-as-errors
sh ops/hosts/h2.sh
elixir -pa _build/test/lib/ternlo/ebin -pa _build/m16/h2/ebin ops/hosts/loopback_test.exs
```

The [six tests](ops/hosts/loopback_test.exs) start and stop ephemeral
listeners on 127.0.0.1. Expect a five-byte `hello` response, rejection above
the input limits, worker cancellation on disconnect or expiry and immediate
port reuse after shutdown. Ranch can log `eaddrinuse` and `killed` during
the intentional occupied-port and deadline tests. Check the test result.
The default Mix suite does not run this optional command.

The [test adapter](ops/hosts/loopback.exs) admits one connection at a time.
Its two-second budget starts when Ranch starts the protocol process, before
reading the request. A connection timer covers the linked Cowboy worker.
The delay fixture holds that worker before the pure call. The timer test
does not measure arbitrary application code or external effects.

The shared transport accepts a bodyless HTTP/1.1 GET with loopback Host.
Before Cowboy normalizes headers, the
adapter checks the original bytes (256-byte target, 8 KiB header block),
then returns them to the socket for Cowboy to parse. Unsupported framing
closes the connection. The response uses fixed headers checked on the wire
against 8 KiB and a 4 KiB body cap. This trial depends on the pinned
`cowboy_http:init/6` entry point and OTP socket pushback. It adds no public
listener API, package permission or release profile.

### HTTP development launcher

[Serve a local greeting](../examples/http-dev/README.md) from a separately
approved, dependency-free source workspace. The launcher uses the loopback
transport with an ordinary HTTP/1.1 GET and a fixed checked `web.app` export.
The opt-in tests and build instructions are in the example.

## M8 language core

The [M8 guide](../examples/core/README.md) covers generic interfaces, explicit implementations, combined bounds, opaque types, record updates, tuples, patterns, lists, maps, sets, vectors, loops, Unicode counts and numeric types. Run the [compiler checks](test/language_test.exs) and the standalone dashboard from compiler/.

```sh
mix test test/language_test.exs
mix ternlo.test ../examples/core/src
mix ternlo.build --out _build/core ../examples/core/src
mix ternlo.verify ../examples/core/src _build/core
erl -boot start_clean -noshell -pa _build/core -eval "$(cat ../examples/core/verify.erl)"
```

## M7 persistent service

The [service tutorial](../examples/service/README.md) covers the packaged OTP runtime, typed local and remote readings, PostgreSQL setup, authenticated HTTPS, replay semantics and the lost-reply integration test. Run `mix ternlo.release ../examples/service _build/m7-release` to build the fixed v1 service offline. Add `--verify` before the project path to compare a release against a fresh build.

## M6 resources and isolated dependencies

The [resource example](../examples/resources/README.md) exercises a read-only file grant, scoped leases and monitored cleanup on OTP. The [package example](../examples/packages/README.md) includes the Linux worker build, operator approval and isolation tests. From compiler/ run

```sh
mix ternlo.run --allow-supervisor --allow-output --read-file ../examples/resources/input.txt ../examples/resources/src
mix ternlo.build --out _build/packages ../examples/packages
mix ternlo.verify ../examples/packages _build/packages
```

The sealed function bound `T: Sendable` is checked recursively after type substitution, including through first-class function references. Secrets, live handles and callbacks cannot satisfy it. A lease may only be read through its scoped binding. The host retains descriptors.

Manifest projects use offline exact-version local packages and a reviewed project.lock. Only `mix ternlo.lock ROOT` updates the lock. Use dedicated output directories for byte-for-byte verification. Untrusted execution is limited to the isolated TLW1 integer subset. The Linux integration test requires an explicitly selected worker image and is excluded from ordinary Mix tests.

## M5 supervised monitor

From compiler/ run the trusted [two-sensor application](../examples/monitor/README.md) with both grants explicitly enabled.

```sh
mix ternlo.check ../examples/monitor/src
mix ternlo.run --allow-supervisor --allow-output ../examples/monitor/src
mix ternlo.build --out _build/monitor ../examples/monitor/src
erl -boot start_clean -noshell -pa _build/monitor -eval "$(cat ../examples/monitor/verify.erl)"
```

The launcher requires one exported `main(grants: Grants)` returning Unit or Unit ! CallError. The M5 grants record requires both scopes. Missing either flag fails before main runs. The [runtime](src/ternlo_rt.erl) uses native OTP supervision, per-instance admission credits and a revocable output handle. Building runtime-dependent sources also writes the three runtime modules. The [actor tests](test/actors_test.exs) cover both compile-time diagnostics and execution on stock OTP. Use first-party code only.

## M4 sensor alerts

From compiler/ run

```sh
mix ternlo.check ../examples/alerts/src
mix ternlo.test ../examples/alerts/src
mix ternlo.build ../examples/alerts/src
erl -boot start_clean -noshell -pa _build/ternlo -eval "$(cat ../examples/alerts/verify.erl)"
```

The [fixture module](../examples/alerts/src/main.ternlo) passes north at 29, west at 30 and east at 34 to [alerts](../examples/alerts/src/alerts.ternlo). The default limit includes west and east. The named override of 34 includes only east. The [Erlang harness](../examples/alerts/verify.erl) checks both digests and empty input, then verifies that a private test is absent from normal exports. The application returns UTF-8 lines. The harness prints them locally.

- Directory commands recursively collect .ternlo files. Each file declares one module. [Project](lib/ternlo/project.ex) checks dependencies first and rejects cycles, duplicate modules and private imports. Pass the entire source directory to rebuild callers after changing defaults. The compiler resolves public interfaces from source in memory.
- Named functions, records and variants accept generic parameters. Local function values use full positional arity. Direct calls support trailing literal defaults or references to literal constants, overridden by name. Pure callbacks can capture immutable locals. The checker rejects ordinary calls in pure callbacks.
- Import `std.list` for map, filter, fold, first, length, reverse and integer sum. Fold passes accumulator then item. List comprehensions have one generator and an optional Boolean filter. Use `Some(x)` and `None` for Option. Interpolation accepts Int, Bool and String. Escape braces by doubling them.
- Constrain Int by value or String by Unicode scalar length with an inclusive interval. A literal is checked at compile time. For a named constraint Port, `Port.parse(n)` returns Option<Port> and `p.value()` returns the underlying value. Computed numbers cannot implicitly narrow.
- Import `std.assert` for equal and fail. Mark private zero-argument Unit functions with `@test`. Builds record test names without running them. The test command compiles temporary test exports and runs each test in a monitored process with a five-second deadline on a fresh OTP VM. It reports the name and status without printing assertion operands. Run `mix ternlo.test ../fixtures/v1/semantic/failing_test.ternlo` to exercise a deliberate nonzero exit.

## BEAM backend

The final command under Try it runs the [trusted acceptance harness](../examples/sensors/verify.erl) on stock OTP. It requires Elixir and Ternlo to be absent from the runtime code path and checks all five [M3 vectors](../design/roadmap.md). Its final line should read `M3: 5/5 passed on OTP 29`.

- `Ternlo.lower/1` runs the checker and returns `{:ok, ir}` or diagnostics. Inspect the typed tree with `mix run -e 'IO.inspect(Ternlo.lower(File.read!("../examples/sensors/src/wire.ternlo")), limit: :infinity)'`.
- Each instruction in [IR](lib/ternlo/ir.ex) records its type, byte span and source line. Bindings use numeric source identities. Explicit temporaries preserve operand order across calls and record construction. Pipeline input becomes the first argument. Direct calls carry a tail-position flag.
- [Forms](lib/ternlo/forms.ex) emits Erlang abstract forms. Guard failure resumes the remaining match arms. Guard faults remain faults. The ? operator exits by a private tagged throw caught only at the enclosing fallible function. Other errors are never converted into a typed failure.
- `Ternlo.compile/1` returns `{:ok, %{name: name, beam: binary, ir: ir, manifest: metadata}}` or diagnostics. The [OTP worker](priv/compile.escript) runs under escript in a fresh process using fixed compile:noenv_forms options. Only compiler-produced forms go into its private temporary directory. The worker isolates generated atoms from the calling VM. It is not an OS sandbox for hostile projects.
- `mix ternlo.build [--out DIR] PATH` writes a .beam and .ternlo.json sidecar, defaulting to _build/ternlo. The sidecar has the compiler and OTP versions, source and artifact digests, public functions and data declarations, and function-level locations. Private runtime layouts are experimental. The M3 Erlang harness calls a trusted raw export. No foreign input validation wrapper or exit-safe application launcher exists yet.

M3 covers the single-module decoder subset, including calls, comparison and integer arithmetic, branches, pattern matching, binary fields, record access and typed error propagation. Only literal module constants are lowered. B1001 reports unsupported lowering or target limits. B1002 reports worker or OTP compiler failures. Generated forms have a 16 MiB serialized-size limit. The compiler is a developer tool for trusted local sources. Full resource isolation, a stable ABI and production deployment remain later milestones.

## Semantic analysis

Run `mix ternlo.check ../fixtures/v1/semantic/unhandled.ternlo` for a syntactically valid program that exits nonzero with E3001 at line 10, column 9. The parser deliberately accepts this program.

`Ternlo.check/1` returns `{:ok, %{tree: tree, functions: signatures, types: types}}` or `{:error, diagnostics}`. Types are indexed by half-open byte spans `{start, stop}`. Internal variables in inferred private signatures are compilation-local references. Syntax diagnostics pass through. Analysis stops on the first semantic diagnostic.

- Collect module-local declarations and constructor signatures before checking bodies. Require annotations for public and recursive functions. Reject duplicate bindings, shadowing, unknown names and private types in public contracts.
- Unify nominal records, variants, Int, Bool, Bytes, Unit, String, Option and Result. Infer private helpers and instantiate their signatures at calls. Check direct calls, simple pipelines, fields, branches, byte widths and earlier unsigned length references.
- Check match coverage for constructors and nested payloads. Guards must be pure Bool expressions and never establish coverage. Integer, string and binary domains require a fallback. Binary reachability detects repeated equivalent segment shapes, not arbitrary overlapping byte layouts.
- Check purity at direct calls and guards. Check propagation against the enclosing error type. Track pending Results through bindings, branches, early exits and transfers. Conservatively reject generic transfers with unresolved obligations and projections that might discard pending fields.

The checker rejects storing pending Results in collections or discarding them through generic callbacks. Use list.traverse for a pure fallible traversal. Runtime authority checks cover local supervision, output, file reads and isolated integer workers. General foreign operations and arbitrary resource adapters remain unsupported. See [semantic fixtures](../fixtures/v1/preview.md) and the [type design](../design/types.md).

## Front end

- `Ternlo.Lexer.scan/1` returns physical tokens with text, comments, documentation, newlines and EOF. Identifiers stay binary strings. No source text is evaluated or converted into atoms.
- `Ternlo.Layout.logical/1` removes trivia and resolves logical newlines. A brace block nested in a call re-enables statement boundaries.
- `Ternlo.parse/1` returns `{:ok, %Ternlo.Node{}}` or `{:error, [%Ternlo.Diagnostic{} | ...]}`. Node fields retain children and significant tokens. Source offsets are half-open byte ranges. Lines and Unicode scalar columns are one-based. Tabs count as one column.
- Lexical errors stop the scan. Parsing recovers at recognizable declaration boundaries and returns up to 20 diagnostics. The renderer omits raw source. Explicit AST output includes source tokens and should be treated as sensitive.
- Current limits are 1 MiB of source, 100,000 physical tokens and 128 nested parentheses, brackets or braces. These are initial front-end safeguards, not a complete compiler resource policy.

## Supported syntax

Scoped using blocks, Sendable function bounds, concrete actors, declarative supervisors, modules and imports, attributes, records, variants, simple generic declarations, nested named types, constants, pure and ordinary functions, parameters and defaults, fallible signatures, blocks, immutable bindings, match and guards, if, integer and Boolean literals, interpolated, multiline and raw strings, list and byte literals, tuple expressions, calls, named arguments, selections, unary and binary operators, grouped propagation, pipelines, constrained declarations, function types, list comprehensions and arrow lambdas. Patterns include bindings, wildcard, integer and string literals, Unit, simple constructors and binary fields with named or fixed lengths and final rest.

The [full grammar](../design/grammar.md) is broader. Unsupported forms include generic actors, method-level generic parameters, nested interval patterns, opaque refinements, durations outside supervisor policy and general compile-time execution. Unsupported input may report a general syntax error. Format spelling is checked here. Use the checker for width fit, length dependencies, call signatures, purity and exhaustiveness.

See the [fixture index](../fixtures/v1/README.md) and [approved roadmap](../design/roadmap.md). The preview coverage plan distinguishes running parser tests from later semantic and runtime cases.
