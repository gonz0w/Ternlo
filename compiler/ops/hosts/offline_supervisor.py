"""Offline #130 model. The only input is a scripted runtime with a virtual clock.

One pass starts at zero. Each request receives an absolute deadline in ms.
No runtime adapter, process handling, package inputs or executable results.
"""
from dataclasses import dataclass, field


@dataclass(frozen=True)
class Profile:
    host: str
    runtime: str
    image: str
    init: bool
    private_pid: bool
    observable_cgroup: bool
    unprivileged: bool
    network: bool
    host_mounts: bool
    read_only: bool
    cpu_millis: int
    memory: int
    pids: int
    scratch: int


MIB = 1024 * 1024
# Test values only. This digest identifies no approved runtime image.
PROFILE = Profile(host="synthetic-linux", runtime="fake-v1", image="sha256:" + "0" * 64,
                  init=True, private_pid=True, observable_cgroup=True, unprivileged=True,
                  network=False, host_mounts=False, read_only=True, cpu_millis=500,
                  memory=128 * MIB, pids=32, scratch=24 * MIB)
END = 60_000
WORK_END = END - 10_000


@dataclass(frozen=True)
class Run:
    boundary: object = field(default_factory=object)


@dataclass(frozen=True)
class Observation:
    run: Run
    action: str
    at_ms: int
    value: object


class Rejected(Exception):
    pass


def require(condition, stage):
    if not condition:
        raise Rejected(stage)


def count(value, minimum, maximum):
    return type(value) is int and minimum <= value <= maximum


def check_members(rows, boundary):
    require(isinstance(rows, dict) and rows.keys() == {"driver", "worker", "helper"}, "members")
    pids = set()
    for row in rows.values():
        require(isinstance(row, tuple) and len(row) == 3, "members")
        pid, group, owner = row
        require(type(pid) is int and pid > 0 and type(group) is int and group > 0
                and owner is boundary and pid not in pids, "members")
        pids.add(pid)
    require(rows["driver"][1] != rows["worker"][1], "members")
    return frozenset(pids)


def receipt(value):
    require(isinstance(value, tuple) and all(type(n) is int and n > 0 for n in value),
            "cleanup")
    require(len(set(value)) == len(value), "cleanup")
    return frozenset(value)


class _Pass:
    def __init__(self, runtime):
        self.runtime = runtime
        self.run = Run()
        self.now = 0
        self.deadline = WORK_END
        self.minimum_scratch = 0
        self.pids = None

    def observe(self, action):
        require(self.now < self.deadline, "timeout")
        try:
            reply = self.runtime.request(action, self.run, self.deadline)
        except TimeoutError:
            self.now = self.deadline
            raise Rejected("timeout") from None
        except ConnectionError:
            raise Rejected("contact") from None
        require(isinstance(reply, Observation) and reply.run is self.run
                and reply.action == action, "identity")
        require(type(reply.at_ms) is int and reply.at_ms >= self.now, "clock")
        self.now = reply.at_ms
        require(self.now < self.deadline, "timeout")
        return reply.value

    def work(self):
        require(self.observe("create") is True, "create")
        profile = self.observe("inspect")
        # Python compares False equal to 0. Require exact field types as well.
        require(type(profile) is Profile and profile == PROFILE and
                all(type(v) is type(getattr(PROFILE, k)) for k, v in vars(profile).items()),
                "inspect")
        forms = self.observe("forms")
        require(count(forms, 1, 16 * MIB), "forms")
        self.pids = check_members(self.observe("members"), self.run.boundary)

        # EOF supplies byte counts only. The driver must outlive both children.
        output = self.observe("drain")
        require(isinstance(output, tuple) and len(output) == 2
                and all(count(n, 0, 65536) for n in output) and sum(output) <= 65536, "drain")
        require(self.observe("exit_order") in (("worker", "helper", "driver"),
                                              ("helper", "worker", "driver")), "exit_order")

        require(self.observe("success") is True, "worker")

        # The fixture holds the forms and immutable output together until teardown.
        size = self.observe("artifact_size")
        require(count(size, 1, 4 * MIB), "artifact_size")
        self.minimum_scratch = forms + size
        read = self.observe("read_artifact")
        require(count(read, size, size), "read_artifact")

    def cleanup(self, cancel):
        self.deadline = END
        # Reconcile even an uncertain creation before targeting any boundary.
        require(self.observe("owned") is True, "cleanup")
        if cancel:
            require(self.observe("cancel") is True, "cleanup")
        exited = receipt(self.observe("exited"))
        # Early cancellation may precede the first live membership observation.
        require(self.pids is None or self.pids == exited, "cleanup")
        require(receipt(self.observe("reaped")) == exited, "cleanup")
        require(self.observe("empty") is True, "cleanup")
        peak = self.observe("scratch_peak")
        require(self.observe("scratch_removed") is True, "cleanup")
        require(self.observe("removed") is True, "cleanup")
        return count(peak, self.minimum_scratch, PROFILE.scratch)


def supervise(runtime):
    attempt = _Pass(runtime)
    outcome = "simulated"
    try:
        attempt.work()
    except Rejected as error:
        outcome = str(error)
    try:
        if not attempt.cleanup(outcome != "simulated"):
            return "scratch_peak"
    except Rejected:
        return "cleanup"
    return outcome
