# Ternlo · Final Phase 0 review

**Status** · All [148 decisions](README.md) are approved. This review records the rationale for the final 25. See the [type rules](types.md) and [compiler roadmap](roadmap.md) for details.

## Consistency review

Each row names a conflict or ambiguity, an approved resolution and a way to detect regression.

| Issue | Recommendation | Acceptance case |
|---|---|---|
| Pipeline propagation | Keep `(text |> parse())?`. A stage must end in a call. | Reject `text |> parse()?` with a grouping suggestion. |
| Omitted defaults and first-class functions | Only a directly named function receives defaults. Import aliases still name definitions. | A function stored in a local variable requires full arity. |
| Ambiguous nested function errors | Bind ! to the innermost return arrow. Spell outer fallibility with explicit Result when returning a function. | `fn() -> fn() -> Int ! E` returns a fallible callback. |
| Wildcard versus exhaustiveness | Ignore unrelated payloads. Once inspecting a closed variant at a position, require explicit constructors for that branch. | Adding a new outcome breaks incomplete matches. |
| Pure guards versus Erlang guards | Preserve Ternlo fault behavior through ordinary branches. | A pure helper that divides by zero in a guard faults instead of taking the next arm. |
| Hidden errors | Track pending Result obligations across branches and transfers. Restrict unsupported storage initially. | A let binding or tuple cannot silently swallow a write failure. |
| Purity versus authority | Check invocation effects and captured authority separately. | An identity function cannot make a lease or capability transferable. |
| Traversals | Keep map and filter pure. Use `for` for effects and a separate fallible traversal. | A logging comprehension fails. A loop handling the same outcome passes. |
| Unicode length | Count scalars in length refinements, bytes at transport boundaries and graphemes through explicit UI APIs. | A Canadian flag counts as two scalars and eight UTF-8 bytes. |
| Contextual words | Treat map, bytes, supervisor and ask contextually. Keep raw route strings. | Parse map.get, a map literal and a local supervisor handle in one module. |
| Collection header ambiguity | Prefer the block after a bare header name. Parenthesize ambiguous literals. | `match map { ... }` and `match (map { "k": 1 }) { ... }` are distinct. |
| Unit and tuples | Recognize () as a Unit pattern as well as a value. Keep task Pair as a named record. | Accept Ok(()) and reject a one-element tuple. |
| Cleanup and tail calls | A pending release or conversion prevents a tail-call guarantee. | A recursive call under using must still release in reverse order. |
| Runtime imports | Require explicit standard module imports for time, task and actor support types. Keep only foundational data and constraints implicit. | Standalone snippets must supply imports assumed in tutorial fragments. |
| Worker and build trust | Package metadata can request authority but cannot grant it. Isolate unapproved packages and reject unsupported backends. | A changed package cannot inherit host approval. |
| SQL inputs and build I/O | The build driver reads declared query files and snapshots as bounded data. The constant evaluator gets no file grant. | Offline query checking never contacts the database. |
| Remote timeout and retries | Persist intent before dispatch and use a stable application key. | Losing a reply across a restart does not replay a write. |
| CLI and packaging | Use Ternlo, ternlo and .ternlo. Do not assume umbrella package or domain availability. | Generated help and paths use the same spelling. |

## Security invariants

| Guarantee | Enforcement | Limit or failure mode |
|---|---|---|
| Ordinary code gets no ambient external authority | Compiler restricts imports and generated calls. Runtime checks opaque grants on each use. | Reviewed host adapters and the runtime are trusted. |
| Narrowing never expands grants | Broker checks operation, principal, object, expiry, revocation and budget at use time. | Revocation cannot undo completed writes. |
| Resources do not escape | Scope checking, explicit cleanup and monitored owners | VM loss can prevent release. Durable commits require reconciliation. |
| No automatic secret disclosure | Reject unsupported printing, logging, serialization and transfers recursively. Redact VM integration output. | No erasure guarantee or complete protection for sensitive plain text. |
| Ordinary actor messages are checked | Static protocol checks, runtime validation of foreign traffic and bounded admission | Local actors share a VM. Admission does not guarantee completion. |
| Unapproved dependency code cannot execute in the host | Artifact review and separate restricted OS worker with mediated interface | Unsupported isolation disables execution. No fallback to plain BEAM processes. |
| Source and metadata cannot run arbitrary build code | Data-only loader, bounded parser, type checker and constants, controlled backend | A trusted build driver still needs explicit access to declared files. |
| Production artifacts do not grant themselves power | Operator policy, verified release identity and readiness checks | No rollout when mandatory grants or worker controls are absent. |

