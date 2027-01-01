"""Recompute the #92 comparison offline. No timing thresholds in CI."""
from contextlib import redirect_stdout
import io
import re
from statistics import median

import final
import final_report
import reducer
import score
from score import center, require


def validate_costs(costs):
    require(set(costs) == set(reducer.REVISIONS), "missing build costs")
    for build, revision in reducer.REVISIONS.items():
        item = costs[build]
        require(item["revision"] == revision and re.fullmatch("[0-9a-f]{64}", item["sha256"]),
                "invalid build identity")
        sizes = item["beam_bytes"]
        require({"warehouse.stock.beam", "bench.sum.beam"} <= sizes.keys() and
                all(type(n) is int and n > 0 for n in sizes.values()), "invalid module sizes")
    require(costs["base"]["sha256"] != costs["inline"]["sha256"], "identical bundles")


def delta(current, old):
    return "/".join(f"{x/y-1:+.2%}" for x, y in zip(center(current), center(old), strict=True))


def comparison(arm, groups, history, frozen):
    base, new = [groups[name + "_" + arm] for name in reducer.REVISIONS]
    score.table(new, final.ARMS[arm], base)
    print("\n```text")
    print("VM case base_ns inline_ns paired_ratio[min,max] vs_base vs_55 vs_51")
    for case in final.ARMS[arm]:
        for i in (1, 2, 3):
            k = i, case, "ternlo"
            pairs = [x[0]/y[0] for x, y in zip(new[k], base[k], strict=True)]
            print(i, case, *["%.2f/%.2f" % center(data[k]) for data in (base, new)],
                  f"{median(pairs):.4f}[{min(pairs):.4f},{max(pairs):.4f}]",
                  delta(new[k], base[k]), delta(new[k], history[k]),
                  delta(new[k], frozen[k]) if arm == "original" else "-")
    print("```")


def resources(arm, raw, groups):
    profile = arm == "original"
    print("\n```text")
    print("VM case build language ops/s reductions/op VM_GC/batch",
          "allocated_words/op" if profile else "process_bytes")
    for name in reducer.REVISIONS:
        stats = final_report.resources(raw[name + ("_profile" if profile else "_fresh")], profile)
        times = groups[name + "_" + arm]
        for case in final.ARMS[arm]:
            for i in (1, 2, 3):
                for lang in score.LANGS:
                    k = i, case, lang
                    print(i, case, name, lang, round(1e9/center(times[k])[0]),
                          *(round(x, 4) for x in stats[k]))
    print("```")


def render(raw, costs):
    validate_costs(costs)
    groups = reducer.verify(raw)
    history = final.verify(final_report.load(score.DATA / "m20/final")[0])
    frozen = score.sessions(score.read(score.DATA / "m20/baseline.json"))
    output = io.StringIO()
    with redirect_stdout(output):
        print("## Module sizes in bytes\n\n| Module | Base | Inline |\n|---|---:|---:|")
        for module in ("warehouse.stock.beam", "bench.sum.beam"):
            print(f'| {module} | {costs["base"]["beam_bytes"][module]} | '
                  f'{costs["inline"]["beam_bytes"][module]} |')
        for arm, title in (("fresh", "Isolated recovery"), ("original", "Frozen suite")):
            print(f"\n## {title}\n")
            comparison(arm, groups, history[arm], frozen)
            resources(arm, raw, groups)
    return output.getvalue()


if __name__ == "__main__":
    path = score.DATA / "m20/reducers"
    print(render(reducer.read(path), score.read(path / "costs.json")), end="")
