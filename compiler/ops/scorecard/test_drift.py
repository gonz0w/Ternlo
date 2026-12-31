import unittest
import io
from contextlib import redirect_stdout
from unittest.mock import patch
from pathlib import Path
import json
import tempfile

import drift as d


def fixture():
    samples = [[lang, case, 10000, count, 100, 1024, 1]
               for r in range(30)
               for case, count in d.REPLAY.items()
               for lang in d.score.LANGS[r % 3:] + d.score.LANGS[:r % 3]]
    return dict(samples=samples, otp="29", erts="17.1.4", guest=1, run=0,
                arm="fresh", setup=dict(schedulers=1, online=1, emulator="jit",
                                        clock="monotonic", resolution=1000000,
                                        warp="multi_time_warp"))


class Drift(unittest.TestCase):
    def test_fixed_replay(self):
        r = fixture()
        rows = d.validate("fresh", r, 1, 0)
        self.assertEqual(rows[1, "cold", "ternlo"], (10000 / 128,) * 2)
        self.assertEqual(len(rows), 6)

    def test_reject_wrong_arm_or_setup(self):
        for key, value in [("arm", "mixed"), ("run", 2), ("guest", 3)]:
            with self.assertRaises(ValueError):
                d.validate("fresh", dict(fixture(), **{key:value}), 1, 0)
        for field in ["online", "schedulers", "resolution", "clock"]:
            r = fixture()
            r["setup"][field] = 0
            with self.assertRaises(ValueError):
                d.validate("fresh", r, 1, 0)

    def test_reject_missing_or_reordered_metrics(self):
        for index, bad in [(0, "elixir"), (2, 0), (3, 64), (4, False), (5, -1), (6, -1)]:
            r = fixture()
            r["samples"][0][index] = bad
            with self.assertRaises(ValueError):
                d.validate("fresh", r, 1, 0)
        for item in ([], [1]):
            r = fixture()
            r["samples"][0][4:] = item
            with self.assertRaises(ValueError):
                d.validate("fresh", r, 1, 0)

    def test_abort_on_first_wrong_arm_and_clean_every_guest(self):
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(d.campaign, "healthy", return_value=True), \
                patch.object(d.campaign, "ssh", side_effect=[json.dumps(fixture()), "", "", ""]) as ssh:
            with self.assertRaises(ValueError):
                d.collect(b"test", Path(tmp)/"out", float("inf"))
            self.assertEqual(ssh.call_count, 4)
            self.assertEqual([c.args[0] for c in ssh.call_args_list], [1,1,2,3])

    def test_published_report(self):
        directory = d.score.DATA / "m20/drift"
        reports = {a: d.score.read(directory / (a + ".json")) for a in d.ARMS}
        report = (d.score.DATA.parent / "M20-DRIFT.md").read_text()
        for fn, args in [(d.history, ()), (d.summarize, (reports,))]:
            out = io.StringIO()
            with redirect_stdout(out):
                fn(*args)
            self.assertIn(out.getvalue(), report)
        reports["stream"]["sessions"][-1]["setup"]["resolution"] += 1
        with self.assertRaisesRegex(ValueError, "mixed runtime or clock"):
            d.verify(reports)

    def test_missing_arm(self):
        with self.assertRaises(ValueError):
            d.verify({"fresh": {"sessions": [fixture()]}})



class History(unittest.TestCase):
    def test_within_session_contrast(self):
        samples = [[None, None, x] for x in [1,2,3,4,100] + [999]*20 + [2,4,6,8,200]]
        self.assertEqual(d.contrast(samples, 2), 2)
        with self.assertRaises(ValueError):
            d.contrast(samples[:-1], 2)

    def test_historical_observations(self):
        old = d.score.read(d.score.DATA / "m20/baseline.json")
        new = d.score.read(d.score.DATA / "m20/services.json")
        for case in d.REPLAY:
            for lang in d.score.LANGS:
                for guest in (1,2,3):
                    self.assertLess(max(d.deltas(old, guest, case, lang, 2)), 1.10)
                    self.assertGreater(min(d.deltas(new, guest, case, lang, 2)), 2)
                    self.assertLess(max(d.deltas(new, guest, case, lang, 4)), 1.01)
                    self.assertGreater(min(d.deltas(new, guest, case, lang, 5)), 2.7)


if __name__ == "__main__":
    unittest.main()
