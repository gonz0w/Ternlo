"""Hardware-accelerated Linux guests. The virtual switch carries only the three private NICs."""

import fcntl
import os
import signal
import socket
import subprocess as sp
import sys
import threading
import time
from pathlib import Path

BASE = Path(__file__).resolve().parents[2]
ROOT = BASE / "_build/m14"
HERE = Path(__file__).resolve().parent
IDS = (1, 2, 3)
os.umask(0o077)


def switch():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 21900))
        s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 524288)
        while True:
            data, (addr, p) = s.recvfrom(65536)
            if addr != "127.0.0.1" or p - 21900 not in IDS or len(data) < 14:
                continue
            targets = IDS if data[0] & 1 else [data[5]]
            for i in targets:
                if i in IDS and i != p - 21900:
                    s.sendto(data, ("127.0.0.1", 21900 + i))


def launch(name, args):
    with (ROOT / f"{name}.log").open("ab") as log:
        p = sp.Popen(
            args, cwd=ROOT, start_new_session=True, stdin=sp.DEVNULL, stdout=log, stderr=log
        )
        time.sleep(0.2)
        if p.poll() is not None:
            raise RuntimeError(f"see {name}.log")
        # A campaign can outlive a guest it started. Reap it immediately on
        # exit so the supervisor never mistakes a zombie for a running VM.
        threading.Thread(target=p.wait, daemon=True, name=f"reap-{name}").start()
        (ROOT / f"{name}.pid").write_text(str(p.pid))


def start(i):
    # Serialize replacement against confirmed-death lease retirement.
    with (ROOT / f"vm{i}.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        _start(i)


def _start(i):
    assert i in IDS
    disk = f"host{i}.qcow2"
    if not (ROOT / disk).exists():
        sp.run(
            ["qemu-img", "create", "-f", "qcow2", "-F", "raw", "-b", "disk.raw", disk],
            cwd=ROOT,
            check=True,
        )
    launch(
        "vm" + str(i),
        [
            "qemu-system-aarch64",
            "-M",
            "virt,accel=hvf,highmem=on",
            "-cpu",
            "host",
            "-smp",
            "4",
            "-m",
            "3072",
            "-display",
            "none",
            "-serial",
            "stdio",
            "-no-reboot",
            "-monitor",
            f"unix:control{i},server=on,wait=off",
            "-kernel",
            "kernel",
            "-initrd",
            "ramdisk",
            "-append",
            "console=ttyAMA0 root=/dev/vda rw init=/boot-host net.ifnames=0 loglevel=4",
            "-drive",
            f"if=virtio,format=qcow2,file={disk}",
            "-drive",
            f"if=virtio,format=raw,readonly=on,file=seed{i}.tar",
            "-netdev",
            f"user,id=u,restrict=on,hostfwd=tcp:127.0.0.1:{22000 + i}-:22,hostfwd=tcp:127.0.0.1:{21000 + i}-:8443",
            "-device",
            f"virtio-net-pci,netdev=u,mac=52:54:00:14:10:0{i}",
            "-netdev",
            f"socket,id=l,udp=127.0.0.1:21900,localaddr=127.0.0.1:{21900 + i}",
            "-device",
            f"virtio-net-pci,netdev=l,mac=52:54:00:14:00:0{i}",
        ],
    )


def cut(i):
    assert i in IDS
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(2)
        s.connect(str(ROOT / f"control{i}"))
        s.recv(1024)
        s.sendall(b"quit\n")


def ssh(i, cmd, data=None, timeout=12):
    assert i in IDS
    return (
        sp.check_output(
            [
                "ssh",
                "-F",
                "/dev/null",
                "-o",
                "BatchMode=yes",
                "-o",
                "ConnectTimeout=2",
                "-o",
                "IdentitiesOnly=yes",
                "-o",
                "StrictHostKeyChecking=yes",
                "-o",
                "UserKnownHostsFile=" + str(ROOT / "known"),
                "-i",
                str(ROOT / "admin"),
                "-p",
                str(22000 + i),
                "root@127.0.0.1",
                cmd,
            ],
            input=data,
            timeout=timeout,
        )
        .decode()
        .strip()
    )


if __name__ == "__main__":
    action = sys.argv[1]
    if action == "network":
        switch()
    elif action == "switch":
        launch("switch", [sys.executable, str(HERE / "vm.py"), "network"])
    elif action == "start":
        start(int(sys.argv[2]))
    elif action == "cut":
        cut(int(sys.argv[2]))
    elif action == "services":
        for tag, script, stop in [
            ("observer", "fence.py", "watch.stop"),
            ("renewal", "renew.py", "renew.stop"),
            ("monitor", "monitor.py", "monitor.stop"),
        ]:
            (ROOT / stop).unlink(missing_ok=True)
            launch(tag, [sys.executable, str(HERE / script), "watch"])
    elif action == "shutdown":
        for stop in ("watch.stop", "renew.stop", "monitor.stop"):
            (ROOT / stop).touch()
        # Quiesce the API and checkpoint before virtual power-off. Target only the named guests
        # and the switch process launched out of this workspace.
        for i in IDS:
            ssh(i, "rm -f /srv/run/enabled")
        time.sleep(2)
        for i in IDS:
            ssh(i, "runuser -u postgres -- psql -v ON_ERROR_STOP=1 -c CHECKPOINT")
        for i in IDS:
            ssh(i, "sync")
        for i in IDS:
            cut(i)
        pid = int((ROOT / "switch.pid").read_text())
        cmd = sp.check_output(["ps", "-p", str(pid), "-o", "command="]).decode().strip()
        if cmd.endswith(str(HERE / "vm.py") + " network"):
            os.kill(pid, signal.SIGTERM)
    elif action == "status":
        for i in IDS:
            print(i, ssh(i, "hostname; cat /proc/sys/kernel/random/boot_id; /seed/status"))
    else:
        raise SystemExit("switch | start N | cut N | status | services | shutdown")
