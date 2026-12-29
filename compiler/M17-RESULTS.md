# M17 · Generalization beyond the sensor service

The [warehouse application](../examples/warehouse/src/stock.ternlo) compiled to BEAM and ran on three existing local Linux guests alongside the M16 sensor deployment. It uses a new Inventory protocol with typed remote calls, concurrent balance reads and supervised in-memory stock. See the [implementation profile](../design/m17.md) for the transport, tooling and language boundaries.

## Three-guest test

Each client held its HTTP/2 upload open until the first reservation result arrived. It split the following command across two DATA frames, then requested 999 units. Each server queried its two peers concurrently over mutually authenticated TLS. The [captured responses](measurements/m17/warehouse.json) show the state across requests.

| Guest | Stock owner | Units requested | Early balance | Two peer balances | Oversized request |
|---|---|---|---|---|---|
| 1 | 2 | 11 | 89 | 89, 100 | Rejected |
| 2 | 3 | 12 | 88 | 88, 100 | Rejected |
| 3 | 1 | 13 | 87 | 87, 89 | Rejected |

The final 89 matches the reservation made through guest 1. The three temporary warehouse VMs exited. I verified that the warehouse ports were clear and the three sensor gateways remained healthy. All guests share one physical Mac. File extraction reported guest clock skew, so the evidence supports functional results only.

## Compiler and tools

- 211 tests passed with Linux worker coverage and warnings treated as errors. The [new regression tests](test/generalization_test.exs) include a separate mailbox protocol and an actual supervised actor restart in a disposable VM.
- The warehouse test, query and simulation test, and all six sensor application tests passed. Seven warehouse artifacts verified. The existing sensor release retained digest `e2aa9afd137b9d9b32cbf074014f83b3994abebfbaa43b90e0f10751e6387ae4`. All nine older public manifests passed compatibility checks.
- The debug adapter stopped five times, stepped through the validation handler, inspected the local size value of 2 and completed successfully. The VSIX was rebuilt. The graphical editor was not launched.
- The [query builder example](../examples/plans/report.ternlo) produced a scoped events query with a Boolean parameter and nullable label. It was validated offline. No database migration was needed.

## Reproduction

Run from the compiler directory with the M16 fleet running and its local SSH state available. Use a fresh output directory for the initial build. Repeat runs can start with verification.

```sh
bin/ternlo build --out _build/m17/app ../examples/warehouse/src
bin/ternlo verify ../examples/warehouse/src _build/m17/app
bin/ternlo test ../examples/warehouse/src
python3 ops/hosts/warehouse.py
```

The [runner](ops/hosts/warehouse.py) uses the existing guest Cowboy installation and private test network. It launches three independent BEAM processes, writes results under _build/m17 and stops its own processes. The warehouse state is temporary. The restart test confirms that an actor starts again with 100 units. Duplicate reservations currently count twice. Durable inventory would require persistent storage and idempotency keys.
