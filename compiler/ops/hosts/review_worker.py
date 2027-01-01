"""Contain one trusted offline review driver and its non-detaching children.

Internal POSIX helper only. The launcher owns argv and the scratch parent.
No shell, workspace input, decoding, baseline or artifact admission here.
"""
import os
import selectors
import signal
import subprocess
import sys
import tempfile
import time

_RECORD = 64 * 1024
# Set the inherited per-file ceiling before exec without a threaded preexec_fn.
# The driver must separately check the smaller BEAM limit before inspection.
_BOOT = """
import os, resource, sys
resource.setrlimit(resource.RLIMIT_FSIZE, (16777216, 16777216))
os.execv(sys.argv[1], sys.argv[1:])
"""


def _collect(proc, deadline):
    output = bytearray()
    diagnostics = 0
    with selectors.DefaultSelector() as events:
        events.register(proc.stdout, selectors.EVENT_READ)
        events.register(proc.stderr, selectors.EVENT_READ)
        while events.get_map():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return "error", "timeout"
            for key, _ in events.select(remaining):
                data = os.read(key.fd, 8192)
                if not data:
                    events.unregister(key.fd)
                elif len(output) + diagnostics + len(data) > _RECORD:
                    return "error", "output"
                elif key.fileobj is proc.stdout:
                    output.extend(data)
                else:
                    diagnostics += len(data)
    try:
        status = proc.wait(timeout=max(0, deadline - time.monotonic()))
    except subprocess.TimeoutExpired:
        return "error", "timeout"
    if status:
        return "error", "exit"
    if diagnostics:
        return "error", "diagnostic"
    if not output:
        return "error", "empty"
    return "ok", bytes(output)


def _stop(proc):
    # A successful driver must have waited for every worker. Even a child
    # which closed both pipes must not outlive a successful return.
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        return False
    proc.wait(timeout=1)
    end = time.monotonic() + 1
    while True:
        try:
            os.killpg(proc.pid, 0)
        except ProcessLookupError:
            return True
        if time.monotonic() >= end:
            raise OSError("group cleanup incomplete")
        time.sleep(0.01)


def run(argv, parent, *, seconds=60):
    """Return bounded unparsed output only after group and scratch cleanup."""
    # Reserve time for reaping the leader and checking its process group.
    if not 0 < seconds <= 60:
        return "error", "timeout"
    deadline = time.monotonic() + seconds
    work_end = deadline - min(2.5, seconds / 4)
    if not argv or not os.path.isabs(argv[0]) or not os.access(argv[0], os.X_OK):
        return "error", "launch"
    try:
        with tempfile.TemporaryDirectory(dir=parent) as scratch:
            env = dict(TMPDIR=scratch, HOME=scratch, PATH=os.defpath, LANG="C")
            if time.monotonic() >= work_end:
                return "error", "timeout"
            with subprocess.Popen(
                [sys.executable, "-I", "-S", "-c", _BOOT, *argv],
                cwd=scratch, env=env, start_new_session=True,
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            ) as proc:
                try:
                    result = _collect(proc, work_end)
                finally:
                    stopped = _stop(proc)
                if stopped and result[0] == "ok":
                    return "error", "descendant"
        if time.monotonic() >= deadline:
            return "error", "timeout"
        return result
    except (OSError, subprocess.TimeoutExpired):
        return "error", "cleanup"
