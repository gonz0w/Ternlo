"""Offline regression checks for worker/session comparison."""
import unittest
import session_cost as s


class WorkerCost(unittest.TestCase):
    def test_archive(self):
        data = s.score.read(s.score.DATA / "m20/worker.json")
        doc = (s.score.DATA.parent / "M20-WORKER.md").read_text()
        self.assertIn(s.report(data, s.WORKERS), doc)

    def test_worker_pairs(self):
        rows = [[i, case, lang, 120, 80, 101, 60 if lang in s.WORKERS else 0]
                for i, case, lang in s.schedule(s.WORKERS)]
        self.assertEqual(len(rows), 40)
        for case in s.c.CASES:
            for i in range(5):
                self.assertCountEqual([r[2] for r in rows if r[:2] == [i, case]],
                                      ["session", "worker-session", "elixir", "erlang"])
        table = s.render(rows, s.WORKERS)
        self.assertIn("Saved vs #129", table)
        self.assertIn("worker-session", table)
        for bad in (rows[:-1], rows[::-1], [r[:6]+[0] for r in rows],
                    [r[:5]+[200, r[6]] if r[2] == "session" else r for r in rows]):
            with self.assertRaises(ValueError):
                s.validate(bad, s.WORKERS)


if __name__ == "__main__":
    unittest.main()
