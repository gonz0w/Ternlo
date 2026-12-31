import hashlib
from pathlib import Path
import tempfile
import unittest

import compile_cost as c
import compile_report as r


class Costs(unittest.TestCase):
    def test_order(self):
        rows = list(c.schedule())
        self.assertEqual(len(rows), 40)
        total = 0
        for case in c.CASES:
            starts = [lang for i, task, lang in rows if task == case][::4]
            self.assertEqual(set(starts[:4]), set(c.LANGS))
            orders = [[lang for n, task, lang in rows if task == case and n == i]
                      for i in range(5)]
            first = sum(row.index("base") < row.index("single") for row in orders)
            self.assertIn(first, (2, 3))
            total += first
        self.assertEqual(total, 5)
        self.assertEqual(len(set(rows)), 40)

    def test_archive(self):
        data = r.load()
        with tempfile.TemporaryDirectory() as scratch:
            tmp = Path(scratch)
            c.sources(tmp)
            for name, digest in data["inputs"].items():
                root = c.HERE if name.startswith("sensor.") else tmp
                self.assertEqual(hashlib.sha256((root / name).read_bytes()).hexdigest(), digest)
        self.assertIn(r.render(data), (r.score.DATA.parent / "M20-BUILDS.md").read_text())
        data["revisions"]["base"] = "0"*40
        with self.assertRaises(ValueError):
            r.render(data)

    def test_reject_corrupt_records(self):
        rows = [[i, case, lang, 101, 112, 500] for i, case, lang in c.schedule()]
        probes = [[case, lang, 100, 20, 30, 10] for case in c.CASES for lang in c.BUILDS]
        c.validate(rows, probes)
        for broken in [rows[:-1], rows[::-1], [rows[0][:-1]+[False]] + rows[1:]]:
            with self.assertRaises(ValueError):
                c.validate(broken, probes)
        probes[0][3] = 120
        with self.assertRaises(ValueError):
            c.validate(rows, probes)


if __name__ == "__main__":
    unittest.main()
