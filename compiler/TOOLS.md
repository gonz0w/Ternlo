# M10 · Ternlo developer tools

Run these commands from the compiler directory with Elixir 1.20, Mix and OTP 29 on PATH. The executable compiles the bootstrap toolchain in this checkout, then restores your working directory. Add this directory's `bin` to PATH to use `ternlo` anywhere. No global installation is required.

```sh
export PATH="$PWD/bin:$PATH"
ternlo --help
ternlo format --check ../examples/rest
ternlo check ../examples/rest
ternlo test ../examples/rest
ternlo build --out _build/rest-build ../examples/rest
ternlo verify ../examples/rest _build/rest-build
ternlo docs --out _build/m10/docs ../examples/rest
ternlo explain E3001
ternlo repl ../examples/rest
```

For agent clients, [start a local MCP server](../docs/mcp.md) with the prepared launcher.

## Build without starting Mix

For repeated builds in a trusted compiler checkout, prepare the compiler
once with Mix. The second command uses a fresh Elixir VM and starts no Mix
application. Run both from `compiler/` with the repository toolchain.

```sh
bin/ternlo-fast prepare
bin/ternlo-fast build --out _build/fast-demo ops/scorecard/sensor.ternlo
bin/ternlo verify ops/scorecard/sensor.ternlo _build/fast-demo
```

The prepared command accepts the usual `build` arguments, including
`--jobs`, `--cache` and paths relative to your calling directory. It retains
type checking, package verification, diagnostics, manifest generation
and the isolated compiler worker. Use `bin/ternlo` for other commands
or to let Mix check compiler freshness on each build.

**After updating to the new receipt format**, run `bin/ternlo-fast prepare`
and restart sessions. The [freshness verifier](M20-FRESHNESS.md) checks
directory membership and file types before reading and hashing compiler
files in bounded batches. A receipt must be a regular file.

Preparation treats warnings as errors and writes a local receipt under
`_build/fast`. A missing receipt, a changed compiler input, a different
checkout path or changed compiler outputs can require another
`bin/ternlo-fast prepare`. Editing application sources alone needs no
preparation. Run preparation again when changing toolchains or build
settings. Keep the compiler checkout and outputs under your control.
The receipt detects changes but cannot authenticate a checkout an attacker
can rewrite. Avoid concurrent preparation or compiler edits during builds.
Keep application output and caches outside the prepared directory.

## Keep the compiler open

After preparation, use one foreground VM for repeated builds of the same
trusted project. This example runs two builds and exits.

```sh
printf 'build\nbuild\nquit\n' | bin/ternlo-fast session --out _build/session-demo ops/scorecard/sensor.ternlo
```

For an editor or build loop, launch that command without the pipeline.
Use private pipes, read `ready` from stdout, send `build` followed by LF
and wait for `ok` or `error` followed by LF before sending another request.
Drain stderr continuously or inherit it for progress and diagnostics.
Only consume artifacts after `ok`. An error can leave previous or partial
outputs. Correct the sources and send another build. Use a dedicated
output directory and avoid concurrent writers.

Send `quit` followed by LF or close stdin to finish. The session exits
after 100 build requests, including errors. Invalid commands and stale
preparation terminate the process with a nonzero exit code. Treat a
missing reply as a failed request. Start a new session after the limit
or after preparing a changed compiler. Clients control idle lifetime.
This interface has no network listener, shared cache or options to run
project code. It accepts neither arbitrary paths on stdin nor build flags
beyond the required output directory at startup.

See the [session measurements](M20-SESSION.md) for startup and repeat costs.

## Reuse the OTP code generator

Use this opt-in mode for repeated builds of one trusted project.
Run from `compiler/` after preparing the checkout.

```sh
bin/ternlo-fast prepare
printf 'build\nbuild\nquit\n' | bin/ternlo-fast worker-session --out _build/worker-demo ops/scorecard/sensor.ternlo
```

