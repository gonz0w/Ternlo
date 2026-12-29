"""Retire only a dead guest's exact Patroni records, under the hypervisor lifecycle lock.
No action on partitions, stale status files, or failed probes. Patroni still chooses
the synchronous candidate and PostgreSQL still requires a synchronous standby.
"""

import base64
import concurrent.futures as cf
import fcntl
import json
import os
import select
import subprocess as sp
import time

from vm import IDS, ROOT, ssh


def encode(s):
    return base64.b64encode(s.encode()).decode()


def change(i, records):
    path = "/service/ternlo/"
    leader = path + "leader"
    member = path + f"members/h{i}"
    sync = path + "sync"
    keys = {base64.b64decode(k["key"]).decode(): k for k in records}
    if not all(k in keys for k in (leader, member, sync)):
        return
    if keys[leader]["value"] != encode(f"h{i}"):
        return
    lease = keys[leader].get("lease")
    if not int(lease or 0) or lease != keys[member].get("lease"):
        return
    state = json.loads(base64.b64decode(keys[sync]["value"]))
    standby = state.get("sync_standby")
    if state.get("leader") != f"h{i}" or standby not in [f"h{j}" for j in IDS if j != i]:
        return
    if path + "members/" + standby not in keys:
        return
    return dict(
        compare=[
            dict(
                key=encode(k),
                target="MOD",
                result="EQUAL",
                mod_revision=str(keys[k]["mod_revision"]),
            )
            for k in (leader, member, sync, path + "members/" + standby)
        ],
        success=[dict(request_delete_range=dict(key=encode(k))) for k in (leader, member)],
    )


def request(host, op, obj):
    return json.loads(
        ssh(
            host,
            "python3 -c 'import sys,json,urllib.request as u; print(u.urlopen(\"http://127.0.0.1:2379/v3/kv/"
            + op
            + "\",sys.stdin.buffer.read(),timeout=2.4).read().decode())'",
            json.dumps(obj).encode(),
            timeout=3,
        )
    )


def pid(i):
    return int((ROOT / f"vm{i}.pid").read_text())


class ExitEvents:
    """Arm process-specific exit events while QEMU is known to be alive.
    macOS can keep a dead child PID until its original parent calls wait().
    """

    def __init__(self):
        self.queue = select.kqueue()
        self.exited = set()

    def arm(self, p):
        self.exited.discard(p)
        self.queue.control(
            [
                select.kevent(
                    p,
                    filter=select.KQ_FILTER_PROC,
                    flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                    fflags=select.KQ_NOTE_EXIT,
                )
            ],
            0,
            0,
        )

    def stopped(self, p):
        for event in self.queue.control(None, 16, 0):
            if not event.flags & select.KQ_EV_ERROR and event.fflags & select.KQ_NOTE_EXIT:
                self.exited.add(event.ident)
        if dead(p):
            return True
        if p not in self.exited:
            return False
        # Fail closed on PID reuse. A zombie cannot execute any more code.
        status = sp.run(["ps", "-p", str(p), "-o", "stat="], capture_output=True, text=True)
        return (status.returncode == 0 and status.stdout.strip().startswith("Z")) or dead(p)


def dead(p):
    try:
        os.kill(p, 0)
    except ProcessLookupError:
        return True
    return False


def link_down(peer, dead_host):
    # A dead virtual NIC cannot answer TCP probes. Report the link loss to
    # surviving kernels instead of waiting for each SYN timeout. The route
    # is scoped to this guest, expires even if the controller exits, and is
    # only installed after confirmed process death with the disk unlocked.
    dest = f"10.14.0.{dead_host}/32"
    script = f"""
    if ip route add unreachable {dest} proto 99 metric 15 2>/dev/null; then
      nohup sh -c 'sleep 6; ip route del unreachable {dest} proto 99 metric 15' </dev/null >/dev/null 2>&1 &
    fi
    """
    try:
        ssh(peer, script, timeout=2)
    except sp.SubprocessError:
        pass


def retire(i, old, events):
    with (ROOT / f"vm{i}.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if pid(i) != old or not events.stopped(old):
            return "changed"
        # Refuse if the disk is still in use by any other QEMU writer.
        sp.run(
            ["qemu-img", "info", f"host{i}.qcow2"],
            cwd=ROOT,
            stdout=sp.DEVNULL,
            check=True,
            timeout=2,
        )
        with cf.ThreadPoolExecutor(2) as pool:
            list(pool.map(lambda j: link_down(j, i), [j for j in IDS if j != i]))
        return release(i)


def release(i):
    # A live candidate refreshes its membership while we read. Re-read on
    # contention and recheck every condition. Never cross a leader incarnation.
    original = None
    for _ in range(4):
        for j in IDS:
            if j == i:
                continue
            try:
                kv = request(
                    j,
                    "range",
                    dict(key=encode("/service/ternlo/"), range_end=encode("/service/ternlo0")),
                )
                txn = change(i, kv.get("kvs", []))
                if not txn:
                    return "no matching leadership"
                if original is None:
                    original = txn["compare"][:2]
                if original != txn["compare"][:2]:
                    return "changed leader"
                if request(j, "txn", txn).get("succeeded"):
                    return "retired"
            except (sp.SubprocessError, ValueError):
                continue
    return "CAS timeout"


def run():
    with (ROOT / "watch.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        events = ExitEvents()
        seen = {}
        (ROOT / "watch.pid").write_text(str(os.getpid()))
        while not (ROOT / "watch.stop").exists():
            for i in IDS:
                try:
                    p = pid(i)
                    if seen.get(i) != p:
                        if dead(p):
                            continue
                        cmd = sp.check_output(["ps", "-p", str(p), "-o", "command="]).decode()
                        if "qemu-system-aarch64" in cmd and f"file=host{i}.qcow2" in cmd:
                            events.arm(p)
                            seen[i] = p
                            print(json.dumps(dict(at=time.time(), armed=i, pid=p)), flush=True)
                    elif events.stopped(p):
                        result = retire(i, p, events)
                        print(json.dumps(dict(at=time.time(), host=i, result=result)), flush=True)
                        if result != "retry":
                            del seen[i]
                except (OSError, ValueError, sp.SubprocessError) as e:
                    print(type(e).__name__, flush=True)
            time.sleep(0.05)


if __name__ == "__main__":
    run()
