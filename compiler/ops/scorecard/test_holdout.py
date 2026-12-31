import unittest
import io
from contextlib import redirect_stdout
import score

import holdout as h


def fixture():
    samples = []
    for r in range(30):
        for k, count in h.WIDTHS.items():
            for j in range(3):
                lang = ("ternlo", "elixir", "erlang")[(r + j) % 3]
                tails = [5, 8, 11, 4] if k.startswith("rpc") else []
                samples.append([lang, k, count * 10, count, 123, 2048, 0, *tails])
    return dict(guest=1, run=0, otp="29", erts="17.1.4", samples=samples)


class Contract(unittest.TestCase):
    def test_summary(self):
        result = h.summarize(fixture(), 1, 0, h.WIDTHS)
        self.assertEqual(result[1, "rpc8", "ternlo"], (10, 10))
        self.assertEqual(len(result), 21)

    def test_reject_unmatched_measurements(self):
        for index, value in [(0, "other"), (1, "rpc8"), (2, 0), (3, 0),
                             (4, -1), (5, True), (6, -1)]:
            report = fixture()
            report["samples"][0][index] = value
            with self.assertRaises(ValueError):
                h.summarize(report, 1, 0, h.WIDTHS)

    def test_request_metrics_cannot_be_missing_or_inverted(self):
        for tail in [[], [5, 8, 7, 4], [5, 8, 11, 10]]:
            report = fixture()
            row = next(s for s in report["samples"] if s[1] == "rpc32")
            row[7:] = tail
            with self.assertRaises(ValueError):
                h.summarize(report, 1, 0, h.WIDTHS)

    def test_published_evidence(self):
        raw = score.read(score.DATA / "m20/services.json")
        baseline = score.read(score.DATA / "m20/baseline.json")
        self.assertEqual(raw["sessions"][0]["erts"], baseline["sessions"][0]["erts"])
        groups = h.sessions(raw)
        self.assertEqual(len(groups), 63)
        report = (score.DATA.parent / "M20-SERVICES.md").read_text()
        for cases, reference in [(list(h.WIDTHS)[:5], None),
                                 (["cold", "snapshot"], score.sessions(baseline))]:
            out = io.StringIO()
            with redirect_stdout(out):
                score.table(groups, cases, reference)
            self.assertIn(out.getvalue(), report)
        out = io.StringIO()
        with redirect_stdout(out):
            h.table(raw)
        self.assertIn(out.getvalue(), report)

    def test_incomplete(self):
        report = fixture()
        report["samples"].pop()
        with self.assertRaises(ValueError):
            h.summarize(report, 1, 0, h.WIDTHS)


if __name__ == "__main__":
    unittest.main()
