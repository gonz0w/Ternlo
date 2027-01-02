"""Test the deterministic replay without a live model."""
import unittest
from unittest.mock import patch

import ternlobench_baseline as baseline


class Replay(unittest.TestCase):
    def test_scores(self):
        self.assertEqual(baseline.score("retry", "Credit", 10), ("pass", 1))
        self.assertEqual(baseline.score("retry", "Debit", 10), ("wrong", 0))
        self.assertEqual(baseline.score("diagnostic", "E1001", 10), ("wrong", 0))
        self.assertEqual(baseline.score("diagnostic", "E3001", 59999), ("pass", 1))
        self.assertEqual(baseline.score("retry", "bad", 0), ("invalid", 0))

    def test_missing_and_deadline_are_distinct(self):
        self.assertEqual(baseline.score("retry", None, None), ("missing", None))
        self.assertEqual(baseline.score("retry", "Credit", 60000), ("timeout", 0))
        self.assertEqual(baseline.score("diagnostic", "E3001", 60001), ("timeout", 0))

    def test_broken_scorer_stops_comparison(self):
        with self.assertRaises(RuntimeError):
            baseline.score("missing", "Credit", 5)
        with patch.object(baseline, "SCORER_SHA256", "changed"):
            with self.assertRaises(RuntimeError):
                baseline.replay()

    def test_pairs(self):
        rows = baseline.replay()
        self.assertEqual(len(rows), 4)
        self.assertEqual(len({r["input_sha256"] for r in rows}), 4)
        self.assertEqual([r["arm"] for r in rows], ["prompt", "docs", "docs", "prompt"])
        for row in rows:
            self.assertEqual(row["outcomes"], {
                "good": ("pass", 1), "bad": ("wrong", 0),
                "late": ("timeout", 0), "absent": ("missing", None),
            })


if __name__ == "__main__":
    unittest.main()
