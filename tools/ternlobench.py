"""Score one TernloBench v1 public answer from stdin. See docs/ternlobench.md."""
import argparse
import re
import sys

CASES = {
    "retry": (rb"Debit|Credit|Refund|None", b"Credit"),
    "diagnostic": (rb"E[0-9]{4}", b"E3001"),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("task", help="retry or diagnostic")
    task = parser.parse_args().task
    if task not in CASES:
        print("unknown task")
        return 3
    syntax, expected = CASES[task]
    answer = sys.stdin.buffer.read(65).removesuffix(b"\n")
    if not re.fullmatch(syntax, answer):
        print("invalid")
        return 2
    if answer != expected:
        print("wrong")
        return 1
    print("pass")
    return 0


if __name__ == "__main__":
    sys.exit(main())
