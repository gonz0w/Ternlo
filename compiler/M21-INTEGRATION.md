# Build with the Ternlo lexer

From a trusted compiler checkout, run these commands in `compiler/`.

```sh
bin/ternlo build --lexer ternlo --out _build/scanned ../examples/sensors/src
bin/ternlo build --lexer elixir --out _build/reference ../examples/sensors/src
```

The first command uses the [Ternlo scanner](M21-LEXER.md) for project
sources and for expressions inside interpolated strings. The second uses
the original Elixir scanner. Omitting the option also selects Elixir.
The selection lasts for one build. Layout, parsing, typing and the
public diagnostic and manifest formats stay the same.

## How a clean build starts

1. Mix compiles the Elixir bootstrap. Before reading the target project,
   the [adapter](lib/ternlo/bootstrap_lexer.ex) checks five compiler source
   files against fixed SHA-256 digests and compiles them using Elixir's
   reference path. No previously generated scanner is required.
2. A [private OTP process](priv/scanner.escript) loads only those generated
   modules. The compiler passes bytes and an origin over a framed pipe,
   then converts the returned spans or diagnostic into existing compiler
   structures. It never loads the generated modules into the compiler VM.
   The process boundary provides isolation within a trusted checkout,
   without an OS sandbox.
3. Each build generates a fresh scanner in memory. The `--cache` option
   can reuse application code generation artifacts. It cannot supply
   scanner code. Parsed and checked trees are scoped to the worker.
   The worker must exit successfully before the build writes artifacts.

When changing a scanner source, review the source and its pin together.
A stale or missing pin is a build failure. Keep the compiler checkout,
toolchain, build directories and caches trusted.

## Recover with Elixir

If a requested scanner cannot be built or fails, the command fails
visibly. For B1003, inspect the pinned sources and OTP installation.
There is no automatic change of scanner. Treat any files from a previous
build as stale. Choose unused output and Mix build directories to recover.

```sh
MIX_BUILD_PATH="$PWD/_build/recovery" bin/ternlo build --lexer elixir --out _build/recovered ../examples/sensors/src
```

The [CLI regression](test/tools/bootstrap_lexer.py) uses a disposable
checkout, first compares clean and cached outputs, then changes and removes
the scanner source. It checks that opt-in builds fail and a clean Elixir
build still emits identical BEAM and manifest bytes. The [integration tests](test/bootstrap_lexer_test.exs)
compare pinned tokens and diagnostics, check interpolation and exercise
worker loss. From `compiler/` run

```sh
python3 -B test/tools/bootstrap_lexer.py
mix test --warnings-as-errors test/bootstrap_lexer_test.exs test/ternlo_lexer_test.exs
```

## Comparison with #104

The [controller](ops/self_hosting/integration.py) uses the [baseline](M21-BASELINE.md)
schedule, three modules, token pins, artifact digests and tool versions.
The [raw observations](measurements/m21/integration.json) follow the same
ordered row format. Wall times include worker startup and exit. The inner
lexer time includes transport and reconstructing tokens in the compiler
over 100 three-module passes with one resident worker. Clean and warm
refer to the Mix bootstrap directory. Both regenerate the scanner.
The separate cache regression uses an application artifact cache.

The ratio divides the candidate median by the archived median. A ratio
above one means more time or memory. These are separate local runs.
Command peak RSS cannot measure combined simultaneous memory across
processes or isolate scanner allocations. The ranges below are minima
and maxima across five rounds. CI validates the evidence offline.

```sh
python3 -B ops/self_hosting/test_integration.py
python3 -B ops/self_hosting/integration.py --report
```

For an untimed smoke round use `python3 -B ops/self_hosting/integration.py`
on the recorded macOS toolchain. A fresh campaign requires separate owner
approval and the baseline host checks. Use the corresponding Git checkout
with a new destination, for example
`python3 -B ops/self_hosting/integration.py --measure _build/new-integration.json`.

The single run on 2027-01-02 used commit `4dd4e67`. Admission recorded
128 seconds on AC and CPU idle readings of 84.89%, 87.18% and 78.32%.
All ten builds matched all six archived output hashes. Resident scanning
took about 8 microseconds more per three-module pass at the medians,
within the observed variation. Warm CLI builds took about 474 ms longer.
The startup control shows a similar increase. It includes scanner generation
and process startup together, so these measurements cannot separate them.
Keep the Ternlo path opt-in while evaluating that cost.

| Median | #104 | #109 | Ratio |
|---|---:|---:|---:|
| startup (ms) | 234.847 | 718.318 | 3.059× |
| lex (ms) | 296.835 | 767.161 | 2.584× |
| clean (ms) | 2460.614 | 2988.269 | 1.214× |
| warm (ms) | 434.348 | 908.530 | 2.092× |
| lex (ms per pass) | 0.494 | 0.502 | 1.016× |
| startup (MiB) | 87.500 | 97.797 | 1.118× |
| lex (MiB) | 98.797 | 100.766 | 1.020× |
| clean (MiB) | 196.250 | 191.094 | 0.974× |
| warm (MiB) | 92.453 | 100.594 | 1.088× |

| Command | Wall (ms) | Peak RSS (MiB) |
|---|---:|---:|
| startup | 718.318 [706.566, 793.015] | 97.80 [96.33, 101.34] |
| lex | 767.161 [759.431, 788.784] | 100.77 [98.31, 101.81] |
| clean | 2988.269 [2952.485, 3142.111] | 191.09 [186.53, 193.64] |
| warm | 908.530 [889.802, 942.136] | 100.59 [99.47, 104.14] |

Resident lexing per three-module pass took 0.502 [0.499, 0.542] ms.

| Tool or platform | Version |
|---|---|
| arch | arm64 |
| elixir | 1.20.4 |
| erts | 17.0.5 |
| macOS | 27.4 |
| mix | 1.20.4 |
| otp | 29.0.5 |
| python | 3.14.7 |
