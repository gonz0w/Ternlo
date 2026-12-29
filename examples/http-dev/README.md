# Serve a local greeting

Use the [development launcher](../../compiler/bin/ternlo-http-dev) with a
reviewed Ternlo workspace. It serves a bodyless HTTP/1.1 GET on IPv4
loopback. You need no database, service credentials or frontend tooling.

## Prepare the host

Start in a fresh Ternlo checkout with OTP 29.0.5, Elixir 1.20.4 and the
three Hex archives in `~/.hex/packages/hexpm` listed by the
[offline builder](../../compiler/ops/hosts/h2.sh). It verifies the hashes
of Cowboy 2.14.2, Ranch 2.2.0 and Cowlib 2.16.0. Stop if an input is
missing or fails verification. Keep the host and its build directory
under the operator's control.

From `compiler/`, compile the host and copy the example into a separate
workspace. To use your own reviewed workspace, set `app` to its directory
and skip the copy.

```sh
MIX_ENV=dev mix compile --warnings-as-errors
sh ops/hosts/h2.sh
app=$(mktemp -d)
cp -R ../examples/http-dev/src ../examples/http-dev/ternlo.json "$app/"
bin/ternlo pkg resolve "$app"
bin/ternlo pkg review "$app"
```

Inspect the [source](src/app.ternlo), manifest and generated lock using the
[package review process](../../compiler/PACKAGES.md#trust-model). Confirm
that the root has no dependencies or capabilities. Replace
`REVIEWED_SHA256` below with the digest you reviewed. A receipt that came
with an untrusted project cannot authorize it.

```sh
bin/ternlo pkg approve "$app" REVIEWED_SHA256
bin/ternlo-http-dev "$app" 8080
```

Wait for `http://127.0.0.1:8080`. In a second terminal run
`curl --noproxy '*' -i http://127.0.0.1:8080/`. Expect status 200,
`text/plain; charset=utf-8` and exactly five bytes, `hello`. Omit the port
or choose 0 for a system-assigned port. Otherwise use 1024 through 65535.
An occupied port fails startup. Choose another port and use the printed URL.

Type `stop` and press Enter in the launcher terminal, or close standard input.
The host releases the port before exiting. Restart to load changes. Resolve,
review and approve a new lock after editing source. Keep the workspace for
reuse or remove only the disposable copy after retaining required evidence.
Build outputs remain in `compiler/_build` under the
[storage policy](../../PROJECT.md#storage-and-recovery).

## What the launcher accepts

The launcher verifies the workspace offline and compiles the approved
snapshot in a fresh VM. Keep the example's single `web.app` module,
record declarations, field order, parameter names and sole public pure
`handle` export. Change the function body to customize the response.
The host checks the resulting types, purity, BEAM digest and actual arity
before binding. No `web.json`, worker graph or caller-supplied BEAM is used.

The host admits one request at a time with a two-second budget. Use
`127.0.0.1` in Host. The target is limited to 256 bytes and headers to
8 KiB. Duplicate fields, transfer encoding, upgrades and nonempty bodies
are refused. The handler receives the raw path and query, an optional
Accept header, an empty body and the host deadline. Return 200 with the
example's plain-text media type and at most 4 KiB. InvalidRequest maps
to 400. Other result shapes yield 500.

This is a development experiment for trusted local inputs. It adds no
outbound grant, public binding, production release profile or browser
write support. It uses the [Phase 2 transport](../../compiler/README.md#optional-loopback-http-experiment).

## Verify the launcher

After preparing the host, run `python3 -B test/tools/http_dev.py -v` from
`compiler/` with Python 3.11+. The opt-in tests build independent temporary
workspaces, switch responses on the same port and check startup rejection,
body limits and shutdown. They approve only their own synthetic fixtures.
Run the linked Phase 2 tests separately for timeouts and disconnects.
