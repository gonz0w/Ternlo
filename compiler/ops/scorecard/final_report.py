"""Recompute the M20 tables from archived evidence without running a VM."""
import argparse
from collections import defaultdict
from contextlib import redirect_stdout
import io
from pathlib import Path
import re
from statistics import median

import final
import score
from score import require


def validate_costs(costs):
    require(re.fullmatch("[0-9a-f]{64}", costs["bundle_sha256"]), "invalid bundle digest")
    final.build_check(costs["builds"])
    sizes = costs["beam_bytes"]
    require(all(m + ".beam" in sizes for m in final.MODULES.values())
            and all(type(n) is int and n > 0 for n in sizes.values()), "invalid BEAM sizes")


def load(directory):
    return ({a: score.read(directory / (a + ".json")) for a in final.ARMS},
            score.read(directory / "costs.json"))


def costs_table(costs):
    print("Language CLI_ms_median[min,max] standalone_BEAM_bytes[min,max] bundle_module_bytes")
    for lang, module in final.MODULES.items():
        ns, sizes = zip(*[(ns, n) for k, ns, n in costs["builds"] if k == lang])
        print(lang, f"{median(ns)/1e6:.2f}[{min(ns)/1e6:.2f},{max(ns)/1e6:.2f}]",
              f"{median(sizes)}[{min(sizes)},{max(sizes)}]", costs["beam_bytes"][module+".beam"])


def resources(raw, profile):
    summaries = defaultdict(list)
    for r in raw["sessions"]:
        batches = defaultdict(list)
        for sample in r["samples"]:
            if profile:
                n = sample["operations"]
                metrics = (sample["reductions"]/n, sample["vm_collections"],
                           sample["allocated_words"]/n)
                key = sample["workload"], sample["language"]
            else:
                lang, case, _, n, red, mem, gc, *tails = sample
                metrics = (red/n, gc, mem, *(x/1000 for x in tails))
                key = case, lang
            batches[key].append(metrics)
        for key, rows in batches.items():
            summaries[r["guest"], *key].append(tuple(map(median, zip(*rows))))
    return {k: tuple(map(median, zip(*rows))) for k, rows in summaries.items()}


def render(reports, costs):
    groups = final.verify(reports)
    validate_costs(costs)
    base = score.sessions(score.read(score.DATA / "m20/baseline.json"))
    out = io.StringIO()
    with redirect_stdout(out):
        print("## Host builds and module sizes\n\n```text")
        costs_table(costs)
        print("```")
        for arm, title in [("original", "Frozen scorecard"), ("fresh", "Isolated recovery"),
                           ("sensors", "Sensor workloads")]:
            original = arm == "original"
            print(f"\n## {title}\n")
            score.table(groups[arm], final.ARMS[arm], base if original else None)
            data = resources(reports["profile" if original else arm], original)
            print("\n```text")
            print("VM case language ops/s reductions/op GC/batch",
                  "allocated_words/op" if original else "process_bytes p50_us p95_us p99_us dispatch95_us")
            for case in final.ARMS[arm]:
                for guest in (1, 2, 3):
                    for lang in score.LANGS:
                        key = guest, case, lang
                        rate = 1e9 / score.center(groups[arm][key])[0]
                        print(*key, round(rate), *(round(x, 4) for x in data[key]))
            print("```")
        print("\n## Ternlo change from #51\n\n```text")
        print("VM case median_change p95_change investigation")
        for case in score.WIDTHS:
            for guest in (1, 2, 3):
                key = guest, case, "ternlo"
                new = score.center(groups["original"][key])
                old = score.center(base[key])
                print(guest, case, *(f"{a/b-1:+.2%}" for a,b in zip(new,old)),
                      "flag" if score.regressed(new, old) else "-")
        print("```")
    return out.getvalue()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?", default=score.DATA / "m20/final")
    print(render(*load(parser.parse_args().directory)), end="")
