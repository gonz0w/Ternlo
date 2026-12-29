"""Check HTTP/2 reuse, scope denial and response consistency on the current deployment."""

import subprocess as sp

from deploy import ctx, fleet, primary, query
from failure import restored
from resilience import save
from session import Session
from vm import IDS, ROOT


def verify():
    assert restored(1)
    context = ctx()
    reader = (ROOT / "reader.token").read_text().strip()
    api = Session(reader, context)
    results = []
    for i in IDS:
        host = f"https://127.0.0.1:{21000 + i}"
        url = host + "/sensors/7/latest"
        output = (
            sp.check_output(
                [
                    "curl",
                    "-q",
                    "--noproxy",
                    "*",
                    "--http2",
                    "--fail",
                    "--silent",
                    "--show-error",
                    "--max-time",
                    "4",
                    "--cacert",
                    str(ROOT / "server.pem"),
                    "-H",
                    "@-",
                    "-w",
                    "%{http_version} %{http_code} %{num_connects}\\n",
                    "-o",
                    "/dev/null",
                    url,
                    "-o",
                    "/dev/null",
                    url,
                ],
                input=f"Authorization: Bearer {reader}\n".encode(),
            )
            .decode()
            .splitlines()
        )
        assert output == ["2 200 1", "2 200 0"], output
        status, body = fleet.request("/sensors/8/latest", 21000 + i, reader, ctx=context)
        assert status == 403
        a, local, errors = api.latest(7, start=i - 1)
        b, strong, misses = api.latest(7, start=i - 1, primary=True)
        assert a == b == "200" and local == strong and not errors and not misses
        results.append(
            dict(gateway=i, http2=output, scope_denied=status, sequence=strong["sequence"])
        )
    assert len({r["sequence"] for r in results}) == 1
    for i in IDS:
        assert (
            query(
                i,
                "select count(*) from readings full join events using(tenant_id,sensor_id,sequence) where tenths is null or alert is distinct from (tenths>=300);",
            )
            == "0"
        )
    p = primary()
    modes = query(p, "select rolconfig from pg_roles where rolname='ternlo_app';")
    assert "synchronous_commit=remote_apply" in modes
    save("acceptance", dict(gateways=results, primary=p, remote_apply=True))
    print("All three gateways passed HTTP/2, scope, integrity and primary/replica checks")


if __name__ == "__main__":
    verify()
