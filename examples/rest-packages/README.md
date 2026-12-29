# M12 · Multi-sensor REST workspace

Version 1.1.0 adds a [one-row latest query](sql/queries/latest.sql) to the M11 workspace. The [deployment guide](../../compiler/PRODUCTION.md) covers the release pipeline and sustained benchmarks.

The [application](src/app.ternlo) owns the routes, SQL and transaction boundaries. The [root manifest](ternlo.json) selects three independently versioned first-party libraries. Their module names preserve the original API. The [M9 project](../rest/README.md) remains a standalone regression fixture.

| Package | Version | Responsibilities | Direct dependencies | Declared capabilities |
|---|---|---|---|---|
| [sensor_validation](packages/sensor_validation/src/validation.ternlo) | 1.2.0 | Typed JSON and route parameters | None | None |
| [sensor_client](packages/sensor_client/src/client.ternlo) | 2.0.0 | Reading codec, alert consistency, deadline-bound GET | sensor_validation ^1.1.0 | http |
| [sensor_middleware](packages/sensor_middleware/src/middleware.ternlo) | 1.0.1 | Positive identifier guard and handler wrapping | None | database |

The middleware passes a database handle to its callback. The client receives an HTTP handle from the caller. A declared capability never creates a handle. These are initial example release numbers. The application and client share one locked version of validation.

## Reproduce from compiler/

Use Elixir 1.20 and OTP 29. The checked-in [lock](ternlo.lock) and review receipt cover the included workspace. Compare the SHA-256 below with an independently trusted copy before relying on it.

```sh
export PATH="$PWD/bin:$PATH"
r=../examples/rest-packages
ternlo pkg review "$r"
ternlo pkg audit "$r"
ternlo format --check "$r"
for name in sensor_client sensor_validation sensor_middleware
do
  ternlo pkg test "$r" "$name"
  ternlo pkg docs "$r" "$name" "_build/m12/examples/docs/$name"
done
ternlo test "$r"
ternlo build --out _build/m12/examples/beam "$r"
ternlo verify "$r" _build/m12/examples/beam
ternlo pkg sbom "$r" _build/m12/examples/sbom.json
ternlo docs --out _build/m12/examples/docs "$r"
```

The example lock digest is **39f516ad6d38519a7caff95f17ee2de3b4f2a757f9b07e7ccb4ed1e78c5bd3a7**. The three member tests check the signed temperature boundary, client identity checks and route identifier bounds. The root tests cover codec round trips and strict JSON. The build verifies 24 artifacts including `packages.lock` and `ternlo.cdx.json`.

Use the [package workflow](../../compiler/PACKAGES.md) to change the graph or publish to a local registry. The following integration test uses ephemeral keys and a private loopback TLS server. It downloads into a fresh consumer, removes the temporary cache, fetches the exact locked versions, stops the server and compares all five web BEAM files with a fresh workspace build. It needs curl, OpenSSL and Python 3.

```sh
python3 test/tools/registry.py
python3 test/tools/lsp.py --packages
```

## Live PostgreSQL verification

Use a fresh release directory for the first build. To check an existing release, use the second command. The fixture shares the [M9 test harness](../rest/verify.py) and uses the disposable `_build/m9-test` cluster. The harness resets its test tables and temporarily changes test privileges. Keep this fixture separate from the persistent demo.

```sh
ternlo release "$r" _build/m12/examples/service
ternlo release --verify "$r" _build/m12/examples/service
(
  set -e
  sh ../examples/rest/setup.sh test
  trap 'pg_ctl -D _build/m9-test/pg -m fast -w stop' EXIT
  python3 ../examples/rest/verify.py _build/m12/examples/service
)
```

For an existing M9 demo listening on 19443, run its read-only sensor 7 probe using the M11 client.

```sh
ternlo run --release _build/m12/examples/service --state _build/m9 --port 19443 --probe "$r"
```