The [session protocol](#keep-the-compiler-open) still uses private pipes.
Drain stderr and read one stdout reply before sending the next command.
The worker starts before `ready`. **Restart after any error** in this
mode. A rejected build returns `error` and the session closes. Worker
failure can close the pipe without a reply. Reject missing replies,
avoid using partial outputs and inspect diagnostics before starting
a new session. Close stdin or send `quit` and wait for successful exit.

One separate OTP VM handles up to 100 module compilations serially
across at most 100 builds. A multi-module project can reach the module
limit sooner. The next module beyond the budget fails the build.
The worker checks its atom count after each compilation and refuses to
return a result at 65,536 atoms or more. It limits a module to 25 seconds
of worker processing and each forms or BEAM payload to 16 MiB. These
guards cannot prevent exhaustion inside a single large compilation.

Use a trusted project, compiler installation and environment. This
isolates generated atoms from the caller. The worker has the same OS
permissions as its parent and offers no sandbox for hostile input.
Use `session` for parallel emission, recovery after type errors and a
fresh worker per module. See [worker comparisons](M20-WORKER.md).

## Pin a compiler for one session

Use `snapshot-session` when a trusted project should keep building with
the compiler that was verified at startup. From `compiler/`, run

```sh
bin/ternlo-fast prepare
printf 'build\nbuild\nquit\n' | bin/ternlo-fast snapshot-session --out _build/snapshot-demo ops/scorecard/sensor.ternlo
```

Keep the checkout stable until `ready`. Startup checks the preparation,
starts the private worker, loads every compiler application module,
retains the Erlang runtime files needed for output and verifies the
preparation again. The VM then removes the prepared directory from
its code path. This trades startup work and resident memory for fewer
filesystem operations on repeat builds. The snapshot exists only in
the foreground VM and its private worker.

**Compiler changes after readiness have no effect on this session.**
This includes fixes, changed receipts and removed compiler output. Stop
the process, prepare again and start a new session to adopt an update.
Use `worker-session` if a compiler change must reject the next request.
Keep the installed toolchain and environment stable throughout.

Project files, package checks and type checking remain live. No project
build result is cached. The [worker protocol and limits](#reuse-the-otp-code-generator)
apply, including termination after errors. Use one trusted project and
a dedicated output directory. This mode provides no OS sandbox.

## Try the REST project

At the shell prompt enter each line separately.

```ternlo
import web.validation as validate
let seq = 42
:type seq
validate.param(map { "seq": seq }, "seq")
:quit
```

The last expression returns `{ok,42} : Result<Int, ServiceError>`. Use `:modules`, `:reset` and `:help`. For multiline input put `:{` and `:}` on their own lines around a block. The REPL checks a pure function with the project's sources and replays successful bindings on each evaluation in a fresh OTP VM. It grants no service access. Private representations are withheld. The evaluation process has a three-second timeout and a heap limit. These are development aids for trusted projects, outside the isolated package runner.

Open the generated `index.html` offline and search for `sql.find`, `Reading` or `std.list.map`. It includes public declarations, adjacent `///` comments, named queries and indexed built-ins.

For the [running service](../examples/rest/README.md), use this read-only probe with its existing release and local state. Omit `--probe` to serve a configured release on a free port. The CLI verifies the release against the project before launch.

```sh
ternlo run --release _build/m9-release --state _build/m9 --port 19443 --probe ../examples/rest
```

## New projects

```sh
ternlo new demo
ternlo generate module util.math demo
ternlo generate test util.checks demo
ternlo format demo
ternlo test demo
ternlo run --allow-supervisor --allow-output demo
ternlo new --template lib sample
ternlo new --template rest site
ternlo check site
```

Use the [workspace template and package commands](PACKAGES.md) for a multi-package application.

Choose unused paths. Generators refuse to overwrite existing files. The REST template copies source, SQL and web configuration. Provision certificates, credentials and database state separately. Formatting preserves line breaks within expressions and checks tokens and logical layout before writing. Use `--check` for CI.

## Editor

[Install the extension](../editors/vscode/README.md) or connect an LSP client to `ternlo lsp` over standard input and output. Open the trusted `examples/rest` folder. In `src/app.ternlo`, hover over `validate.reading`, preview a rename, or jump from `sql.find` to the SQL query. Delete the final letter of `reading` to try a checked quick fix. In `src/client.ternlo` request completion after `r.` inside `encode`.

The server checks full in-memory Ternlo documents and reads SQL from disk. It reports the first failing project check, retaining the last good index for completion. Rename covers indexed functions, parameters and locals. It checks the proposed project and rejects ambiguous edits. External consumers are outside its scope. Tasks operate on saved files. This preview indexes the project source tree and selected standard library APIs.

## Navigate approved packages

From `compiler/` in a trusted checkout, compare the saved project with the editor.

```sh
bin/ternlo query ../examples/rest-packages web.validation.reading
python3 test/tools/lsp.py --packages
```

1. Open [rest-packages](../examples/rest-packages) as the VS Code folder. The example includes its reviewed lock and approval. Hover over `validate.reading` in `src/app.ternlo`. Expect the fully qualified CLI symbol ID above the signature. [MCP](../docs/mcp.md) accepts the same ID in `ternlo_query` as `symbol`.
2. Use Go to Definition on `reading`. It opens `packages/sensor_validation/src/validation.ternlo`. Find All References on the declaration and select the call in `web.app.put` to go back. The CLI reports four uses with zero-based UTF-16 ranges. The editor may also include the declaration.
3. Preview Rename Symbol to `field`. That name already exists in the dependency, so expect no edits. Preview `parse_reading` to see changes across local workspace files, then cancel. The server checks proposed sources in memory. Saving changes to locked sources requires renewed review. No external callers are checked.
4. Insert a blank line at the top of the dependency without saving. The definition moves one line in the editor. CLI and MCP still see disk. Introduce a syntax error there. Navigation and rename pause throughout the project, while completion can use the last good index for the same approved lock. Undo both changes to refresh.

Package requests recheck the saved graph offline, then check unsaved Ternlo text for known files. This costs a project check on interactive requests. Unsaved edits are provisional and confer no approval. With missing cache data, lock drift or missing approval, expect S9001 and no package suggestions. Restore reviewed files or follow [package verification](../docs/tasks.md#verify-packages). Reopen stale tabs after a version change. Watch events and the next request refresh the graph. The server never fetches or approves dependencies.

**Read-only registry documents (preview v1).** Locations for cached bundles use `ternlo-pkg:` instead of `file:` on the absolute virtual path under `.ternlo/<name>/<version>/src/`. Clients can send `ternlo/packageSource` with params `{"uri":"<returned URI>"}` for source text from the open approved graph. An unavailable entry returns JSON-RPC error `-32602`. VS Code supplies this provider. Other clients need equivalent support to open these locations. Rename is refused if any affected source belongs to the registry. The [registry probe](test/tools/registry.py) creates a loopback fixture, shuts down the server and checks navigation, missing cache and refusal offline.

## Verification

```sh
mix test test/tools_test.exs
python3 test/tools/lsp.py
```

To exercise the actual VS Code extension host, run `npm ci --ignore-scripts` inside `editors/vscode`, then run from `compiler` with a local VS Code CLI on PATH and an isolated profile. The test temporarily edits an unsaved buffer and reverts it. Use a clean checkout.

```sh
profile=$(mktemp -d)
TERNLO_PATH="$PWD/bin/ternlo" code --user-data-dir="$profile" --extensions-dir="$profile/extensions" --disable-workspace-trust --disable-telemetry --skip-welcome --skip-release-notes --extensionDevelopmentPath="$PWD/../editors/vscode" --extensionTestsPath="$PWD/test/tools/vscode.js" "$PWD/../examples/rest"
```

Repeat with `../examples/rest-packages` as the folder for the dependency round trip and rename refusal. With the same extension dependencies and `code` on PATH, run `python3 test/tools/registry.py --vscode` for an isolated registry consumer. Expect `VS Code registry navigation and rename refusal passed`. This optional test checks the host log for both success messages.
