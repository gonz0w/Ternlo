import unittest

import fast_build as f
import score
import fast_report


class FastBuild(unittest.TestCase):
    def test_archive(self):
        expected = (score.DATA.parent / "M20-LAUNCHER.md").read_text()
        self.assertIn(fast_report.render(score.read(score.DATA / "m20/fast.json")), expected)

    def test_report(self):
        data = dict(revisions=f.REVISIONS,
                    inputs=score.read(score.DATA / "m20/builds.json")["inputs"],
                    rows=[[i, case, lang, 100, 80, 300] for i, case, lang in f.schedule()])
        self.assertIn("parity", fast_report.render(data))
        data["inputs"] = {}
        with self.assertRaises(ValueError):
            fast_report.render(data)

    def test_equal_coverage_and_rejections(self):
        rows = [[i, case, lang, 100, 80, 300] for i, case, lang in f.schedule()]
        self.assertEqual(len(rows), 40)
        self.assertEqual({r[2] for r in rows}, {"regular", "fast", "elixir", "erlang"})
        first = 0
        for case in f.c.CASES:
            orders = [[lang for i, task, lang, *_ in rows if i == n and task == case]
                      for n in range(5)]
            count = sum(o.index("fast") < o.index("regular") for o in orders)
            self.assertIn(count, (2, 3))
            first += count
        self.assertEqual(first, 5)
        f.validate(rows)
        for bad in (rows[:-1], rows[::-1], [rows[0][:3]+[0, 1, 1]]+rows[1:],
                    [rows[0][:5]+[301]]+rows[1:]):
            with self.assertRaises(ValueError):
                f.validate(bad)


if __name__ == "__main__":
    unittest.main()
