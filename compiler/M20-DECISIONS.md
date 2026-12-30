# M20 · What does a guarded decision cost?

The [warehouse planner](../examples/durable/workflow.ternlo) returns the same nested tuple on a successful decision as before. The compiler now emits **two fewer fallback functions** for this planner. In the [local profile](measurements/m20/decisions/profile.json) that saves about 0.625 BEAM reductions per decision. Heap allocation stays flat.

## Where the extra calls went

A failed pattern and a false guard both need to reach the next arm. Previously every guard put that suffix in a shared function. [The compiler](lib/ternlo/forms.ex) now handles two cases directly.

1. **B · Native comparisons.** Compare two locals or literals in the Erlang clause guard. This lets OTP combine dispatch across several arms. A call, field access or division still runs as an ordinary expression. Erlang would otherwise turn an exception into a mismatch.
2. **C · Terminal tags.** When the only remaining arm is an unguarded wildcard returning a variant without fields, both exits can return the same atom. Other suffixes keep one lazy continuation. The condition still runs exactly once after its pattern matches.

[Decision tests](test/decision_test.exs) cover repeated patterns, boundary values, invalid inputs, skipped and reached arithmetic failures and disassembled function names. [Backend tests](test/backend_test.exs) also cover bindings and a private helper that raises. No substitution of remote code, new exports, authority or ABI changes.

### Reading the generated code

With OTP 29, inspect `beam_disasm:file/1` on each module and include generated functions prefixed with `-plan/5-`. These counts describe static instruction sites. Each decision follows only one path.

* **A · Current compiler before #53.** The eight [decision inputs](ops/warehouse/recovery_bench.erl) exercise debit, credit, refund and unknown phases. The planner has four tail-call sites across two fallback functions. B leaves one site and one function. C removes both. OTP already lowered the closures to local calls, so there was no `make_fun3` allocation here.
* **C and the matched references.** All three have four `bs_match` sites, ten `put_tuple2` sites and three external call sites for `permitted/4`. Ternlo retains a private `valid/2` call. Standalone Erlang and Elixir express the checks directly. A broader helper-inlining policy would need separate evidence.
* **Independent [route selector](ops/scorecard/route.ternlo).** A has four tail-call sites in `choose/2` and its continuations. B and C use `select_val` like [Elixir](ops/scorecard/route.ex) and [Erlang](ops/scorecard/route.erl). All return literals without constructing tuples at runtime. The route module size also includes `checked/2`, which exercises faults separately.

### Untimed local diagnostics

| Metric | A | B | C |
|---|---:|---:|---:|
| Workflow BEAM bytes | 1,832 | 1,768 | 1,712 |
| Route BEAM bytes | 948 | 796 | 744 |
| Warehouse reductions per decision (`decision`) | 10.045 | 9.670 | 9.420 |
| Warehouse reductions per decision (`shared_decision`) | 10.025 | 9.654 | 9.407 |
| Route reductions per decision | 7.409 | 6.009 | 6.009 |

The standalone warehouse references used 5.636 reductions per decision in Elixir and 5.637 in Erlang. Both used 7.421 with the shared helper and 6.003 for route. Traced heap words per operation including the harness were 10.625 for warehouse and 0.600 for route in every language and build. Reductions include accounting overhead. The [measurement guide](ops/scorecard/README.md) explains why these counts cannot establish elapsed speed.

## Reproduction

The [comparison controller](ops/scorecard/decision_comparison.py) pins all three revisions. Fetch the PR head to retain the intermediate commits after squash merge. From a clean checkout under `compiler/` with the documented toolchain, run

```sh
mix test test/decision_test.exs test/backend_test.exs
python3 -B ops/scorecard/test_campaign.py
python3 -B ops/scorecard/decision_comparison.py --profile _build/decision-profile.json
```

Use a new output path. The extra route program runs only in the local diagnostic. The guest command requires separate owner approval and exclusive admission to the existing lab. It uses the [frozen #51 workloads](M20-BASELINE.md) unchanged.
