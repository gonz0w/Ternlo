"""Exercise the actual shell launcher from a separate caller and clean compiler."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Launcher(unittest.TestCase):
    def test_preview_utf8_stdin(self):
        launcher = ROOT / "bin/ternlo"
        with tempfile.TemporaryDirectory() as scratch:
            file = Path(scratch) / "sample.ternlo"
            original = "module demo\npub pure fn value() -> Int { 1 }\n"
            file.write_text(original)
            query = subprocess.check_output(
                [launcher, "query", file, "demo.value"], timeout=90)
            point = {"line": 0, "character": 0}
            edit = {"path": file.name, "range": {"start": point, "end": point},
                    "text": "// 😀\n"}
            request = {"schema": 1, "snapshot": json.loads(query)["snapshot"], "edits": [edit]}
            for data, status in [(json.dumps(request, ensure_ascii=False).encode(), 0),
                                 (b"{", 2), (b" " * 1_048_577, 2)]:
                result = subprocess.run([launcher, "preview", file], input=data,
                                        capture_output=True, timeout=90)
                self.assertEqual(result.returncode, status, result.stdout)
                self.assertEqual(json.loads(result.stdout)["schema"], 1)
                self.assertEqual(file.read_text(), original)

    def test_single_mix_with_current_compiler_and_checked_outputs(self):
        with tempfile.TemporaryDirectory() as scratch:
            caller = Path(scratch) / "caller directory"
            caller.mkdir()
            project = Path(scratch) / "compiler"
            for name in ("lib", "src", "priv"):
                shutil.copytree(ROOT / name, project / name)
            shutil.copy(ROOT / "mix.exs", project)
            (project / "bin").mkdir()
            launcher = project / "bin/ternlo"
            shutil.copy(ROOT / "bin/ternlo", launcher)
            log = caller / "starts"
            shim = caller / "mix"
            shim.write_text('#!/bin/sh\necho start >> "$LOG"\nexec "$REAL_MIX" "$@"\n')
            shim.chmod(0o700)
            env = dict(os.environ, LOG=str(log), REAL_MIX=shutil.which("mix"),
                       PATH=str(caller) + os.pathsep + os.environ["PATH"])
            for name in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
                env.pop(name, None)

            def build(out, success=True):
                log.write_text("")
                result = subprocess.run(
                    [launcher, "build", "--out", out, "--cache", "cache", "a file.ternlo"],
                    cwd=caller, env=env, capture_output=True, text=True, timeout=90)
                self.assertEqual(result.returncode == 0, success, result.stderr)
                self.assertEqual(log.read_text().splitlines(), ["start"])
                if not success:
                    self.assertFalse((caller / out).exists())
                return result

            source = caller / "a file.ternlo"
            code = "module demo\npub pure fn value() -> Int { 1 }\n"
            source.write_text(code)
            first = build("cold")
            self.assertIn("Compiling", first.stderr)
            self.assertNotIn("Compiling", first.stdout)
            self.assertIn("1 cache hits", build("repeat").stdout)
            original = (caller / "cold/demo.beam").read_bytes()
            self.assertEqual(original, (caller / "repeat/demo.beam").read_bytes())
            source.write_text(code.replace("1", "42"))
            build("edit")
            self.assertNotEqual(original, (caller / "edit/demo.beam").read_bytes())
            source.write_text(code.replace("Int", "Bool"))
            self.assertIn("E1001", build("invalid", False).stderr)
            source.write_text(code)
            warning = project / "lib/launcher_warning.ex"
            warning.write_text("defmodule LauncherWarning do\n  def f(unused), do: 1\nend\n")
            self.assertIn("unused", build("stale", False).stderr)


if __name__ == "__main__":
    unittest.main()
