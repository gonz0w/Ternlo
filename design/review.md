# Phase 0 review

These are design tests. They describe expected behavior for a future implementation. See the [M1 fixtures](../fixtures/v1/README.md) for executable syntax checks. Later contracts remain pending.

## Read the syntax out loud

| Expression | Expected reading |
|---|---|
| raw \|> trim() \|> parse() | Call parse(trim(raw)) and keep any Result intact |
| let n = (raw \|> parse())? | Propagate a matching error from the enclosing fallible function |
| raw \|> parse()? | Reject under the call-only pipeline rule. Suggest parentheses around the pipeline before ? |
| let _ = save(user) | Reject when save returns a Result |
| let p: Port = 0 | Reject at compile time |
| Port.parse(number) | Return Option<Port> |
| if 1 { true } else { false } | Reject a non-boolean condition |
| match status with a missing variant | Reject even if a guard looks exhaustive |
| print(secret) | Reject before execution |
| let f = () => inbox.assign(id, category) | The closure carries write authority even with zero parameters |
| counter.send(Read()) | Reject a request sent as a one-way message |

## Walk through failures

| Scenario | Required outcome | Enforcement |
|---|---|---|
| A valid ticket belongs to another tenant | Deny assignment | Application and broker |
| A plugin returns Billing for every ticket | Accept the valid shape, assess quality separately | Application |
| A worker replies with an unknown category | Typed protocol failure, no write | Host decoder |
| A worker is unavailable or the sandbox cannot start | Fail closed, never load into the host | Launcher |
| A package update adds a build hook | Do not execute it | Build tool |
| A dependency changes after host approval | Require fresh approval or use a compatible isolated interface | Package manager |
| A grant expires while an actor is queued | Check again when the operation executes | Broker |
| A worker exceeds its reply budget | Stop reading, terminate worker, report bounded failure | Broker and OS |
| A worker tries to read host credentials | No inherited credentials or access to host storage | Launcher and OS |
| A second customer calls a stateful plugin | Prior customer's data unavailable under fresh-worker policy | Launcher |
| A database write times out | Report unknown completion, avoid blind retry | Adapter and application |
| A supervised actor crashes after admission | Queued work may be lost, stale handles fail | Actor runtime |
| A foreign adapter returns a malformed User | Reject at adapter boundary | Runtime decoder |

## Remaining policy choices

The [final review](final-review.md) recommends explicit pipeline grouping for propagation, pure collection helpers with effectful for loops and isolation for unapproved packages. These refinements are approved.

## Composition checks for the locked composition decisions

| Case | Expected result |
|---|---|
| Pass a logging callback to map_value | Reject the callback at the pure parameter |
| Use .id with an inaccessible field | Reject without attempting a method lookup |
| Infer a standalone None without context | Ask for the missing payload type |
| Implement Sequenced twice for Reading<Int> | Reject overlap with the generic implementation |
| Implement Sendable manually for a secret wrapper | Reject sealed constraint implementation |
| Construct SensorId outside dashboard.sensor | Reject even with a positive number |
| Import a module that indirectly imports its caller | Report the cycle with module paths |
| Publish sequence 8 then 3 to the same cache | Retain 8 while the instance lives |
| Ask an empty live cache | Return Ok(None) |
| Ask using a handle from before a restart | Return a transport error |
| One child in both fails while another is running | Request cancellation and finish cleanup before returning |
| Resolve an authorized service after recovery | Reach the replacement for a new call without replaying old work |
| Import a supervisor declaration without spawn authority | No children start |

## Values and resource lifetime checks for the locked data and resource decisions

| Case | Expected outcome |
|---|---|
| Read ASCII 443 with a trailing newline | Return Ok(443) as a Port |
| Read 65 bytes, even if the first 64 look valid | Reject excess input and release the file |
| Decode malformed UTF-8 | Return InvalidText before numeric parsing |
| Parse 0, 65536, +80 or an empty file | Return InvalidPort |
| Add an Int and Float without conversion | Reject the expression |
| Compute -7 / 3 and -7 % 3 | Produce -2 and -1 |
| Compare precomposed é and decomposed e plus acute | Unequal before normalization |
| Count the Canadian flag | Eight UTF-8 bytes, two scalars, one grapheme |
| Read an absent map key and a key storing None | Distinguish None from Some(None) |
| Destructure a possibly empty list with let [head, ..tail] | Reject the refutable binding |
| Use a logging guard or rely on a guard for exhaustiveness | Reject at compile time |
| Keep a small slice of a large binary | Retention is possible. Explicit copy detaches the slice. |
| Return a closure capturing a live file lease | Reject the escaping capture |
| Fail opening the second of two nested resources | Release only the first |
| Close fails after successful parsing | Return Io with the release error |
| Close fails after invalid text | Return InvalidText and record the secondary failure without payloads |
| Kill an actor with an open lease | Monitor reclaims the lease while the resource owner survives |

