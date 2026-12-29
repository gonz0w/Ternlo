# M9 · Multi-sensor REST application

[web.app](src/app.ternlo) declares routes, validates inputs, queries PostgreSQL and commits each reading with an associated event. The [Ternlo client](src/client.ternlo) checks a decoded response against the requested sensor, allowed fields, integer ranges and alert threshold. [Middleware](src/middleware.ternlo) wraps typed handlers with a resource ID policy. The TLS host owns certificates, authentication, deadlines and the database pool. The service reuses the M7 bounded HTTP parser. Native Erlang distribution is disabled.

The [M11 workspace](../rest-packages/README.md) extracts the client, middleware and validation as versioned packages while preserving this standalone regression fixture.

## Try the demo

Use the compiler directory for all commands. Tested on macOS ARM64 with OTP 29, Elixir 1.20, PostgreSQL 18, Python 3, OpenSSL and curl. The release embeds the local ERTS and selected OTP apps. Native dependencies still need a compatible host. Choose a fresh output directory when rebuilding.

```sh
mix ternlo.check ../examples/rest
mix ternlo.test ../examples/rest
mix ternlo.release ../examples/rest _build/m9-release
sh ../examples/rest/setup.sh
python3 ../examples/rest/control.py start _build/m9-release
sh ../examples/rest/demo.sh
```

For an existing running instance, read a sensor or probe with compiled Ternlo.

```sh
curl -fsS --cacert _build/m9/ca.pem -H @_build/m9/reader.header https://127.0.0.1:19443/sensors/7/latest
_build/m9-release/bin/service probe "$PWD/_build/m9" 19443
curl -fsS --cacert _build/m9/ca.pem -H @_build/m9/writer.header https://127.0.0.1:19443/metrics
```

The demo creates four immutable readings. The latest values are 31.0 °C for sensor 7, 21.5 °C for sensor 8 and 34.0 °C for sensor 9. Alerts start at 30.0 °C. Replaying the demo returns four 204 responses.

| Method and path | Behavior |
|---|---|
| GET /ready | Public database schema, permissions and pool check |
| GET /metrics | Authenticated counts by status, cancellations and cumulative durations |
| PUT /sensors/{sensor}/readings/{seq} | Accept a JSON object with exactly sequence and tenths |
| GET /sensors/{sensor}/readings/{seq} | One reading or 404 |
| GET /sensors/{sensor}/latest | Highest sequence or 404 |
| GET /sensors/{sensor}/readings | Up to 50 readings, descending by sequence |
| GET /sensors/{sensor}/events | Up to 50 alert decisions, including nullable labels |

```sh
curl -si --cacert _build/m9/ca.pem -H @_build/m9/writer.header \
  -H 'Content-Type: application/json' -X PUT \
  -d '{"sequence":43,"tenths":295}' https://127.0.0.1:19443/sensors/8/readings/43
```

Sequence is an unsigned 32-bit integer and must match the URL. Temperature is signed 16-bit tenths. Invalid JSON or duplicate fields return 400, invalid domain values 422, unsupported media 415 and oversized requests 413. Missing credentials return 401 and insufficient scope 403. First write returns 201 with Location, identical replay 204 and conflict 409. A 504 or lost response can mean an unknown write outcome. Reconcile by reading the same key. A missing row can still be in flight.

## Build another service

Use a project root with [web.json](web.json), src, sql/schema.json, sql/queries and sql/migrations. Pass that root to Mix so the checker loads the query catalog. The required entry point is a pure web.app.routes function returning a list of method, path template, permission and handler tuples. Each handler receives Database, Map<String, Int>, Json and Deadline and returns Result<(Int, Json), ServiceError>. Register GET routes as read and PUT, POST, PATCH or DELETE routes as write. Each route needs the configured resource parameter. Templates support literal segments and unsigned numeric placeholders. The host rejects ambiguous routes before binding. Write routes expect JSON. The optional probe mode calls web.app.probe with a reader client.

