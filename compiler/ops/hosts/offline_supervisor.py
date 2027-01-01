"""Offline #130 and #161 model. The only input is a scripted runtime with a virtual clock.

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
    mounts: tuple
    cgroup_driver: str
    exclusive_parent: bool
    cpu_millis: int
    memory: int
    pids: int
    scratch: int


MIB = 1024 * 1024
# Test values only. This digest identifies no approved runtime image.
PROFILE = Profile(host="synthetic-linux", runtime="fake-v1", image="sha256:" + "0" * 64,
                  init=True, private_pid=True, observable_cgroup=True, unprivileged=True,
                  network=False, host_mounts=False, read_only=True, cpu_millis=500,
                  mounts=(("/", "image-ro"), ("/scratch", "private-tmpfs")),
                  cgroup_driver="cgroupfs", exclusive_parent=True,
                  memory=128 * MIB, pids=32, scratch=24 * MIB)
END = 60_000
WORK_END = END - 10_000


@dataclass(frozen=True)
class Run:
    boundary: object = field(default_factory=object)
    descriptor: object = field(default_factory=object)


@dataclass(frozen=True)
class Request:
    run: Run
    action: str
    sequence: int
    deadline: int
    watchdog: bool


@dataclass(frozen=True)
class Observation:
    request: Request
    at_ms: int
    value: object
    control_bytes: int


@dataclass(frozen=True)
class Artifact:
    reader: int
    descriptor: object
    expected: int
    size: int
    complete: bool
    eof: bool


class ObserverLost(Exception):
    """The supervisor lost its observer. Only the watchdog can continue."""


class Rejected(Exception):
    pass


def require(condition, stage):
    if not condition:
        raise Rejected(stage)


def count(value, minimum, maximum):
    return type(value) is int and minimum <= value <= maximum


def check_members(rows, boundary):
    require(isinstance(rows, dict) and rows.keys() == {"init", "driver", "worker", "helper"}, "members")
    pids = set()
    for row in rows.values():
        require(isinstance(row, tuple) and len(row) == 3, "members")
        pid, group, owner = row
        require(type(pid) is int and pid > 0 and type(group) is int and group > 0
                and owner is boundary and pid not in pids, "members")
        pids.add(pid)
    require(rows["driver"][1] != rows["worker"][1], "members")
    return {role: row[0] for role, row in rows.items()}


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
        self.sequence = 0
        self.control_bytes = 0
        self.watchdog = False
        self.creation = "pending"
        self.start = "not_started"

    def observe(self, action):
        require(self.now < self.deadline, "timeout")
        self.sequence += 1
        query = Request(self.run, action, self.sequence, self.deadline, self.watchdog)
        try:
            reply = self.runtime.request(query)
        except TimeoutError:
            self.now = self.deadline
            raise Rejected("timeout") from None
        except ObserverLost:
            self.watchdog = True
            raise Rejected("observer") from None
        except ConnectionError:
            raise Rejected("contact") from None
        # The scripted channel must echo this exact immutable request, even
        # for consecutive polls of the same operation.
        require(isinstance(reply, Observation) and reply.request is query, "identity")
        # A matching frame consumes control bytes even when it arrives too late.
        require(count(reply.control_bytes, 0, 8192 - self.control_bytes), "control")
        self.control_bytes += reply.control_bytes
        require(type(reply.at_ms) is int and reply.at_ms >= self.now, "clock")
        self.now = reply.at_ms
        require(self.now < self.deadline, "timeout")
        return reply.value

    def artifact(self, action):
        result = self.observe(action)
        require(type(result) is Artifact and result.descriptor is self.run.descriptor
                and type(result.reader) is int and result.reader == self.pids["init"]
                and result.complete is True and count(result.expected, 1, 4 * MIB)
                and count(result.size, result.expected, result.expected), action)
        return result

    def work(self):
        self.creation = self.observe("create")
        require(self.creation == "created", "create")
        profile = self.observe("inspect")
        # Python compares False equal to 0. Require exact field types as well.
        require(type(profile) is Profile and profile == PROFILE and
                all(type(v) is type(getattr(PROFILE, k)) for k, v in vars(profile).items()),
                "inspect")
        self.start = "pending"
        self.start = self.observe("start")
        require(self.start == "started", "start")
        self.pids = check_members(self.observe("members"), self.run.boundary)
        forms = self.observe("forms")
        require(count(forms, 1, 16 * MIB), "forms")

        # EOF supplies byte counts only. The driver must outlive both children.
        output = self.observe("drain")
        require(isinstance(output, tuple) and len(output) == 2
                and all(count(n, 0, 65536) for n in output) and sum(output) <= 65536, "drain")
        require(self.observe("exit_order") in (("worker", "helper", "driver"),
                                              ("helper", "worker", "driver")), "exit_order")

        require(self.observe("success") is True, "worker")

        # Init survives the three fixture roles and retains one open descriptor.
        size = self.artifact("artifact_size").size
        self.minimum_scratch = forms + size
        read = self.artifact("read_artifact")
        require(read.size == size and read.eof is True, "read_artifact")

    def settle(self, operation, status, terminal):
        if status in terminal:
            return status
        # One initial lookup and one bounded confirmation. Empty visibility
        # while pending is never a terminal negative.
        for _ in range(2):
            status = self.observe("reconcile_" + operation)
            if status in terminal:
                return status
            require(status == "pending_empty", "cleanup")
        raise Rejected("cleanup")

    def cleanup(self, cancel):
        self.deadline = END
        if self.watchdog:
            require(self.observe("takeover") is True, "cleanup")
        self.creation = self.settle("create", self.creation, ("created", "absent"))
        self.start = self.settle("start", self.start, ("started", "not_started"))
        started = self.start == "started"
        if started:
            require(self.observe("leaf_present") is True, "cleanup")
            if cancel:
                require(self.observe("cancel") is True, "cleanup")
            if self.pids is None:
                self.pids = check_members(self.observe("recovered_members"), self.run.boundary)
            # Host-observed exits, fixture child waits and runtime init wait
            # are independent evidence. An empty parent cannot replace them.
            require(receipt(self.observe("exited")) == frozenset(self.pids.values()), "cleanup")
            init = self.pids["init"]
            children = frozenset(self.pids.values()) - {init}
            require(receipt(self.observe("reaped")) == children, "cleanup")
            waited = self.observe("init_wait")
            require(type(waited) is int and waited == init, "cleanup")
        require(self.observe("empty") is True, "cleanup")
        within_budget = True
        if started:
            peak = self.observe("scratch_peak")
            within_budget = count(peak, self.minimum_scratch, PROFILE.scratch)
            for action in ("handles_closed", "unmounted", "scratch_removed"):
                require(self.observe(action) is True, "cleanup")
        require(self.observe("removed") is True, "cleanup")
        return within_budget


def supervise(runtime):
    # Acquire the scripted host for the entire pass. Uncertain cleanup leaves
    # it unavailable, including to a nested attempt during reconciliation.
    if runtime.quarantined:
        return "quarantined"
    runtime.quarantined = True
    attempt = _Pass(runtime)
    outcome = "simulated"
    try:
        attempt.work()
    except Rejected as error:
        outcome = str(error)
        # Unlike a payload overrun, losing the bounded control channel
        # leaves no trustworthy way to prove teardown in this script.
        if outcome == "control":
            return "cleanup"
    try:
        if not attempt.cleanup(outcome != "simulated"):
            outcome = "scratch_peak"
    except Rejected:
        return "cleanup"
    runtime.quarantined = False
    return outcome
