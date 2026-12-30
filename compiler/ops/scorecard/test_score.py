import io
import unittest
from contextlib import redirect_stdout
from copy import deepcopy
import score


class ScoreTest(unittest.TestCase):
    def test_decisions(self):
        for ratios, expected in [
            ([.8]*5, "lead"), ([.99]*5, "lead"), ([1]*5, "parity"),
            ([.95, 1, 1.05, 1, 1], "parity"), ([1.06]*5, "miss"),
            ([.94, .99, .99, 1, 1], "inconclusive"),
            ([1.06, 1, 1, 1, 1], "inconclusive")
        ]:
            self.assertEqual(score.verdict(ratios), expected)
        for bad in [[1]*4, [0]*5, [float("nan")]*5]:
            with self.assertRaises(ValueError):
                score.verdict(bad)

    def test_frozen_table(self):
        data = score.read(score.DATA / "m20/baseline.json")
        rows = score.sessions(data)
        self.assertEqual(len(rows), 72)
        self.assertEqual(data["sessions"][0]["erts"], "17.1.4")
        output = io.StringIO()
        with redirect_stdout(output):
            score.table(rows, score.WIDTHS)
        self.assertEqual(output.getvalue().count("| parity |"), 9)
        self.assertEqual(output.getvalue().count("| miss |"), 15)
        report = (score.DATA.parent / "M20-BASELINE.md").read_text()
        self.assertIn(output.getvalue(), report)

    def test_replay_comparison_evidence(self):
        directory = score.DATA / "m20/replay"
        baseline = score.sessions(score.read(directory.parent / "baseline.json"))
        reports = {}
        for name in ("base", "loop", "direct"):
            raw = score.read(directory / (name + ".json"))
            self.assertEqual(raw["sessions"][0]["erts"], "17.1.4")
            reports[name] = score.sessions(raw)
        output = io.StringIO()
        with redirect_stdout(output):
            score.table(reports["direct"], score.WIDTHS, baseline)
        report = (score.DATA.parent / "M20-REPLAY.md").read_text()
        self.assertIn(output.getvalue(), report)
        self.assertNotIn("investigate", output.getvalue())

    def test_decision_comparison_evidence(self):
        from statistics import median
        from decision_comparison import REVISIONS

        directory = score.DATA / "m20/decisions"
        profiles = score.read(directory / "profile.json")
        baseline = score.sessions(score.read(directory.parent / "baseline.json"))
        runs = []
        for name, revision in REVISIONS.items():
            self.assertEqual(profiles[name]["revision"], revision)
            raw = score.read(directory / (name + ".json"))
            self.assertEqual(raw["sessions"][0]["erts"], "17.1.4")
            runs.append(score.sessions(raw))

        def saving(old, new):
            return 100 * (1 - median(b[0] / a[0] for a, b in zip(old, new, strict=True)))

        report = (score.DATA.parent / "M20-DECISIONS.md").read_text()
        output = io.StringIO()
        with redirect_stdout(output):
            score.table(runs[-1], score.WIDTHS, baseline)
        self.assertIn(output.getvalue(), report)
        for case in score.WIDTHS:
            for guest in (1, 2, 3):
                key = guest, case, "ternlo"
                a, b, c = [run[key] for run in runs]
                cells = [str(guest), case]
                cells += [f"{score.center(x)[0]:.2f}" for x in [baseline[key], a, b, c]]
                cells += [f"{saving(x,y):+.2f}%" for x, y in [(a,b), (b,c), (a,c)]]
                self.assertIn("| " + " | ".join(cells) + " |", report)

    def test_history(self):
        raw = score.read(score.M19)
        rows = score.history(raw)
        self.assertEqual(len(rows), 27)
        self.assertAlmostEqual(rows[1, "cold", "ternlo"][0], 4449.1, places=1)
        for column, value in enumerate(["elixir", "cold", True, 1]):
            broken = deepcopy(raw)
            broken["guests"][0]["samples"][0][column] = value
            with self.assertRaises(ValueError):
                score.history(broken)
        raw["guests"][1]["ns_per_op_median_p95"]["ternlo_cold"][1] += 1
        with self.assertRaises(ValueError):
            score.history(raw)

    def test_synthetic_campaign(self):
        raw = {"sessions": []}
        for run in range(5):
            for shift in range(3):
                guest = (shift + run) % 3 + 1
                batch = []
                for round_id in range(30):
                    for case, width in score.WIDTHS.items():
                        for i in range(3):
                            name = score.LANGS[(i+guest-1+run+round_id)%3]
                            batch.append([name, case, (round_id+1)*width, width])
                raw["sessions"].append(dict(guest=guest, run=run, otp="29", erts="17.0", samples=batch))
        result = score.sessions(raw)
        self.assertEqual(result[2, "cold", "erlang"], [(15.5, 29)]*5)
        for key, value in [("guest", 2), ("run", 1), ("otp", "28"), ("erts", "17.1"), ("samples", [])]:
            broken = deepcopy(raw)
            broken["sessions"][0][key] = value
            with self.assertRaises(ValueError):
                score.sessions(broken)
        raw["sessions"].pop()
        with self.assertRaises(ValueError):
            score.sessions(raw)

    def test_ratios_and_regression(self):
        self.assertEqual(score.ratios([10, 20], [20, 5], [5, 40]), [2, 4])
        self.assertFalse(score.regressed([105, 210], [100, 200]))
        self.assertTrue(score.regressed([100, 211], [100, 200]))
        self.assertTrue(score.regressed([106, 190], [100, 200]))


if __name__ == "__main__":
    unittest.main()
