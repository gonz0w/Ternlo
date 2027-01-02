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

## Preview edits and find affected tests

From `compiler/` with Python 3.11 or newer and the project toolchain, use a trusted, saved project that passes checking. This local preview checks proposed text in memory. It never saves the edits, loads the application or runs suggested tests. The launcher can still write compiler build files. Use an ordinary project directory or a standalone Ternlo file. Package roots are unsupported because checking edited package sources would also require a new approval review.

### Try a REST signature change

This example inserts a required parameter in [reading](../examples/rest/src/validation.ternlo). It sends the proposal, simulates an outdated snapshot and then tries a harmless space against the current input.

```sh
python3 - <<'PY'
import json, subprocess
root = "../examples/rest"
cmd = ["bin/ternlo", "query", root, "web.validation.reading"]
page = json.loads(subprocess.check_output(cmd))
point = {"line": 14, "character": 45}
edit = {"path": "src/validation.ternlo", "range": {"start": point, "end": point},
        "text": ", extra: Int"}
request = {"schema": 1, "snapshot": page["snapshot"], "edits": [edit]}
def preview(request):
    run = subprocess.run(["bin/ternlo", "preview", root],
                         input=json.dumps(request).encode(), capture_output=True)
    report = json.loads(run.stdout)
    print(run.returncode, report.get("error"), report.get("added"), report.get("tests"))
preview(request)
preview(dict(request, snapshot="old"))
preview(dict(request, edits=[dict(edit, text=" ")]))
PY
```

1. Expect exit 1 with E1003 at the [REST call](../examples/rest/src/app.ternlo). The call now lacks an argument. Follow `web.tests.strict_json` through `via` to the [test call](../examples/rest/src/tests.ternlo). The first reported error need not be in the edited file.
2. Expect exit 2 with `stale`. To recover after a real edit, query again, inspect the new source and recalculate all ranges. Never attach a new snapshot to old offsets without checking them.
3. Expect exit 0, no added diagnostics and test suggestions for both versions. The original file remains unchanged. For a complete three-file rename see the [preview tests](../compiler/test/preview_test.exs).

### Preview contract v1

Send one UTF-8 JSON object to `bin/ternlo preview PROJECT` on stdin, then close stdin. The Elixir entry point `Ternlo.Preview.check(path, request)` accepts the decoded string-keyed map and returns the status and report. Supply exactly these fields.

| Field | Meaning |
| --- | --- |
| `schema` | Integer 1 |
| `snapshot` | Opaque ID from a [query](#query-a-checked-symbol) on the same saved sources |
| `edits` | Array of 1–100 replacements. Each has exactly `path`, `range` and `text`. |

Use exact indexed relative paths with no symlinks. File creation, deletion and moves are unsupported. Each range uses the [UTF-16 coordinates](#diagnostic-contract-v1) of the original text. Equal endpoints insert text. Empty text deletes a span. Ranges must be ordered internally, disjoint and have distinct starting points. The CLI request limit is 1 MiB. Total replacement bytes are also limited to 1 MiB. Keep the checkout stable while checking.

Exit 0 means the checked overlay is valid. Exit 1 with `valid: false` reports the first failed project check under `added`. The original must pass, so `removed` is empty. Exit 1 with `error: rejected` means the saved project already failed. Repair it first. Exit 2 refuses the request or inputs. Check the version, snapshot, path, range boundaries and overlap before resubmitting.

Each `impacted` entry identifies a declaration, a `side` (base or candidate) and source `evidence`. An edit outside one declaration conservatively includes its file. Direct call sites lead back to callers through `via`, one recorded path per declaration. The `tests` list selects test declarations from that graph. Rejected proposals have only base evidence. Suggestions can miss type dependencies, aliases resolved at runtime, generated adapters and external clients. Coverage is always partial. Run the normal checks even if the list is empty.

## Build a bounded context

Use this local preview from `compiler/` with the project toolchain. It reads saved sources without running application code. The CLI prints a compact JSON page. A [local MCP session](mcp.md) exposes the same report as `ternlo_context` with `subject` and optional `task`, `budget` and `cursor` arguments. Start that session at the application root or at `compiler/` for bootstrap hints.

### Inspect a transfer within 470 bytes

```sh
bin/ternlo context ../examples/durable/saga warehouse.transfer.retry --budget 470
```

Expect the checked retry signature, three omitted items and a non-null `next` handle. To expand the page with Python 3.11 or newer, run

```sh
python3 - <<'PY'
import json, subprocess
cmd = ["bin/ternlo", "context", "../examples/durable/saga", "warehouse.transfer.retry"]
page = json.loads(subprocess.check_output(cmd + ["--budget", "470"]))
while page["next"]:
    page = json.loads(subprocess.check_output(cmd + ["--cursor", page["next"]]))
    print(page["items"])
PY
```

Follow the dependency links to `valid` and `same` in [transfer.ternlo](../examples/durable/saga/transfer.ternlo). The example points to a matching call in the [README](../examples/durable/saga/README.md). On the initial preview the full report used 638 bytes for four items. The first page used 326 bytes for one item with its continuation. These are fixture measurements. They vary with signatures and examples.

### Locate a compiler diagnostic

```sh
bin/ternlo context . E3001 --task diagnose
bin/ternlo context . compiler:checker --task test
```

Expect an explanation and hints for the [Result checker](../compiler/lib/ternlo/checker/obligations.ex) and [rejection cases](../compiler/test/checker_test.exs). The first report covered seven items in 782 bytes on the initial preview. Verify the relevant branch against the diagnostic message before changing code.

The [bootstrap map](../compiler/lib/ternlo/context_hints.ex) covers `compiler:frontend`, `compiler:checker`, `compiler:editor` and `compiler:backend`. Codes beginning with E or P and four digits select their first textual occurrence in each mapped diagnostic file. These are navigation hints for the Elixir bootstrap. They do not classify runtime requirements. Reconcile this map with the [compiler dependency inventory](https://github.com/gonz0w/Ternlo/issues/133) as ownership moves to Ternlo.

### Context contract v1

- Give one exact qualified declaration or compiler subject (1–256 UTF-8 bytes). The default task `inspect` prioritizes dependencies after the signature. Use `change` for callers, `test` for test callers and examples or `diagnose` for diagnostics and related definitions. Ties use path, line and identity.
- The default budget is 4096 UTF-8 bytes. Choose 256–65536. This bounds the compact report including metadata, excluding the final newline and MCP transport envelope. It does not count model tokens or limit compiler work. Items are never split. Increase the budget on `budget_too_small`. If an entire item exceeds the maximum, inspect the source directly.
- Paths are root-relative and line numbers are **one-based**. `checked` rows use the application index or the first failed check. `hint` rows are textual leads. Only the project README and fixed bootstrap paths are considered for hints. Missing or oversized files are omitted. Check the linked source before relying on a hint.
- `omitted` counts ranked items after this page. A null `next` ends the list. Keep the task and subject fixed while expanding. Restart without a cursor on `stale_cursor`. Coverage stays partial even on the last page. Only direct indexed application calls are followed. External tests and dynamically chosen callees can be absent.
- Exit 0 returns a page. Exit 1 means an unknown subject or a rejected project with diagnostic rows. Exit 2 means invalid options, unavailable input or a budget or cursor error. See the [context tests](../compiler/test/context_test.exs) for boundary cases.
