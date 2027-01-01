"""Offline checks for #170."""
import copy
import unittest

import fresh_cost as f


class Costs(unittest.TestCase):
    def setUp(self):
        self.rows = [[i, case, arm, 10_000_000, 15_000_000, [2_999_999]*5, 500]
                     for i, case, arm in f.schedule()]

    def test_pairs(self):
        self.assertEqual(len(self.rows), 20)
        self.assertEqual(sum(row[2] == "candidate" for row in self.rows[::2]), 5)
        for row in self.rows:
            if row[2] == "baseline":
                row[5] = [5_999_998]*5
        text = f.render(self.rows)
        self.assertEqual(text.count("| met |"), 2)
        self.assertIn("50.00%", text)
        first = next(row for row in self.rows if row[2] == "candidate")
        first[5] = [2_000_000]*2+[3_000_000]*3
        self.assertEqual(f.render(self.rows).count("| miss |"), 1)

    def test_archive(self):
        data = f.score.read(f.score.DATA / "m20/fresh.json")
        doc = (f.score.DATA.parent / "M20-FRESHNESS.md").read_text()
        self.assertIn(f.report(data), doc)
        for invalid in (dict(data, inputs={}), dict(data, revisions={})):
            with self.assertRaises(ValueError):
                f.report(invalid)

    def test_invalid(self):
        for rows in (self.rows[:-1], self.rows[::-1]):
            with self.assertRaises(ValueError):
                f.render(rows)
        for col, value in [(3, 16_000_000), (5, [10]*4), (5, [True]*5), (6, 501)]:
            rows = copy.deepcopy(self.rows)
            rows[0][col] = value
            with self.assertRaises(ValueError):
                f.render(rows)


if __name__ == "__main__":
    unittest.main()
