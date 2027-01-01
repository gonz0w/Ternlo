"""Offline checks for the two distinct compiler lifetimes in #174."""
from pathlib import Path
import unittest

import snapshot_cost as s


class SnapshotCost(unittest.TestCase):
    def test_modes(self):
        for arm, mode in (("baseline", "worker-session"), ("candidate", "snapshot-session")):
            self.assertEqual(s.command(arm, Path("p"), "src", "out"),
                             [Path("p/bin/ternlo-fast"), mode, "--out", "out", "src"])
        with self.assertRaises(KeyError):
            s.command("unknown", Path("p"), "src", "out")

    def test_archive(self):
        data = s.score.read(s.score.DATA / "m20/snapshot.json")
        doc = (s.score.DATA.parent / "M20-SNAPSHOT.md").read_text()
        self.assertIn(s.report(data), doc)

    def test_strict(self):
        rows = [[i, case, arm, 100, 200, [2_999_999]*5, 500]
                for i, case, arm in s.cost.schedule()]
        data = dict(inputs=s.score.read(s.score.DATA / "m20/builds.json")["inputs"],
                    rows=rows, revisions=s.REVISIONS, modes=s.MODES)
        self.assertEqual(s.report(data).count("| met |"), 2)
        rows[1][5] = [3_000_000]*5
        self.assertEqual(s.report(data).count("| miss |"), 1)
        for bad in (dict(data, modes={}), dict(data, revisions={}), dict(data, inputs={})):
            with self.assertRaises(ValueError):
                s.report(bad)


if __name__ == "__main__":
    unittest.main()
