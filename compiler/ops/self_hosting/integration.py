"""#109. Compare the opt-in lexer to the frozen #104 measurements."""
import argparse
import json
from pathlib import Path
import re
from statistics import median
import subprocess
import tempfile

import bootstrap as b

DATA = b.DATA.with_name("integration.json")


def report(data):
    base = json.loads(b.DATA.read_bytes())
    b.report(base)
    rev = data["revision"]
    b.require(re.fullmatch("[a-f0-9]{40}", rev) and rev != b.REVISION and
              data["lexer"] == "ternlo", "invalid candidate")
    b.require(data["tools"] == base["tools"] and data["artifacts"] == base["artifacts"],
              "baseline drift")
    details = b.report(data, rev)
    lines = ["| Median | #104 | #109 | Ratio |", "|---|---:|---:|---:|"]
    for mode, col, unit, divisor in [
            *((m, 2, "ms", 1e6) for m in b.MODES),
            ("lex", 4, "ms per pass", 1e6*b.BATCH),
            *((m, 3, "MiB", 2**20) for m in b.MODES)]:
        a, c = (median(row[col] for row in d["rows"] if row[1] == mode)/divisor
                for d in [base, data])
        lines.append(f"| {mode} ({unit}) | {a:.3f} | {c:.3f} | {c/a:.3f}× |")
    return "\n".join(lines) + "\n\n" + details


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--measure", type=Path)
    modes.add_argument("--report", action="store_true")
    args = parser.parse_args()
    if args.report:
        print(report(json.loads(DATA.read_bytes())), end="")
    else:
        rev = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=b.ROOT, text=True).strip()
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory).resolve()
            if args.measure:
                with args.measure.open("x") as fp:
                    data = b.campaign(tmp, True, candidate=rev)
                    report(data)
                    json.dump(data, fp, sort_keys=True, indent=2)
                    fp.write("\n")
            else:
                b.campaign(tmp, False, candidate=rev)
                print("Integration smoke passed")
