"""Transient M17 exercise alongside M16. Stop only this run's processes."""

import io
import json
import secrets
import subprocess
import tarfile
import time
from vm import BASE, HERE, IDS, ssh
from deploy import healthy

out = BASE / "_build/m17"
directory = "/srv/warehouse-" + secrets.token_hex(6)


def run():
    subprocess.run(
        ["bin/ternlo", "verify", "../examples/warehouse/src", str(out / "app")],
        cwd=BASE,
        check=True,
    )
    subprocess.run(
        [
            "erlc",
            "-Werror",
            "-o",
            str(out),
            str(HERE / "warehouse_http.erl"),
            str(HERE / "ternlo_peer.erl"),
        ],
        check=True,
    )
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        for f in [
            *sorted((out / "app").iterdir()),
            out / "warehouse_http.beam",
            out / "ternlo_peer.beam",
        ]:
            tar.add(f, f.name)
    started = []
    results = []
    try:
        for i in IDS:
            assert healthy(i)
            ssh(
                i,
                f"""set -e
mkdir {directory}
cd {directory}
tar xzmf -
chmod -R a+rX .
touch ready
chown service ready
nohup runuser -u service -- erl +S 2:2 -noshell -noinput -pa . -pz /srv/app/ebin -eval 'warehouse_http:start().' -extra {i} </dev/null >startup.log 2>&1 &""",
                buf.getvalue(),
            )
            started.append(i)
        for i in started:
            for _ in range(30):
                if ssh(i, f"cat {directory}/ready"):
                    break
                time.sleep(0.25)
            else:
                raise RuntimeError(ssh(i, f"head -c 500 {directory}/startup.log"))
        for i in IDS:
            data = json.loads(ssh(i, f"python3 - {i}", (HERE / "order_probe.py").read_bytes()))
            results.append(dict(host=i, owner=i % 3 + 1, **data))
        print(json.dumps(results, indent=2))
        (out / "warehouse.json").write_text(json.dumps(results, indent=2) + "\n")
    finally:
        for i in started:
            ssh(
                i,
                f"""cd {directory} || exit 1
pid=$(cat ready)
if test -n "$pid" && test "$(readlink /proc/$pid/cwd)" = "$PWD" && grep -aq warehouse_http /proc/$pid/cmdline; then
 kill -TERM "$pid"
 for n in $(seq 1 50); do
    test "$(readlink /proc/$pid/cwd)" = "$PWD" || exit 0
    sleep .1
 done
 exit 1
fi""",
            )
        for i in started:
            assert healthy(i)


if __name__ == "__main__":
    run()
