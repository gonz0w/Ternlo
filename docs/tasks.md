# Find a Ternlo tool by task

Use this index with the development preview in your checkout. For an application, start with [Check a project](#check-a-project). For compiler work, [trace a diagnostic](#trace-a-diagnostic) or use the [change map](../CONTRIBUTING.md#find-the-change).

| I want to… | Start here | Runs application code? |
| --- | --- | --- |
| Connect a coding agent over local MCP | [Start the read-only server](mcp.md) | No |
| Fit a symbol or compiler diagnostic into a context budget | [Build a bounded context](analysis.md#build-a-bounded-context) | No |
| Find callers, Result obligations, permissions or actor messages | [Query a checked symbol](analysis.md#query-a-checked-symbol) | No |
| Check a multi-file edit or find affected tests | [Preview edits](analysis.md#preview-edits-and-find-affected-tests) | No |
| Jump into a dependency and find the caller | [Navigate approved packages](../compiler/TOOLS.md#navigate-approved-packages) | No |
| Diagnose a typo or inspect an editor suggestion | [REST quick fix](#rest-quick-fix) | No |
| Inspect dependencies, capabilities and the lock | [Verify packages](#verify-packages) | No |
| Find the next step after a crash | [Warehouse recovery](#warehouse-recovery) | Only the test command |
| Step through local tests or inspect variables | [Debug tests](#debug-tests) | Yes |

## Before running commands

Reading the linked sources needs no toolchain. For compiler commands, use a trusted checkout with the [pinned toolchain](../README.md#run-it-locally). From the repository root run the following once, then stay in `compiler/` through the debugger example. The [benchmark](#score-a-benchmark-answer) runs separately from the repository root. The launcher builds the compiler with Mix and can write build files even for help. None of these examples needs a running database or web service.

```sh
cd compiler
mix --version
bin/ternlo --help
```

Expect the developer tools menu. If Mix is missing, put the matching Elixir and Erlang installation on PATH and retry in the same shell. If the menu differs, use the guide from the same revision as the launcher. The Python probes below require Python 3.11 or newer.

## Check a project

```sh
bin/ternlo check ../examples/rest
```

Look for `Checked` lines including `app.ternlo`. This checks saved sources without running the service. If the project cannot be found, check that `../examples/rest/src` exists from your working directory. For a rejection, start with the reported location and code. See [developer tools](../compiler/TOOLS.md) for build and test commands.

For automation, [check a project as JSON](analysis.md#check-a-project-as-json) and locate the rejected REST call.

## Trace a diagnostic

```sh
bin/ternlo explain E3001
```

This lookup explains an unhandled Result without reading your application. Handle both cases or propagate the error with `?` in a compatible fallible function, then check again. For compiler work, search for `E3001` in the [explanation table](../compiler/lib/ternlo/tool.ex), [checker](../compiler/lib/ternlo/checker.ex) and [rejection tests](../compiler/test/checker_test.exs). A code can have several causes. Match the reported message before choosing a test.

## REST quick fix

Open the [REST application](../examples/rest/src/app.ternlo) and find `validate.reading`. In the [language server probe](../compiler/test/tools/lsp.py), search for `Change to reading`. The probe removes the final letter in memory and asks for a code action. To exercise LSP without a graphical editor, run

```sh
python3 -B test/tools/lsp.py
```

Expect `LSP passed`. To try the [VS Code client](../editors/vscode/README.md), open the trusted `examples/rest` folder and reproduce the typo without saving. Apply the suggestion or undo the edit. If the fix is missing, restore the original text and resolve the first project error. The [server](../compiler/TOOLS.md) can offer completions from its last good index.

## Verify packages

```sh
bin/ternlo pkg verify ../examples/rest-packages
```

Expect package names including `sensor_api` and a lock digest. Offline verification checks the existing approval. It does not grant runtime permissions. On mismatch, stop and follow the [package review procedure](../compiler/PACKAGES.md#create-and-review). Never approve a digest just to clear an error.

## Warehouse recovery

Read [retry in the transfer module](../examples/durable/saga/transfer.ternlo) alongside the [first saga test](../compiler/test/saga_test.exs). Follow `M:retry(Held,R)` after the debit. The next step is Credit for the same request. Once complete, there is no next step. To run the local tests on BEAM, use

```sh
mix test test/saga_test.exs --warnings-as-errors
```

Expect a passing summary. If a step differs, compare the committed rows and head with the [recovery rules](../examples/durable/saga/README.md). Never replace failed recovery with an empty book. These tests do not establish storage durability.

## Debug tests

The [debug adapter probe](../compiler/ops/hosts/debug_probe.py) executes local tests in a fresh Erlang VM. It stops in `reading` in the mature sensor example and checks scalar variables.

```sh
python3 -B ops/hosts/debug_probe.py
```

Expect `DAP passed` and a stop count. In [VS Code](../editors/vscode/README.md#debug-ternlo-tests), set a breakpoint on a function declaration before launch. If it stays inactive, check the configured launcher supports `debug` and the tests call that function. Live service attachment is unavailable.

## Score a benchmark answer

Use [TernloBench v1](ternlobench.md) from the repository root to score a recovery step or diagnostic code with Python. This local preview accepts answer data only and runs no application. [Replay the fixture baseline](ternlobench-baseline.md) to compare correct, wrong, late and missing answers.

## Register a task

Add a searchable task heading and keep its anchor stable. Link the authoritative reference and a working fixture or probe. State maturity, required versions, working directory, permissions, execution effects, expected output and recovery. Check the example from both entry points in a fresh checkout. Keep proposals in GitHub until the behavior ships.