- **std.sql** derives functions from named SQL files at compile time. For example, sql.find(repo, seq, deadline) returns a fallible list of integer pairs. The host supplies the first two BIGINT parameters from authenticated tenant and resource scope. No Ternlo code chooses a raw SQL string or supplies the tenant. A single selected column yields scalar rows, multiple columns yield tuples. Supported snapshot types are bigint, integer, smallint, text and boolean. A trailing ? maps a nullable column to Option.
- **std.db** runs db.transaction(repo, callback, deadline) at Read Committed. A successful Result commits, an error rolls back, and an interrupted lease discards the socket. Writes require a transaction and a write grant. A transaction handle is process-local and expires with its callback. These handles cannot cross actor boundaries.
- **std.json** provides fallible encode and decode plus object, array, integer, string and boolean accessors. The Json variants are JNull, JBool, JInt, JFloat, JString, JArray and JObject. Use explicit domain codecs for application types. The codec limits encoded bytes to 65,536 and nesting depth to 32.
- **std.http** exposes http.request(peer, method, path, body, deadline). The TLS client accepts a granted peer rather than an arbitrary URL, verifies the local CA and localhost name, follows no redirects and sends trace context. It retries GET once on unavailability or 503 when the deadline permits. A dispatched write with no reliable reply returns OutcomeUnknown.

The [offline SQL checker](../../compiler/lib/ternlo/sql.ex) accepts a restricted grammar for public tables, ordered equality placeholders and bounded SELECT, INSERT with key conflict handling, UPDATE and DELETE with RETURNING. Use the example spelling. SELECT requires LIMIT 1–100. No joins, arbitrary predicates, dynamic identifiers or runtime SQL. Results have a 100-row and 64 KiB budget and each protocol frame has an 8 KiB limit. Migrations are trusted administrator SQL. The [migration runner](migrate.py) verifies the applied checksum prefix before executing pending numbered migrations in order. The packaged release includes the plan and migration files. Startup checks declared columns, nullability, keys and required table privileges against the live database. The snapshot cannot prove every migration constraint or production query cost.

## Runtime policy and verification

The demo uses 12 supervised TLS workers, four reusable database connections, 4 KiB bodies and a 3 s request budget. X-Timeout-Ms can shorten the budget. The HTTP parser limits headers to 8 KiB and 32 fields. Pool saturation returns 503. A deadline or client disconnect terminates the request process and closes its borrowed database connection. A statement may still complete on the server. PostgreSQL also applies statement, lock and idle transaction timeouts. Metrics are in memory. JSON logs in _build/m9/live.log contain route templates, named queries, timings and trace IDs. Incoming traceparent version 00 connects HTTP and query spans. The probe prints requested data to the caller.

The writer is scoped to tenant 1, sensors 7–9 and metrics. The reader is scoped to tenant 1, sensor 7. The other identity reads and writes tenant 2, sensor 7. Setup generates local bearer credentials and a test CA in _build/m9. The Unix-socket-only database trusts connections from within that private directory. Treat the OS account, migration scripts, compiler and release directory as trusted. This preview has static token files and loopback TLS. It does not provide production identity provisioning, key rotation, a remote database transport, a telemetry exporter or independent database row-level security. Removing _build/m9 destroys its persisted state.

Run the live test against a separate fixture. It truncates only the two tables in m9-test and temporarily changes test privileges. It verifies rollback, lost replies, VM restart, tenant separation, concurrency, cancellation, backpressure, retries, trace redaction and in-flight drain.

```sh
mix ternlo.release --verify ../examples/rest _build/m9-release
sh ../examples/rest/setup.sh test
python3 ../examples/rest/verify.py _build/m9-release
pg_ctl -D _build/m9-test/pg -m fast -w stop
```

Stop the demo without deleting data. To resume, repeat setup and start.

```sh
python3 ../examples/rest/control.py stop
pg_ctl -D _build/m9/pg -m fast -w stop
```
