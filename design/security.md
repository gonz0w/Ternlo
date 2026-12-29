# Security model · draft 0.7

## Promise and limits

An application author can identify which code receives authority to act, restrict that authority and run untrusted packages behind an OS-enforced boundary. An ordinary dependency update must never silently expand that authority.

Assume hostile inputs, a compromised third-party package, accidental secret disclosure, malformed replies, resource exhaustion and programming mistakes. Trust the deployment operator, OS isolation mechanism, compiler, runtime, policy loader, broker, approved host code and approved foreign adapters. A compromised host or kernel is outside this model. Side channels, perfect availability, correct business decisions and protection against a deliberately malicious trusted host are outside the guarantee.

Three distinct checks apply to a request.

| Question | Decision maker |
|---|---|
| Is the input well formed? | Decoder and constrained types |
| May this user act on this particular object? | Application authorization logic |
| May this component perform the operation now? | Runtime capability broker and deployment policy |

A typed ticket ID proves neither ownership nor permission. A valid category does not prove that the plugin classified the ticket honestly.

## Trust boundaries

| Code | Where it runs | Authority |
|---|---|---|
| Application and explicitly approved libraries | Host BEAM | Passed handles, including authority captured by closures |
| Untrusted third-party package and its private dependencies | Separate restricted OS worker per trust domain | Bounded request and reply channel by default |
| Erlang, Elixir and native adapters | Explicitly approved trusted host adapter or isolated worker | Host adapters can exercise host privileges |
| Package metadata and schemas | Parsed as data with limits | No execution |

Treat third-party packages as isolated by default. Linking one into the host requires a recorded approval for the exact locked contents and review of its transitive host dependencies. Changed contents invalidate that approval. An incompatible package fails to load. Do not fall back to in-process execution. Isolation costs startup time, memory and serialization. A tiny helper library and a remote service should not look equally cheap. Isolated interfaces are visibly fallible clients.

A BEAM actor shares the VM with other actors. [OTP's native extension documentation](https://www.erlang.org/doc/apps/erts/erl_nif.html) explains how a native crash can take down the entire VM. A second VM running under the same unrestricted account is also insufficient. Disable Erlang distribution by default, including for local plugin communication. [OTP's distribution guidance](https://www.erlang.org/doc/system/distributed.html) describes the default transport risks.

## Authority flow

1. The operator sets a maximum policy. The project declares requested grants. Startup fails for required grants outside policy. Optional grants must be explicitly modeled as Option.
2. The trusted entry point receives only the approved root handles. Ordinary modules cannot manufacture handles from strings, IDs, environment variables or raw process identifiers. Imports provide names only.
3. The host narrows handles by operation, object scope, expiry and budget. A child grant cannot expand its parent. A broker verifies scope and revocation on every operation. Revoking a parent invalidates descendants for future operations. In-flight work may already have committed.
4. Passing a handle, a bound method, a closure capturing it, or an actor client that uses it delegates authority. Ordinary in-process delegation is allowed. The optional `pure` declaration requires compiler checking through callbacks and interface calls. A parameter list alone gives no purity guarantee. No mutable global capability registry.
5. Handles are opaque, non-printable and excluded from ordinary serialization. An isolated worker gets only interface-specific operations exposed by a host broker. The broker identifies the worker by its channel and binds each operation to a grant. Never accept a claimed worker identity or arbitrary handle from the message body.
6. Check end-user access before issuing a scoped handle. The broker derives tenant and object scope from trusted context. Never let a plugin select a privileged target through an unchecked argument.

For example, an invoice renderer needs a particular invoice and a place to return bytes. Giving it a general database client or a URL fetcher creates avoidable risk. Prefer host-supplied data. If it needs a logo, consider a single read_logo operation.

## Enforcement by layer

| Layer | Required behavior |
|---|---|
| Compiler | Reject forged handles, unauthorized foreign imports, implicit secret printing, unhandled errors and invalid typed messages. No arbitrary runtime evaluation or compile-time package execution. |
| Build and package tools | Pin exact artifacts and transitive dependencies. Verify integrity before use. Treat changes to trust, grants and build behavior as reviewable changes. Never run dependency install scripts by default. Keep production secrets out of builds. |
| Host runtime | Mediate privileged operations, bind grants to resources, check limits, invalidate handles, redact diagnostics and record authorization decisions without payloads. |
| OS worker boundary | Start restricted before any package code loads. Deny host files, inherited credentials, other process access, arbitrary subprocesses and network by default. Allow only runtime essentials and the broker channel. Enforce CPU, memory, process and lifetime limits. Terminate the worker group on violation. |
| Application | Authorize users, minimize disclosure, validate business invariants and reconcile uncertain outcomes. |

No security claim for an isolation backend until these requirements are tested on that OS. A sensible first target is a Linux deployment worker with a separately verified local development path. Unsupported hosts may use a stub during development. Real isolated calls must fail closed.

## Boundary rules

- Use a bounded, versioned data protocol with closed schemas. Enforce byte limits before decoding and depth, collection, numeric and string limits during decoding. Reject unknown variants, duplicate fields and unexpected fields. Never turn input strings into arbitrary BEAM atoms or load executable terms. See [OTP secure coding guidance](https://www.erlang.org/doc/system/secure_coding.html).
- Validate both directions. Accept one response per live request. Drop late responses. Associate each request with a deadline, instance and budget. Bound queued work before it enters the host mailbox. Rate-limit restarts.
- Keep filesystem and network authority out of the first plugin API. Future file grants must stay under an authorized directory even through link changes. Network grants must constrain actual destinations and recheck redirects. Separate read access from permission to send data elsewhere.
- Limit worker reuse to an explicitly chosen trust and data scope. A long-lived worker can remember previous inputs. Default to a fresh worker per invocation until a reuse policy is reviewed.
- No automatic retries of writes after a timeout. A timeout does not undo work. An actor restart does not restore a transaction. Exhausted recovery budgets surface a failure to the caller.

## Secrets and disclosure

Secret<T> is opaque. Printing, interpolation, ordinary serialization, deriving printable output for containing records and sending secrets through plugin interfaces are compile errors. Trusted operations may consume secrets for a narrowly defined purpose. No general unwrap in application code. Runtime diagnostics must omit secret values, raw request bodies and captured locals by default. Restrict access to crash dumps and debugging facilities.

A plain String can contain sensitive text. Validation does not remove that sensitivity. Once a package receives data, it can encode information in results, errors or timing. A plugin with no network access can still influence host output. The initial design does not claim full information-flow tracking or guaranteed memory erasure.

## Interoperability

Treat every foreign adapter as a trust decision. Require declared input and output schemas, error mapping, effect documentation and explicit package approval. Check returned values at runtime. A typed wrapper around arbitrary foreign code cannot constrain what that code does inside the VM. Keep raw module dispatch, ports, native loading, process inspection, unrestricted messaging and dynamic code loading outside ordinary source APIs.

## Build-time boundary

The [locked build rules](flow.md) allow bounded compiler evaluation of constant data and compiler-owned derivations. A package supplies declarations only. Neither metadata nor a pure function declaration authorizes running package code during compilation. Budget parsing, type checking, derivation and constant evaluation across the entire dependency graph. Keep test execution separate from building and subject it to explicit grants. Exact limits and enforcement mechanisms remain open.
