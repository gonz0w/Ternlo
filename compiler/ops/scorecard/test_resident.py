"""Offline paired results and rejection checks."""
import copy
import unittest

import resident as r


class Resident(unittest.TestCase):
    def setUp(self):
        self.rows = [[i, case, lang, 10_000_000, 30_000_000,
                      [2_000_000, 2_000_000, 2_000_000, 3_000_000, 50_000_000], 500]
                     for i, case, lang in r.schedule()]

    def test_archive(self):
        data = r.score.read(r.score.DATA / "m20/resident.json")
        doc = (r.score.DATA.parent / "M20-RESIDENT.md").read_text()
        self.assertIn(r.report(data), doc)
        with self.assertRaises(ValueError):
            r.report(dict(data, inputs={}))
        with self.assertRaises(ValueError):
            r.report(dict(data, revision="invalid"))

    def test_rotation_and_pairing(self):
        self.assertEqual(len(self.rows), 30)
        for case in ("sensor", "route"):
            orders = [[lang for i, c, lang, *_ in self.rows if i == n and c == case]
                      for n in range(5)]
            for order in orders:
                self.assertCountEqual(order, ("ternlo", "elixir", "erlang"))
            self.assertEqual(len({x[0] for x in orders}), 3)
        self.assertEqual(r.render(self.rows).count("parity"), 4)
        for row in self.rows:
            if row[2] == "ternlo":
                row[5] = [1_000_000]*5
        self.assertEqual(r.render(self.rows).count("lead"), 2)
        self.rows[0][5] = [4_000_000]*5
        self.assertIn("inconclusive", r.render(self.rows))

    def test_reject_bad_records(self):
        for bad in (self.rows[:-1], self.rows[::-1]):
            with self.assertRaises(ValueError):
                r.render(bad)
        for col, value in ((3, 30_000_001), (4, False), (5, [1]*4),
                           (5, [1, 1, 0, 1, 1]), (6, 501)):
            bad = copy.deepcopy(self.rows)
            bad[0][col] = value
            with self.assertRaises(ValueError):
                r.render(bad)


if __name__ == "__main__":
    unittest.main()
