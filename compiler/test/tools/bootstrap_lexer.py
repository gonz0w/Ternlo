"""Clean checkout, warm cache, and explicit recovery without generated code."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Bootstrap(unittest.TestCase):
    def test_build_and_recovery(self):
        with tempfile.TemporaryDirectory() as scratch:
            tmp = Path(scratch).resolve()
            project = tmp / "compiler"
            for name in ("bin", "lib", "src", "priv", "ops/self_hosting"):
                shutil.copytree(ROOT / name, project / name)
            shutil.copy(ROOT / "mix.exs", project)
            src = tmp / "input.ternlo"
            src.write_text('module probe\npub pure fn value() -> String { "é {1 + 2}" }\n')
            env = {k: v for k, v in os.environ.items() if not k.startswith("MIX_")}
            env["ERL_FLAGS"] = "+S 2:2"

            def build(name, *options, ok=True):
                out = tmp / name
                p = subprocess.run([project / "bin/ternlo", "build", *options, "--out", out, src],
                                   cwd=tmp, env=env, capture_output=True, timeout=60, text=True)
                self.assertEqual(p.returncode == 0, ok, p.stderr)
                if not ok:
                    self.assertFalse(out.exists())
                    return p.stderr
                return {f.name: f.read_bytes() for f in out.iterdir()}, p.stdout

            selected = ("--lexer", "ternlo")
            flags = (*selected, "--cache", tmp / "cache")
            clean, log = build("clean", *flags)
            self.assertEqual(set(clean), {"probe.beam", "probe.ternlo.json"})
            self.assertIn("1 misses", log)
            warm, log = build("warm", *flags)
            self.assertEqual(clean, warm)
            self.assertIn("1 cache hits", log)
            self.assertEqual(clean, build("default")[0])
            build("unknown", "--lexer", "unknown", ok=False)
            build("duplicate", *selected, "--lexer", "elixir", ok=False)
            src.write_text('module probe\npub pure fn value() -> String { "é {$}" }\n')
            error = build("bad", *selected, ok=False)
            self.assertIn("P0003", error)
            self.assertEqual(error, build("reference", "--lexer", "elixir", ok=False))
            scanner = project / "ops/self_hosting/scanner.ternlo"
            scanner.write_text(scanner.read_text() + "\n// drift\n")
            self.assertIn("B1003", build("drift", *flags, ok=False))
            scanner.unlink()
            self.assertIn("B1003", build("missing", *flags, ok=False))
            src.write_text('module probe\npub pure fn value() -> String { "é {1 + 2}" }\n')
            env["MIX_BUILD_PATH"] = str(project / "_build/recovery")
            self.assertEqual(clean, build("recovery", "--lexer", "elixir")[0])


if __name__ == "__main__":
    unittest.main()
