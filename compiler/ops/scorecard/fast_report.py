"""Offline #127 evidence checks. No VM or timing access."""

from compile_report import spread
import fast_build as f
import score
from score import require


def render(data):
    require(data["revisions"] == f.REVISIONS, "wrong revisions")
    require(data["inputs"] == score.read(score.DATA / "m20/builds.json")["inputs"],
            "wrong fixture digests")
    rows = data["rows"]
    f.validate(rows)
    lines = ["## CLI wall time in milliseconds", "",
             "| Case | Launcher | Empty [range] | Repeat [range] | Module bytes |",
             "|---|---|---:|---:|---:|"]
    paired = []
    for case in f.c.CASES:
        samples = {}
        for lang in ("regular", "fast", "elixir", "erlang"):
            group = [r for r in rows if r[1:3] == [case, lang]]
            samples[lang] = [[r[col]/1e6 for r in group] for col in (3, 4)]
            clean, repeat = map(spread, samples[lang])
            lines.append(f"| {case} | {lang} | {clean} | {repeat} | {group[0][5]} |")
        for i, mode in enumerate(("empty", "repeat")):
            fast, regular = samples["fast"][i], samples["regular"][i]
            saving = [100*(1-x/y) for x, y in zip(fast, regular, strict=True)]
            ratios = score.ratios(fast, samples["elixir"][i], samples["erlang"][i])
            paired.append(f"| {case} | {mode} | {spread(saving)} | {spread(ratios)} | "
                          f"{score.verdict(ratios)} |")
    lines.extend(["", "## Paired observations", "",
                  "| Case | Output | Time saved (%) [range] | Ratio to faster reference [range] | Finding |",
                  "|---|---|---:|---:|---|", *paired])
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    print(render(score.read(score.DATA / "m20/fast.json")), end="")
