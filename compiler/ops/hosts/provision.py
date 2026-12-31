"""Create per-host boot drives. Never copy CA keys or another host's private keys into a guest."""

import json
import secrets
import shutil
import subprocess as sp
import sys
import tarfile

from vm import BASE, HERE, IDS, ROOT


def run(*args):
    sp.run(args, check=True, stderr=sp.DEVNULL)


def certificate(d, kind, i):
    ca = ROOT / kind
    if not ca.with_suffix(".key").exists():
        run(
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "ec",
            "-pkeyopt",
            "ec_paramgen_curve:prime256v1",
            "-nodes",
            "-keyout",
            str(ca) + ".key",
            "-out",
            str(ca) + ".pem",
            "-days",
            "90",
            "-subj",
            "/CN=M14-" + kind,
            "-addext",
            "basicConstraints=critical,CA:TRUE",
            "-addext",
            "keyUsage=critical,keyCertSign,cRLSign",
        )
    d.mkdir(exist_ok=True, parents=True)
    key, pem = d / (kind + ".key"), d / (kind + ".pem")
    shutil.copyfile(str(ca) + ".pem", d / (kind + "-ca.pem"))
    ext = ROOT / "ext"
    ext.write_text(
        f"subjectAltName=DNS:h{i},DNS:localhost,IP:10.14.0.{i},IP:127.0.0.1\n"
        "authorityKeyIdentifier=keyid:always\nsubjectKeyIdentifier=hash\nkeyUsage=critical,digitalSignature\nbasicConstraints=critical,CA:FALSE\nextendedKeyUsage=serverAuth,clientAuth\n"
    )
    run(
        "openssl",
        "req",
        "-newkey",
        "ec",
        "-pkeyopt",
        "ec_paramgen_curve:prime256v1",
        "-nodes",
        "-keyout",
        key,
        "-out",
        ROOT / "csr",
        "-subj",
        f"/CN=h{i}",
    )
    run(
        "openssl",
        "x509",
        "-req",
        "-in",
        ROOT / "csr",
        "-CA",
        str(ca) + ".pem",
        "-CAkey",
        str(ca) + ".key",
        "-CAcreateserial",
        "-days",
        "30",
        "-extfile",
        ext,
        "-out",
        pem,
    )
    return pem, key


def config(i, pw):
    ip = f"10.14.0.{i}"
    return dict(
        scope="ternlo",
        name=f"h{i}",
        ctl=dict(
            cacert="/seed/pg/db-ca.pem", certfile="/seed/pg/db.pem", keyfile="/seed/pg/db.key"
        ),
        restapi=dict(
            listen="0.0.0.0:8008",
            certfile="/seed/pg/db.pem",
            keyfile="/seed/pg/db.key",
            cafile="/seed/pg/db-ca.pem",
            verify_client="required",
            connect_address=ip + ":8008",
            authentication=dict(username="ops", password=pw["ops"]),
        ),
        etcd3=dict(host="127.0.0.1:2379", use_proxies=True),
        bootstrap=dict(
            dcs=dict(
                ttl=20,
                loop_wait=2,
                retry_timeout=3,
                synchronous_mode=True,
                synchronous_mode_strict=True,
                synchronous_node_count=1,
                maximum_lag_on_failover=0,
                postgresql=dict(
                    use_pg_rewind=True, parameters=dict(wal_log_hints="on", wal_keep_size="128MB")
                ),
            ),
            initdb=["data-checksums", {"encoding": "UTF8"}],
        ),
        postgresql=dict(
            listen="0.0.0.0:5432",
            connect_address=ip + ":5432",
            data_dir="/data/pg",
            bin_dir="/usr/lib/postgresql/17/bin",
            authentication={
                role: dict(
                    username=name,
                    password=pw[name],
                    sslmode="verify-ca",
                    sslrootcert="/seed/pg/db-ca.pem",
                )
                for role, name in [("superuser", "postgres"), ("replication", "replicator")]
            },
            parameters=dict(
                ssl="on",
                ssl_cert_file="/seed/pg/db.pem",
                ssl_key_file="/seed/pg/db.key",
                unix_socket_directories="/run/postgresql",
                password_encryption="scram-sha-256",
            ),
            pg_hba=[
                "local all postgres peer",
                "host postgres ternlo_app 127.0.0.1/32 trust",
                "hostssl replication replicator 127.0.0.1/32 scram-sha-256",
                "hostssl replication replicator 10.14.0.0/24 scram-sha-256",
                "hostssl all postgres 10.14.0.0/24 scram-sha-256",
                "hostssl all postgres 127.0.0.1/32 scram-sha-256",
            ],
        ),
    )


