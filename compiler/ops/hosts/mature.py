"""Rolling M16 upgrade on the existing local three-guest deployment."""

import hashlib
import io
import json
import re
import shutil
import subprocess
import sys
import tarfile
import time

from vm import BASE, ROOT, IDS, HERE, ssh
from deploy import query, primary, healthy, ctx, fleet
from provision import pack

OUT = BASE / "_build/m16"
RELEASE = OUT / "release"


def migrate():
    files = sorted((RELEASE / "sql/migrations").glob("*.sql"))
    p = primary()
    sql = """BEGIN;
SET LOCAL lock_timeout='2s';
SELECT pg_advisory_xact_lock(160016);
CREATE TABLE IF NOT EXISTS public.ternlo_migrations(
 version text PRIMARY KEY, checksum text NOT NULL);
"""
    for index, f in enumerate(files, 1):
        if not re.fullmatch(f"{index:03d}_[a-z_]+.sql", f.name):
            raise ValueError(f.name)
        digest = hashlib.sha256(f.read_bytes()).hexdigest()
        # Baseline was applied by deploy.migrate on the original fleet.
        if index <= 2:
            for i in IDS:
                original = ROOT / f"seed{i}/app/sql/migrations" / f.name
                if original.read_bytes() != f.read_bytes():
                    raise ValueError("baseline changed")
        body = (
            f.read_text()
            if index > 2
            else "PERFORM 'public." + ("readings" if index == 1 else "events") + "'::regclass;"
        )
        sql += f"""
DO $migrate$
BEGIN
IF EXISTS (SELECT FROM public.ternlo_migrations WHERE version='{f.name}' AND checksum<>'{digest}') THEN
 RAISE EXCEPTION 'migration checksum mismatch';
ELSIF NOT EXISTS (SELECT FROM public.ternlo_migrations WHERE version='{f.name}') THEN
 {body}
 INSERT INTO public.ternlo_migrations VALUES ('{f.name}','{digest}');
END IF;
END $migrate$;
"""
    query(p, sql + "COMMIT;")
    return query(p, "select version from ternlo_migrations order by version").splitlines()


def probe(i):
    return json.loads(ssh(i, f"python3 - {19853 + i}", (HERE / "native_probe.py").read_bytes()))


def restart(i, src, old):
    ssh(
        i,
        f"""set -eu
cd /srv
test -d {src}/ebin
test ! -e {old}
for file in /run/api.pid /run/read[01].pid; do
  test -f "$file" || continue
  pid=$(cat "$file")
  test -f /proc/$pid/cmdline || continue
  grep -aq '/srv/app/ebin' /proc/$pid/cmdline || exit 1
done
mv app {old}
mv {src} app || {{ mv {old} app; exit 1; }}
for file in /run/api.pid /run/read[01].pid; do
  test -f "$file" || continue
  pid=$(cat "$file")
  if grep -aq '/srv/app/ebin' /proc/$pid/cmdline; then kill -TERM "$pid"; fi
done""",
    )


def inventory():
    files = {}
    for folder in [RELEASE, OUT / "h2"]:
        for rel in ("ebin", "sql", "web.json") if folder == RELEASE else ("ebin",):
            path = folder / rel
            for f in path.rglob("*") if path.is_dir() else [path]:
                if f.is_file():
                    key = f.relative_to(folder).as_posix()
                    if key in files or not re.fullmatch(r"[a-zA-Z0-9_./-]+", key):
                        raise ValueError(key)
                    files[key] = hashlib.sha256(f.read_bytes()).hexdigest()
    return "".join(f"{v}  {k}\n" for k, v in sorted(files.items())).encode()


def matches(i, folder, digests):
    return (
        ssh(i, f"cd {folder} && sha256sum -c - >/dev/null 2>&1 && echo ok || true", digests) == "ok"
    )


