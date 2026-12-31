# Planned guest shutdown

This is a staged protocol for a trusted operator of the private three-guest lab.
The [supervisor](agent.py) controls one guest. The operator coordinates all three.
A local success does not establish cluster-wide safety.

**Deployment boundary.** Both [M14](provision.py) and [M15](performance.py)
include the [controller](maintenance.py) in newly prepared boot media. Editing
the checkout or replacing a tar file cannot upgrade an already running PID 1.
Do not improvise a live upgrade. A guest without this protocol requires a
separately reviewed transition. Never cut power to install it.

Before operational use, require a separately authorized disconnected rehearsal
of the actual three-member topology, including cancellation, shutdown, cold
start, replication and service recovery. The [CI checks](test_maintenance.py)
exercise supervisor policy and simulated process outcomes. They cannot certify
a real guest shutdown.

## Control and preflight

Use an authorized root session inside each guest through the existing pinned
management channel. Run `python3 /seed/maintenance.py status` first. Substitute
one verb from the table below for `status`. The Linux Unix socket under
`/run` accepts only root peers. There is no remote command listener. Commands
run serially. The hold lives in PID 1 and disappears on a fresh boot.

Before starting, verify identities, boot media, independent backups and
recovery, three healthy etcd members, a single known primary, two streaming
replicas and matching replay positions after writes have drained. Record the
current routing, leadership, membership and service configuration. Exclude
other operators, deployments, tests, scheduled failovers and client traffic.
Confirm that all three controllers report `running`.

From the host's `compiler/` directory use `python3 ops/hosts/vm.py stop-services`.
This requests exit of the observer, renewal and monitoring processes. Verify
actual exit and completion of any ongoing work before proceeding. Keep the
virtual switch up through database and coordination shutdown.

## One barrier at a time

| Guest command | Expected state | Operator gate |
|---|---|---|
| `hold` | `held` | Require all three holds. Normal starts, restarts and automatic enable/disable actions are suspended. Existing processes continue. |
| `cancel` | `running` | Only before any drain begins. Cancel on every held guest and verify service recovery before restoring ingress and host controllers. |
| `drain` | `drained` | Withdraw external traffic first. Wait for capacity control and discovery to exit and web workers to acknowledge their drain. Require all three results. |
| `router` | `isolated` | Only after every web tier has drained, request HAProxy soft stop on each guest. Wait for all three exits before detaching Patroni. |
| `patroni` | `detached` | Pause Patroni cluster-wide first, as described below. Stop paused Patroni on replicas first, then the primary. Verify PostgreSQL remains up everywhere. |
| `database` | `stopped` | Require all Patroni processes detached, no clients and synchronized replicas. Stop the primary with replicas still available, then stop both replicas. Check each clean shutdown result. |
| `etcd` | `ready` | Require all databases stopped and no remaining coordination clients. Stop a follower and verify the remaining pair. Stop the other follower and then the leader. |
| `poweroff` | Guest exits | Only after every guest is ready. PID 1 syncs, remounts root read-only, verifies it and requests Linux power-off. Verify actual VM exit from the host. |

Use the installed Patroni administration tool with the guest configuration
to request a cluster pause and wait for acknowledgement from **all** members.
Confirm no leadership change, no pending manual operations, and a final primary
checkpoint replayed by both standbys. Do not weaken synchronous replication.
The controller checks the shared pause flag before stopping local Patroni.
The operator must still check individual acknowledgements, stable roles and
replication. PostgreSQL smart stop waits for clients and performs a shutdown
checkpoint. The controller checks the resulting control-file state.

Record the etcd leader immediately before stopping members. The second stop
intentionally loses quorum. Do not remove members or request consensus writes
after that boundary. Verify exit locally. Only after all VMs have exited and
disk handles are clear, use `python3 ops/hosts/vm.py stop-switch` and verify
switch exit. The former `vm.py shutdown` shortcut refuses to run. The `cut`
operation belongs exclusively to separately authorized failure tests.

## Failure and recovery

A refused command does not advance the protocol. A failed destructive stage
latches a failure and leaves restarts inhibited. Stop the sequence, preserve
logs and inspect actual child and database state. A timeout or a lost reply
can mean an operation took effect. Query status and reconcile instead of
resending. A closed SSH channel alone never proves a clean shutdown.
After drain starts there is no automatic rollback. Require an operator recovery
decision before any restart, forced action or change to cluster membership.

For an authorized cold start, preserve the original backing image, overlays
and identities. Keep traffic fenced. Start the switch and the three existing
guests. The fresh supervisor starts in normal mode, while the cluster pause
can persist in etcd. Verify membership and the correct primary history before
resuming Patroni. If PostgreSQL is stopped under pause, require a reviewed
recovery plan for that state. Never bootstrap a second primary. Confirm
a single leader, two caught-up replicas, application readiness and expected
data before re-enabling traffic. Start host services only once.

## Controlled recovery from a clean shutdown under pause

Use [cold_start.py](cold_start.py) only for the three-member lab described
above, with separate maintenance authority and a single operator. The tool
uses the existing pinned SSH channel. Keep all ingress, host controllers and
other operators excluded. While held, withdraw the API enable flags on every
guest and keep them absent across reboot. Fence the external network too.
The flags alone cannot block local readers. Do not change the media, service
configuration, membership or PostgreSQL options between these steps.

1. After all three database stops and **before** stopping etcd, capture the
   receipt below from the compiler directory. Set WRITER to the last verified
   primary number and RECEIPT to a new file in private operator storage.
   Require clean shutdown roles, matching checkpoint, timeline and system
   identifier, the original three etcd identities and a shared pause.
   Preserve the receipt with the shutdown evidence. Complete the remaining
   shutdown barriers. Never reconstruct a missing receipt after boot.
2. After the authorized cold boot verify the same disks and guests, healthy
   quorum, fresh supervisors, all three Patroni members paused and stopped,
   no leader, and no outside traffic. Run recover once with that receipt.

```sh
python3 -B ops/hosts/cold_start.py record "$WRITER" "$RECEIPT"
# Complete the shutdown, cold boot and checks above before continuing.
python3 -B ops/hosts/cold_start.py recover "$RECEIPT"
```

The tool starts the recorded primary with its prior PostgreSQL settings.
[Paused Patroni](https://patroni.github.io/latest/pause.html) can reacquire
the lock when that primary runs. Only then start the two recorded standbys
in order. Require two streaming peers, one synchronous peer and replay
through the writer's flushed WAL before resuming Patroni. Confirm management
and replication again. The tool never promotes or initializes a node.

On any error, leave the fence in place, including after a lost response.
A subset of databases may be running or management may have resumed.
Preserve evidence, inspect each member and obtain a reviewed recovery
decision. Do not rerun the command. After success verify the expected data
and a fresh checkpoint on both replicas. Enable the application behind the
fence, check discovery, reader, API and gateway readiness on all nodes, then
follow the authorized traffic and host service restoration plan above.
