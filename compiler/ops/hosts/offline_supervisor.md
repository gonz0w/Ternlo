# Offline supervisor experiment

Run `python3 -B -W error ops/hosts/test_offline_supervisor.py` from
`compiler/`. Each test scripts observations for a single virtual run.
The result `simulated` means only that the trace satisfied the model.
There is no runtime adapter, process launch, artifact admission or package execution.

The fixture assumes a synthetic Linux host, a fake runtime and a placeholder
image digest. The profile fixes a read-only root, private PID namespace,
reaping init, observable dedicated cgroup, unprivileged execution, no network
or host mounts, 500 millicores, 128 MiB memory, 32 PIDs and 24 MiB scratch.
These are test assumptions. A real Linux profile still needs separate review
and approval under #98.

Each reply identifies the run and action and supplies virtual elapsed
milliseconds. Work must finish before 50 seconds. All teardown must finish
before 60 seconds from the same origin. The scripted runtime must respect
absolute deadlines. The model cannot interrupt a blocked OS call.

The live membership snapshot binds the driver, worker and helper to one
boundary, with the driver and worker in different process groups. EOF only
ends output accounting (64 KiB combined). Both children must exit before
the driver and the worker must succeed. Forms and the immutable artifact
remain together in scratch. The model checks the 16 MiB forms limit and
the 4 MiB artifact limit before requesting a simulated read. A separate
peak observation includes other scratch usage.

After any work failure, including uncertain creation, the supervisor
requires ownership before cancellation. Teardown checks exit and reaping
receipts against each other and against the live snapshot when available.
It requires an empty boundary, scratch removal and boundary removal.
Unresolved ownership or incomplete teardown yields `cleanup` even if work
already failed. The model stops at missing cleanup evidence and cannot
establish that any real processes or files were removed.
