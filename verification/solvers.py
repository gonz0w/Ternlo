"""Optional, untrusted finite checks. No solver is invoked by the release gate."""
import argparse
import re
import subprocess
import time

# Each query asks for a violation. The relaxed guard admits one witness.
CASES = {
    # 0 = Empty, 1 = Full(false), 2 = Full(true).
    "coverage": (2, "(and (<= 0 w) (<= w 2))",
                 "(not (or (= w 0) (= w 1) {guard}))", "(= w 2)"),
    # Outstanding jobs before evaluating a second, fallible operand.
    "pending": (1, "(and (<= 0 w) (<= w 1))",
                "(and {guard} (> (+ w 1) 1))", "(= w 0)"),
    # One row after checkpoint 3. The trusted head is 5.
    "replay": (5, "(and (> w 3) (<= w 5))",
               "(and {guard} (= w 5) (not (= (- w 3) 1)))", "(= w (+ 3 1))"),
}


def encode(name, relaxed):
    _, domain, violation, guard = CASES[name]
    if relaxed:
        guard = "false" if name == "coverage" else "true"
    query = violation.format(guard=guard)
    return (f"(set-logic QF_LIA)\n(set-option :produce-models true)\n"
            f"(declare-const w Int)\n(assert {domain})\n(assert {query})\n"
            "(check-sat)\n" + ("(get-value (w))\n" if relaxed else ""))


def classify(output, name, relaxed):
    if not relaxed and output.strip() == "unsat":
        return "unsat"
    match = re.fullmatch(r"sat\s+\(\(w\s+(\d+)\)\)", output.strip())
    if relaxed and match and int(match[1]) == CASES[name][0]:
        return f"sat w={match[1]}"
    raise ValueError(f"unresolved {name} relaxed={relaxed}: {output!r}")


def run(command, query):
    response = subprocess.run(command, input=query, text=True, timeout=5, check=True,
                              capture_output=True)
    if response.stderr:
        raise ValueError(f"unresolved solver diagnostic: {response.stderr}")
    return response.stdout


def check_version(actual, expected):
    if actual != expected and not actual.startswith(expected + " "):
        raise ValueError(f"unexpected version {actual}")


def trial(exe, version, flags):
    actual = run([exe, "--version"], "").splitlines()[0]
    check_version(actual, version)
    print(actual, flush=True)
    start = time.monotonic()
    for name in CASES:
        for relaxed in (False, True):
            result = run([exe, *flags], encode(name, relaxed))
            print(name, "relaxed" if relaxed else "strict",
                  classify(result, name, relaxed), flush=True)
    print(f"six processes in {time.monotonic() - start:.3f}s")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("z3")
    parser.add_argument("cvc5")
    args = parser.parse_args()
    trial(args.z3, "Z3 version 5.5.0", ["-in", "-smt2"])
    trial(args.cvc5, "cvc5 1.5.0", ["--lang=smt2"])


if __name__ == "__main__":
    main()
