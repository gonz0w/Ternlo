"""Guest-local maintenance protocol. State lives only in PID 1."""


import ctypes
import json
import os
import re
import signal
import socket
import struct
import subprocess
import sys
from pathlib import Path


class Maintenance:
    transitions = {
        ("running", "hold"): "held",
        ("held", "cancel"): "running",
        ("held", "drain"): "drained",
        ("drained", "router"): "isolated",
        ("isolated", "patroni"): "detached",
        ("detached", "database"): "stopped",
        ("stopped", "etcd"): "ready",
        ("ready", "poweroff"): "powering-off",
    }

    def __init__(self, guest):
        self.guest = guest
        self.state = "running"

    @property
    def held(self):
        return self.state != "running"

    def request(self, verb, uid):
        if uid != 0:
            return "denied"
        if verb == "status":
            return self.state
        target = self.transitions.get((self.state, verb))
        if not target:
            return "rejected"
        try:
            if verb != "cancel":
                getattr(self.guest, verb)()
            self.state = target
        except Exception:
            if verb == "hold":
                return "unavailable"
            self.state = "failed-" + verb
        return self.state


class Guest:
    def __init__(self, running):
        self.running = running

        self.expected = set()

    def require_live(self, name):
        if name not in self.running or self.running[name][0].poll() is not None:
            raise RuntimeError("missing daemon")
        return self.running[name][0]

    def hold(self):
        self.expected = set(self.running)
        for name in self.expected | {"etcd", "patroni", "router", "discover"}:
            self.require_live(name)

    def stop(self, name, sig=signal.SIGTERM):
        p = self.require_live(name)
        p.send_signal(sig)
        if p.wait(timeout=30) not in (0, -sig):
            raise RuntimeError("abnormal exit")
        del self.running[name]

    def drain(self):
        # Freeze discovery and elasticity before withdrawing the web workers.
        if "capacity" in self.expected:
            self.stop("capacity")
        self.stop("discover")
        for name in ("api", "read1", "read0"):
            if name in self.expected:
                drain_web(name, self.require_live(name))
                del self.running[name]

    def router(self):
        # Peers can use this proxy until their own web workers have drained.
        self.stop("router", signal.SIGUSR1)

    def patroni(self):
        # The operator must first obtain cluster-wide pause acknowledgements.
        self.require_live("etcd")
        raw = run("etcdctl", "get", "/service/ternlo/config", "--print-value-only")
        if json.loads(raw).get("pause") is not True:
            raise RuntimeError("Patroni not paused")
        self.stop("patroni")

    def database(self):
        pg = ("runuser", "-u", "postgres", "--")
        psql = (*pg, "psql", "-XAtq", "-v", "ON_ERROR_STOP=1", "-c")
        clients = run(*psql, "SELECT count(*) FROM pg_stat_activity "
                      "WHERE backend_type='client backend' AND pid<>pg_backend_pid()")
        if clients.strip() != "0":
            raise RuntimeError("database busy")
        # Smart shutdown waits for clients and writes the shutdown checkpoint.
        run(*pg, "pg_ctl", "-D", "/data/pg", "-m", "smart", "-w", "-t", "45", "stop")
        state = run(*pg, "pg_controldata", "/data/pg")
        if not re.search(r"^Database cluster state:\s+shut down( in recovery)?$", state, re.M):
            raise RuntimeError("unclean database")

    def etcd(self):
        if set(self.running) != {"etcd"}:
            raise RuntimeError("unexpected child set")
        self.stop("etcd")

    def poweroff(self):
        if self.running or os.getpid() != 1:
            raise RuntimeError("not a drained guest")
        os.sync()
        run("mount", "-n", "-o", "remount,ro", "/dev/vda", "/")
        if not os.statvfs("/").f_flag & os.ST_RDONLY:
            raise RuntimeError("root writable")
        os.sync()
        # Linux LINUX_REBOOT_CMD_POWER_OFF, only from the guest's init.
        ctypes.CDLL(None).reboot(0x4321FEDC)
        raise RuntimeError("power-off returned")


def run(*args):
    return subprocess.run(args, check=True, timeout=55, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env=dict(os.environ, LC_ALL="C", ETCDCTL_API="3")).stdout


def drain_web(name, process):
    state = Path("/srv") / ("run" if name == "api" else name)
    marker = state / f"drain.{process.pid}"
    with Path("/var/log", name + ".log").open("rb") as log:
        log.seek(0, os.SEEK_END)
        marker.touch(exist_ok=False)
        if process.wait(timeout=30) != 0 or marker.exists():
            raise RuntimeError("missing drain acknowledgement")
        events = set()
        for line in log:
            try:
                events.add(json.loads(line).get("event"))
            except (ValueError, AttributeError):
                continue
        if "stopped" not in events or "drain_timeout" in events:
            raise RuntimeError("unclean application drain")


ADDRESS = "/run/ternlo-maintenance.sock"


def listener():
    server = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    server.bind(ADDRESS)
    os.chmod(ADDRESS, 0o600)
    server.listen(4)
    server.setblocking(False)
    return server


def poll(server, control):
    # One bounded local request per supervision cycle. A disconnected client
    # cannot undo an accepted operation. Query status before any further step.
    try:
        client, _ = server.accept()
        with client:
            client.settimeout(0.2)
            peer = client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
            uid = struct.unpack("3i", peer)[1]
            verb = client.recv(64).decode("ascii")
            client.sendall(control.request(verb, uid).encode())
    except (OSError, UnicodeError):
        return


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("expected one maintenance command")
    with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as client:
        client.settimeout(200)
        client.connect(ADDRESS)
        client.sendall(sys.argv[1].encode())
        reply = client.recv(64).decode()
        print(reply or "unknown")
        if not reply or reply.startswith(("failed-", "rejected", "denied", "unavailable")):
            raise SystemExit(1)
