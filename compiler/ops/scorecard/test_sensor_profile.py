"""Offline evidence checks for #176."""
import copy
import unittest

import sensor_profile as p


class SensorProfile(unittest.TestCase):
    def setUp(self):
        self.events = []
        for i in range(6):
            for j, name in enumerate(p.PARTS):
                start = 1000*i + 100*j
                if name == "worker":
                    self.events.append(["otp", 0, 30])
                self.events.append([name, start, start+50])
        self.rows = [[i, case, arm, 100, 5000, [2999999]*5, 844,
                      p.decode(self.events) if arm == "probe" else []]
                     for i, case, arm in p.schedule()]

    def test_nested_time(self):
        totals = p.account(self.rows[1][-1][0], 1000)
        self.assertEqual(totals["OTP compilation"], 30)
        self.assertEqual(totals["Other worker time"], 20)
        self.assertEqual(totals["Unassigned"], 600)
        self.assertEqual(sum(totals.values()), 1000)

    def test_archive(self):
        data = p.score.read(p.score.DATA / "m20/sensor-profile.json")
        doc = (p.score.DATA.parent / "M20-SENSOR-PROFILE.md").read_text()
        self.assertIn(p.report(data), doc)
        for bad in (dict(data, inputs={}), dict(data, mode="worker-session"),
                    dict(data, revision="unknown")):
            with self.assertRaises(ValueError):
                p.report(bad)

    def test_schedule(self):
        self.assertEqual([r[2] for r in self.rows[::2]], ["stock", "probe", "stock", "probe", "stock"])
        self.rows[1][5] = [4000000]*5
        self.assertIn("| met |", p.render(self.rows))
        self.rows[0][5] = [3000000]*5
        self.assertIn("| miss |", p.render(self.rows))
        for bad in (self.rows[:-1], self.rows[::-1]):
            with self.assertRaises(ValueError):
                p.render(bad)

    def test_bad_trace(self):
        for events in (self.events[:-1], self.events[::-1]):
            with self.assertRaises(ValueError):
                p.decode(events)
        for index, value in [(0, ["check", 0, 101]), (4, ["otp", 0, 51]),
                             (4, ["otp", 0, True]), (5, ["write", 400, 450])]:
            events = copy.deepcopy(self.events)
            events[index] = value
            with self.assertRaises(ValueError):
                p.account(p.decode(events)[0], 1000)


if __name__ == "__main__":
    unittest.main()
