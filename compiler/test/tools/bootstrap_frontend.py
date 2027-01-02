"""Prove full frontend selection and source-only recovery in a disposable checkout."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Frontend(unittest.TestCase):
    def test_clients_and_recovery(self):
        with tempfile.TemporaryDirectory() as scratch:
            tmp = Path(scratch).resolve()
            project = tmp / "compiler"
            for name in ("bin", "lib", "src", "priv", "ops/self_hosting"):
                shutil.copytree(ROOT / name, project / name)
            shutil.copy(ROOT / "mix.exs", project)
            env = {k: v for k, v in os.environ.items() if not k.startswith("MIX_")}
            env["ERL_FLAGS"] = "+S 2:2"
            src = tmp / "probe.ternlo"
            original = (ROOT.parent / "verification/probe.ternlo").read_bytes()
            src.write_bytes(original)
            selected = ("--frontend", "ternlo")
            reference = ("--frontend", "elixir")

            def run(command, *args, ok=True):
                p = subprocess.run([project / "bin/ternlo", command, *args, src],
                                   cwd=tmp, env=env, capture_output=True, timeout=90)
                self.assertEqual(p.returncode == 0, ok, p.stderr)
                return p

            def build(name, *args, ok=True):
                out = tmp / name
                p = run("build", *args, "--out", out, ok=ok)
                if not ok:
                    self.assertFalse(out.exists())
                    return p.stderr
                files = {f.name: f.read_bytes() for f in out.iterdir()}
                self.assertEqual(set(files), {"probe.beam", "probe.ternlo.json"})
                return files, p.stdout

            flags = (*selected, "--cache", tmp / "cache")
            clean, stats = build("clean", *flags)
            self.assertIn(b"1 misses", stats)
            warm, stats = build("warm", *flags)
            self.assertIn(b"1 cache hits", stats)
            self.assertEqual(clean, warm)
            self.assertEqual(clean, build("default")[0])
            build("unknown", "--frontend", "other", ok=False)
            build("mixed", *selected, "--lexer", "ternlo", ok=False)
            build("duplicate", *selected, *reference, ok=False)
            for command, extra in (("check", ("--json",)), ("parse", ("--ast",)),
                                   ("format", ("--check",))):
                self.assertEqual(run(command, *selected, *extra).stdout,
                                 run(command, *reference, *extra).stdout)

            invalid = 'module probe\nfn f() { "🌿 {1 + }" }\n'
            src.write_text(invalid)
            for command in ("parse", "format", "build", "check"):
                error = run(command, *selected, ok=False).stderr
                self.assertIn(b"P1003", error)
                self.assertEqual(error, run(command, *reference, ok=False).stderr)
            report = run("check", *selected, "--json", ok=False).stdout
            self.assertEqual(report, run("check", *reference, "--json", ok=False).stdout)
            self.assertEqual(json.loads(report)["diagnostics"][0]["code"], "P1003")
            self.assertEqual(src.read_text(), invalid)

            src.write_bytes(original)
            sources = project / "ops/self_hosting"
            parser = sources / "frontend/declarations.ternlo"
            parser.write_bytes(parser.read_bytes() + b"\n// drift\n")
            self.assertIn(b"B1004", build("drift", *flags, ok=False))
            for command in ("check", "parse", "format"):
                self.assertIn(b"B1004", run(command, *selected, ok=False).stderr)
            failed = run("check", *selected, "--json", ok=False)
            self.assertEqual(failed.returncode, 2)
            self.assertIn(b"B1004", failed.stderr)
            failure = json.loads(failed.stdout)
            self.assertFalse(failure["complete"])
            self.assertEqual(failure["diagnostics"][0]["code"], "input_unavailable")
            sources.rename(tmp / "offline")
            self.assertIn(b"B1004", build("missing", *flags, ok=False))
            env["MIX_BUILD_PATH"] = str(project / "_build/recovery")
            self.assertEqual(clean, build("recovery", *reference)[0])
            self.assertEqual(clean, build("recovered_default")[0])


if __name__ == "__main__":
    unittest.main()
