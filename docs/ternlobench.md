# TernloBench v1

This local preview measures two narrow decisions. Can a reader choose the next delivery after a crash and identify a checker rejection? Use the examples to calibrate the scorer. Their answers are public, so a pass says nothing about unseen tasks or a model's ability to implement a patch.

## Score a public answer

From the repository root use Python 3.11 or newer and a trusted, clean checkout. The scorer reads one answer from standard input. It needs no compiler, package approval, model, network or write access.

**Recovery prompt** (`retry`). A valid request moves seven units from depot 1 to depot 2. Only its debit committed before a crash. For the same key and identical request, return one of `Debit`, `Credit`, `Refund` or `None`.

```sh
printf 'Credit\n' | python3 -I -B tools/ternlobench.py retry
printf 'Debit\n' | python3 -I -B tools/ternlobench.py retry
```

The first prints `pass`. The second prints `wrong` and exits 1. A second debit would repeat the committed step. Check [retry](../examples/durable/saga/transfer.ternlo) and the [saga assertions](../compiler/test/saga_test.exs) before changing an expectation.

**Compiler prompt** (`diagnostic`). In the [checker fixture](../compiler/test/checker_test.exs), `save()` returns `Unit ! Problem`. A function calls it as a statement and returns unit without handling the Result. Return the diagnostic code.

```sh
printf 'E3001\n' | python3 -I -B tools/ternlobench.py diagnostic
python3 -B tools/test_ternlobench.py
```

Expect `pass` and a successful test suite. [Trace the diagnostic](tasks.md#trace-a-diagnostic) if the checker changes. Preserve the old result under its original revision.

| Exit | Output | Interpretation |
| --- | --- | --- |
| 0 | `pass` | Exact expected token |
| 1 | `wrong` | Another permitted step or code |
| 2 | `invalid` | Bad submission. Supply exactly one case-sensitive ASCII token with at most one trailing LF. Codes use E and four digits. |
| 3 | `unknown task` | Fix the task identifier before scoring |

Use `--help` for invocation errors. Missing arguments, unexpected output, runner failures and missing tools are setup failures. Only the documented status and exit pairs from a valid invocation count. The runner reads at most 65 bytes. It never applies a patch or runs a submitted command.

## Freeze a comparison

1. Record the full source and evaluator commits, task revision, prompt and fixture digests, split, rights and independent reviewer before collecting answers. The public v1 prompts and scorer are original BSD-3-Clause material derived from this [repository](../LICENSE). Use the [task index revision](https://github.com/gonz0w/Ternlo/commit/9218018384e334a0620cdd3adb67af26da262022) as the source baseline. Pin the integrated scorer separately. Any prompt, rule or oracle change creates a new revision.
2. Keep evaluation in a separate trusted checkout pinned by the evaluator. Give the participant only the prompt and permitted inputs. Never accept a participant-supplied scorer, command, task selection or result. Reject any patch to tests, scorer, policy, lock, hidden inputs or files outside an explicit allowlist before scoring. For these two tasks the allowlist is empty. Feed only the raw answer, never a checkout or shell expansion.
3. Compare prompt-only and prompt plus a frozen documentation excerpt in fresh sessions. Keep model identifier and build, runtime, hardware, sampling settings, seed when supported and task order recorded. Use temperature zero, one attempt, no tools, at most 4096 input and 256 output tokens and 60 seconds per answer. Count documentation toward input. Alternate arm order across tasks. If settings or counts are unavailable, label them unknown and exclude unmatched comparisons. No paid or external inference without approval.
4. Start a monotonic timer immediately before requesting the answer. Stop at completion or deadline. A confirmed deadline miss scores zero even if a late token is correct. A wrong or invalid submission also scores zero. A missing run or broken harness has no score. Record elapsed time, input and output tokens, cost if known, outcome and reason per arm. Static fixtures have no inference metrics.
5. Report passes over attempted tasks and missing counts by family and arm. Report paired differences only on matched tasks. Include regressions and actual denominators. Tiny samples are descriptive. Repeated prompts and sibling variants are correlated. Do not pool them as independent evidence or claim a model improvement from fixture runs.

## Separate the families

The first two rows are runnable calibration cases. The next four are public task designs for future patch evaluations. The last two are evaluator-only families. The public scorer accepts neither patches nor private cases.

| Family | Task | Independent acceptance check |
| --- | --- | --- |
| Recovery | Resume the committed debit | Compare with the retry transition for the same request |
| Compiler diagnostics | Classify the discarded Result | Compare with the checker's rejected fixture |
| Results | Repair a fallible helper | Exercise both outcomes and reject silent error loss |
| API evolution | Extend a record used by two callers | Check both consumers and compare public manifests |
| Refactoring | Rename a helper with a shadowed local | Check bindings and unchanged behavior, including the local |
| Language extension | Add one agreed syntax form | Check positive, malformed and legacy inputs on both frontends |
| Actors | Route a typed reply after a worker restart | Compare recipients against an independently written message trace |
| Concurrency | Reconcile two producers with per-sender ordering | Check the proposed schedule against an independent ordering oracle |

### Prepare held-out variants

An independent evaluator instantiates these specifications outside the participant checkout. Keep the concrete prompts, bindings and expected observations together in evaluator custody. Public templates alone do not establish a blind result.

- **Actors A and B.** Assign distinct opaque names to a supervisor, two workers and two clients. Give each outstanding request its own reply destination. In A restart the first worker between requests. In B exchange client order and restart the other worker before either reply. Ask for the destination of each correlated reply. Independently tabulate the destinations from the original requests. Reject a missing, duplicated or misdirected reply.
- **Concurrency A and B.** Give each of two senders three distinct private event names and a common receiver. In A interleave the two streams while retaining sender order. In B transpose two adjacent events of one sender in a fresh interleaving. Ask whether the observation is permitted under per-sender FIFO. Compare each sender's projected sequence to its submitted stream. Randomize presentation order and omit variant labels.

Reserve both families entirely from training, prompt examples and retrieval. For each submission, record origin, redistribution and evaluation rights, revision and related task lineage. Compare normalized prompts, source overlap and underlying solutions across splits. A renamed or reordered sibling stays with its family. Quarantine uncertain rights, contamination or prior exposure. Record unknown pretraining exposure. If a case leaks, retire the whole affected family from that comparison.

To contribute, propose the family, user need, scope, rights and observable success condition in GitHub. Keep blind inputs and answers out of issues, repositories, logs and model context. Have a separate reviewer verify the oracle against a correct and a deliberately wrong submission before freezing the split. Publish only aggregate results for held-out cases. Without an independent custodian, report them unavailable.
