"""Offline checks of the parallel wall-time model and stock-only target."""
import copy
import unittest

import fresh_profile as p


class FreshProfile(unittest.TestCase):
    def setUp(self):
        # Concurrent tasks deliberately overlap. Each row contains launch,
        # start, finish, stat, read, hash, file count and bytes.
        tasks = [[20+i, 30+i, 130+i, 10, 60, 20, 2, 512] for i in range(8)]
        self.trace = [10, 20, 40, 140, 150, 3, tasks]
        self.rows = [[i, case, arm, 10_000_000, 15_000_000, [2_999_999]*5, 500,
                      [self.trace]*6 if arm == "probe" else []]
                     for i, case, arm in p.base.schedule()]

    def test_overlap(self):
        values = p.account(self.trace, 200)
        self.assertEqual(values["Freshness"], 150)
        self.assertEqual(values["Other build work"], 50)
        self.assertEqual(values["Parallel window"], 120)
        self.assertEqual(values["All reads"], 480)
        self.assertEqual(values["Last task reads"], 60)
        self.assertEqual(values["Last task pre-start"], 17)
        self.assertEqual(values["Last task remainder"], 10)
        self.assertEqual(values["Join tail"], 3)

    def test_bounds(self):
        for col, value in [(1, 41), (4, 201), (5, 0), (6, self.trace[6][:-1])]:
            bad = copy.deepcopy(self.trace)
            bad[col] = value
            with self.assertRaises(ValueError):
                p.account(bad, 200)
        for col, value in [(0, 19), (1, 0), (2, 142), (3, 90), (4, -1), (5, True), (6, 0)]:
            bad = copy.deepcopy(self.trace)
            bad[-1][0][col] = value
            with self.assertRaises(ValueError):
                p.account(bad, 200)

    def test_archive(self):
        data = p.score.read(p.score.DATA / "m20/fresh-profile.json")
        doc = (p.score.DATA.parent / "M20-REPROFILE.md").read_text()
        self.assertIn(p.report(data), doc)
        for invalid in (dict(data, inputs={}), dict(data, revision="unknown")):
            with self.assertRaises(ValueError):
                p.report(invalid)
        changed = copy.deepcopy(data)
        changed["rows"][1][7][1][-1][0][-1] += 1
        with self.assertRaises(ValueError):
            p.report(changed)

    def test_target(self):
        self.assertEqual(p.render(self.rows).count("| met |"), 2)
        self.rows[0][5] = [3_000_000]*5
        self.assertEqual(p.render(self.rows).count("| miss |"), 1)
        for bad in (self.rows[::-1], self.rows[:-1]):
            with self.assertRaises(ValueError):
                p.render(bad)
        self.rows[1][7] = []
        with self.assertRaises(ValueError):
            p.render(self.rows)


if __name__ == "__main__":
    unittest.main()
