# Discover a remote actor

Use [Remote<A>](m17.md#typed-peers) for a checked actor protocol. The trusted host chooses the actor name, owner and wire codec. The new [directory adapter](../compiler/src/ternlo_discovery.erl) lets a long-lived client find the current export on each operation.

```erlang
Name = <<"box">>,
Directory = fun() -> #{Name => {2, 7}} end,
Peer = ternlo_discovery:remote(Name, Directory, Transport),
client:submit(Peer, ternlo_rt:deadline(1000)).
```

Here 2 identifies a peer and 7 is the ownership generation. The [client test](../compiler/test/discovery_test.exs) supplies an in-memory transport. In a changing cluster read the current authoritative directory each time. The host must fence the previous owner before publishing a new route, increment the generation on handoff and withdraw uncertain routes. There is no election, replicated registry or partition consensus here. A stale directory and an unfenced old server can agree on an obsolete route.

## Serve a request

1. Publish only the authorized names. Store `Name => ternlo_discovery:bind(Generation, LocalPid)` in the owner's export map. Bind once per instance. Replace the binding on restart even if the generation stays the same. Remove it on withdrawal. Serialize map updates and dispatch on the owner.
2. Provide `Transport(Peer, Request, Limit)` for a single exchange. Authenticate both peers, restrict allowed exports and operations, check protocol compatibility and bound frames. Encode a lookup as `{lookup, Name, Generation}` or a call as `{call, Name, Generation, Token, Request}` using an explicit wire codec. Never send Erlang terms, PIDs or grants over the network. Respect the original local deadline across both exchanges. Bound a publish with host policy.
3. On the owner, pass the decoded request to `ternlo_discovery:serve(Exports, Request, Dispatch)`. The server checks generation, liveness and the fresh 16-byte instance identity on use. Dispatch receives the exact local PID and decoded operation. Use only the local handle for that PID. Resolving a replacement inside dispatch could send the message to the wrong actor. The instance identity is a freshness check. Authentication and authorization remain transport responsibilities.
4. For a typed peer the operation is `{MessageName, Arguments}`. Return `{ok, Value}` after validating the reply or `{ok, unit}` for a successful publish. Discovery failures surface as `Unavailable` to the typed caller. Failure after dispatch leaves the outcome uncertain. Do not automatically repeat an effect.

## Observe lookup separately

Hosts can call `lookup(Routes, Name, Exchange)` followed by `call(CurrentRoutes, Ticket, Operation, Exchange)`. Here Exchange takes just the peer and request. A successful lookup returns a process-local single-use ticket. A call consumes it before network I/O and rechecks the route. This prevents local reuse, including after disconnection. It does not deduplicate messages on the server.

| Result | Meaning | Action |
| --- | --- | --- |
| `missing` | No route, no export or dead actor | Wait for the host to publish a live export |
| `stale` | Generation, instance or route changed, or ticket consumed | Discard the ticket and resolve again |
| `unavailable` | Transport failed or reply was unusable | Check the outcome before another operation |

Record these fixed outcomes separately from private requests and handles. Use [replay decisions](m19-persistent.md#inspect-replay) when inspecting recovered state.

## Reproduce the check

From `compiler/`, run `mix test test/discovery_test.exs test/persistent_test.exs --warnings-as-errors` and `python3 -B ops/hosts/discovery_check.py`. The latter builds and verifies the warehouse and runs the closed binary protocol in memory.

Only with an approved [three-guest lab](../compiler/ops/hosts/README.md) and scheduled window, add `--guests` to the Python command. The [controller](../compiler/ops/hosts/discovery_check.py) uses pinned SSH, temporary memory-backed files and one bounded BEAM per guest under the service account. The [probe](../compiler/ops/hosts/discovery_probe.erl) uses the existing mesh certificates with mutual TLS and peer pins on private port 19929. It exports only the synthetic warehouse projection's committed head. It never opens a database.

All three guests check repeated cold replay and snapshot replay against a known balance. Guest 1 checks a missing export on guest 2, a dropped test connection, rejection after projection replacement, fresh resolution, then stale and current generations on guest 3. The fixtures exercise host-provided routing decisions without moving a live owner. The controller checks service readiness and scratch removal. On failure, verify the temporary processes have exited and the services remain ready before diagnosing or scheduling another run.
