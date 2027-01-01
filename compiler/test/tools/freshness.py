"""Live session changes must be rejected before any new output is written."""
from contextlib import contextmanager
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


@contextmanager
def mutate(path, kind):
    if kind == "directory":
        path.mkdir()
        try:
            yield
        finally:
            path.rmdir()
    elif kind == "add":
        path.write_bytes(b"")
        try:
            yield
        finally:
            path.unlink()
    elif kind == "backdate":
        data = path.read_bytes()
        old = path.stat().st_mtime_ns
        path.write_bytes(data[:-1]+bytes([data[-1] ^ 1]))
        os.utime(path, ns=(old, old))
        try:
            yield
        finally:
            path.write_bytes(data)
    else:
        saved = path.with_name(path.name+".saved")
        path.rename(saved)
        try:
            if kind == "link":
                path.symlink_to(saved)
            elif kind == "retarget":
                path.symlink_to(path.parent)
            yield
        finally:
            if path.is_symlink():
                path.unlink()
            saved.rename(path)


class Freshness(unittest.TestCase):
    def test_recheck(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            for folder in ("bin", "lib", "src", "priv"):
                shutil.copytree(ROOT / folder, root / folder)
            shutil.copy(ROOT / "mix.exs", root)
            fast = root / "bin/ternlo-fast"
            source = root / "sample.ternlo"
            source.write_text("module sample\npub pure fn value() -> Int { 1 }\n")
            env = os.environ.copy()
            for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
                env.pop(key, None)
            subprocess.run([fast, "prepare"], cwd=root, env=env, capture_output=True,
                           timeout=60, check=True)
            build = root / "_build/fast"
            app = build / "lib/ternlo"
            cases = [
                (build / "ready", "link"),
                (root / "lib/newdir", "directory"),
                (root / "mix.lock", "add"),
                (root / "lib/ternlo.ex", "backdate"),
                (app / "ebin/Elixir.Ternlo.beam", "backdate"),
                (app / "ebin/extra.beam", "add"),
                (root / "priv/compile.escript", "remove"),
                (app / "priv", "retarget"),
                (root / "mix.exs", "link"),
                (root / "lib", "link"),
                (build / "ready", "backdate"),
            ]
            for i, (path, kind) in enumerate(cases):
                mode = "session" if i % 2 == 0 else "worker-session"
                out = root / f"out-{i}"
                with self.subTest(path=path.name, kind=kind), subprocess.Popen(
                        [fast, mode, "--out", out, source], cwd=root, env=env,
                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
                    try:
                        self.assertTrue(select.select([p.stdout], [], [], 30)[0])
                        self.assertEqual(p.stdout.readline(), b"ready\n")
                        with mutate(path, kind):
                            result, log = p.communicate(b"build\nquit\n", timeout=30)
                            self.assertEqual(p.returncode, 1)
                            self.assertIn(b"prepare", log)
                            self.assertEqual(result, b"")
                            self.assertFalse(out.exists())
                    finally:
                        if p.poll() is None:
                            p.kill()


if __name__ == "__main__":
    unittest.main()
