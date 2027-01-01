"""Verify the prepared build entry against the ordinary checkout CLI."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class FastBuild(unittest.TestCase):
    def test_standalone_build(self):
        with tempfile.TemporaryDirectory() as scratch:
            tmp = Path(scratch)
            project = tmp / "compiler"
            for name in ("bin", "lib", "src", "priv"):
                shutil.copytree(ROOT / name, project / name)
            shutil.copy(ROOT / "mix.exs", project)
            caller = tmp / "caller with spaces"
            caller.mkdir()
            fast = project / "bin/ternlo-fast"
            self.assertTrue(fast.is_file(), "missing prepared build launcher")
            tool = project / "lib/ternlo/tool.ex"
            entry = "  def main([cwd | args]) do"
            self.assertIn(entry, tool.read_text())
            tool.write_text(tool.read_text().replace(entry, entry + """
    if System.get_env("NO_MIX_TEST") && List.keymember?(Application.started_applications(), :mix, 0) do
      raise "Mix started"
    end"""))
            marker = caller / "invoked"
            trap = caller / "mix"
            trap.write_text('#!/bin/sh\ntouch "$MARKER"\nexit 77\n')
            trap.chmod(0o700)
            env = os.environ.copy()
            for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
                env.pop(key, None)

            def invoke(*args, ok=True, ordinary=False):
                launch = project / "bin/ternlo" if ordinary else fast
                settings = env.copy()
                if not ordinary and args[0] != "prepare":
                    settings.update(NO_MIX_TEST="1", PATH=str(caller)+os.pathsep+env["PATH"], MARKER=str(marker))
                p = subprocess.run([launch, *args], cwd=caller, env=settings, capture_output=True,
                                   timeout=60)
                self.assertFalse(marker.exists())
                self.assertEqual(p.returncode == 0, ok, (args, p.stderr))
                return p

            def files(name):
                return {p.name: p.read_bytes() for p in (caller / name).iterdir()}

            src = caller / "a file.ternlo"
            good = "module demo\npub pure fn value() -> Int { 1 }\n"
            src.write_text(good)
            args = ["build", "--out", "out", src.name]
            self.assertIn(b"prepare", invoke(*args, ok=False).stderr)
            invoke("prepare")
            invoke("build", "--out", "normal", src.name, ordinary=True)
            invoke(*args, "--cache", "cache")
            self.assertEqual(files("out"), files("normal"))
            self.assertIn(b"1 cache hits", invoke(*args, "--cache", "cache").stdout)
            src.write_text(good.replace("1", "2"))
            invoke(*args, "--cache", "cache")
            self.assertNotEqual(files("out"), files("normal"))
            src.write_text(good.replace("Int", "Bool"))
            rejected = invoke(*args, ok=False)
            self.assertIn(b"E1001", rejected.stderr)
            self.assertEqual(rejected.stderr, invoke(*args, ordinary=True, ok=False).stderr)
            src.write_text(good)
            invoke("run", src.name, ok=False)
            shutil.copytree(ROOT.parent / "examples/packages", caller / "pkg")
            invoke("build", "--out", "package", "pkg")
            invoke("build", "--out", "reference", "pkg", ordinary=True)
            self.assertEqual(files("package"), files("reference"))
            (caller / "pkg/project.lock").write_text("invalid")
            self.assertIn(b"K6001", invoke("build", "--out", "bad", "pkg", ok=False).stderr)
            self.assertFalse((caller / "bad").exists())

            for file in [project / "lib/ternlo.ex", project / "priv/compile.escript",
                         next((project / "_build/fast").rglob("Elixir.Ternlo.beam"))]:
                original = file.read_bytes()
                old = file.stat().st_mtime_ns
                file.write_bytes(original[:-1] + b"!")
                os.utime(file, ns=(old, old))
                self.assertIn(b"prepare", invoke(*args, ok=False).stderr)
                file.write_bytes(original)
            lock = project / "mix.lock"
            lock.write_text("%{}")
            self.assertIn(b"prepare", invoke(*args, ok=False).stderr)
            lock.unlink()
            extra = project / "lib/warning.ex"
            extra.write_text("defmodule Warning do\n def f(unused), do: 1\nend\n")
            self.assertIn(b"prepare", invoke(*args, ok=False).stderr)
            self.assertIn(b"unused", invoke("prepare", ok=False).stderr)


if __name__ == "__main__":
    unittest.main()
