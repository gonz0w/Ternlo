# M13 · Three-VM sensor service

The [application](src/app.ternlo) uses the packaged REST service's SQL, HTTP configuration, tests and versioned packages. [ShardTree](src/shard.ternlo) runs one supervised classifier on each Erlang VM. See the [measurements](../../compiler/M13-RESULTS.md) for load, crash and partition results.

## Operate the local deployment

Run from `compiler/` on a Unix host with the compiler toolchain, Python 3.10+, OpenSSL with `-addext`, and PostgreSQL server and client programs on PATH. Tested on Apple silicon with OTP 29 and PostgreSQL 18.6. Run as a regular user. Reserve loopback ports 19553–19556 and 19654–19656.

```sh
python3 ops/cluster.py status
curl --fail --cacert _build/m13/state/secrets/server.pem https://127.0.0.1:19553/ready
PYTHONPATH=ops python3 - <<'PY'
import cluster as c
reader = (c.KEYS/"reader.token").read_text().strip()
print(c.f.request("/sensors/7/latest", c.FRONT, reader))
PY
```

A fresh database has no latest reading until the first write. Keep `_build/m13/state` private and backed up. It holds the database, private CA, keys, credentials and logs. Cleaning the build tree destroys this local deployment. The peer certificates last 30 days. Renewal and pin distribution require operator intervention.

For a **new** installation use the following sequence. Staging assembles the source overlays once, checks both approved locks and verifies release inventories. The current slot b is 1.2.1 with a bounded decision counter. Slot a reproduces 1.2.0 with the old counter. Staging reuses existing source directories, so use a fresh build workspace when changing the recipe.

```sh
mix compile --warnings-as-errors
python3 ops/cluster.py stage
bin/ternlo test _build/m13/app
python3 ops/cluster.py setup
python3 ops/cluster.py start 3 b
```

`roll a` and `roll b` on the cluster operator change one member at a time. The gateway withdraws the target before drain and replacement. Check all three slots after an interrupted rollout and explicitly roll to the desired version. `stop` stops the gateway and VMs. `shutdown` also stops the private database. Run `setup` before starting again after shutdown.

## Follow a request

1. A loopback TCP gateway balances new TLS connections across ready replicas. Each terminates HTTPS and checks the token and sensor scope. GET reads PostgreSQL locally through that replica's pool.
2. A PUT invokes the fallible `cluster.classify` before opening a transaction. The compiler checks the effect, signature, mandatory error handling, root capability and linked actor contract. The runtime requires a scoped write grant. Only tenant 1 and sensors 7–9 participate in v1.
3. Rendezvous hashing selects a live member by tenant and sensor. With all three online, sensors 7, 8 and 9 map to nodes 2, 3 and 1. A remote decision travels on a pinned mutual TLS 1.3 link with a generation, bounded fields, remaining time and trace context. The receiver resolves its supervised actor and asks `Classify(Int, Int, Int) -> Bool`. No database handle, bearer token, arbitrary BEAM term or remote PID crosses this link. Native Erlang distribution stays disabled.
4. The ingress VM commits the reading and event together. Actor state is disposable. Repeating the same key and payload returns 204 after a commit. Changing the payload returns 409. After a connection failure retry the identical PUT. A missing response alone cannot establish whether a transaction committed.

The [mesh](../../compiler/src/ternlo_mesh.erl) tracks live members from a fixed roster using heartbeats and a 550 ms lease. A write needs a local majority view. Views may briefly disagree. PostgreSQL enforces durable uniqueness. This is unsuitable for exclusive distributed ownership or consensus. A two-member deployment needs both members for writes.

The [operator](../../compiler/ops/cluster.py) manages restart budgets and admission. One local controller, gateway, database and host are shared failure domains. Each VM has four schedulers, 16 web workers and eight database connections. The database role limit is 24. Trace IDs join the HTTP, classification, remote actor and SQL records in `state/node*.jsonl`. Inspect `state/operator.jsonl` for lifecycle events.

## Reproduce the experiments

Use an isolated local installation without other clients. These commands add rows, replace processes, inject failures, change versions and overwrite measurement JSON in `_build/m13/`. The first series starts with one VM. Both series finish with three on success.

```sh
python3 ops/cluster.py stop
python3 ops/cluster.py start 1 b
python3 ops/scale.py 30 8
python3 ops/cluster_checks.py
python3 ops/recovery.py 2
python3 ops/recovery.py 1
python3 ops/recovery.py 3
python3 ops/scale.py 30 8 --per-node
python3 ops/cluster.py status
```

The partition exercise interrupts peer traffic while keeping HTTPS and database access available. The recovery exercise kills one managed VM per invocation and checks PostgreSQL before replaying failed writes. To investigate a failed run, inspect status, slots and logs before resuming. The scaling scripts restart the service between replica counts. Only the rolling checks exercise live version changes.
