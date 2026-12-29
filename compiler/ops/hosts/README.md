# M14 · Three virtual hosts

For the upgraded cluster use the [M15 operator instructions](M15.md). This page describes the original M14 installation.

Run from `compiler/` on Apple silicon with QEMU (HVF), Docker, OpenSSH, OpenSSL, Python 3.10+, Elixir and OTP 29. Docker builds the guest filesystem. QEMU runs three independently bootable Linux kernels with persistent copy-on-write disks. The machine needs enough free memory for 9 GiB of guests and space for a 6 GiB backing disk, three growing overlays and Docker build files.

[Results](../../M14-RESULTS.md) · [Host controller](vm.py) · [Guest supervisor](agent.py) · [Discovery](discover.py) · [Configuration](provision.py)

## Inspect the running deployment

```sh
python3 ops/hosts/vm.py status
for port in 21001 21002 21003; do
  curl -fsS --cacert _build/m14/server.pem "https://127.0.0.1:$port/ready"
done
python3 ops/hosts/profile_cluster.py
```

Use the full list of endpoints in a failover-aware client. Each gateway balances across all discovered services. There is no floating IP. Read the latest value without exposing a token in process arguments.

```sh
PYTHONPATH=ops/hosts python3 - <<'PY'
from bench import fleet, token, context
print(fleet.request('/sensors/7/latest', 21001, token, ctx=context))
PY
```

Keep `_build/m14` private. This contains CA private keys, management credentials, bearer tokens, guest disks, logs and configuration drives. Never share it or run a build cleanup against it. Use the sanitized measurements directory for reports. The per-host SSH ports 22001–22003 and HTTPS ports bind to Mac loopback. The private switch uses UDP loopback ports 21900–21903. It routes Ethernet frames between 10.14.0.1–3. These are lab-only interfaces.

## First installation

Use a clean build directory. The application is the verified M13 b release. Only the portable BEAM modules, SQL and application configuration go into Linux. Each guest runs the image's native Erlang runtime. Debian packages are resolved during image creation.

```sh
mix compile --warnings-as-errors
python3 ops/cluster.py stage
sh ops/hosts/image.sh
python3 ops/hosts/provision.py
python3 ops/hosts/vm.py switch
for i in 1 2 3; do python3 ops/hosts/vm.py start "$i"; done
python3 ops/hosts/deploy.py migrate
python3 ops/hosts/deploy.py 3
```

Run `migrate` once. It waits for a synchronous standby and applies the SQL transaction on the elected writer. The deployment command changes the API replica count and restarts the API tier. It requires all three hosts, even when enabling only one API. It keeps the SQL tier running.

For a cold stop use `python3 ops/hosts/vm.py shutdown`. This disables the APIs, checkpoints PostgreSQL, syncs the disks and cuts guest power. For a restart repeat the switch and three start commands, wait for database recovery and run `python3 ops/hosts/deploy.py 3`. Preserve the backing disk and all overlays. Recreating the image underneath an overlay breaks the guest.

## How failover works

- Each of three etcd voters has a distinct peer certificate. Patroni uses the local client endpoint for distributed leadership and synchronous PostgreSQL replication. One standby must confirm commits. Both remaining hosts are needed after one loss. A primary outage also interrupts reads because the application uses the writer for every query.
- Each guest's HAProxy checks Patroni's primary role over an authenticated link. The service's private Unix socket goes through a mutually authenticated proxy to the current writer. Marking a writer down closes stale sessions. PostgreSQL replication uses TLS and a replication role. The application role has a cluster budget of 24 connections.
- A healthy, quorate service renews its discovery entry every second with a five-second etcd lease. Gateways compare the registered generation against the operator's epoch and adjust weights. Only the three provisioned identities are eligible. Active checks temporarily remove unhealthy backends after two failures. The controller halves each gateway's per-backend connection cap on errors or average latency above 80 ms, and adds one below 35 ms, within 2–12. Queue wait is bounded at 250 ms. Health and registration can lag real failures.
- The [typed RPC adapter](../../src/ternlo_rpc.erl) binds one approved child and ask message from compiler metadata per listener. It checks the schema fingerprint, pinned TLS peer, bounded JSON arguments and reply. It supports Bool, signed 64-bit Int and bounded UTF-8 String. The adapter is a trusted host API. The packaged REST service continues to use its specialized sensor wire protocol. Arbitrary Ternlo interface implementations, resource handles and generic user-defined data types cannot be shipped to peers.
- `python3 ops/hosts/rotate.py` rolls the HTTPS leaf key pairs, checks each live certificate and updates the next boot image. The example uses 30-day leaves and 90-day authorities. Peer pins, database and etcd certificates still require coordinated reprovisioning. No automatic CA renewal is configured.

## Reproduce the measurements

Use a dedicated deployment with no other writers. These tests add readings and replace samples under `_build/m14`. Run Python with assertions enabled. Failure tests abruptly power off a whole guest, perform a post-test audit and replay failed PUTs with identical keys. A failed assertion may leave a guest offline. Check the current leader and recovery state before restarting that guest with `vm.py start N`. Never bootstrap a second primary manually.

```sh
python3 ops/hosts/test_policy.py
python3 ops/hosts/rpc_check.py
python3 ops/hosts/bench.py
python3 ops/hosts/failure.py secondary
python3 ops/hosts/failure.py primary
python3 ops/hosts/rotate.py
PYTHONPATH=ops/hosts python3 - <<'PY'
from bench import enable, scale
for n in (1,3):
    enable(n)
    scale(n,4*n)
PY
python3 ops/hosts/profile_cluster.py
```

This deployment trusts the guest OS and local users. The etcd client endpoint is local-only and the operator holds all credentials. The switch, storage, management process and load generator share a physical host. Production use still requires independent fault domains, external fencing and backups, monitoring, access control for infrastructure management, managed certificate renewal and an ingress failover policy. Guest logs are size-limited and disposable.
