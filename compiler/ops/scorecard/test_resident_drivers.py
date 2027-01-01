"""Disposable reference compilers must re-read disk and fail on bad source."""
from pathlib import Path
import subprocess
import tempfile
import unittest

import resident as r


class Drivers(unittest.TestCase):
    def test_rejection(self):
        for lang, suffix in (("elixir", ".ex"), ("erlang", ".erl")):
            with self.subTest(lang=lang), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                src = root / ("sensor"+suffix)
                src.write_text("invalid !!!")
                cmd = r.command(lang, root, src, root)
                result = subprocess.run(cmd, input=b"build\nquit\n", capture_output=True,
                                        cwd=root, timeout=45)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, b"ready\n")
                self.assertFalse(list(root.glob("*.beam")))

    def test_recompile(self):
        for lang, suffix in (("elixir", ".ex"), ("erlang", ".erl")):
            with self.subTest(lang=lang), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                source = root / ("sensor" + suffix)
                source.write_bytes((r.c.HERE / source.name).read_bytes())
                with subprocess.Popen(r.command(lang, root, source, root), cwd=root,
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                      bufsize=0) as p:
                    try:
                        r.expect(p, b"ready\n", None)
                        outputs = []
                        for n in range(2):
                            p.stdin.write(b"build\n")
                            r.expect(p, b"ok\n", None)
                            beam, = root.glob("*.beam")
                            outputs.append(beam.read_bytes())
                            source.write_text(source.read_text().replace("300", "301"))
                        self.assertNotEqual(*outputs)
                        p.stdin.write(b"quit\n")
                        self.assertEqual(p.wait(10), 0)
                    finally:
                        if p.poll() is None:
                            p.kill()


if __name__ == "__main__":
    unittest.main()
