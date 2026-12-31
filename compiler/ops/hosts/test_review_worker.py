"""Synthetic POSIX controls for the offline review launcher. No package code."""
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch


class Containment(unittest.TestCase):
    def setUp(self):
        import review_worker
        self.worker = review_worker
        parent = tempfile.TemporaryDirectory()
        self.addCleanup(parent.cleanup)
        self.parent = Path(parent.name).resolve()

    def launch(self, source, seconds=5):
        with tempfile.TemporaryDirectory(dir=self.parent) as base:
            result = self.worker.run([sys.executable, "-I", "-c", source],
                                     Path(base), seconds=seconds)
            self.assertEqual(list(Path(base).iterdir()), [])
            return result

    def test_private_scratch_and_clean_environment(self):
        with patch.dict(os.environ, {"ERL_FLAGS": "fixture", "TERNLO_APPROVED_LOCK": "fixture"}):
            result = self.launch("""
import os, pathlib, tempfile
p = pathlib.Path.cwd()
assert p == pathlib.Path(tempfile.gettempdir()).resolve()
assert p.stat().st_mode & 0o777 == 0o700
assert os.getpid() == os.getpgrp()
assert 'ERL_FLAGS' not in os.environ and 'TERNLO_APPROVED_LOCK' not in os.environ
(p / 'forms').write_bytes(b'fixture')
print('candidate')
""")
        self.assertEqual(result, ("ok", b"candidate\n"))

    def test_failure_discards_partial_output_and_diagnostics(self):
        self.assertEqual(self.launch("""
import sys
open('artifact', 'wb').write(b'partial')
print('partial candidate')
print('private diagnostic', file=sys.stderr)
sys.exit(2)
"""), ("error", "exit"))

    def test_exact_output_limit_and_one_byte_over(self):
        for size in (65536, 65537):
            with self.subTest(size=size):
                result = self.launch(f"import sys; sys.stdout.buffer.write(b'x' * {size})")
                expected = ("ok", b"x" * size) if size == 65536 else ("error", "output")
                self.assertEqual(result, expected)

    def test_diagnostics_cannot_flood_the_launcher(self):
        self.assertEqual(self.launch("import sys; sys.stderr.write('x' * 65537)"),
                         ("error", "output"))

    def test_unexpected_stderr_invalidates_success(self):
        self.assertEqual(self.launch("import sys; print('diagnostic', file=sys.stderr)"),
                         ("error", "diagnostic"))

    def test_missing_executable(self):
        result = self.worker.run([str(self.parent / "missing")], self.parent, seconds=5)
        self.assertEqual(result, ("error", "launch"))
        self.assertEqual(list(self.parent.iterdir()), [])

    def test_scratch_file_ceiling_is_inherited(self):
        self.assertEqual(self.launch("""
import resource, subprocess, sys
assert resource.getrlimit(resource.RLIMIT_FSIZE) == (16777216, 16777216)
subprocess.check_call([sys.executable, "-I", "-c",
    "import resource; assert resource.getrlimit(resource.RLIMIT_FSIZE)[1] == 16777216"])
print('bounded')
"""), ("ok", b"bounded\n"))

    def test_closed_pipes_do_not_disable_deadline(self):
        self.assertEqual(self.launch("import os,time; os.close(1); os.close(2); time.sleep(6)", 1),
                         ("error", "timeout"))

    def test_timeout_stops_descendant_and_removes_scratch(self):
        marker = self.parent / 'started'
        source = f"""
import subprocess, sys, time
subprocess.Popen([sys.executable, '-I', '-c', '''
import os, pathlib, time
pathlib.Path("artifact").write_bytes(b"partial")
pathlib.Path({str(marker)!r}).write_text(str(os.getpid()))
time.sleep(8)
'''])
time.sleep(8)
"""
        start = time.monotonic()
        self.assertEqual(self.launch(source, 2), ("error", "timeout"))
        self.assertLess(time.monotonic() - start, 5)
        pid = int(marker.read_text())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)

    def test_driver_success_with_unjoined_child_is_rejected(self):
        result = self.launch("""
import subprocess, sys
subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(6)"],
                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print("candidate")
""")
        self.assertEqual(result, ("error", "descendant"))

    def test_empty_result_cannot_be_a_candidate(self):
        self.assertEqual(self.launch("pass"), ("error", "empty"))

    def test_expired_budget_never_starts_driver(self):
        marker = self.parent / "started"
        with patch.object(self.worker.subprocess, "Popen", side_effect=AssertionError("launched")):
            result = self.launch(f"open({str(marker)!r}, 'w').close()", 0)
        self.assertEqual(result, ("error", "timeout"))
        self.assertFalse(marker.exists())

    def test_cleanup_failure_suppresses_candidate(self):
        cleanup = tempfile.TemporaryDirectory.cleanup

        def failed_receipt(directory):
            cleanup(directory)
            raise OSError("synthetic cleanup failure")

        with patch.object(tempfile.TemporaryDirectory, "cleanup", failed_receipt):
            result = self.worker.run([sys.executable, "-I", "-c", "print('candidate')"],
                                self.parent, seconds=5)
        self.assertEqual(result, ("error", "cleanup"))


if __name__ == "__main__":
    unittest.main()
