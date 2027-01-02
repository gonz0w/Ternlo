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
