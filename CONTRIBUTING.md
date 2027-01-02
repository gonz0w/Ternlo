# Contributing to Ternlo

Read the [project policy](PROJECT.md) and [working instructions](AGENTS.md). Find or open a scoped [issue](https://github.com/gonz0w/Ternlo/issues) before changing files. State the user outcome, exclusions, dependencies, lead, acceptance and checks. Wait for owner prioritization before implementing a proposal. Use a topic branch named for the issue. Keep continuation notes in the issue.

## Find the change

Use the [task index](docs/tasks.md) to follow a diagnostic into the compiler or find a focused probe before editing.

| Question | Start in the full checkout | Focused evidence |
| --- | --- | --- |
| What syntax or types are accepted? | `design/`, `compiler/lib/`, `fixtures/v1/` | Positive and rejected fixtures, diagnostics, corresponding tests in `compiler/test/` |
| Does generated code run correctly? | `compiler/src/`, `examples/core/` | Mix regression and Ternlo tests on BEAM |
| Can users edit or inspect programs? | `compiler/TOOLS.md`, `editors/vscode/` | Language server probes and affected editor interactions |
| How are packages approved? | `compiler/PACKAGES.md`, `examples/rest-packages/` | Lock audit, clean and warm builds, registry probe |
| How do actors reconnect? | [Discovery and replay](design/m19-discovery.md) | `compiler/test/discovery_test.exs` and the local warehouse probe |
| How do transfers recover? | [Warehouse sagas](examples/durable/saga/README.md) | `compiler/test/saga_test.exs` and the local three-VM probe |
| How do I compare BEAM performance? | [Scorecard](compiler/ops/scorecard/README.md) and [baseline](compiler/M20-BASELINE.md) | From `compiler/`, run `python3 -B ops/scorecard/test_score.py` and `python3 -B ops/scorecard/campaign.py`. Timing needs separate approval. |
| How does the migrated warehouse recover? | [Worker and measurement guide](design/m19-warehouse.md) | `compiler/test/warehouse_test.exs` and `python3 -B ops/hosts/warehouse_check.py` from `compiler/` |
| How do services recover? | `examples/durable/README.md`, `compiler/M18-RESULTS.md` | Local tests first. Obtain owner approval for live recovery work. |

## Verify a change

Record the relevant failure before changing behavior. For refactoring, capture behavior before moving it. Use a fresh checkout with the [README toolchain](README.md), Python 3.11+, Git and a POSIX shell. Run the applicable checks from the repository root.

```sh
python3 -B tools/test_public_tree.py
python3 -B tools/check_public_tree.py
cd compiler
mix format --check-formatted
mix test --warnings-as-errors
bin/ternlo test ../examples/core/src
bin/ternlo test ../examples/durable/src
```

The publication check reads the Git index. Stage intended files first and inspect the diff for sensitive information manually. Verify the offline bundle from its directory with `shasum -a 256 -c SHA256SUMS`. Compare it to the pinned upstream tree when updating policy.

For the release job, run the following from `compiler/` in a disposable checkout with Docker available. The registry tests use loopback and OpenSSL. The [mailbox tests](examples/mailbox/README.md) require PostgreSQL server tools via `pg_config` and an unprivileged account. Containers may require image downloads. Use only an approved environment.

```sh
sh ops/ci.sh
bin/ternlo release ../examples/rest-packages _build/m12/green
python3 ops/container.py --test
```

The optional isolated worker suite requires a locally approved image via `TERNLO_WORKER_IMAGE`. A default CI pass alone does not qualify worker or live cluster changes. Report missing coverage explicitly.

## Submit for review

Open a PR against main. Include a closing line for each completed issue, commands and results, before and after evidence, risks, recovery and outstanding limits. Arrange [independent review and integration](PROJECT.md#review-and-integration). After integration, verify main, issue closure, branch cleanup and milestone state. Route sensitive findings through [private reporting](SECURITY.md).
