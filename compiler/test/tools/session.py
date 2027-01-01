"""Exercise the actual prepared session and isolated worker."""
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Session(unittest.TestCase):
    def test_session(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            tool = root / "compiler"
            for name in ("lib", "priv", "src", "bin"):
                shutil.copytree(ROOT / name, tool / name)
            shutil.copy(ROOT / "mix.exs", tool)
            fast = tool / "bin/ternlo-fast"
            src = root / "with space.ternlo"
            good = "module demo\npub pure fn value() -> Int { 1 }\n"
            src.write_text(good)
            args = ["--out", "my out", src.name]
            cmd = [fast, "session", *args]
            env = os.environ.copy()
            for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
                env.pop(key, None)

            def run(argv, data=b""):
                return subprocess.run(argv, cwd=root, input=data, capture_output=True,
                                      env=env, timeout=60)

            def files():
                return {p.name: p.read_bytes() for p in (root / "my out").iterdir()}

            self.assertEqual(run([fast, "prepare"]).returncode, 0)
            self.assertEqual(run([fast, "build", *args]).returncode, 0)
            expected = files()
            shutil.rmtree(root / "my out")
            with tempfile.TemporaryFile() as log, subprocess.Popen(
                    cmd, cwd=root, env=env, stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE, stderr=log) as proc:
                def exchange(reply, request=b"build\n"):
                    if request:
                        proc.stdin.write(request)
                        proc.stdin.flush()
                    self.assertTrue(select.select([proc.stdout], [], [], 45)[0])
                    self.assertEqual(proc.stdout.readline(), reply + b"\n")

                try:
                    exchange(b"ready", None)
                    exchange(b"ok")
                    self.assertEqual(files(), expected)
                    src.write_text(good.replace("Int", "Bool"))
                    exchange(b"error")
                    self.assertEqual(files(), expected)
                    src.write_text(good.replace("1", "2"))
                    exchange(b"ok")
                    self.assertNotEqual(files(), expected)
                    (tool / "mix.exs").write_text("# changed\n")
                    proc.stdin.write(b"build\n")
                    proc.stdin.flush()
                    self.assertEqual(proc.wait(45), 1)
                    log.seek(0)
                    diagnostics = log.read()
                    self.assertIn(b"E1001", diagnostics)
                    self.assertIn(b"prepare", diagnostics)
                finally:
                    if proc.poll() is None:
                        proc.kill()
            shutil.copy(ROOT / "mix.exs", tool)
            for data in (b"", b"quit\n"):
                p = run(cmd, data)
                self.assertEqual((p.returncode, p.stdout), (0, b"ready\n"))
            for data in (b"run\n", b"build", b"a"*500):
                self.assertNotEqual(run(cmd, data).returncode, 0)
            src.write_text("module demo\n")
            src.unlink()
            p = run(cmd, b"build\n"*101)
            self.assertEqual(p.stdout, b"ready\n"+b"error\n"*100)
            self.assertEqual(p.returncode, 0)


if __name__ == "__main__":
    unittest.main()
