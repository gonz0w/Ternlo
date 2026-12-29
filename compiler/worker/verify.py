"""Inspect just the disposable Linux test worker and check its independent wall limit."""
import json
import re
import secrets
import subprocess
import sys
import time

image = sys.argv[1]
if not re.fullmatch(r"sha256:[a-f0-9]{64}", image):
    raise SystemExit("expected a local image ID")
docker = ["docker", "--host=unix:///var/run/docker.sock"]
name = "ternlo-profile-" + secrets.token_hex(10)
args = [
    "run", "--pull=never", "--rm", "--network=none", "--read-only",
    "--cap-drop=ALL", "--pids-limit=1", "--memory=32m", "--memory-swap=32m",
    "--cpus=0.5", "--security-opt=no-new-privileges", "--user=65534:65534",
    "--log-driver=none", "--name", name, "-i", image,
]


def check(ok, msg):
    if not ok:
        raise SystemExit(msg)


with subprocess.Popen(docker + args, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
    try:
        check(proc.stdout.read(4) == b"TLW1", "worker isolation self-check failed")
        state = json.loads(subprocess.check_output(docker + ["inspect", name]))[0]
        policy = state["HostConfig"]
        check(state["Image"] == image and not state["Mounts"], "image or mounts")
        check(not policy["Privileged"] and policy["ReadonlyRootfs"], "root filesystem")
        check(policy["NetworkMode"] == "none", "network policy")
        check(policy["CapDrop"] == ["ALL"] and not policy["CapAdd"], "capabilities")
        check(policy["PidsLimit"] == 1 and policy["NanoCpus"] == 500000000, "CPU or PID limit")
        check(policy["Memory"] == policy["MemorySwap"] == 33554432, "memory limit")
        check(state["Config"]["User"] == "65534:65534", "worker identity")
        print("PASS image, mounts, identity, network, capabilities, PID, CPU and memory policy")
        # Keep stdin open without sending a package. The worker must exit independently.
        check(proc.wait(timeout=8) == 142, "missing independent worker timeout")
    finally:
        if proc.poll() is None:
            subprocess.run(docker + ["rm", "--force", name], timeout=5, check=False)
for _ in range(20):
    ids = subprocess.check_output(docker + ["ps", "-aq", "--filter", "name=" + name])
    if not ids.strip():
        print("PASS idle worker terminated and container removed")
        break
    time.sleep(0.1)
else:
    raise SystemExit("worker container survived deadline")
