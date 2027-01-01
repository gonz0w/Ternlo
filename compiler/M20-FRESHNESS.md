# M20 · Checking prepared compilers on repeat builds

The optimized compiler won all ten repeat comparisons. Median paired
savings were 46.57% on sensor and 43.61% on route. Neither fixture met
the 3 ms goal. None of the 50 individual candidate repeats was under
3 ms. These figures compare the same compiler workflow in one campaign.
The baseline times differ from those in #167, so use the paired
measurements below to estimate the improvement.

First output showed no consistent improvement across fixtures. The
last candidate sensor session took 855.044 ms through first output.
Of that, 821.834 ms elapsed before readiness and 33.210 ms afterward.
This places the delay in startup. The available observations cannot
distinguish compiler startup work from host contention. All observations
are retained. Five sessions cannot establish a reliable tail estimate.

## What to investigate next

Reprofile the optimized path before attributing the remaining time.
Measure directory enumeration, regular-file reads, hashing and task
overhead separately. Compare the remaining cost with an immutable,
session-owned compiler snapshot only after defining how the session
would detect edits and invalidate that snapshot. Keep the same
backdated-edit, link, receipt and artifact rejection tests. The earlier
#167 measurements cannot tell us how much each phase costs now.

## Campaign record

One local macOS comparison ran on 1 January 2027 from 20:10:31 to
20:11:02 UTC with Elixir 1.20.4 and OTP 29 (ERTS 17.0.5). The host
passed two minutes of AC sampling, normal memory pressure and idle
samples of 74.69%, 84.70% and 85.00%. Admission cannot ensure continuous
host isolation. All 120 builds in 20 sessions passed artifact and
behavior checks. The driver verified worker reuse and exit. No retries.

## Upgrade and behavior

From `compiler/`, run `bin/ternlo-fast prepare` after updating and
restart any existing sessions. The receipt format changed. Keep the
compiler checkout and prepared directory trusted and avoid concurrent
edits or preparation. Use the [ordinary CLI](TOOLS.md) if preparation
is unavailable. The normal compiler and its output formats are unchanged.

The [#167 profile](M20-PROFILE.md) identified repeated compiler input
and output checks as the largest measured cost. The [launcher](bin/fast.exs)
now records file types, directory membership, content digests and the
resource link target alongside toolchain identity. It verifies the
complete inventory before adding prepared code to the VM. An existing
receipt must be a regular file. The session pins the verified inventory
and receipt in memory.

Before each build the launcher rechecks the receipt, optional inputs,
toolchain and resource link. The [session verifier](lib/ternlo/freshness.ex)
checks directories in parent-first order. It divides regular files
among at most eight tasks using direct OTP file operations. Each task
checks file types and reads and hashes contents again. This avoids
rebuilding the full inventory and routing all regular file reads through
the shared file server. It neither relies on timestamps nor trusts a
cached digest without rereading the file. A session retains path lists
and digests and can have several reads in flight at once.

The [mutation tests](test/tools/freshness.py) cover same-size backdated
changes, additions, removal, links and receipt changes after readiness.
Any mismatch requires a fresh preparation and restart. These checks
cannot authenticate a checkout that someone else controls or make a
series of filesystem operations atomic.

## Method

The [controller](ops/scorecard/fresh_cost.py) prepares separate archives
of `45534d9` (baseline) and `a086fa3` (candidate). Both use uninstrumented
`worker-session` with two schedulers per VM and the same isolated OTP
emitter. Five rounds rotate case and compiler order as in #167. Each
compiler leads five of the ten pairs. The [resident driver](M20-RESIDENT.md)
replaces old artifacts before each repeat, checks behavior in a separate
VM, compares all output bytes across both compilers and checks worker
identity and exit. Preparation, verification of results and shutdown
are outside the measured intervals. The compiler's own freshness
verification stays inside.

Ready and first output are both measured from launch. Repeat is the
median of five requests in one session after its first build. Table
values are medians and ranges across five sessions in milliseconds.
Savings are medians of round-paired percentages relative to the baseline.
The goal requires every unrounded candidate session repeat median to be
strictly below 3 ms on each fixture. No CI performance threshold is used.

## Reproduction

Run `python3 -B ops/scorecard/fresh_cost.py --report` from `compiler/` to
render the [raw measurements](measurements/m20/fresh.json). Run
`python3 -B ops/scorecard/test_fresh_cost.py` to check the archive offline.

Fetch pre-squash revisions with `git fetch origin refs/pull/171/head`.
Use `python3 -B ops/scorecard/fresh_cost.py` for the untimed parity check.
Only with separate owner approval, append `--measure _build/new-fresh.json`
with a new path after 120 seconds of stable AC power, normal memory
pressure and three consecutive CPU samples above 70% idle. Use a
595-second watchdog around the 550-second campaign with 45-second
operation limits. Stop on failure without retries.

| Case | Compiler | Ready | First output | Repeat |
|---|---|---:|---:|---:|
| sensor | baseline | 416.260 [397.968, 446.620] | 455.510 [431.805, 497.317] | 14.620 [13.223, 21.352] |
| sensor | candidate | 409.229 [377.867, 821.834] | 441.228 [405.776, 855.044] | 8.091 [7.544, 9.305] |
| route | baseline | 390.750 [364.155, 441.757] | 423.765 [396.019, 476.897] | 11.933 [11.118, 13.974] |
| route | candidate | 393.868 [369.339, 455.858] | 422.216 [396.134, 490.326] | 6.667 [6.201, 7.437] |

| Case | First saving | Repeat saving | Repeat pair wins | Under 3 ms |
|---|---:|---:|---:|---|
| sensor | 5.22% | 46.57% | 5/5 | miss |
| route | -0.03% | 43.61% | 5/5 | miss |
