"""Recompute matched latency summaries. Never runs a benchmark."""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
from statistics import median

DATA = Path(__file__).resolve().parents[2] / "measurements"
M19 = DATA / "m19/recovery.json"
LANGS = ("ternlo", "elixir", "erlang")
ORIGINAL = {"decision": 32768, "cold": 128, "snapshot": 16384}
WIDTHS = {**ORIGINAL, "shared_decision": 32768, "shared_cold": 128,
          "shared_snapshot": 16384, "holdout": 256, "counter": 256}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read(path):
    def unique(pairs):
        obj = dict(pairs)
        require(len(obj) == len(pairs), "duplicate JSON key")
        return obj
    return json.loads(Path(path).read_text(), object_pairs_hook=unique)


def verdict(values):
    require(len(values) == 5 and all(math.isfinite(v) and v > 0 for v in values),
            "need five positive ratios")
    if max(values) < 1:
        return "lead"
    if min(values) >= .95 and max(values) <= 1.05:
        return "parity"
    if min(values) > 1.05:
        return "miss"
    return "inconclusive"


def ratios(t, x, e):
    return [a / min(b, c) for a, b, c in zip(t, x, e, strict=True)]


def regressed(current, baseline):
    return any(a / b > 1.05 for a, b in zip(current, baseline, strict=True))


def summarize(report, guest, run, widths):
    require(report["otp"] == "29", "OTP mismatch")
    rows = report["samples"]
    require(isinstance(rows, list) and len(rows) == 90 * len(widths), "incomplete batches")
    it = iter(rows)
    groups = defaultdict(list)
    for n in range(30):
        for case, size in widths.items():
            for j in range(3):
                expected = LANGS[(guest - 1 + run + n + j) % 3]
                name, kind, elapsed, width = next(it)
                require((name, kind) == (expected, case), "invalid batch order")
                require(type(width) is int and width == size and type(elapsed) is int
                        and 0 < elapsed < 2**63, "invalid elapsed or width")
                groups[guest, case, name].append(elapsed / width)
    return {k: (median(v), sorted(v)[28]) for k, v in groups.items()}


def history(raw):
    require(len(raw["guests"]) == 3, "missing M19 guest")
    result = {}
    for guest, report in enumerate(raw["guests"], 1):
        rows = summarize(report, guest, 0, ORIGINAL)
        expected = {lang + "_" + case: list(pair) for (_, case, lang), pair in rows.items()}
        require(expected == report["ns_per_op_median_p95"], "M19 summary mismatch")
        result.update(rows)
    return result


def sessions(raw, widths=WIDTHS):
    reports = raw["sessions"]
    require(len(reports) == 15, "incomplete campaign")
    version = reports[0]["erts"]
    require(isinstance(version, str) and version.startswith("17.")
            and all(v.isdigit() for v in version.split(".")), "invalid ERTS")
    groups = defaultdict(list)
    for i, report in enumerate(reports):
        require(report["erts"] == version, "mixed ERTS versions")
        run = i // 3
        guest = (i + run) % 3 + 1
        require(type(report["guest"]) is int and type(report["run"]) is int
                and (report["guest"], report["run"]) == (guest, run), "session order")
        for key, pair in summarize(report, guest, run, widths).items():
            groups[key].append(pair)
    return dict(groups)


def center(pairs):
    return tuple(map(median, zip(*pairs)))


def table(groups, widths, baseline=None):
    print("| Guest | Workload | Ternlo | Elixir | Erlang | Ratio [range] | Finding |")
    print("|---|---|---:|---:|---:|---:|---|")
    for case in widths:
        for guest in (1, 2, 3):
            sets = [groups[guest, case, name] for name in LANGS]
            values = ratios(*[[m for m, _ in pairs] for pairs in sets])
            label = verdict(values) if len(values) == 5 else "historical"
            if baseline and regressed(center(sets[0]), center(baseline[guest, case, "ternlo"])):
                label += " / investigate"
            cells = [f"{m:.2f}/{p:.2f}" for m, p in map(center, sets)]
            spread = f"{median(values):.4f} [{min(values):.4f}, {max(values):.4f}]"
            print(" | ".join([f"| {guest}", case, *cells, spread, label + " |"]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("campaign", nargs="?")
    parser.add_argument("--baseline")
    args = parser.parse_args()
    old = history(read(M19))
    if args.campaign:
        candidate = read(args.campaign)
        current = sessions(candidate)
        base = None
        if args.baseline:
            reference = read(args.baseline)
            base = sessions(reference)
            require(candidate["sessions"][0]["erts"] == reference["sessions"][0]["erts"],
                    "cannot compare different ERTS versions")
        table(current, WIDTHS, base)
    elif args.baseline:
        parser.error("supply a candidate campaign")
    else:
        table({k: [v] for k, v in old.items()}, ORIGINAL)
