# Your first Ternlo program

Write a stock check that distinguishes an empty shelf from a missing reading. Then remove one case and let the compiler find the gap.

Use a [source checkout with the pinned toolchain](../README.md#run-it-locally). From the repository root, enter the compiler directory and create a fresh folder under the ignored build directory. Stay in `compiler/` for the rest of this guide.

```sh
cd compiler
mix compile --warnings-as-errors
mkdir -p _build/first/src
```

Save this file as `_build/first/src/shelf.ternlo`.

```ternlo
module demo.shelf
import std.assert

pub pure fn label(count: Option<Int>) -> String {
    match count {
        None => "check the shelf",
        Some(0) => "restock",
        Some(n) => "{n} on hand",
    }
}

@test
fn readings() {
    assert.equal(label(None), "check the shelf")
    assert.equal(label(Some(0)), "restock")
    assert.equal(label(Some(7)), "7 on hand")
}
```

`Option<Int>` tells callers that a reading may be missing. The first matching arm wins, so check zero before the general `Some(n)` case. The function returns the value of the match. `pure` keeps this decision independent of the sensor or database that supplies the reading. This small example assumes nonnegative counts.

## Check, run and change it

```sh
bin/ternlo check _build/first/src
bin/ternlo test _build/first/src
```

The first command checks the program without executing it. The second compiles and runs `readings` on the Erlang VM. Expect one passing test.

Remove the `None` arm and repeat the check. The compiler should reject the incomplete match. Restore that arm and then change only the `Some(0)` arm to return `"order more"`. Leave the assertion alone and run both commands again. The type still fits. The test catches the changed message. Restore the original before continuing.

## Build something you can inspect

```sh
bin/ternlo build --out _build/first/beam _build/first/src
bin/ternlo verify _build/first/src _build/first/beam
bin/ternlo docs --out _build/first/docs _build/first/src
```

Inspect the generated `.beam` file and its manifest, then open `_build/first/docs/index.html` in a browser. Verification checks the build against its sources. It cannot tell you whether “restock” is the right business decision.

## Where to go next

- [Try a record and a generic function](../examples/core/src/model.ternlo). See how [the tests](../examples/core/src/monitor.ternlo) choose the newest sensor reading.
- [Use the formatter, REPL or VS Code client](../compiler/TOOLS.md).
- [Follow a transfer through recovery](decisions.md#follow-seven-units) and see what a pure function can decide after a crash.

[Back to Ternlo](../README.md)
