"""M15 boot overlay. Keep the existing HA databases and verified Ternlo release."""

import json
import shutil

from provision import pack, router
from vm import HERE, IDS, ROOT, ssh


def routing(i):
    # Keep M14's mTLS database transport and checks. Isolate reads from
    # any writer drain and let the public gateway own ALPN and connection reuse.
    prefix, rest = router(i).split("listen ingress")
    _, mesh = rest.split("listen peer")
    prefix = prefix.replace("check port 8009", "inter 150ms fastinter 100ms rise 1 check port 8009")
    for listener in ("database", "writer"):
        prefix = prefix.replace(
            "listen " + listener + "\n",
            "listen " + listener + "\n  timeout client 24h\n  timeout server 24h\n",
        )
    cfg = (
        prefix
        + """listen localdb
  timeout client 24h
  timeout server 24h
  bind /run/router/local mode 600 user service group service
  server db 127.0.0.1:5432
frontend public
  mode http
  bind 10.0.2.15:8443 ssl crt /seed/edge.bundle ssl-min-ver TLSv1.3 alpn h2,http/1.1
  timeout http-request 4s
  timeout http-keep-alive 20s
  acl read method GET
  acl sensor path_beg /sensors/
  acl strong req.hdr(x-consistency) -i primary
  use_backend readers if read sensor !strong
  default_backend ingress
backend readers
  mode http
  option httpchk
  http-check send meth GET uri /ready ver HTTP/1.1 hdr Host localhost
  http-check expect status 200
  option http-server-close
  http-response set-header X-Consistency local-replica
  balance leastconn
"""
    )
    for slot in (0, 1):
        cfg += (
            f"  server read{slot} 127.0.0.1:{19800 + slot} ssl verify required ca-file /seed/server-ca.pem verifyhost h{i} check inter 300ms rise 1 maxconn 10"
            + (" disabled" if slot else "")
            + "\n"
        )
    cfg += """backend ingress
  mode http
  option http-server-close
  http-response set-header X-Consistency primary
  balance leastconn
  option httpchk
  http-check send meth GET uri /ready ver HTTP/1.1 hdr Host localhost
  http-check expect status 200
"""
    for n, sensor in [(1, 9), (2, 7), (3, 8)]:
        cfg += f"  use-server h{n} if {{ path_beg /sensors/{sensor}/ }} {{ srv_is_up(ingress/h{n}) }}\n"
    for n in IDS:
        cfg += f"  server h{n} 10.14.0.{n}:9443 ssl verify required ca-file /seed/server-ca.pem verifyhost h{n} check inter 200ms rise 1 maxconn 12\n"
    return cfg + "listen peer" + mesh


def overlay(i):
    d = ROOT / f"seed{i}"
    for name in ("agent.py", "maintenance.py", "start", "discover.py", "capacity.py"):
        shutil.copy(HERE / name, d)
    (d / "router.cfg").write_text(routing(i))
    sec = d / "state/secrets"
    (d / "edge.bundle").write_bytes(
        (sec / "server.pem").read_bytes() + (sec / "server.key").read_bytes()
    )
    (d / "state/runtime.json").write_text('{"workers":16,"pool_size":5}')
    reader = d / "reader"
    reader.mkdir(exist_ok=True)
    (reader / "runtime.json").write_text('{"workers":12,"pool_size":4}')
    identities = json.loads((sec / "identities.json").read_text())
    for entry in identities:
        entry["permissions"] = ["read"]
    (reader / "identities.json").write_text(json.dumps(identities))
    pack(i)


if __name__ == "__main__":
    from deploy import primary, query

    p = primary()
    print(
        ssh(
            p,
            "patronictl -c /seed/pg/patroni.json edit-config ternlo --set loop_wait=1 --set postgresql.parameters.wal_sender_timeout=2500ms --set postgresql.parameters.wal_receiver_status_interval=1s --set postgresql.parameters.wal_receiver_timeout=3s --force |tail -1",
        )
    )
    query(p, "ALTER ROLE ternlo_app SET synchronous_commit='remote_apply';")
    for i in IDS:
        overlay(i)
