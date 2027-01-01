"""Offline checks for the persistent compiler comparison."""
import unittest
import session_cost as s


class SessionCost(unittest.TestCase):
    def test_archive(self):
        data = s.score.read(s.score.DATA / "m20/session.json")
        doc = (s.score.DATA.parent / "M20-SESSION.md").read_text()
        self.assertIn(s.report(data), doc)

    def test_complete_evidence(self):
        with self.assertRaises(ValueError):
            s.report(dict(inputs={}, revisions=s.REVISIONS, rows=[]))

    def test_schedule_and_validation(self):
        order = list(s.schedule())
        self.assertEqual(len(order), 40)
        for case in ("sensor", "route"):
            for i in range(5):
                self.assertCountEqual([lang for n, c, lang in order if i == n and c == case],
                                      ["session", "fast", "elixir", "erlang"])
        rows = [[i, case, lang, 150, 80, 300, 90 if lang == "session" else 0]
                for i, case, lang in order]
        s.validate(rows)
        report = s.render(rows)
        self.assertIn("parity", report)
        self.assertIn("sensor", report)
        for bad in (rows[:-1], rows[::-1], [r[:4]+[0]+r[5:] for r in rows],
                    [r[:6]+[0] for r in rows],
                    [r[:5]+[301, r[6]] if r[2] == "fast" else r for r in rows]):
            with self.assertRaises(ValueError):
                s.validate(bad)


if __name__ == "__main__":
    unittest.main()