**First isolation target.** Require a verified Linux worker profile before enabling untrusted dependencies. Keep local macOS development available for first-party programs and fake clients. Require separate checks for network, inherited handles, filesystem, process creation, resource limits and cleanup. No claim of secure worker support until those tests pass. A [native extension can crash its VM](https://www.erlang.org/doc/apps/erts/erl_nif.html).

**Compiler process boundary.** Keep user identifiers as text or numeric IDs throughout parsing. Limit identifiers and generated symbols before generating Erlang forms. Use short-lived backend processes for untrusted projects so interned symbols cannot accumulate in a long-running editor. Do not use arbitrary user strings as runtime atoms. See [OTP secure coding guidance](https://www.erlang.org/doc/system/secure_coding.html).

## Performance model

Propose measurable behavior before committing to numeric speed promises. Compare the same operation and output with idiomatic Erlang on the same OTP release, host, input and scheduler settings. Record versions, warmup, run count and variance. Separate cold compile, VM startup and steady state.

| Workload | Measure | First acceptance criterion |
|---|---|---|
| 1k, 10k and 100k generated source lines | Parse time, peak memory, diagnostics count | Enforce configured budgets and report limits instead of partial success. |
| One million eligible self tail calls | Live stack depth and result | Correct answer without stack growth proportional to depth. |
| Map/filter a list of integers | Elapsed time, allocations and result | Single evaluation of pipeline input. No hidden quadratic append. |
| Seven-byte sensor packets, valid and invalid | Throughput and retained binary memory | Exact decode, bounded rejection and no retained input after release of results. |
| Saturated actor with paused consumer | Admitted count and bytes, refusal latency, process memory | Admission never exceeds configured credits. Refuse before unbounded enqueue. |
| Worker failure during a lease | Open handles and cleanup latency | Resource count returns to baseline inside configured recovery budget. |

Share generic code initially. Pass operation tables for bounds when required. Prefer direct calls, immutable tagged data and explicit checks at boundaries. Measure before specializing, fusing pipelines or copying slices. Some local messages still copy data. See [BEAM process costs](https://www.erlang.org/doc/system/eff_guide_processes.html). Keep hard real-time behavior, universal zero-copy and guaranteed memory erasure outside the contract.

## Versioning and compatibility

- Treat design revision 0.7 as a document revision. The first compiler preview would be 0.1.0. Neither is a stable language edition.
- Pin a project language edition separately from compiler, package, runtime and wire-schema versions. For the preview use edition "preview-1". Reject unknown editions. Build artifacts record the exact compiler, target and OTP version. No stable BEAM layout promise for private generated types.
- Use semantic versioning for packages. During preview document breaking changes in minor releases and keep patches compatible. At 1.0 require a major change for incompatible public contracts. New syntax that changes existing parses needs an explicit edition transition.
- Treat added closed variants, new required capabilities, changed default behavior, reduced purity, renamed argument labels and newly possible failures as compatibility reviews. New grants always require explicit operator approval regardless of version.
- Preserve diagnostic code meanings. Retire codes instead of reassigning them. Ship deprecation guidance before removal where practical. Never silently weaken a security rule to load an old package.
- Test wire compatibility explicitly across adjacent deployments. Reject incompatible peers before dispatch. Rollback requires readable persistent data. Migration of live actor state remains deferred.

## Approved direction

1. Accept the consistency resolutions above and [type rules](types.md), including monomorphic local bindings and conservative pending-error restrictions.
2. Accept the enforcement split and Linux-first worker target. Keep untrusted execution unavailable until verified.
3. Accept the benchmark methodology and preview version policy.
4. Accept the [compiler architecture and milestone scope](roadmap.md). The first executable test is a pure sensor decoder. The first application milestone adds a supervised local actor and a scoped output capability.

Implementation follows the Phase 1 roadmap.
