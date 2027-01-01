# Offline supervisor experiment

Run `python3 -B -W error ops/hosts/test_offline_supervisor.py` from
`compiler/`. The scripted runtime reports virtual observations only.
There is no process launch, container adapter, artifact admission or package
execution. The model cannot interrupt a blocked OS call or prove actual cleanup.

## Profile gate

The synthetic host, fake runtime and placeholder image digest carry no
approval. Before start, require the exact read-only image and private tmpfs
inventory, cgroupfs driver and exclusive parent delegation. Reject extra
mounts including host-backed configuration files. The fixture assumes a
private PID namespace, reaping init, unprivileged execution, no network or
host mounts, 500 millicores, 128 MiB memory, 32 tasks and 24 MiB scratch.

Before any live experiment, #98 requires separate review and owner approval
of the actual VM and image digests, kernel, runtime and component versions,
fixture and supervisor identities, effective mount and security policies,
delegated cgroup v2 controllers, resource ceilings and recovery procedure.
The two-entry inventory describes a test fixture. A real inventory must
account for every runtime-managed mount. Reject incompatible candidates.

## One virtual pass

The runtime represents a single host. It blocks reentry from the first
request through terminal cleanup. Each observation echoes the same immutable
request object, binding run, boundary, action, sequence, absolute deadline
and observer. These identities exist only within the scripted pass.

Work must finish before 50,000 ms. Cleanup must finish before 60,000 ms
from the same origin, including the last removal receipt. The virtual
clock must never regress. Observer loss during work hands the existing
run to the watchdog for cleanup only. A missing takeover acknowledgement
or further loss during teardown leaves the host quarantined.

Create and start each have two terminal states. Create resolves to
`created` or `absent`. Start resolves to `started` or `not_started`.
An uncertain operation ends work immediately. During cleanup the fixture
allows a lookup and one confirmation under the original deadline. An empty
lookup while pending never proves absence. Only a confirmed start permits
cancellation. Neither operation is retried. The two observations bound
the script and do not define a live polling policy.

## Evidence and results

Init, driver, worker and helper share the run boundary. Driver and worker
must occupy different groups. After early failure the watchdog or supervisor
may recover the recorded membership snapshot. The host reports all four
exits, the fixture reports waits for the three children and the runtime
reports its wait for init. Require the leaf to remain observable until
teardown begins, an empty retained parent, closure of observation handles,
unmount, scratch removal and final removal. For an unstarted run only
parent emptiness and final removal of owned resources apply.

The model counts 64 KiB combined child output separately from 8 KiB of
control receipts across work and cleanup. Payload overflow still allows
cleanup evidence. An invalid or excessive control count instead leaves
the host quarantined. EOF alone never proves exit. Forms are limited to 16 MiB.
After both children and the driver exit, init remains to read one fixed
descriptor. Require successful writer completion and the full expected
length within 4 MiB before reading. Recheck descriptor, reader, length and
EOF on the read receipt. The trusted script supplies expected lengths and
aggregate scratch peak, including concurrently retained forms and artifact.

- `simulated` means the complete trace satisfied the model.
- A work rejection such as `contact` or `drain` retains its reason after
  proven cleanup. A rejected peak count returns `scratch_peak`.
- `cleanup` means evidence was incomplete. The runtime remains unavailable
  and later calls return `quarantined` without issuing any requests.
