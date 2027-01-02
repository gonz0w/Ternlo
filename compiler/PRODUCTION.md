# M12 · Packaged sensor deployment

The [packaged sensor service](../examples/rest-packages/README.md) was tested on one local machine. In this M12 example the 1.1.0 release occupies the green slot. A new checkout has no running service. A loopback TCP gateway sends new connections to the active slot while OTP terminates TLS 1.3. The host deployment uses PostgreSQL 18.6 over a private Unix socket. The separate container smoke test uses PostgreSQL 17. No public listener, external registry, DNS service or cloud account is needed.

## Inspect and operate

Use the compiler directory. Keep `_build/m12/state` private. It contains the PostgreSQL data directory, logs, private tokens and TLS key. Cleaning the build tree would destroy this local deployment. Do not commit, upload or cache that directory. For long-term operation use a separately backed-up data volume and an OS service manager.

```sh
cd compiler
curl --fail --cacert _build/m12/state/secrets/server.pem https://127.0.0.1:19453/ready
bin/ternlo release --verify ../examples/rest-packages _build/m12/green
python3 ops/fleet.py plan green
```

Read the authenticated metrics endpoint without putting a token in a process argument.

```sh
PYTHONPATH=ops python3 - <<'PY'
from fleet import KEYS, request
print(request("/metrics", token=(KEYS/"writer.token").read_text().strip()))
PY
```

The following commands change the local deployment. Run them individually when needed.

| Command | Effect |
|---|---|
| `python3 ops/fleet.py switch blue` | Verify and start 1.0.0, check readiness and authentication, switch new traffic and drain the previous VM |
| `python3 ops/fleet.py switch green` | Return to 1.1.0 or restart that version with refreshed runtime settings |
| `python3 ops/fleet.py rotate` | Generate a new reader token, redeploy and drain. Update readers from the protected token file |
| `python3 ops/fleet.py stop` | Drain the active service, stop the gateway and shut down only the dedicated cluster |

To restart after an orderly stop, use `setup`, `switch green` and `start` in that order. The operator serializes commands with a local file lock. There is a single gateway, database and host. An unplanned host failure can require manual recovery. This preview does not automatically fail over to another machine.

## Stage from a fresh checkout

Use Elixir 1.20.4, OTP 29, Python 3, PostgreSQL 18 command-line tools and OpenSSL. The baseline script recreates the previously approved application using the M12 runtime and the original 50-row query. It refuses to overwrite existing inputs. Both versions support the same schema.

```sh
python3 ops/baseline.py
bin/ternlo release _build/m12/baseline _build/m12/blue
bin/ternlo release ../examples/rest-packages _build/m12/green
python3 ops/fleet.py setup
python3 ops/fleet.py plan blue
python3 ops/fleet.py migrate blue
python3 ops/fleet.py switch blue
python3 ops/fleet.py start
```

A first setup creates a private cluster and credentials with a 30-day local certificate. The owner authenticates via local peer mapping. The app role depends on the protected socket directory. The gateway listens on 19453 and the two BEAM slots alternate between 19454 and 19455. All listeners bind only to 127.0.0.1. The gateway forwards TLS bytes without terminating TLS. It has a ten-second idle timeout.

The migration command verifies the release, checks the existing ordered SHA-256 ledger, serializes updates with a transaction-scoped advisory lock and applies missing trusted SQL with its receipts in one transaction. Use transaction-compatible scripts and backward-compatible schema changes. Plan rolls its transaction back. Release rollback switches code only. No automatic down migration runs. Use a tested database backup and restore procedure before destructive schema work.

## Security and observability

- The runtime accepts only `workers`, `pool_size`, `request_ms` and `max_body` overrides from `state/runtime.json`. The tested values are 16, 8, 3000 and 4096. Changing the tenant scope or route policy requires rebuilding. The process rejects malformed settings and unsafe secret permissions in deploy mode.
- The operator places the server key, identities and random bearer tokens under a private directory with owner-only files. The server keeps token hashes for constant-time comparison. Route checks enforce tenant, resource and operation restrictions. Rotation currently covers the reader. Writer and certificate replacement need separate operator management.
- Only the root application may declare aggregate Grants. The compiler checks dependency capabilities and the root's allowance. Production packages still execute as trusted first-party BEAM. The compiler, OS identity, approved source, deployment operator and database administrator remain trusted.
- JSON lines in `state/blue.jsonl` and `state/green.jsonl` include the package-lock digest, route template, status, durations, trace, parent and span IDs. Standard traceparent context links inbound requests, client calls and SQL operations. Logs omit tokens, bodies and SQL text. The local gateway has no external collector or automatic log rotation. Provision retention and disk limits before longer runs.
- The metrics identity can read response status and latency bucket counts, query time, cancellations, deadlines, pool occupancy, BEAM process count, memory and scheduler queue. Counters reset on VM restart. Readiness checks PostgreSQL, the schema and privileges.
- The TLS test fixture is local. Internet deployment would require managed certificates and credentials, ingress controls, external monitoring, capacity planning, backup restoration tests and an independent deployment review.

## Build and release checks

```sh
bin/ternlo build --jobs 4 --cache _build/m12/cache --out _build/m12/beam ../examples/rest-packages
bin/ternlo verify ../examples/rest-packages _build/m12/beam
mix run ops/compiler_bench.exs
sh ops/ci.sh
python3 ops/container.py --test
```

The incremental stage caches code generation per module, keyed by the exact generated forms, compiler worker, OTP compiler fingerprint, system architecture and emulator version. Parsing, checking, lowering and metadata generation still run. A corrupted cache entry is recompiled. Keep the cache local and trusted. Its checksum cannot authenticate an arbitrary cache provider. Releases and independent verification bypass this cache. Parallelism defaults to four workers and can be set from one to sixteen for builds.

The [CI script](ops/ci.sh) checks formatting, tests, capabilities, signed package registry round trips, LSP behavior, cold and warm builds, independent verification and two matching release inventories. Set `TERNLO_WORKER_IMAGE` to a trusted image digest to include the Linux worker profile. Set `M12_LOCK` from a protected CI setting to enforce a separately reviewed digest. The [workflow](../.github/workflows/ternlo.yml) also builds and tests the Linux image. Reproducibility is scoped to the same compiler, OTP, architecture and environment. The hosted workflow runs these checks on PRs and manual dispatches. On main it [verifies the tested integration](../PROJECT.md#verification) before deciding whether to repeat the build.

The container builder sends only the verified ebin and SQL directories, web configuration and entrypoint to a digest-pinned Linux OTP base. It excludes the local runtime, state and secrets. The smoke test uses disposable, network-disabled containers, a shared PostgreSQL socket, ephemeral test credentials, a read-only app filesystem, non-root execution, dropped capabilities, bounded memory and processes, and a temporary filesystem for secrets. It checks a TLS read via the compiled Ternlo client and sends SIGTERM to verify drain. The image remains local as `ternlo-sensor:1.1.0`. The smoke test removes both test containers and their socket volume.

## Reproduce the measurements

Run only on a dedicated fixture in the blue state. The exercise intentionally stops its database briefly, rotates a credential and tests a failing migration. The load tests persist real data and replace previous aggregate reports.

```sh
python3 ops/load.py 60 8
python3 ops/exercise.py
python3 ops/load.py 120 8
python3 ops/compare.py
mix run ops/compiler_bench.exs
python3 ops/report.py
```

Open `_build/m12/report.html` for the local interactive report. The [results](M12-RESULTS.md) distinguish the mixed workload from the equal-rate comparison.
