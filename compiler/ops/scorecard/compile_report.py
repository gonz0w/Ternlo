"""Render the #93 CLI results offline without invoking any compilers."""
from statistics import median
import re

import compile_cost as c
import score
from score import require


def load():
    return score.read(score.DATA / "m20/builds.json")


def spread(values):
    return f"{median(values):.2f} [{min(values):.2f}, {max(values):.2f}]"


def render(data):
    require(data["revisions"] == c.BUILDS, "unexpected compiler revision")
    inputs = data["inputs"]
    require(set(inputs) == {f"{case}.{ext}" for case in c.CASES for ext in ("ex", "erl", "ternlo")}
            and all(re.fullmatch("[0-9a-f]{64}", digest) for digest in inputs.values()),
            "invalid input inventory")
    rows, probes = data["rows"], data["probes"]
    c.validate(rows, probes)
    lines = ["## CLI wall time in milliseconds", "",
             "| Case | CLI | Clean [range] | Repeat [range] | Module bytes |",
             "|---|---|---:|---:|---:|"]
    pairs = []
    for case in c.CASES:
        samples = {}
        for lang in c.LANGS:
            group = [row for row in rows if row[1:3] == [case, lang]]
            sizes = {r[-1] for r in group}
            require(len(sizes) == 1, "inconsistent module sizes")
            samples[lang] = [[r[col]/1e6 for r in group] for col in (3, 4)]
            clean, repeat = map(spread, samples[lang])
            lines.append(f"| {case} | {lang} | {clean} | {repeat} | {sizes.pop()} |")
        for i, mode in enumerate(("clean", "repeat")):
            new, old = samples["single"][i], samples["base"][i]
            saving = [100*(1-x/y) for x, y in zip(new, old, strict=True)]
            ratios = score.ratios(new, samples["elixir"][i], samples["erlang"][i])
            pairs.append(f"| {case} | {mode} | {spread(saving)} | {spread(ratios)} | "
                         f"{score.verdict(ratios)} |")
    lines.extend(["", "## Paired results", "",
                  "| Case | Output | Time saved (%) [range] | Faster-reference ratio [range] | Finding |",
                  "|---|---|---:|---:|---|", *pairs, "", "## Separate phase probes in milliseconds", "",
                  "| Case | CLI | Total | Mix checks | Artifacts | Write and log | Other overhead |",
                  "|---|---|---:|---:|---:|---:|---:|"])
    for case, lang, wall, mix, compiler, write in probes:
        values = [wall, mix, compiler, write, wall-mix-compiler-write]
        lines.append(f"| {case} | {lang} | " + " | ".join(f"{v/1e6:.3f}" for v in values) + " |")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    print(render(load()), end="")
