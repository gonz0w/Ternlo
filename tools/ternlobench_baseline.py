"""Replay TernloBench v1 public fixtures. No model or candidate code runs."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

SCORER = Path(__file__).with_name("ternlobench.py")
SCORER_SHA256 = "96e653841bc0e39499cca5c5cf31a41b00bf0b1ccdbf8100ae8081727abf829b"
DEADLINE_MS = 60_000

# Plain text of the two public prompts, with a frozen optional reference excerpt.
TASKS = {
    "retry": (
        "A valid request moves seven units from depot 1 to depot 2. Only its debit "
        "committed before a crash. For the same key and identical request, return "
        "one of Debit, Credit, Refund or None.",
        "If the journal records only the debit, resume the credit with the same key.",
        "Credit", "Debit",
    ),
    "diagnostic": (
        "In the checker fixture, save() returns Unit ! Problem. A function calls it "
        "as a statement and returns unit without handling the Result. Return the diagnostic code.",
        "E3001 — A Result remains unhandled. Match Ok and Err or propagate the error "
        "with ? in a compatible fallible function.",
        "E3001", "E1001",
    ),
}


def score(task, answer, elapsed_ms):
    if answer is None:
        return "missing", None
    if elapsed_ms >= DEADLINE_MS:
        return "timeout", 0
    result = subprocess.run(
        [sys.executable, "-I", "-B", SCORER, task],
        input=answer.encode("ascii"), capture_output=True, timeout=5,
    )
    outcomes = {
        (0, b"pass\n"): ("pass", 1),
        (1, b"wrong\n"): ("wrong", 0),
        (2, b"invalid\n"): ("invalid", 0),
    }
    pair = result.returncode, result.stdout
    if pair not in outcomes or result.stderr:
        raise RuntimeError("Unexpected scorer response. Check the pinned evaluator.")
    return outcomes[pair]


def replay():
    if hashlib.sha256(SCORER.read_bytes()).hexdigest() != SCORER_SHA256:
        raise RuntimeError("Scorer changed. Use the frozen TernloBench v1 checkout.")
    rows = []
    for task, (prompt, excerpt, good, bad) in TASKS.items():
        arms = ("prompt", "docs") if task == "retry" else ("docs", "prompt")
        for arm in arms:
            text = prompt if arm == "prompt" else prompt + "\n\n" + excerpt
            rows.append({
                "task": task,
                "arm": arm,
                "input_sha256": hashlib.sha256(text.encode()).hexdigest(),
                "outcomes": {
                    "good": score(task, good, 1000),
                    "bad": score(task, bad, 1000),
                    "late": score(task, good, 60001),
                    "absent": score(task, None, None),
                },
            })
    return rows


if __name__ == "__main__":
    print(json.dumps(replay(), indent=2, sort_keys=True))
