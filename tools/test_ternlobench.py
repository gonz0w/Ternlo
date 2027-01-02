"""Exercise the public scorer as a separate process with data-only submissions."""
import subprocess
import sys
import unittest
from pathlib import Path


class Scoring(unittest.TestCase):
    def check(self, case, answer, code, status):
        result = subprocess.run(
            [sys.executable, "-I", "-B", Path(__file__).with_name("ternlobench.py"), case],
            input=answer, capture_output=True, timeout=5,
        )
        self.assertEqual((result.returncode, result.stdout), (code, status + b"\n"), result.stderr)

    def test_retry(self):
        self.check("retry", b"Credit\n", 0, b"pass")
        self.check("retry", b"Debit\n", 1, b"wrong")
        self.check("retry", b"None", 1, b"wrong")

    def test_diagnostic(self):
        self.check("diagnostic", b"E3001", 0, b"pass")
        self.check("diagnostic", b"E1001\n", 1, b"wrong")

    def test_refuse_edits_and_malformed_answers(self):
        for data in [b"", b"Credit\nDebit", b"Credit\n--- a/tools/ternlobench.py\n",
                     b"Credit ", b"\xff", b"x" * 65, b"E3001"]:
            self.check("retry", data, 2, b"invalid")
        self.check("diagnostic", b"E12345", 2, b"invalid")

    def test_unknown_task_is_a_setup_error(self):
        self.check("missing", b"Credit", 3, b"unknown task")


if __name__ == "__main__":
    unittest.main()
