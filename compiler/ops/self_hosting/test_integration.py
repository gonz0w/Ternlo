"""Validate comparisons offline. Do not run timing in CI."""
import json
import unittest

import bootstrap as b
import integration as i


class Comparison(unittest.TestCase):
    def test_archived_report(self):
        data = json.loads(i.DATA.read_bytes())
        self.assertEqual(data["revision"], "4dd4e6765a9f3cd4321d5c6fe52e5e3431062f93")
        self.assertIn(i.report(data), (b.ROOT / "compiler/M21-INTEGRATION.md").read_text())

    def test_comparison(self):
        base = json.loads(b.DATA.read_bytes())
        data = dict(base, revision="a"*40, lexer="ternlo")
        text = i.report(data)
        self.assertIn("0.494", text)
        self.assertIn("1.000×", text)
        for key, bad in [("artifacts", {}), ("lexer", "elixir"),
                         ("revision", b.REVISION), ("inputs", {}), ("rows", [])]:
            with self.assertRaises(ValueError):
                i.report(dict(data, **{key: bad}))


if __name__ == "__main__":
    unittest.main()
