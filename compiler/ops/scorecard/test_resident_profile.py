"""Offline checks for #167. No timing or compiler execution."""
import copy
import unittest

import resident_profile as p


class Profile(unittest.TestCase):
    def setUp(self):
        self.rows = []
        for i, case, arm in p.schedule():
            spans = [[[k, j*100_000, j*100_000+50_000] for j, k in enumerate(p.PARTS)]
                     for _ in range(6)] if arm == "probe" else []
            self.rows.append([i, case, arm, 10_000_000, 15_000_000, [2_999_999]*5, 500, spans])

    def test_order_and_target(self):
        self.assertEqual(len(self.rows), 20)
        for name in p.PARTS:
            self.assertIn(f"| {name} | 0.050 ", p.render(self.rows))
        self.assertEqual(sum(row[2] == "stock" for row in self.rows[::2]), 5)
        self.assertEqual(p.render(self.rows).count("| met |"), 2)
        for row in self.rows:
            if row[2] == "probe":
                row[5] = [4_000_000]*5
        self.assertEqual(p.render(self.rows).count("| met |"), 2)
        first = next(row for row in self.rows if row[2] == "stock")
        first[5] = [2_000_000]*2+[3_000_000]*3
        self.assertEqual(p.render(self.rows).count("miss"), 1)

    def test_bad_evidence(self):
        for rows in (self.rows[:-1], self.rows[::-1]):
            with self.assertRaises(ValueError):
                p.render(rows)
        for col, value in [(3, 16_000_000), (5, [10]*4), (6, 501), (7, [])]:
            rows = copy.deepcopy(self.rows)
            next(row for row in rows if row[2] == "probe")[col] = value
            with self.assertRaises(ValueError):
                p.render(rows)

    def test_trace_boundaries(self):
        events = [[k, -9000+j*100, -8950+j*100] for j, k in enumerate(p.PARTS)]
        parsed = p.normalize([[k, a+i*5000, b+i*5000]
                                         for i in range(6) for k, a, b in events])
        self.assertEqual(len(parsed), 6)
        self.assertEqual(parsed[2][0], [p.PARTS[0], 0, 50])
        for bad in (events, events*6, events[:-1]*6):
            with self.assertRaises(ValueError):
                p.normalize(bad)

    def test_archive(self):
        data = p.score.read(p.score.DATA / "m20/resident-profile.json")
        doc = (p.score.DATA.parent / "M20-PROFILE.md").read_text()
        self.assertIn(p.report(data), doc)
        for invalid in (dict(data, inputs={}), dict(data, revision="wrong")):
            with self.assertRaises(ValueError):
                p.report(invalid)

    def test_spans(self):
        spans = next(row[-1][0] for row in self.rows if row[2] == "probe")
        totals = p.phases(spans, 3_000_000)
        self.assertEqual(len(totals), 6)
        self.assertEqual(sum(totals), 3_000_000)
        self.assertEqual(totals[-1], 3_000_000-50_000*len(spans))
        for bad in (spans[::-1], spans[1:], [spans[0]]+spans,
                    [[spans[0][0], 0, 200_000]]+spans[1:]):
            with self.assertRaises(ValueError):
                p.phases(bad, 3_000_000)
        with self.assertRaises(ValueError):
            p.phases(spans, 10)


if __name__ == "__main__":
    unittest.main()
