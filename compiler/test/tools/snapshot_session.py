"""Check compiler pinning and current application inputs in a private checkout."""
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import unittest

from freshness import ROOT, mutate
from worker_session import children


class Snapshot(unittest.TestCase):
    def test_snapshot(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            tool = root / "compiler"
            for name in ("lib", "src", "priv", "bin"):
                shutil.copytree(ROOT / name, tool / name)
            shutil.copy(ROOT / "mix.exs", tool)
            fast = tool / "bin/ternlo-fast"
            src = root / "sample.ternlo"
            text = ("module sample\nimport std.decimal\n"
                    "pub pure fn value() -> Int { decimal.scale(1.00d) }\n")
            src.write_text(text)
            out = root / "out"
            args = ["--out", out, src]
            env = os.environ.copy()
            for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
                env.pop(key, None)

            def run(*argv):
                return subprocess.run([fast, *argv], cwd=root, env=env, input=b"quit\n",
                                      capture_output=True, timeout=60)

            def files():
                return {p.name: p.read_bytes() for p in out.iterdir()}

            run("prepare").check_returncode()
            run("build", *args).check_returncode()
            expected = files()
            self.assertIn("ternlo_decimal.beam", expected)
            shutil.rmtree(out)
            build = tool / "_build/fast"
            app = build / "lib/ternlo"
            mode = "snapshot-session"
            for path, kind in [(tool / "mix.exs", "backdate"), (app / "priv", "retarget"),
                               (app / "ebin/ternlo_decimal.beam", "backdate"),
                               (build / "ready", "link")]:
                with self.subTest(path=path.name), mutate(path, kind):
                    result = run(mode, *args)
                    self.assertEqual(result.returncode, 1)
                    self.assertEqual(result.stdout, b"")
                    self.assertIn(b"Missing or stale compiler", result.stderr)
                    self.assertFalse(out.exists())

            with subprocess.Popen([fast, mode, *args], cwd=root, env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE) as p:
                def reply(want):
                    if want != b"ready\n":
                        p.stdin.write(b"build\n")
                        p.stdin.flush()
                    self.assertTrue(select.select([p.stdout], [], [], 30)[0])
                    self.assertEqual(p.stdout.readline(), want)

                try:
                    reply(b"ready\n")
                    pid, = children(p.pid)
                    with mutate(build, "remove"), mutate(tool / "priv", "remove"):
                        reply(b"ok\n")
                        self.assertEqual(files(), expected)
                        src.write_text(text.replace("1.00d", "2.0d"))
                        reply(b"ok\n")
                        self.assertNotEqual(files()["sample.beam"], expected["sample.beam"])
                        self.assertEqual(children(p.pid), [pid])
                        last = files()
                        src.write_text(text.replace("Int", "Bool"))
                        reply(b"error\n")
                        self.assertEqual(p.wait(30), 1)
                        self.assertEqual(files(), last)
                        with self.assertRaises(ProcessLookupError):
                            os.kill(pid, 0)
                finally:
                    if p.poll() is None:
                        p.kill()


if __name__ == "__main__":
    unittest.main()
