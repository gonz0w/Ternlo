# Try the Ternlo frontend

From `compiler/` in a trusted source checkout, select Ternlo for one
command. Put the selector directly after the command name.

```sh
bin/ternlo parse --frontend ternlo --ast ../examples/sensors/src/wire.ternlo
bin/ternlo check --frontend ternlo --json ../examples/rest
bin/ternlo format --frontend ternlo --check ../examples/rest-packages
bin/ternlo build --frontend ternlo --out _build/selected ../examples/rest-packages
```

For an editor that supports a custom server command, launch
`bin/ternlo lsp --frontend ternlo` with the same working directory.
The selection lasts until server shutdown. The editor protocol and its
UTF-16 positions are unchanged. No extension configuration changes are
required to continue using the default.

| Selection | Scanner | Layout and parser |
| --- | --- | --- |
| Omitted or `--frontend elixir` | Elixir | Elixir |
| `--lexer ternlo` on build | Ternlo | Elixir |
| `--frontend ternlo` | Ternlo | Ternlo |

Build accepts one selector. The [scanner-only option](M21-INTEGRATION.md)
remains available for comparisons. All paths use the existing Elixir checker
and backend. Other commands and persistent build sessions keep their
existing defaults.

## What runs where

The [bootstrap](lib/ternlo/bootstrap_lexer.ex) verifies the SHA-256 pins
on five scanner sources plus the layout and parser sources, then compiles
them with the Elixir frontend. Only the [private OTP worker](priv/scanner.escript)
loads the generated modules. It receives source bytes, token rows and
lexical chunks over a framed pipe. Source text stays data. This is process
isolation within a trusted checkout, without an OS sandbox.

The [adapter](lib/ternlo/frontend.ex) reconstructs existing syntax nodes,
tokens and diagnostics. For [interpolation](M22-DECLARATIONS.md#interpolation-boundary)
the two paths share literal splitting and decoding. Ternlo scans and
parses the embedded code. Editor token requests and formatter checks
use the selected scanner. Formatting also compares logical tokens before
and after formatting and reparses the proposed text.

Each invocation starts with a fresh worker. The worker identity scopes
process-local parse and check caches. Build publishes artifacts after the
worker exits successfully. The application code generation cache never
supplies the bootstrap modules. The scanner limits still apply. A request
or reply exceeding the 16 MiB transport limit or a worker exchange taking
over 30 seconds can fail even for an input within the scanner limits.

## Recover with Elixir

A failed selection never silently switches parsers. For B1004, check the
trusted checkout, pinned files and OTP installation. A JSON check reports
`input_unavailable` with exit 2 and writes the frontend error to stderr.
Source errors keep their [normal diagnostic format](../docs/analysis.md).
Restart a failed server with `--frontend elixir`. For a clean build choose
unused build and output directories, for example

```sh
MIX_BUILD_PATH="$PWD/_build/reference-mix" bin/ternlo build --frontend elixir --out _build/reference-beam ../examples/rest-packages
```

Recovery needs the Elixir compiler sources and toolchain. It can run
without the Ternlo frontend sources, generated modules or previous cache.

## Reproduce the checks

```sh
mix test --warnings-as-errors test/bootstrap_frontend_test.exs test/ternlo_declarations_test.exs test/ternlo_expressions_test.exs
python3 -B test/tools/bootstrap_frontend.py
python3 -B test/tools/lsp.py --packages
python3 -B test/tools/lsp.py --packages --frontend
```

The [CLI test](test/tools/bootstrap_frontend.py) changes pins and removes
sources only in a disposable checkout. The [editor test](test/tools/lsp.py)
drives the actual server with unsaved edits. [Release checks](ops/ci.sh)
compare packaged application outputs byte for byte. The
[verification probe](../verification/README.md#compare-the-frontend-paths)
also compares runtime observations across the three paths. These results
cover the tested cases and do not prove parser equivalence.
