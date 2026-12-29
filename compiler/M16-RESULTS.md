# M16 · Language maturity and distributed service

The [1.3.0 application](../examples/mature/README.md) is installed on three existing Linux virtual guests on one Mac. Each runs an Erlang writer with a supervised Ternlo classifier plus the existing read service. The application contains 357 lines across ten Ternlo source files including packages and tests. HTTP transport, database pooling, actor transport and task coordination remain in Erlang. The installer and probes use Python. See the [language profile](../design/m16.md) for semantics.

## Evidence

| Check | Result |
|---|---|
| Compiler and runtime | 203 passed with Linux worker tests enabled and warnings treated as errors |
| Application | Six tests passed, including 500 generated readings and all six orderings of three events |
| Editor | Ten files passed formatting. The DAP probe stopped three times in web.validation.reading, inspected the sequence parameter, resumed and exited successfully |
| Compatibility | All nine previous public module manifests passed against the final build |
| Deployment | 117 expected files matched on each guest, including optional HTTP/2 dependencies |
| [Native HTTP/2](measurements/m16/verified.json) | Two simultaneous TLS streams per guest. Each returned 50 NDJSON readings and counts of 11 alerts and five normal readings in the latest 16. All three public summary responses agreed. Unauthorized sensor access returned 403 |
| [Remote classification](measurements/m16/actors.json) | Traced VM 1 → 2 for sensor 7, 2 → 3 for sensor 8 and 3 → 1 for sensor 9. Each returned 201 on create, 204 on replay and 409 on conflict. Three new persisted pairs, zero mismatches |
| [Final gateway checks](measurements/m16/acceptance.json) | Each reused its HTTP/2 connection, denied the out-of-scope read and matched the primary on sensor 7 sequence 308575. The whole-table comparison found zero missing or inconsistent events on every replica |

A second native read after the remote writes returned ten alerts and six normal readings on each VM. The window moved by one sensor 7 reading. The rollout applied migration 003 once and then successfully rechecked all three ledger entries on redeployment. The original two migrations were adopted from the existing deployment.

The verified release digest is `e2aa9afd137b9d9b32cbf074014f83b3994abebfbaa43b90e0f10751e6387ae4`. The separately built [Cowboy listener](ops/hosts/ternlo_h2.erl) and its three pinned dependencies are included in the guest inventory, outside the base release digest.

## Boundaries

The run exercised real guest-to-guest traffic on a shared physical machine. It measured functional correctness. It did not repeat the M15 failover benchmark or reboot the guests. Native HTTP/2 is a private read listener. Streaming is bounded by the checked query result. The public gateways retain their existing write path. Remote actor syntax currently targets the classifier protocol only. Deterministic ordering tests cover a pure model. The debugger supports function-entry breakpoints and scalar parameters during local tests. The VSIX was built and the protocol tested without launching the graphical editor.
