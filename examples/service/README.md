# Ternlo M7 · Persistent readings

The [Ternlo application](src/readings.ternlo) combines the existing binary decoder and alert functions with a supervised Latest actor. PostgreSQL owns the immutable readings. The actor accepts only increasing sequence numbers and rehydrates from the store at boot and on latest reads. The Erlang host owns sockets, authorization, deadlines and database transactions. Eight supervised workers each handle one HTTP/1.1 exchange at a time over TLS 1.3. Erlang distribution stays off.

## Run the local preview

Use the compiler directory for every command below. Tested on macOS ARM64 with Elixir 1.20, OTP 29, PostgreSQL 18, OpenSSL and Python 3.14. Put the PostgreSQL tools on PATH. Build into a fresh output directory. Reuse the existing directory for verification or choose another name after changing the compiler or application.

```sh
mix ternlo.release ../examples/service _build/m7-release
sh ../examples/service/setup.sh
python3 ../examples/service/control.py start _build/m7-release
```

The launcher rebuilds and verifies the inventory before starting. To verify independently, run `mix ternlo.release --verify ../examples/service _build/m7-release`. The release includes ERTS, selected OTP applications, BEAM modules, SQL and SHA256SUMS. It uses the build host's platform and native library dependencies. Verification trusts the local sources, compiler and OTP installation. Keep the verified directory under operator control. Direct execution of bin/service skips the rebuild check.

```sh
_build/m7-release/bin/service put "$PWD/_build/m7" 18443 42 215
_build/m7-release/bin/service get "$PWD/_build/m7" 18443 42
curl -fsS --cacert _build/m7/ca.pem https://127.0.0.1:18443/ready
curl -fsS --cacert _build/m7/ca.pem -H @_build/m7/auth.header https://127.0.0.1:18443/sensors/7/latest
printf '\001\000\000\000\052\000\327' | curl -si --cacert _build/m7/ca.pem \
  -H @_build/m7/auth.header -H 'Content-Type: application/octet-stream' \
  -X PUT --data-binary @- https://127.0.0.1:18443/sensors/7/readings/42
```

The v1 client pins the local test CA, localhost name and loopback address. The default protocol is 1. An explicit X-Ternlo-Version must match. A bearer token grants reads and writes for tenant 1, sensor 7. GET /ready checks the database contract and supervised worker without credentials. Other routes require authorization. GET /sensors/7/readings/42 returns the stored sequence, sensor, signed tenths of a degree and an alert at 30 °C or above. Missing keys return 404.

PUT takes exactly seven bytes, version 1 followed by a big-endian unsigned 32-bit sequence and signed 16-bit tenths. A path mismatch or malformed frame returns 400. Oversize and unsupported media return 413 and 415. First insertion returns 201 with Location. An identical replay returns 204 and conflicting content returns 409. The sequence must never be reused for a different reading.

ReadingRepo and RemoteReadings are host-supplied handles. Both require a Deadline and return a Result with ServiceError. The fixed SQL profile pins exact reviewed files to the v1 binary parameter and result codecs. It rejects all other SQL and snapshot edits until the codecs and contract are explicitly reviewed. Startup checks columns, key, sequence constraint and privileges. Each operation owns a fresh Unix socket. Writes use Read Committed and a fresh lookup after a uniqueness conflict. A lost commit response triggers a read on another connection. A lost client reply can yield OutcomeUnknown. Reconcile with GET before retrying the same key and bytes. A missing row can still be in flight.

Requests have a 3 s local budget, reducible with X-Timeout-Ms. Headers are limited to 8 KiB and 32 fields. Chunked bodies and duplicate headers are rejected. HTTP and operation events in _build/m7/live.log share a generated trace ID. Client output includes the value requested by the caller. Service logs omit payloads and credentials.

## Recovery exercise

The test deliberately truncates readings **only in the separate m7-test fixture**. It discards a successful write response, kills its own server VM, restarts it, reconciles via the Ternlo client and checks PostgreSQL directly. It also checks simultaneous requests, authorization, invalid frames, readiness on privilege loss, trace fields and completion of a partially received request during drain.

```sh
sh ../examples/service/setup.sh test
python3 ../examples/service/verify.py _build/m7-release
pg_ctl -D _build/m7-test/pg -m fast -w stop
```

## Stop the demo

```sh
python3 ../examples/service/control.py stop
pg_ctl -D _build/m7/pg -m fast -w stop
```

Re-run setup and start to resume. The cluster persists across restarts. Removing _build/m7 destroys its database, token and TLS keys. Back up any data you want to keep. PostgreSQL trusts local socket clients inside that private directory, including the same OS user's administrative connections. Keep this fixture on a trusted development account. The certificate lasts 90 days. This preview has a fixed API and schema, local credentials and a single scope. Production deployment needs separate identity, key rotation, migration, backup and operational review.