def router(i):
    ip = f"10.14.0.{i}"
    tls = "ssl crt /seed/link.bundle ca-file /seed/link-ca.pem verify required"
    cfg = f"""global
  maxconn 512
  user service
  group service
  stats socket /run/router/control mode 600 level admin
defaults
  mode tcp
  timeout connect 500ms
  timeout client 10s
  timeout server 10s
  timeout check 800ms
  timeout queue 250ms
  default-server inter 400ms fall 2 rise 2
listen primary
  bind {ip}:8009 {tls}
  server local 127.0.0.1:8008 ssl crt /seed/db.bundle verify required ca-file /seed/pg/db-ca.pem verifyhost h{i}
listen database
  bind {ip}:5433 {tls}
  server local 127.0.0.1:5432
listen writer
  bind /run/router/db mode 600 user service group service
  option httpchk GET /primary
  http-check expect status 200
"""
    for n in IDS:
        cfg += f"  server h{n} 10.14.0.{n}:5433 {tls} verifyhost h{n} check port 8009 check-ssl on-marked-down shutdown-sessions\n"
    cfg += f"""listen web
  bind {ip}:9443
  server local 127.0.0.1:{19553 + i}
listen ingress
  bind 10.0.2.15:8443
  balance roundrobin
  option httpchk
  http-check send meth GET uri /ready ver HTTP/1.1 hdr Host localhost
  http-check expect status 200
"""
    for n in IDS:
        cfg += f"  server h{n} 10.14.0.{n}:9443 check check-ssl verify required ca-file /seed/server-ca.pem verifyhost h{n} maxconn 12\n"
    cfg += f"listen peer\n  bind {ip}:19653\n  server local 127.0.0.1:{19653 + i}\n"
    for n in IDS:
        if n != i:
            cfg += f"listen to{n}\n  bind 127.0.0.1:{19653 + n}\n  server peer 10.14.0.{n}:19653\n"
    return cfg


def pack(i):
    d = ROOT / f"seed{i}"
    with tarfile.open(ROOT / f"seed{i}.tmp", "w") as tar:
        for f in d.rglob("*"):
            if f.is_file():
                info = tar.gettarinfo(str(f), str(f.relative_to(d)))
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                info.mode = 0o755 if f.name == "status" else 0o600
                with f.open("rb") as stream:
                    tar.addfile(info, stream)

    (ROOT / f"seed{i}.tmp").replace(ROOT / f"seed{i}.tar")


def prepare():
    import hashlib
    import ssl

    src = BASE / "_build/m13/b"
    sp.run(
        [BASE / "bin/ternlo", "release", "--verify", src.parent / "app", src], check=True, cwd=BASE
    )
    if (ROOT / "admin").exists():
        raise RuntimeError("already initialized")
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", ROOT / "admin")
    pw = {u: secrets.token_hex(24) for u in ["ops", "replicator", "postgres", "reader", "writer"]}
    (ROOT / "writer.token").write_text(pw["writer"] + secrets.token_hex(8))
    (ROOT / "reader.token").write_text(pw["reader"] + secrets.token_hex(8))
    pins = {}
    for i in IDS:
        d = ROOT / f"seed{i}"
        state = d / "state"
        sec = state / "secrets"
        sec.mkdir(parents=True, exist_ok=True)
        certificate(d, "raft", i)
        a, b = certificate(d, "link", i)
        (d / "link.bundle").write_bytes(a.read_bytes() + b.read_bytes())
        certificate(d / "pg", "db", i)
        certificate(sec, "server", i)
        shutil.copy(ROOT / "server.pem", d / "server-ca.pem")
        pem, key = certificate(state, "mesh", i)
        pins[i] = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem.read_text())).hexdigest()
        pem.rename(state / f"peer{19553 + i}.pem")
        key.rename(state / f"peer{19553 + i}.key")
        for name in ("reader.token", "writer.token"):
            shutil.copy(ROOT / name, sec / name)
        (sec / "identities.json").write_text(
            json.dumps(
                [
                    dict(
                        name="writer",
                        tenant=1,
                        resources=[7, 8, 9],
                        permissions=["read", "write", "metrics"],
                    ),
                    dict(name="reader", tenant=1, resources=[7], permissions=["read"]),
                ]
            )
        )
        (state / "runtime.json").write_text('{"workers":16,"pool_size":8}')
        for folder in ("ebin", "sql"):
            shutil.copytree(src / folder, d / "app" / folder)
        shutil.copy(src / "web.json", d / "app")
        run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", d / "ssh_host")
        with (ROOT / "known").open("a") as k:
            k.write(f"[127.0.0.1]:{22000 + i} " + (d / "ssh_host.pub").read_text())
        shutil.copy(ROOT / "admin.pub", d)
        (d / "pg/patroni.json").write_text(json.dumps(config(i, pw)))
        (d / "id").write_text(str(i))
    (ROOT / "pins.json").write_text(json.dumps(pins))
    refresh()


def refresh():
    for i in IDS:
        d = ROOT / f"seed{i}"
        for name in ("agent.py", "maintenance.py", "discover.py", "start", "status"):
            shutil.copy(HERE / name, d)
        (d / "db.bundle").write_bytes(
            (d / "pg/db.pem").read_bytes() + (d / "pg/db.key").read_bytes()
        )
        (d / "router.cfg").write_text(router(i))
        pack(i)


if __name__ == "__main__":
    if sys.argv[1:] == ["refresh"]:
        refresh()
    else:
        prepare()
