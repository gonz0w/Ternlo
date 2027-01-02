# Reproduce the public TernloBench v1 baseline

This is a fixture check of the [scoring protocol](ternlobench.md). It tests whether the same answer receives the same score with and without reference text. No model participated. The responses and elapsed times are scripted, so these numbers cannot estimate the benefit of documentation, agent accuracy or latency.

## Replay from the repository root

Use a clean trusted checkout containing this page and Python 3.11 or newer. No compiler, network, service or write access is required. The runner starts the fixed Python scorer in isolated mode. It accepts no participant code.

```sh
python3 -B tools/test_ternlobench_baseline.py
python3 -I -B tools/ternlobench_baseline.py
```

Expect four passing test groups and four JSON rows. Start with the first row. The recovery prompt alone has an input digest beginning `6abd06d1`. The good answer is Credit, which returns `["pass", 1]`. The bad answer is Debit, which returns `["wrong", 0]`. Follow the [original assertions](../compiler/test/saga_test.exs) to check why the first debit changes the next step.

## Recorded fixture results

Each row contains four independent controls. The documented arm appends two LF characters and a frozen excerpt to the plain prompt. The [runner](../tools/ternlobench_baseline.py) contains the exact UTF-8 text and answers. The excerpts come from the [warehouse walkthrough](../README.md) and [E3001 explanation](../compiler/lib/ternlo/tool.ex). The documented inputs deliberately include the answer. Never use these public controls to claim blind performance.

| Task | Input | Correct at 1 s | Wrong at 1 s | Correct at 60.001 s | Absent |
| --- | --- | --- | --- | --- | --- |
| Recovery | Prompt | Credit · 1 | Debit · 0 | Timeout · 0 | Unscored |
| Recovery | Prompt with excerpt | Credit · 1 | Debit · 0 | Timeout · 0 | Unscored |
| Diagnostic | Prompt with excerpt | E3001 · 1 | E1001 · 0 | Timeout · 0 | Unscored |
| Diagnostic | Prompt | E3001 · 1 | E1001 · 0 | Timeout · 0 | Unscored |

In each family and arm, one of three attempted controls passed and one run was missing. The paired difference was zero for every attempted control. Only the scorer sees the answer. No inference took place in either arm. Model, token counts, inference time and cost are unavailable. Both arms use one answer per control and a simulated deadline of 60 seconds. At or beyond that deadline the answer scores zero. A separate five-second subprocess guard aborts a broken scorer without assigning a score.

## Check the pinned inputs

The original source revision is [9218018](https://github.com/gonz0w/Ternlo/commit/9218018384e334a0620cdd3adb67af26da262022). The [integrated evaluator](https://github.com/gonz0w/Ternlo/commit/f1357b22d08a01e17f22085fc414b680c781416c) includes the same recovery and diagnostic fixtures. The recorded run used CPython 3.14.7. The [baseline tests](../tools/test_ternlobench_baseline.py) exercise the deadline boundary, missing answers, invalid submissions and evaluator failure. Compare SHA-256 values over unmodified file bytes and complete JSON stdout including its final LF.

| Artifact | SHA-256 |
| --- | --- |
| tools/ternlobench.py | `96e653841bc0e39499cca5c5cf31a41b00bf0b1ccdbf8100ae8081727abf829b` |
| tools/ternlobench_baseline.py | `9c60137f7da751ff2fce4b78232b1601bc8898e570658bbcf48747dd2e54d1c5` |
| Replay stdout | `e428172a11f1321cea8824f24de20d8044e61344982d566957bd786358e8632d` |

On mismatch, stop and check the source revision, file endings and Python version. Restore a separate trusted checkout of the reviewed baseline. Avoid refreshing a digest to accept a new result.

## Compare after a compiler transition

The fixture replay alone cannot detect a compiler regression. From `compiler/` with the [project toolchain](../README.md#run-it-locally), run the following on the trusted baseline and again on the proposed revision. This executes local tests on BEAM.

```sh
mix test test/checker_test.exs test/saga_test.exs --warnings-as-errors
```

The baseline passed 59 tests. After [frontend migration](https://github.com/gonz0w/Ternlo/issues/113), compare parsing and diagnostic identity for the discarded call. After [checker migration](https://github.com/gonz0w/Ternlo/issues/116), confirm the same Result rejection and the same transfer retry transitions. Exercise the actual migrated paths and record which compiler ran. If unavailable, mark that comparison missing. Pair results only where source inputs, prompts, expected observations, scorer and limits still agree. Preserve changed semantics or revised questions as a separate series.
