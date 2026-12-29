# Preview contracts after M1

Versioned fixture recipes for the [roadmap](../../design/roadmap.md). M2-01 through M2-06 run in the [checker tests](../../compiler/test/checker_test.exs). M3-01 runs in the [backend tests](../../compiler/test/backend_test.exs) using a stock OTP VM. M4-01 through M4-08 run in the [core tests](../../compiler/test/core_test.exs). M5-01 through M5-05 run in the [actor tests](../../compiler/test/actors_test.exs) and [OTP harness](../../examples/monitor/verify.erl). Case IDs identify acceptance cases, separate from diagnostic codes.

| Case | Positive fixture or input | Negative change and expected outcome |
|---|---|---|
| M2-01 record and types | decoder.ternlo constructs Reading with Int fields | Replace seq with true and reject field type |
| M2-02 coverage | decoder.ternlo has a fallback | Delete final arm and require E2041 |
| M2-03 effects | guards.ternlo tests a Boolean | Replace guard with a logging operation and reject impure guard |
| M2-04 errors | decoder.ternlo ends in result? | End with () instead and report pending Result |
| M2-05 propagation | semantic/errors.ternlo with both operations returning Error | Change save error to Other and reject propagation |
| M2-06 lengths | binary.ternlo binds len before payload | Use an unbound size and reject it |
| M3-01 execution | Decode 01 00 00 00 2A 00 D7 into 42 and 215 | Remove last byte and return Err(Malformed). Run all five vectors in the roadmap. |
| M4-01 modules | Import a public function from a second module | Remove pub and reject visibility |
| M4-02 generics | Instantiate identity at Int and Bool separately | Pass a mixed list to a homogeneous list parameter and reject |
| M4-03 constraints | Bind 443 to Port | Bind 65536 and reject the range |
| M4-04 callback | Map a pure projection over readings | Capture a logger and invoke it in pure map, reject |
| M4-05 defaults | Override the limit by name in the alert example | Pass the optional limit positionally and reject |
| M4-06 text and collections | Run the alert comprehension over 29, 30 and 34 and select two | Interpolate a Secret and reject disclosure |
| M4-07 absence | Handle Some and None | Omit None and require E2041 |
| M4-08 tests | Build discovers @test without executing the body | Explicit test run of a failing assertion exits nonzero |
| M5-01 protocol | Publish to LatestReading under a supervisor | Send an undeclared message and reject |
| M5-02 restart | Resolve a replacement after child loss | Use stale instance and return a transport error |
| M5-03 admission | Admit up to configured credits | Reject one additional message without queuing |
| M5-04 deadline | Ask with a deadline | Omit deadline and reject the call |
| M5-05 grants | Run main with scoped output | Revoke output and deny the next use |
| M6-01 leases | [Read owned bytes](../../examples/resources/src/main.ternlo) | Reject lease return, storage or closure capture |
| M6-02 cleanup | [Release after success](../../compiler/test/resources_test.exs) | Kill the borrower and recover two descriptors |
| M6-03 constraints | Sendable data through a generic | Reject nested handles and secrets |
| M6-04 locked inputs | [Rebuild the local graph](../../compiler/test/packages_test.exs) | Alter a transitive source or worker artifact |
| M6-05 isolation | [Calibrate 20 to 42](../../examples/packages/README.md) | Deny absent grants, private dependencies and missing worker images |
| M7-01 typed handles | [Check repository and client calls](../../compiler/test/service_test.exs) | Reject missing deadlines, ignored errors, pure calls and handle transfer |
| M7-02 release | Rebuild the OTP inventory | Reject changed SQL or extra artifacts |
| M7-03 HTTP | [Store and read a frame](../../examples/service/verify.py) | Reject wrong scope, media type, length, version or sequence |
| M7-04 recovery | Lose a reply and restart the VM | Reconcile one row and refuse conflicting content |
| M7-05 lifecycle | Complete a partial request during drain | Fail readiness on privilege loss and check traces for payloads |
| M8-01 data | [Lists, maps, sets, tuples and vectors](../../examples/core/src/collections.ternlo) | Reject duplicate keys, unstable keys and unhandled errors |
| M8-02 matching | Match tuple, list tail, record and integer range patterns | Reject incomplete arms, covered ranges and refutable let |
| M8-03 interfaces | [Implement and forward combined bounds](../../examples/core/src/model.ternlo) | Reject missing bounds, signature drift, foreign owners and overlaps |
| M8-04 modules | [Use opaque values through public functions](../../examples/core/src/monitor.ternlo) | Reject field access and construction outside the defining module |
| M8-05 control | [Exit loops through file leases](../../compiler/test/language_test.exs) | Reject jumps across lambda boundaries |
| M8-06 numbers | [Exact arithmetic and half-even rounding](../../examples/core/src/numbers.ternlo) | Reject mixed types and unspecified decimal division |
| M8-07 OTP | [Report ordered alerts and sum 100,000 values](../../examples/core/verify.erl) | Verify stale input cannot replace newer samples |
| M9-01 typed SQL | [Compile a second schema](../../compiler/test/web_test.exs) | Reject unknown columns, unscoped queries and wrong types |
| M9-02 router and JSON | [Decode a typed reading](../../examples/rest/src/tests.ternlo) | Reject duplicate fields, ambiguous routes and inconsistent alerts |
| M9-03 durability | [Persist reading and event](../../examples/rest/verify.py) | Revoke event insert and verify rollback, restart after a lost reply |
| M9-04 isolation | Same key in two tenants | Reject a reader write and a different resource |
| M9-05 reliability | Trace spans and drain a partial request | Saturate pool, disconnect, expire deadline and retry GET |
| M10-01 formatting | [Format examples twice](../../compiler/test/tools_test.exs) | Refuse malformed input |
| M10-02 editor | [Navigate to SQL and rename a function](../../compiler/test/tools/lsp.py) | Report a typo in an unsaved buffer and offer a checked fix |
| M10-03 shell and docs | Evaluate validation code and search exported signatures | Discard failed bindings and escape markup |
| M10-04 VS Code | [Run providers on web.app](../../compiler/test/tools/vscode.js) | Restore the original source after an unsaved spacing change |
| M11-01 resolution | [Share a compatible transitive dependency](../../compiler/test/ecosystem_test.exs) | Reject conflicts, cycles and undeclared edges |
| M11-02 review | Verify approved sources and SQL | Reject drift, invalid capability declarations and missing approval |
| M11-03 registry | [Publish, fetch over TLS and test offline](../../compiler/test/tools/registry.py) | Reject changed bytes, an unpinned signer and version replacement |
| M11-04 inventories | Verify the CycloneDX dependency graph | Fail on a matching test advisory |
| M11-05 live service | [Build and run the packaged application](../../examples/rest-packages/README.md) | Exercise rollback, restarts and tenant isolation |
| M12-01 incremental | [Compare cached and parallel artifacts](../../compiler/test/build_cache_test.exs) | Corrupt a cache entry and edit a dependent type |
| M12-02 rollout | [Serve reads across both slots](../../compiler/ops/exercise.py) | Reject old token and unsafe config, roll back failed SQL and recover after PostgreSQL restart |
| M12-03 load | [Record client latencies](../../compiler/ops/load.py) | Fail if response bodies or committed changes disagree |
| M12-04 container | [Probe the Linux image](../../compiler/ops/container.py) | Require graceful SIGTERM drain |
| M12-05 CI | [Rebuild two inventories](../../compiler/ops/ci.sh) | Fail on any difference |
| M13-01 typed mesh | [Route supervised decisions](../../compiler/test/cluster_test.exs) | Reject invalid scope, message, deadline and capability |
| M13-02 partition | [Verify trace and rolling replacement](../../compiler/ops/cluster_checks.py) | Fence isolated writer and replay after healing |
| M13-03 scaling | [Compare one to three VMs](../../compiler/ops/scale.py) | Fail on mismatched actor counts, responses or commits |
| M13-04 failure | [Kill one managed VM](../../compiler/ops/recovery.py) | Reconcile ambiguous writes and require membership recovery |
| M14-01 remote asks | [Check two boolean replies and peer identity](../../compiler/ops/hosts/rpc_check.py) | [Reject schema drift and authority types](../../compiler/test/rpc_test.exs) |
| M14-02 routing | [Rotate HTTPS identities](../../compiler/ops/hosts/rotate.py) | [Reduce admission after errors](../../compiler/ops/hosts/test_policy.py) |
| M14-03 scale | [Measure the API tier](../../compiler/ops/hosts/bench.py) | [Check all replica contents](../../compiler/ops/hosts/profile_cluster.py) |
| M14-04 recovery | [Cut guest power](../../compiler/ops/hosts/failure.py) | Check promotion, write reconciliation and changed boot identity |
| M15-01 fencing | [Confirm process exit](../../compiler/ops/hosts/test_resilience.py) | Reject a changed lease or missing synchronous peer |
| M15-02 session | [Read from another replica](../../compiler/ops/hosts/test_session.py) | Reject older data, never retry a denied request or a PUT automatically |
| M15-03 batch | [Send three asks in order](../../compiler/ops/hosts/rpc_check.py) | [Reject a malformed member before dispatch](../../compiler/test/rpc_test.exs) |
| M15-04 replication | [Merge concurrent changes](../../examples/distributed/src/replicas.ternlo) | Replaying earlier state must preserve deletions |
| M15-05 campaign | [Vary outage and role](../../compiler/ops/hosts/campaign.py) | [Report missed recovery objectives](../../compiler/ops/hosts/dashboard.py) |

