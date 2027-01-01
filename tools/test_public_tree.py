import hashlib
import subprocess
import unittest
from check_public_tree import check_path, check_bundle, check_links
from pathlib import Path
from tempfile import TemporaryDirectory


class PublicTree(unittest.TestCase):
    def test_ci_scratch(self):
        # Exercise the actual shell setup and exit traps without invoking Mix.
        script = Path(__file__).resolve().parents[1] / "compiler/ops/ci.sh"
        setup, marker, _ = script.read_text().partition("mix format --check-formatted")
        self.assertTrue(marker)
        for action, status in [
            ("true", 0), ("exit 17", 17), ("kill -TERM $$", 143),
            ('touch "$out/.hold"', 1),
            ('mv "$out" "$out.saved"; mkdir "$out"; touch "$out/other"', 1),
        ]:
            with self.subTest(action=action), TemporaryDirectory() as tmp:
                base = Path(tmp)
                (base / "ops").mkdir()
                green = base / "_build/m12/green"
                green.mkdir(parents=True)
                path = base / "ops/ci.sh"
                path.write_text(setup + 'touch "$out/output"\n' + action + "\n")
                result = subprocess.run(["sh", path], capture_output=True)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertTrue(green.is_dir())
                if status == 1:
                    self.assertTrue(list(green.parent.glob("ci.*/output")))
                    if "saved" in action:
                        self.assertTrue(list(green.parent.glob("ci.*/other")))
                else:
                    self.assertEqual(list(green.parent.glob("ci.*")), [])

    def test_ci_refuses_redirected_build(self):
        script = Path(__file__).resolve().parents[1] / "compiler/ops/ci.sh"
        with TemporaryDirectory() as tmp:
            base = Path(tmp)
            (base / "ops").mkdir()
            target = base / "other"
            target.mkdir()
            (base / "_build").symlink_to(target)
            path = base / "ops/ci.sh"
            path.write_text(script.read_text().split("mix format --check-formatted")[0])
            result = subprocess.run(["sh", path], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(list(target.iterdir()), [])

    def test_exclusions(self):
        for name in ["compiler/_build/m14/admin", "compiler/tmp/job", ".env.local",
                     "a/peer.key", "a/x.qcow2", "a/node_modules/test", "a/__pycache__/b"]:
            with self.subTest(name=name), self.assertRaises(ValueError):
                check_path(name, b"sample")
        check_path("examples/mature/ternlo.lock", b"{}")
        for value in [b"-----BEGIN " + b"PRIVATE KEY-----", b"/Users" + b"/example/source"]:
            with self.assertRaises(ValueError):
                check_path("lib/source", value)

    def test_complete_manifest(self):
        with TemporaryDirectory() as d:
            p = Path(d)
            files = {"METHOD.md", "LICENSE", "profiles/github.md", "profiles/strict-test-first.md"}
            (p / "profiles").mkdir()
            for name in files:
                (p / name).write_bytes(b"original")
            digest = hashlib.sha256(b"original").hexdigest()
            (p / "SHA256SUMS").write_text("".join(f"{digest}  {n}\n" for n in sorted(files)))
            inventory = files | {"SHA256SUMS", "SOURCE.md"}
            check_bundle(p, inventory)
            with self.assertRaisesRegex(ValueError, "inventory"):
                check_bundle(p, inventory | {"EXTRA"})
            (p / "LICENSE").write_text("changed")
            with self.assertRaisesRegex(ValueError, "checksum"):
                check_bundle(p, inventory)

    def test_links(self):
        check_links("a/page.md", "[guide](../guide.md)", {"guide.md"})
        with self.assertRaises(ValueError):
            check_links("a/page.md", "[guide](../missing.md)", {"guide.md"})


if __name__ == "__main__":
    unittest.main()
