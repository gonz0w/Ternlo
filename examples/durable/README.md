# Persistent warehouse

See the [three-guest recovery results](../../compiler/M19-RESULTS.md) for worker takeover and matched Ternlo, Elixir and Erlang replay measurements.

Start with the [migrated warehouse](../../design/m19-warehouse.md). Build the entire directory to include typed recovery and transfer policy. The local check exercises PostgreSQL rollback and recovery without guest access.

Try [recoverable transfer sagas](saga/README.md) to exercise duplicate deliveries, interrupted steps and refunds on three fresh Erlang VMs.

The [persistent actor example](../../design/m19-persistent.md) compares cold replay with recovery from recorded snapshots on a local Erlang VM.

Try [typed event migration and replay](../../design/m19-events.md) locally without starting PostgreSQL or the guest lab.

[Inventory](src/ledger.ternlo) evaluates reservations and transfers. The [PostgreSQL journal](sql/001.sql) persists the commands, changes, snapshots, refund holds and receipts. The [audit module](audit/replay.ternlo) can replay retained events in Ternlo. See [M18 results](../../compiler/M18-RESULTS.md) and the [implementation profile](../../design/m18.md).

## Run the existing rolling upgrade exercise

Use the existing M16 three-guest lab with its PostgreSQL primary, TLS configuration, guest Cowboy installation and local SSH state. Run from the compiler directory. The M17 and M18 temporary warehouse processes use the same private ports. Leave the sensor deployment running.

```sh
bin/ternlo test ../examples/durable/src
mix test test/durable_test.exs
python3 ops/hosts/durable.py
```

The first exercise builds and verifies both revisions in _build/m18, installs a fresh isolated schema, starts three warehouse processes, injects a pre-commit failure, rolls through a schema and writer upgrade, verifies the result and stops the warehouse processes. It prints a schema name and retains _build/m18/SCHEMA.json. After all three heartbeats have expired, substitute that name below.

```sh
python3 ops/hosts/durable.py recover SCHEMA
```

Recovery expects the ten-command state created by the first exercise and advances it to twelve commands. Run the recovery stage once per fresh schema. The scripts leave the warehouse data, logs and artifacts available for inspection. No sensor table is migrated. They do not keep a warehouse HTTP endpoint running after validation.

## Private API during the exercise

POST newline-separated JSON to /orders on guest loopback port 19917 using HTTP/2 over TLS, the existing writer bearer token and application/x-ndjson. The [probe](../../compiler/ops/hosts/durable_probe.py) handles this inside a guest.

| Command | Meaning |
|---|---|
| `[31,1,0,5]` | Reserve five units from depot 1 under key 31 |
| `[32,1,2,7]` | Transfer seven units from depot 1 to depot 2 |
| `["status",32]` | Read the command phase, result and worker |
| `["stock",1]` | Read available units, held capacity, snapshot version, tail count and owner |
| `["preview",11]` | Test a remote decision against a hypothetical 100 units without changing stock |

The submission response is an acknowledgement. Poll status until done, rejected or compensated. Reuse the original key and payload after an ambiguous response. A new key requests another operation.