## Semantic diagnostic codes

| Code | Meaning |
|---|---|
| E1001 | Type mismatch or infinite type |
| E1002 | Duplicate declaration or binding |
| E1003 | Invalid signature, arity, field list or recursion |
| E1004 | Unknown name, field or type |
| E1005 | Syntax outside the implemented semantic subset |
| E1006 | Ambiguous type |
| E1007 | Private type exposed by a public contract |
| E2001 | Ordinary call in a pure context |
| E2002 | Unsupported constant expression |
| E2041 | Incomplete pattern match |
| E2042 | Unreachable arm |
| E2043 | Coverage analysis budget exhausted |
| E2044 | Refutable let pattern |
| E2101 | Invalid binary length reference |
| E2102 | Literal outside its binary field range |
| E3001 | Unhandled Result or unsupported transfer |
| E3002 | Propagation outside a fallible function |
| E2201 | Invalid constraint or out-of-range literal |
| E4001 | Missing module or unknown alias |
| E4002 | Member absent from the public interface |
| E4003 | Module cycle, duplicate or reserved module |
| E4101 | Invalid test declaration or direct test invocation |
| E5001 | Missing or incorrect terminal state transition |
| E5002 | Unknown message, wrong mode or invalid actor operation |
| E5003 | Missing deadline or extra message arguments |
| E5004 | Invalid policy, child declaration or supervisor operation |
| E5005 | Non-transferable actor state or payload |
| E6001 | Lease passed outside an approved borrowing operation |
| E6002 | Invalid using acquisition or error boundary |
| K6001 | Package or lock validation failed |
| K6002 | Missing or invalid operator approval |
| K6003 | Artifact inventory mismatch |
| S7001 | Unsupported SQL or snapshot drift |
| S7002 | Incompatible service exports |
| S7003 | Release inventory or content mismatch |
| E8001 | Invalid collection key or duplicate map literal key |
| E8002 | Loop control outside an enclosing loop |
| E8003 | Decimal division without explicit policy |
| E8101 | Invalid interface or bound |
| E8102 | Invalid implementation, ownership or signature |
| E8103 | Missing implementation or required bound |
| E9001 | Unknown named SQL query |
| S9001 | Unsupported SQL or invalid schema snapshot |
| S9002 | Invalid web application entry point or unsupported project combination |
| S1002 | Disallowed interpolation type, including Secret |

The semantic files are valid syntax fixtures. [failing_test.ternlo](semantic/failing_test.ternlo) compiles successfully and fails when explicitly tested. The checker accepts [errors.ternlo](semantic/errors.ternlo) and rejects [unhandled.ternlo](semantic/unhandled.ternlo) at the ignored binding. The original valid/errors.ternlo remains a parser-only fragment referring to undeclared helpers.