def install():
    subprocess.run(
        ["bin/ternlo", "release", "--verify", "../examples/mature", str(RELEASE)],
        cwd=BASE,
        check=True,
    )
    subprocess.run(["sh", "ops/hosts/h2.sh"], cwd=BASE, check=True)
    buff = io.BytesIO()
    with tarfile.open(fileobj=buff, mode="w:gz") as archive:
        for f in ("ebin", "sql", "web.json"):
            archive.add(RELEASE / f, f)
        archive.add(OUT / "h2/ebin", "ebin")
    digests = inventory()
    for i in IDS:
        subprocess.run(
            ["bin/ternlo", "compat", str(ROOT / f"seed{i}/app/ebin"), str(RELEASE / "ebin")],
            cwd=BASE,
            check=True,
        )
    print(migrate(), flush=True)
    for i in IDS:
        if matches(i, "/srv/app", digests):
            print(i, probe(i))
        else:
            ssh(
                i,
                "set -e; mkdir /srv/new16; tar xzf - -C /srv/new16; chmod -R a+rX /srv/new16",
                buff.getvalue(),
            )
            if not matches(i, "/srv/new16", digests):
                raise RuntimeError("guest staging mismatch")
            previous = "before16_" + str(time.time_ns())
            restart(i, "new16", previous)
            try:
                for _ in range(30):
                    time.sleep(1)
                    if healthy(i) and ssh(
                        i, f"grep -qi ':{19853 + i:04X} ' /proc/net/tcp && echo up || true"
                    ):
                        print(i, probe(i), flush=True)
                        break
                else:
                    raise RuntimeError("startup failed")
            except Exception:
                restart(i, previous, "failed16_" + str(time.time_ns()))
                raise
        app = ROOT / f"seed{i}/app"
        if any(
            not (app / k).is_file() or hashlib.sha256((app / k).read_bytes()).hexdigest() != v
            for v, k in (line.split() for line in digests.decode().splitlines())
        ):
            staged = OUT / f"staged{i}"
            shutil.copytree(RELEASE / "ebin", staged / "ebin")
            shutil.copytree(OUT / "h2/ebin", staged / "ebin", dirs_exist_ok=True)
            shutil.copytree(RELEASE / "sql", staged / "sql")
            shutil.copy(RELEASE / "web.json", staged)
            app.rename(OUT / f"previous{i}_{time.time_ns()}")
            staged.rename(app)
        pack(i)


def verify():
    import bench
    from failure import restored

    assert restored(1)
    p = primary()
    base = bench.count(p)
    writes = [bench.issue(k, base, i)[2] for i, k in zip(IDS, [0, 5, 10])]
    assert writes == ["201"] * 3, writes
    assert bench.audit(p, base) == [3, 0]
    time.sleep(1)
    data = []
    reader = (ROOT / "reader.token").read_text().strip()
    for i in IDS:
        assert matches(i, "/srv/app", inventory())
        native = probe(i)
        status, body = fleet.request("/sensors/7/summary", 21000 + i, reader, ctx=ctx())
        assert status == 200 and body == native["summary"], (status, body)
        assert fleet.request("/sensors/8/summary", 21000 + i, reader, ctx=ctx())[0] == 403
        data.append(dict(host=i, **native, scope_denial=403))
    print(json.dumps(dict(hosts=data, writes=writes, audit=bench.audit(p, base)), indent=2))


def actors():
    import bench
    from failure import restored

    assert restored(1)
    p = primary()
    base = bench.count(p)
    probes = []
    for i in IDS:

        def score(sensor, node):
            return hashlib.sha256(
                b"ternlo:actor:v1"
                + (1).to_bytes(8, "big")
                + sensor.to_bytes(4, "big")
                + bytes([node])
            ).digest()

        target = i % 3 + 1
        sensor = next(s for s in [7, 8, 9] if max(IDS, key=lambda n: score(s, n)) == target)
        probe = json.loads(
            ssh(i, f"python3 - {i} {sensor} {base + i}", (HERE / "actor_probe.py").read_bytes())
        )
        assert probe["owner"] == target
        probes.append(probe)
    assert bench.audit(p, base) == [3, 0]
    print(json.dumps(dict(probes=probes, audit=bench.audit(p, base)), indent=2))


if __name__ == "__main__":
    {"install": install, "verify": verify, "actors": actors}[sys.argv[1]]()
