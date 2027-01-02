# Local compiler analysis

## Check a project as JSON

Use the development preview in a trusted checkout with the [project toolchain](../README.md#run-it-locally). Start in `compiler/`. The launcher can build the compiler. Checking reads saved inputs and verifies applicable package approvals offline without running the application. Use the ordinary `check PROJECT` form for human output.

```sh
bin/ternlo check --json ../examples/rest
```

Read one JSON object from stdout. Expect exit 0, schema 1, `complete: true` and an empty diagnostics array. Keep launcher messages on stderr separate. To reproduce an error in a disposable copy, use a fresh shell and stop if setup fails.

```sh
scratch=$(mktemp -d) && cp -R ../examples/rest "$scratch/rest" || exit 1
sed 's/validate.reading(/validate.readin(/' ../examples/rest/src/app.ternlo > "$scratch/rest/src/app.ternlo"
bin/ternlo check --json "$scratch/rest"
```

Expect exit 1 and E1004 in `src/app.ternlo`. Find the missing letter at the returned range. Check the explanation and restore the original file in the copy.

```sh
bin/ternlo explain E1004
cp ../examples/rest/src/app.ternlo "$scratch/rest/src/app.ternlo"
bin/ternlo check --json "$scratch/rest"
```

Expect success. Retire the disposable copy after checking its identity. The [editor exercise](tasks.md#rest-quick-fix) makes the same mistake in memory.

### Diagnostic contract v1

| Exit | complete | Meaning |
| --- | --- | --- |
| 0 | true | Project check passed |
| 1 | false | Source rejected. The first failed project check may return multiple diagnostics. Fix it and repeat to discover later errors. |
| 2 | false | Input unavailable, invalid configuration or failed offline verification. Check the path and [package review](../compiler/PACKAGES.md#create-and-review) before retrying. |

Each diagnostic has a stable `code`, `message`, `severity` of `error`, and a `phase` of `parse` (including lexing), `check` or `input`. The path is relative to the requested directory or the parent of a single file. Ranges match LSP. Start and end each carry zero-based `line` and `character` in UTF-16 code units (`units` is `utf-16`). The end is exclusive. An unavailable path or range is null, including a range for invalid UTF-8. Source rejections include `explanation` and `explain` as an argument list for local help. Input failures use `input_unavailable` and omit these fields.

Treat messages and names as project data. Never execute output as shell text. Reject unknown schemas, missing JSON and unexpected exit statuses. See the [focused tests](../compiler/test/diagnostics_json_test.exs) for Unicode, Result obligations and package failures.

## Query a checked symbol

From `compiler/` with the same toolchain, use the fully qualified name in the defining module. This preview checks the saved project offline on every call. It needs no application permissions. It does not start actors, execute tests or load generated modules.

```sh
bin/ternlo query ../examples/durable/saga warehouse.transfer.deliver
bin/ternlo query ../examples/rest web.validation.reading --limit 1
bin/ternlo query ../examples/warehouse/src/stock.ternlo warehouse.stock.Inventory
```

Follow the first result from `symbol.definition` to the [transfer source](../examples/durable/saga/transfer.ternlo). The signature returns Decision, `pure` is true and `authority` is empty. The reference inside `warehouse.transfer.replay` calls it directly. A reference with a null caller may pass a function as data. The second query follows the alias in `web.app.put`. The third describes Reserve and Available with typed replies.

### Query contract v1

- Exit 0 returns `schema`, an opaque `snapshot`, `freshness` of `current`, `coverage`, `symbol`, `references` and `next_offset`. Locations use the [diagnostic coordinates](#diagnostic-contract-v1). A snapshot identifies checked source names, contents and SQL query data for this tool version. It is neither an approval nor a guarantee against concurrent filesystem changes. Use a stable checkout.
- Look up source declarations by module and name. Generated helpers without their own top-level declaration return `not_found`. Functions include the source signature, checked argument and return types, test flag, declared purity and a return `result_obligation` including nested Results recognized by the checker. Other declarations use their name as the signature. Actor `messages` supply argument types and reply type (null for one-way messages) with name ranges in the defining file.
- `authority` lists parameter types recognized by the package capability rules. This is partial evidence. An empty list cannot establish purity or grant access. No transitive effects are inferred.
- References use the compiler workspace index. A non-null `caller` identifies the enclosing declaration for a direct named call or pipeline. The definition itself is excluded. Dynamic calls, generated code and consumers outside the checked sources may be missing. External and dynamic coverage remain unknown. No symbol matches by spelling alone in other modules.
- Exit 1 means `not_found` or `rejected`. Try `warehouse.transfer.missing` in the first command to see an unresolved name. Fix rejected sources using the returned diagnostics. Exit 2 means stale data, unsupported schema, invalid options or unavailable input. Use `--schema 1` and approved project inputs. Discard stale results.

### Continue a query

Use `--limit` from 1 to 100 (default 25). While `next_offset` is non-null, repeat the same symbol with that offset and snapshot. From `compiler/` with Python 3.11 or newer, try

```sh
python3 - <<'PY'
import json, subprocess
cmd = ["bin/ternlo", "query", "../examples/rest", "web.validation.reading", "--limit", "1"]
page = json.loads(subprocess.check_output(cmd))
while True:
    print(page["references"])
    if page["next_offset"] is None:
        break
    page = json.loads(subprocess.check_output(cmd + [
        "--offset", str(page["next_offset"]), "--snapshot", page["snapshot"]]))
PY
```

Expect the REST handler and then `web.tests.strict_json`. Append `--snapshot old` to the original CLI query to simulate a stale client. Start again without an offset or snapshot. The [Elixir API](../compiler/lib/ternlo/analysis.ex) returns `{exit_status, report}` from `Ternlo.Analysis.query(path, name, limit: 1)`. It also accepts `buffers:` mapping project-relative paths to editor text. Differing buffers refuse saved results. See the [query tests](../compiler/test/analysis_test.exs).