## Control flow and compilation checks for the locked control flow and compilation decisions

| Case | Expected outcome |
|---|---|
| Readings of 29, 30 and 34 with default limit 30 | Select 30 and 34 in order |
| Supply limit 34 through a pipeline | Select only 34 |
| Empty input to deliver | Return Ok(()) without sending |
| Second send fails | Stop there, propagate the error and leave the first send intact |
| Continue inside a using block | Release the lease before the next iteration |
| Release fails while breaking | Propagate release failure instead of completing the break |
| Break from a lambda nested inside a loop | Reject the cross-function jump |
| Log in a comprehension filter | Reject the impure filter |
| Project a value that would fault on a filtered-out item | Never evaluate that projection |
| Tail recursion with pending resource cleanup | No constant-stack guarantee |
| Omit a default on an indirect call through a function value | Require full arity or a wrapper |
| Supply a clock read as a default | Reject the nonconstant default |
| Import an unrelated helper with the same name as a method | Existing dot calls retain their meaning |
| Misspell @deprecated | Reject the unknown attribute |
| Compile a module with @test | Register the test without running it |
| Derive Equal for a nested secret | Reject and show the offending field path |
| Evaluate a pure user function in a constant | Reject outside the permitted expression subset |
| Evaluate cyclic constants or exceed the integer budget | Report a build diagnostic without runtime fallback |

## Production service checks for the locked production decisions

These are acceptance criteria for [Production services](production.md). They have not been executed.

| Scenario | Expected result |
|---|---|
| Definitive rejection | Stop without restarting the actor |
| Failure proven to precede dispatch | Retry only if policy and deadline permit |
| Timeout followed by late acceptance | Reconcile using the original key, no blind resend |
| Missing OutcomeUnknown arm | E2041 in CLI, editor and machine output with the original source span |
| Test declared while building a dependency | No test execution during compilation |
| Worker exits after dispatch and before recording the outcome | A replacement sees the durable intent |
| Source map build ID differs from the release | Refuse misleading source attribution |
| Logger receives a nested secret | Reject emission before buffering |
| Foreign adapter crashes with a sensitive payload | No raw error term in host telemetry |
| Exporter unavailable | Bound the queue, count dropped telemetry and preserve business state |
| Locked artifact contents changed | Refuse the build and invalidate affected trust approval |
| Hex dependency requires an unapproved build script | No execution, report the separate packaging requirement |
| Foreign worker sends an unknown success tag | Report contract failure and reconcile if dispatch was possible |
| External caller supplies an invalid constrained value | Reject before the exported function runs |
| Required sandbox missing on deployment target | Fail before readiness |
| Upgrade while delivery is pending | Reconcile with the original key across releases |
| Previous release cannot read the current job schema | Block automated rollback |

## Platform and identity checks

| Case | Expected outcome |
|---|---|
| Decode 01 00 00 00 2A 00 D7 | Sequence 42 and 215 tenths |
| Decode 01 00 00 00 2A FF F6 | Sequence 42 and −10 tenths |
| Truncate the first frame or append an extra byte | Malformed at decoder |
| Change the version to 02 | UnsupportedVersion |
| Length prefix exceeds remaining input | No match and no speculative allocation |
| Use a later field as a length | Reject at compile time |
| Path sequence disagrees with payload | Reject before storage |
| Repeat PUT with identical content | One durable row, initial 201 then 204 |
| Reuse a key with different temperature | 409 and preserve the first value |
| Concurrent conflict invisible in initial snapshot | Use a fresh authorized read, unresolved if inconclusive |
| Lose connection during commit | Unknown outcome until reconciled |
| Discover a new endpoint | No grant follows from membership |
| Forward a local deadline | Transmit bounded remaining time, never the local clock value |
| Build against missing schema snapshot | Fail checked SQL validation offline |
| Generate API documentation | Check examples without running them |
| Parse a nested List<Option<Int>> and a binary pattern | Distinguish generic closers from binary delimiters |
| Use a raw route string containing braces | Preserve placeholders literally |
| Check project identity | Ternlo, ternlo and .ternlo |
