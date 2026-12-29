# Multi-sensor API 1.3.0

The application runs on the existing three Linux guests. [Routes](src/app.ternlo) validate input, choose retries, call the remote actor and commit a reading and event in a single transaction. [Policy](src/policy.ternlo) supplies the threshold and parallel counts. [Shard](src/shard.ternlo) defines the classifier, its supervisor and restart limits. The client, validation and middleware packages remain independently versioned.

GET /sensors/7/summary returns alerts and normal counts for the latest 16 readings. The named [window query](sql/queries/window.sql) uses a JSON select plan inside the locked query catalog. The compiler validates identifiers, projections, filters and limit, injects tenant and sensor placeholders, and infers the Ternlo result type. Pass additional equality filter values in declared order. The plan is compiled before deployment. Do not feed this file directly to psql.

Run from the compiler directory.

```sh
bin/ternlo check ../examples/mature
bin/ternlo test ../examples/mature
python3 ops/hosts/debug_probe.py
bin/ternlo release --verify ../examples/mature _build/m16/release
```

For a new build use `bin/ternlo release ../examples/mature _build/m16/release` with a fresh output directory. The guest installer needs the running M15 fleet, its local state, an available synchronous primary and the three pinned archives in the local Hex cache listed in [h2.sh](../../compiler/ops/hosts/h2.sh). Keep the previous release and boot images for rollback.

```sh
python3 ops/hosts/mature.py install
python3 ops/hosts/mature.py verify
python3 ops/hosts/mature.py actors
```

Install verifies the release, builds the optional native listener, checks compatibility, records the existing two migrations and applies the third in a transaction. It restarts application processes one guest at a time and updates their boot seeds. The migration ledger rejects checksum changes. Only use reviewed migration SQL. Restoring an old application leaves the additive index and ledger in place. Both verification commands insert three durable readings each. Use an otherwise idle test fleet.

External requests still use the existing authenticated gateways. The private GET listener speaks HTTP/2 over TLS on guest loopback ports 19854 through 19856. Request application/x-ndjson for a list route. The handler materializes a bounded response before streaming individual JSON lines. It does not hold a PostgreSQL cursor open. [Results](../../compiler/M16-RESULTS.md) include the tested limits.
