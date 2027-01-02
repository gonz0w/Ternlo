# Bootstrap costs before the lexer port

Use this baseline to compare the same work after a compiler stage moves into Ternlo.
The [differential harness](M21-DIFFERENTIAL.md) checks correctness separately.
The three real modules are the sensor wire decoder, core collections and the
capability audit. The benchmark builds them together from source. It never runs
the generated programs.

## Reading the measurements

Each row shows the median and [minimum, maximum] of five local observations.
Wall time starts before launching the command and ends after collecting its output.
It includes the macOS time wrapper and process exit. Peak RSS comes from
`/usr/bin/time -l` in bytes, converted to MiB. It describes the command and
includes VM overhead. It cannot isolate lexer allocations or give the simultaneous
sum of all worker and parent memory.

- **Startup** runs a fresh Mix VM with an already compiled bootstrap, loads the
  probe and lexer with `mix run --no-compile --no-start`, prints readiness and exits.
- **Lex** includes that setup, source reads, checks and a batch of 100 passes.
  The separate resident figure divides each batch's monotonic elapsed time by 100.
  Each pass scans all three in-memory inputs and collects results. Warmup checks
  pinned token hashes and exact equality. The final pass is checked again outside
  the inner timer. Startup is never subtracted from another measurement.
- **Clean** invokes `bin/ternlo build` with an absent Mix build directory.
  It compiles the Elixir bootstrap and emits all three Ternlo modules.
- **Warm** starts another CLI VM using the same compiled bootstrap within that
  round. It still generates new outputs into an empty destination. Both builds
  verify module identity, source and BEAM digests and byte equality of all six
  outputs across rounds.

The controller rotates the command order while keeping clean before warm.
Each round uses a distinct bootstrap directory. The probes share a separate
prebuilt directory. The OS file cache stays intact. Two normal schedulers are
requested for the driver VM. These short local samples can vary with background
work. They establish neither a performance threshold nor a comparison with
M20 persistent sessions.

## Reproduce

From `compiler/` in a checkout containing the pinned Git object, use the
[controller](ops/self_hosting/bootstrap.py) and [probe](ops/self_hosting/bootstrap.exs).
The [raw record](measurements/m21/bootstrap.json) holds the #103 compiler revision,
input and output SHA-256 digests and ordered rows of zero-based round, command,
wall nanoseconds, peak bytes and optional inner batch nanoseconds.

```sh
python3 -B ops/self_hosting/test_bootstrap.py
python3 -B ops/self_hosting/bootstrap.py --report
python3 -B ops/self_hosting/bootstrap.py
```

The first two commands validate and summarize the archive offline. The third
runs one untimed smoke round from a temporary Git export. CI checks evidence
consistency without timing gates. For a separately approved macOS campaign,
use a fresh destination and the recorded tool versions. Require two minutes
on AC, three consecutive CPU samples over 70% idle, normal memory pressure
and over 12 GiB free. Allow one launch within ten minutes with no retries.

```sh
mkdir -p _build
python3 -B ops/self_hosting/bootstrap.py --measure _build/new-bootstrap.json
```

## Results

| Command | Wall (ms) | Peak RSS (MiB) |
|---|---:|---:|
| startup | 234.847 [230.535, 250.291] | 87.50 [87.00, 90.62] |
| lex | 296.835 [284.031, 326.116] | 98.80 [97.69, 105.48] |
| clean | 2460.614 [2413.994, 2485.104] | 196.25 [184.42, 197.45] |
| warm | 434.348 [418.923, 458.597] | 92.45 [90.89, 92.89] |

Resident lexing per three-module pass took 0.494 [0.485, 0.749] ms.

| Tool or platform | Version |
|---|---|
| arch | arm64 |
| elixir | 1.20.4 |
| erts | 17.0.5 |
| macOS | 27.4 |
| mix | 1.20.4 |
| otp | 29.0.5 |
| python | 3.14.7 |

The clean build took about 5.7 times the warm build at the medians.
For a lexer port, compare the resident per-pass figures first. Even the
slowest batch averaged under 0.8 ms per pass, so CLI startup can easily
obscure a change of that size. Use a separate allocation study if the
question is how much memory the lexer alone needs.

The single run on 2027-01-02 used controller `399357e` after 417 seconds on AC
and admission samples of 76.38%, 90.80% and 92.78% idle. All five rounds
passed the token checks and all ten builds emitted identical files.
