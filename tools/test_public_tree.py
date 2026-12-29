import hashlib
import unittest
from check_public_tree import check_path, check_bundle, check_links
from pathlib import Path
from tempfile import TemporaryDirectory


class PublicTree(unittest.TestCase):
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
